#!/usr/bin/env python3
"""Scan for Find My (offline finding) advertisements and check whether any carry one of
YOUR keys from keys/output-WALLET/WALLET.keys. No Apple account involved.

Find My adv (Apple company ID 0x004C), manufacturer data after the company ID:
  [0]=0x12 type  [1]=0x19 length  [2]=status  [3:25]=key[6:28]  [25]=key[0]>>6  [26]=hint
(The first 6 key bytes are the BLE MAC address, which macOS hides, so we match on bytes 6-28.)
"""
import asyncio, base64, os, sys, time
from bleak import BleakScanner

HERE = os.path.dirname(os.path.abspath(__file__))
KEYS = os.path.join(HERE, "keys", "output-WALLET", "WALLET.keys")
SCAN_SECONDS = int(sys.argv[1]) if len(sys.argv) > 1 else 30

mine = {}
for line in open(KEYS):
    if line.startswith("Advertisement key:"):
        k = base64.b64decode(line.split(":", 1)[1].strip())
        mine[k[6:28]] = (len(mine), k)
print(f"Loaded {len(mine)} of your keys. Scanning {SCAN_SECONDS}s... keep the DK powered on and nearby.\n")

seen_other, hits = set(), {}

def on_adv(dev, adv):
    d = adv.manufacturer_data.get(0x004C)
    if not d or len(d) < 27 or d[0] != 0x12 or d[1] != 0x19:
        return
    tail = bytes(d[3:25])
    if tail in mine:
        idx, k = mine[tail]
        top_ok = (k[0] >> 6) == d[25]
        if idx not in hits:
            print(f"MATCH  key #{idx}  RSSI {adv.rssi} dBm  status 0x{d[2]:02x}  top-bits {'ok' if top_ok else 'MISMATCH'}")
        hits[idx] = adv.rssi
    else:
        seen_other.add(tail)

async def main():
    async with BleakScanner(on_adv):
        await asyncio.sleep(SCAN_SECONDS)
    print()
    print(f"Other Find My devices seen (AirTags, iPhones, etc.): {len(seen_other)}")
    if hits:
        print(f"PASS: the board is broadcasting your key(s) {sorted(hits)} in valid Find My format.")
    elif seen_other:
        print("FAIL: scanner works (it saw other Find My devices) but none carried your keys.")
    else:
        print("INCONCLUSIVE: no Find My advertisements seen at all. Check Bluetooth permission for Terminal.")

asyncio.run(main())
