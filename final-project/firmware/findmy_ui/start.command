#!/bin/zsh
# Starts the Find My-style app with Bluetooth "Nearby" detection. Close this window to stop it.
cd "$(dirname "$0")/.." || exit 1
(sleep 2; open http://127.0.0.1:8090) &
exec .venv/bin/python -u findmy_ui/server.py
