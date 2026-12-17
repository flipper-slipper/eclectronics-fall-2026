#!/bin/zsh
# Builds Haystack.app into mac_app/build/ and signs it with your Apple Development certificate.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Haystack.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
[[ -f AppIcon.icns ]] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
xcrun swiftc -parse-as-library -swift-version 5 -O \
  -target "$(uname -m)-apple-macos26.0" \
  Sources/*.swift -o "$APP/Contents/MacOS/Haystack"
IDENT=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
codesign --force --sign "${IDENT:--}" --timestamp=none "$APP"
codesign --verify --verbose=1 "$APP"
echo "Built $PWD/$APP (signed: ${IDENT:-ad-hoc})"
