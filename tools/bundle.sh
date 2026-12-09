#!/bin/bash
# Wrap the SwiftPM executable into a real .app so macOS treats it as an
# application: Dock icon, menu bar, correct activation and window behaviour.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f Sources/Kino/Net/SignerKey.swift ]; then
  echo "Missing Sources/Kino/Net/SignerKey.swift." >&2
  echo "Run: KINO_SIGN_KEY=... KINO_API_KEY=... ./tools/setup-signer-key.sh" >&2
  exit 2
fi

CONFIG="${1:-release}"
swift build -c "$CONFIG" --product Kino
BIN=".build/$CONFIG/Kino"
APP="build/Kino.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Kino"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Kino</string>
  <key>CFBundleDisplayName</key><string>Kino</string>
  <key>CFBundleIdentifier</key><string>app.kino.photos</string>
  <key>CFBundleExecutable</key><string>Kino</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key><true/>
    <key>NSAllowsLocalNetworking</key><true/>
  </dict>
</dict>
PLIST

# Ad-hoc sign so Keychain and network exceptions behave on a local build.
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "built $APP"
