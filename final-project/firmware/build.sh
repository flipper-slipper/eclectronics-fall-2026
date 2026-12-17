#!/bin/bash
# Builds heystack-nrf5x for nRF52832-QFAB (256 KB / 32 KB), merges the S132 SoftDevice,
# patches in keys/output-WALLET/WALLET_keyfile, and writes wallet_tracker_qfab.hex.
# Needs: brew install --cask gcc-arm-embedded
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/heystack-nrf5x-master"
SDK="$REPO/nrf-sdk/nRF5_SDK_15.3.0_59ac345"
GCC="$(command -v arm-none-eabi-gcc || true)"
[ -n "$GCC" ] || { echo "arm-none-eabi-gcc not found. Run: brew install --cask gcc-arm-embedded"; exit 1; }
GCC_BIN="$(dirname "$GCC")/"

cd "$REPO/nrf52832/armgcc_qfab"
make clean >/dev/null
make nrf52832_xxaa GNU_INSTALL_ROOT="$GCC_BIN" GNU_VERSION="$(arm-none-eabi-gcc -dumpversion)" -j8
"${GCC_BIN}arm-none-eabi-size" _build/nrf52832_xxaa.out

python3 "$HERE/merge_and_patch.py" \
  _build/nrf52832_xxaa.hex \
  "$SDK/components/softdevice/s132/hex/s132_nrf52_6.1.1_softdevice.hex" \
  "$HERE/keys/output-WALLET/WALLET_keyfile" \
  "$HERE/wallet_tracker_qfab.hex"
echo
echo "Done. Flash $HERE/wallet_tracker_qfab.hex with Programmer: Add file -> Erase & write."
