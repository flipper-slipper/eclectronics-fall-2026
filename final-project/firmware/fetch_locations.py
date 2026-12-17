#!/usr/bin/env python3
"""Fetch and decrypt Find My location reports for the 50 WALLET keys.

Apple sign-in and anisette run in the local Macless-Haystack container (http://127.0.0.1:6176).
This script sends it only the hashed advertisement keys; the reports come back encrypted and are
decrypted here with the private keys, which never leave this Mac.

Usage:  .venv/bin/python fetch_locations.py [days] [--map]      (default 7 days)
  --map  also writes map.html (coordinates only, no keys) and opens it in the browser.
"""
import argparse
import base64
import html
import json
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

from findmy import KeyPair, LocationReport

NAME = "Wallet"  # tracker name shown in the output and on the map

HERE = Path(__file__).resolve().parent
KEYS_FILE = HERE / "keys" / "output-WALLET" / "WALLET.keys"
MAP_FILE = HERE / "map.html"
ENDPOINT = "http://127.0.0.1:6176/"
_args = argparse.ArgumentParser(description=__doc__.splitlines()[0])
_args.add_argument("days", nargs="?", type=int, default=7)
_args.add_argument("--map", action="store_true")
ARGS = _args.parse_args() if __name__ == "__main__" else _args.parse_args([])
DAYS = ARGS.days


def load_keys(keys_file: Path = KEYS_FILE) -> list[KeyPair]:
    """Private + advertisement + hashed keys from WALLET.keys; each private key must derive the other two."""
    fields: dict[str, list[bytes]] = {"Private key": [], "Advertisement key": [], "Hashed adv key": []}
    for line in keys_file.read_text().splitlines():
        name, sep, val = line.partition(":")
        if sep and name.strip() in fields:
            fields[name.strip()].append(base64.b64decode(val.strip()))
    priv, adv, hashed = fields.values()
    if not priv or not len(priv) == len(adv) == len(hashed):
        sys.exit("WALLET.keys: private/advertisement/hashed key counts differ.")
    keys = []
    for i, (p, a, h) in enumerate(zip(priv, adv, hashed)):
        kp = KeyPair(p, name=f"#{i}")
        if kp.adv_key_bytes != a or kp.hashed_adv_key_bytes != h:
            sys.exit(f"WALLET.keys: key #{i}'s private key does not derive its advertisement key.")
        keys.append(kp)
    return keys


def fetch(keys: list[KeyPair]) -> list[dict]:
    """One request per key: Apple's fetch answers only for the last id in a request (verified 2026-12-15)."""
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(6) as ex:
        return [e for part in ex.map(_fetch_one, keys) for e in part]


def _fetch_one(k: KeyPair) -> list[dict]:
    body = json.dumps({"ids": [k.hashed_adv_key_b64], "days": DAYS}).encode()
    req = urllib.request.Request(ENDPOINT, data=body, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=90) as r:
            return json.load(r).get("results", [])
    except urllib.error.HTTPError as e:
        sys.exit(f"Endpoint error HTTP {e.code}; see: docker logs --tail 40 macless-haystack")
    except urllib.error.URLError as e:
        sys.exit(f"Endpoint not reachable at {ENDPOINT} ({e.reason}). Is the macless-haystack container running?")


