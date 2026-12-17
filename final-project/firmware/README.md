# Tracker firmware and location software

Firmware for the bill tracker, and the scripts and Mac app that fetch its Find My locations.

| Path | What |
|---|---|
| `heystack-nrf5x-master/` | [heystack-nrf5x](https://github.com/pix/heystack-nrf5x) firmware, without the Nordic SDK. My changes: the `nrf52832/armgcc_qfab/` target for the nRF52832-QFAB (256 KB flash / 32 KB RAM), and `KEEP_DEBUG_OPEN` in `main.c`, which keeps SWD open on rev 3 chips. |
| `build.sh`, `merge_and_patch.py` | Build the QFAB firmware, merge the S132 SoftDevice, patch in the keys: `wallet_tracker_qfab.hex` |
| `verify_broadcast.py` | Bluetooth scan that checks whether something nearby is advertising one of the keys. No Apple account needed. |
| `fetch_locations.py` | Fetch and decrypt the Find My reports for the last N days. `--map` writes `map.html`. |
| `findmy_ui/` | Local decrypt server (port 8090) and web map |
| `mac_app/` | Haystack, the Mac app: starts `findmy_ui/server.py` and shows the map and the Bluetooth "Nearby" reading |

Not in the repo: `keys/`, `mh_data/`, `apple_session.json`, `map.html` and the built `.hex` (it contains the public keys).

## Build and flash

1. Nordic SDK 15.3.0 in `heystack-nrf5x-master/nrf-sdk/nRF5_SDK_15.3.0_59ac345/`. Compiler: `brew install --cask gcc-arm-embedded`.
2. Keys: `mkdir -p keys && cd keys && python3 ../heystack-nrf5x-master/tools/generate_keys.py -n 50 -p WALLET`
3. `./build.sh`
4. Flash `wallet_tracker_qfab.hex` with nRF Connect Programmer (Erase & write), through the nRF52 DK debug-out header and the TC2030-CTX-NL cable.

Defaults: 50 keys, a new key every 3 h (`MAX_KEYS`, `KEY_ROTATION_INTERVAL` in `main.h`).

## Locations

1. Run the [macless-haystack](https://github.com/dchristl/macless-haystack) server container on port 6176 and sign in to Apple there.
2. `python3 -m venv .venv && .venv/bin/pip install -r requirements.txt`
3. Either `.venv/bin/python fetch_locations.py 7 --map`, or `findmy_ui/start.command`, or `mac_app/build.sh` and open `mac_app/build/Haystack.app`.

The app looks for this folder in `~/Downloads/wallet-tracker`. To point it here: `defaults write local.haystack.app projectDir <path to this folder>`.
