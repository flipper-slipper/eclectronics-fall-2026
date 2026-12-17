#!/usr/bin/env python3
"""Merge app hex + SoftDevice hex, patch in the Find My keys, write one flashable .hex.
Stands in for Nordic's mergehex/hex2bin.py and the Makefile's patched_ step."""
import sys

def read_hex(path, mem):
    base = 0
    for line in open(path):
        line = line.strip()
        if not line.startswith(":"):
            continue
        b = bytes.fromhex(line[1:])
        n, addr, typ, data = b[0], (b[1] << 8) | b[2], b[3], b[4:4 + b[0]]
        if typ == 0:
            for i, v in enumerate(data):
                a = base + addr + i
                if a in mem and mem[a] != v:
                    sys.exit(f"overlap at 0x{a:08x} between app and SoftDevice")
                mem[a] = v
        elif typ == 2:
            base = int.from_bytes(data, "big") << 4
        elif typ == 4:
            base = int.from_bytes(data, "big") << 16
        elif typ == 1:
            break

def write_hex(path, mem):
    out, upper = [], None
    def rec(addr, typ, data):
        b = bytes([len(data), (addr >> 8) & 0xFF, addr & 0xFF, typ]) + bytes(data)
        return ":" + (b + bytes([(-sum(b)) & 0xFF])).hex().upper()
    addrs = sorted(mem)
    i = 0
    while i < len(addrs):
        a = addrs[i]
        if (a >> 16) != upper:
            upper = a >> 16
            out.append(rec(0, 4, upper.to_bytes(2, "big")))
        chunk = [mem[a]]
        while (i + len(chunk) < len(addrs) and len(chunk) < 16
               and addrs[i + len(chunk)] == a + len(chunk)
               and ((a + len(chunk)) >> 16) == upper):
            chunk.append(mem[a + len(chunk)])
        out.append(rec(a & 0xFFFF, 0, chunk))
        i += len(chunk)
    out.append(":00000001FF")
    open(path, "w").write("\n".join(out) + "\n")

app_hex, sd_hex, keyfile, out_hex = sys.argv[1:5]
mem = {}
read_hex(sd_hex, mem)
read_hex(app_hex, mem)

keys = open(keyfile, "rb").read()[1:]          # first byte = key count, same as Makefile's skip=1
lo, hi = min(mem), max(mem)
blob = bytes(mem.get(a, 0xFF) for a in range(lo, hi + 1))
marker = b"OFFLINEFINDINGPUBLICKEYHERE!"
off = blob.find(marker)
if off < 0:
    sys.exit("key placeholder not found in firmware")
for i, v in enumerate(keys):
    mem[lo + off + i] = v
patched = bytes(mem.get(a, 0xFF) for a in range(lo, hi + 1))
if b"ENDOFKEYSENDOFKEYSENDOFKEYS!" not in patched:
    sys.exit("end-of-keys marker missing after patch: keyfile too big for MAX_KEYS?")
# nRF52 rev 3: UICR.APPROTECT (0x10001208) = HwDisabled (0x5A). Erase & write clears UICR,
# so put the unlock value in the hex itself or the chip locks SWD at the next reset.
import os
if os.environ.get('KEEP_DEBUG_OPEN', '1') == '1':
    for i, v in enumerate((0x5A, 0, 0, 0)):
        mem[0x10001208 + i] = v
    print('UICR.APPROTECT = HwDisabled (debug stays open)')
write_hex(out_hex, mem)
app_end = max(a for a in mem if 0x26000 <= a < 0x10000000)
print(f"patched {len(keys)//28} keys at 0x{lo+off:05x}")
print(f"app ends at 0x{app_end:05x}; QFAB flash ends at 0x40000 -> {'OK' if app_end < 0x40000 else 'TOO BIG'}")
print(f"wrote {out_hex}")
