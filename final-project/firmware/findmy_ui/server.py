#!/usr/bin/env python3
"""Local Find My-style app for your OpenHaystack trackers.

Serves the UI at http://127.0.0.1:8090. Private keys stay in this process: it asks the
Macless-Haystack endpoint (127.0.0.1:6176) for reports by hashed key, decrypts them here and
gives the page coordinates only. Run from Terminal.app (Bluetooth allowed) and it also marks
items it can hear as "Nearby".

Run:  .venv/bin/python findmy_ui/server.py [--no-ble] [--address]
Items: findmy_ui/items.json  ({id, name, emoji, keys: path to a .keys file})
"""
import argparse
import asyncio
import base64
import json
import sys
import time
from pathlib import Path

import aiohttp
from aiohttp import web

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import fetch_locations as fl  # noqa: E402
from findmy import LocationReport  # noqa: E402

HERE = Path(__file__).resolve().parent
ENDPOINT = "http://127.0.0.1:6176/"
DAYS = 7
CACHE_S = 120       # automatic refresh: ask Apple at most every 2 min (one request per key)
PARALLEL = 6        # requests in flight to the endpoint
NEARBY_S = 60       # "Nearby" if heard over Bluetooth in the last minute
NOMINATIM = "https://nominatim.openstreetmap.org/reverse"


def load_items() -> list[dict]:
    items = []
    for it in json.loads((HERE / "items.json").read_text()):
        keys = fl.load_keys(ROOT / it["keys"])
        items.append({
            "id": it["id"], "name": it["name"], "emoji": it.get("emoji", "📍"), "keys": keys,
            "image": ROOT / it["image"] if it.get("image") else None,
            "by_hash": {k.hashed_adv_key_b64: i for i, k in enumerate(keys)},
            "by_tail": {k.adv_key_bytes[6:28]: i for i, k in enumerate(keys)},
        })
    return items


class State:
    def __init__(self, items, ble: bool, address: bool):
        self.items = items
        self.reports: dict[str, list[dict]] = {it["id"]: [] for it in items}
        self.fetched_at = 0.0
        self.error: str | None = None
        self.nearby: dict[str, dict] = {}
        self.ble = "starting" if ble else "off"
        self.address = address
        self.addr_cache: dict[str, str] = {}
        self.lock = asyncio.Lock()
        self.http: aiohttp.ClientSession | None = None

    async def refresh(self, force: bool = False) -> None:
        async with self.lock:
            if time.time() - self.fetched_at < (15 if force else CACHE_S):
                return
            # Apple's fetch answers only for the LAST id in a request (verified 2026-12-15), so ask one key per request.
            ids = [k.hashed_adv_key_b64 for it in self.items for k in it["keys"]]
            sem = asyncio.Semaphore(PARALLEL)

            async def one(hid: str) -> list[dict] | int:
                async with sem:
                    async with self.http.post(ENDPOINT, json={"ids": [hid], "days": DAYS},
                                              timeout=aiohttp.ClientTimeout(total=90)) as r:
                        if r.status != 200:
                            return r.status
                        return (await r.json(content_type=None)).get("results", [])

            try:
                answers = await asyncio.gather(*(one(h) for h in ids), return_exceptions=True)
            except Exception as e:  # noqa: BLE001
                self.error = f"Report fetch failed: {type(e).__name__}"
                return
            if any(isinstance(a, aiohttp.ClientConnectorError) for a in answers):
                self.error = "Can't reach the Macless-Haystack container on port 6176. Is it running?"
                return
            failed = [a for a in answers if not isinstance(a, list)]
            if len(failed) == len(answers):
                codes = sorted({a for a in failed if isinstance(a, int)})
                self.error = (f"Report fetch failed (HTTP {', '.join(map(str, codes)) or 'error'}). Apple may have "
                              "refused the session; see: docker logs --tail 40 macless-haystack")
                return
            results = [e for a in answers if isinstance(a, list) for e in a]
            new = {it["id"]: {} for it in self.items}
            for entry in results:
                for it in self.items:
                    i = it["by_hash"].get(entry.get("id"))
                    if i is None:
                        continue
                    k = it["keys"][i]
                    rep = LocationReport(base64.b64decode(entry["payload"]), k.hashed_adv_key_bytes)
                    try:
                        rep.decrypt(k)
                    except Exception:  # noqa: BLE001
                        continue
                    p = {"t": rep.timestamp.timestamp(), "lat": rep.latitude, "lon": rep.longitude,
                         "acc": rep.horizontal_accuracy, "key": i}
                    new[it["id"]][(p["t"], p["lat"], p["lon"])] = p
            self.reports = {iid: sorted(d.values(), key=lambda p: p["t"]) for iid, d in new.items()}
            self.fetched_at = time.time()
            self.error = f"{len(failed)} of {len(answers)} key lookups failed; showing the rest." if failed else None

    async def place(self, lat: float, lon: float) -> str | None:
        """Street-level place name for the newest report (OpenStreetMap Nominatim, cached)."""
        if not self.address:
            return None
        ck = f"{lat:.4f},{lon:.4f}"
        if ck in self.addr_cache:
            return self.addr_cache[ck]
        try:
            async with self.http.get(NOMINATIM, params={"lat": lat, "lon": lon, "format": "jsonv2", "zoom": 18},
                                     headers={"User-Agent": "personal-findmy-ui/1.0"},
                                     timeout=aiohttp.ClientTimeout(total=8)) as r:
                a = (await r.json()).get("address", {}) if r.status == 200 else {}
        except Exception:  # noqa: BLE001
            return None
        first = a.get("amenity") or a.get("building") or " ".join(x for x in (a.get("house_number"), a.get("road")) if x)
        town = a.get("town") or a.get("city") or a.get("village") or a.get("suburb")
        name = ", ".join(x for x in (first, town) if x) or None
        self.addr_cache[ck] = name
        return name

    def on_adv(self, dev, adv) -> None:
        d = adv.manufacturer_data.get(0x004C)
        if not d or len(d) < 27 or d[0] != 0x12 or d[1] != 0x19:
            return
        tail = bytes(d[3:25])
        for it in self.items:
            i = it["by_tail"].get(tail)
            if i is not None:
                self.nearby[it["id"]] = {"seen": time.time(), "rssi": adv.rssi, "key": i}

    async def ble_loop(self) -> None:
        try:
            from bleak import BleakScanner
            async with BleakScanner(self.on_adv):
                self.ble = "on"
                await asyncio.Event().wait()
        except asyncio.CancelledError:
            raise
        except Exception as e:  # noqa: BLE001
            self.ble = f"unavailable ({type(e).__name__})"