def main() -> None:
    keys = load_keys()
    print(f"Loaded {len(keys)} keys; private keys match the advertisement keys.")
    results = fetch(keys)

    by_hash = {k.hashed_adv_key_b64: (i, k) for i, k in enumerate(keys)}
    found, failed = [], 0
    for entry in results:
        i, k = by_hash.get(entry.get("id"), (None, None))
        if k is None:
            continue
        r = LocationReport(base64.b64decode(entry["payload"]), k.hashed_adv_key_bytes)
        try:
            r.decrypt(k)
        except Exception:  # noqa: BLE001 - count and skip malformed reports
            failed += 1
            continue
        found.append((i, r))

    keys_hit = len({i for i, _ in found})
    print(f"{len(found)} reports in the last {DAYS} days, from {keys_hit} of {len(keys)} keys"
          + (f" ({failed} could not be decrypted)." if failed else "."))
    if not found:
        print("No reports yet: an Apple device must see the tracker and upload its location.")
        return

    idx, r = max(found, key=lambda t: t[1].timestamp)
    age_min = (datetime.now(timezone.utc) - r.timestamp).total_seconds() / 60
    print()
    print(f"{NAME}: newest report (key #{idx})")
    print(f"  time      {r.timestamp:%Y-%m-%d %H:%M:%S %Z} ({age_min:.0f} min ago)")
    print(f"  lat, lon  {r.latitude:.6f}, {r.longitude:.6f}")
    print(f"  accuracy  {r.horizontal_accuracy} m")
    print(f"  map       https://maps.apple.com/?ll={r.latitude:.6f},{r.longitude:.6f}"
          f"&q={urllib.parse.quote(NAME)}")
    if ARGS.map:
        write_map(found)
        print(f"  map.html  {MAP_FILE}")
        subprocess.run(["open", str(MAP_FILE)], check=False)


def write_map(found: list) -> None:
    """Leaflet page: every report as a dot, newest with its accuracy circle, track in time order."""
    pts = sorted(({"t": r.timestamp.strftime("%Y-%m-%d %H:%M %Z"), "ts": r.timestamp.timestamp(),
                   "lat": r.latitude, "lon": r.longitude, "acc": r.horizontal_accuracy, "key": i}
                  for i, r in found), key=lambda p: p["ts"])
    MAP_FILE.write_text(MAP_TEMPLATE.replace("__NAME__", html.escape(NAME))
                        .replace("__POINTS__", json.dumps(pts)))


MAP_TEMPLATE = """<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>__NAME__</title>
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="https://unpkg.com/leaflet@1.9.4/dist/leaflet.css"
 integrity="sha256-p4NxAoJBhIIN+hmNHrzRCf9tD/miZyoHS5obTRR9BMY=" crossorigin="">
<script src="https://unpkg.com/leaflet@1.9.4/dist/leaflet.js"
 integrity="sha256-20nQCchB9co0qIjJZRGuk2/Z9VM+kNiyxNV1lvTlZBo=" crossorigin=""></script>
<style>html,body,#map{height:100%;margin:0;font:14px -apple-system,sans-serif}
#info{position:absolute;z-index:1000;top:10px;left:50px;background:#fff;padding:8px 12px;
border-radius:8px;box-shadow:0 1px 4px #0004}</style></head>
<body><div id="map"></div><div id="info"></div><script>
const name = "__NAME__", pts = __POINTS__;
const map = L.map("map");
L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png",
  {maxZoom: 19, attribution: "&copy; OpenStreetMap contributors"}).addTo(map);
const ll = pts.map(p => [p.lat, p.lon]);
L.polyline(ll, {color: "#888", weight: 2, dashArray: "4 4"}).addTo(map);
pts.forEach((p, n) => {
  const last = n === pts.length - 1;
  L.circleMarker([p.lat, p.lon], {radius: last ? 9 : 5, color: last ? "#d00" : "#36c", fillOpacity: .8})
    .bindPopup(`<b>${last ? name + " (latest)" : name}</b><br>${p.t}<br>&plusmn;${p.acc} m &middot; key #${p.key}`)
    .addTo(map);
  if (last) L.circle([p.lat, p.lon], {radius: p.acc, color: "#d00", weight: 1, fillOpacity: .1}).addTo(map);
});
const last = pts[pts.length - 1];
document.getElementById("info").innerHTML =
  `<b>${name}</b> &middot; ${pts.length} reports &middot; latest ${last.t} (&plusmn;${last.acc} m)`;
map.fitBounds(L.latLngBounds(ll).pad(0.3), {maxZoom: 17});
</script></body></html>
"""


if __name__ == "__main__":
    main()