async def api_state(request: web.Request) -> web.Response:
    st: State = request.app["state"]
    await st.refresh(force=request.query.get("force") == "1")
    now = time.time()
    out = []
    for it in st.items:
        reps = st.reports[it["id"]]
        nb = st.nearby.get(it["id"])
        latest = reps[-1] if reps else None
        out.append({
            "id": it["id"], "name": it["name"], "emoji": it["emoji"], "reports": reps,
            "image": f"/api/image/{it['id']}" if it["image"] and it["image"].is_file() else None,
            "place": await st.place(latest["lat"], latest["lon"]) if latest else None,
            "nearby": {"rssi": nb["rssi"], "ago": now - nb["seen"], "key": nb["key"]}
                      if nb and now - nb["seen"] < NEARBY_S else None,
        })
    return web.json_response({"items": out, "fetched_at": st.fetched_at or None, "error": st.error,
                              "ble": st.ble, "now": now})


async def api_beacons(request: web.Request) -> web.Response:
    """Public broadcast bytes (advertisement key bytes 6..27) per item, for Bluetooth "Nearby" in the Mac app.
    These are what the tracker transmits over the air; no private keys."""
    st: State = request.app["state"]
    return web.json_response({"items": [{"id": it["id"], "tails": [t.hex() for t in it["by_tail"]]} for it in st.items]})


async def api_image(request: web.Request) -> web.StreamResponse:
    st: State = request.app["state"]
    it = next((i for i in st.items if i["id"] == request.match_info["id"]), None)
    if not it or not it["image"] or not it["image"].is_file():
        raise web.HTTPNotFound()
    return web.FileResponse(it["image"])


async def index(request: web.Request) -> web.FileResponse:
    return web.FileResponse(HERE / "index.html", headers={"Cache-Control": "no-store"})


async def on_startup(app: web.Application) -> None:
    st: State = app["state"]
    st.http = aiohttp.ClientSession()
    if st.ble != "off":
        app["ble_task"] = asyncio.create_task(st.ble_loop())


async def on_cleanup(app: web.Application) -> None:
    if "ble_task" in app:
        app["ble_task"].cancel()
    await app["state"].http.close()


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--no-ble", action="store_true", help="don't scan Bluetooth for nearby items")
    ap.add_argument("--address", action="store_true", help="look up place names (sends the newest coordinates to OpenStreetMap Nominatim)")
    ap.add_argument("--port", type=int, default=8090)
    a = ap.parse_args()
    app = web.Application()
    app["state"] = State(load_items(), ble=not a.no_ble, address=a.address)
    app.router.add_get("/", index)
    app.router.add_get("/api/state", api_state)
    app.router.add_get("/api/beacons", api_beacons)
    app.router.add_get("/api/image/{id}", api_image)
    app.on_startup.append(on_startup)
    app.on_cleanup.append(on_cleanup)
    print(f"Find My-style app: http://127.0.0.1:{a.port}")
    web.run_app(app, host="127.0.0.1", port=a.port, print=None)


if __name__ == "__main__":
    main()
