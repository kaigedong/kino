#!/bin/bash
# Build the Apple TV app and wrap it into an unsigned .ipa for atvloadly.
#
# There is no SwiftPM target for tvOS on purpose. The TV app is the portable half
# of Sources/Kino (Net + Model) plus Sources/KinoTV, compiled into one module.
# Adding a target would mean restructuring files other work is editing.
#
#   tools/tvos-ipa.sh         device build -> build/KinoTV.app, build/KinoTV.ipa
#   tools/tvos-ipa.sh sim     simulator build -> build/KinoTV-sim.app
#
# The .ipa is deliberately unsigned: atvloadly re-signs it with the person's own
# certificate and team id, and a signature here would only be replaced.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f Sources/Kino/Net/SignerKey.swift ]; then
  echo "Missing Sources/Kino/Net/SignerKey.swift." >&2
  echo "Run: KINO_SIGN_KEY=... KINO_API_KEY=... ./tools/setup-signer-key.sh" >&2
  exit 2
fi

MODE="${1:-device}"
APP="KinoTV"
BUNDLE_ID="app.kino.tv"
SHORT_VERSION="0.1"
# A build stamp rather than a counter file: it keeps increasing across a wiped
# build directory, and it says which build is on the TV when someone asks.
BUILD_NUMBER="${KINO_BUILD_NUMBER:-$(date +%Y%m%d%H%M%S)}"
OUT="build"

# The deployment target follows the installed SDK instead of repeating a version
# literal in four places (device target, simulator target, Info.plist
# MinimumOSVersion, actool). A literal rots silently: the binary keeps claiming a
# version the SDK no longer matches. 26.0 stays as the fallback for an offline or
# broken xcrun, and KINO_TVOS_MIN pins a lower target for a TV that has not been
# updated yet.
SDK_VERSION="$(xcrun --sdk appletvos --show-sdk-version 2>/dev/null || true)"
SDK_VERSION="${SDK_VERSION:-26.0}"
# Deployment floor. The SDK is 27, but the app has always shipped with a
# 26.0 floor and a television on tvOS 26 must still install it; override
# with KINO_TVOS_MIN only when a build really needs the newer floor.
MIN_TVOS="${KINO_TVOS_MIN:-26.0}"

case "$MODE" in
  device)
    SDK="$(xcrun --sdk appletvos --show-sdk-path)"
    TARGET="arm64-apple-tvos$MIN_TVOS"
    PLATFORM="AppleTVOS"
    APP_DIR="$OUT/$APP.app"
    DEBUG_FLAGS=()
    ;;
  sim)
    SDK="$(xcrun --sdk appletvsimulator --show-sdk-path)"
    TARGET="arm64-apple-tvos$MIN_TVOS-simulator"
    PLATFORM="AppleTVSimulator"
    APP_DIR="$OUT/$APP-sim.app"
    # The simulator build carries the verification hooks the Mac app has under
    # `#if DEBUG` (KINO_OPEN). The .ipa is built without them.
    DEBUG_FLAGS=(-DDEBUG)
    ;;
  *)
    echo "usage: $0 [device|sim]" >&2
    exit 2
    ;;
esac

# The Info.plist has to describe the toolchain that produced the binary the way
# Xcode's own archive does, because the sideloading signer decides the platform
# from those keys. Ask the active SDK rather than hard-coding a version.
SDK_BUILD="$(xcrun --sdk appletvos --show-sdk-build-version 2>/dev/null || echo unknown)"
XCODE_VERSION="$(xcodebuild -version 2>/dev/null | awk 'NR==1{printf "%d%02d", $2, $3}' || echo unknown)"
XCODE_BUILD="$(xcodebuild -version 2>/dev/null | awk 'NR==2{print $3}' || echo unknown)"

SOURCES=(
  Sources/Kino/Net/*.swift
  Sources/Kino/Model/*.swift
  Sources/KinoTV/*.swift
)

# The clang importer reads SDKROOT, not -sdk, and warns about the macOS sysroot
# on every module it builds without it.
export SDKROOT="$SDK"

# The compiler keeps its module caches under /var/folders by default and starts
# macro plugins through `sandbox-exec`. Both are outside this workspace, so a
# sandboxed shell (the way an agent runs this script) turns every `@Observable`
# and `@State` into "swift-plugin-server produced malformed response". Point the
# caches inward and let the plugin server start: the flags are harmless on an
# unrestricted machine and the difference is a build versus no build here.
CACHE="$OUT/.cache"
mkdir -p "$CACHE/swift" "$CACHE/clang"
SANDBOX_FLAGS=(-disable-sandbox
               -module-cache-path "$CACHE/swift"
               -Xcc "-fmodules-cache-path=$CACHE/clang")

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR"

echo "compiling $MODE — $TARGET"
# -swift-version 5 mirrors Package.swift's `swiftLanguageMode(.v5)`; the portable
# sources were written for it. -parse-as-library because the entry point is an
# `@main` App, not a main.swift.
xcrun swiftc \
  -sdk "$SDK" \
  -target "$TARGET" \
  -swift-version 5 \
  -parse-as-library \
  -O \
  "${SANDBOX_FLAGS[@]}" \
  ${DEBUG_FLAGS[@]+"${DEBUG_FLAGS[@]}"} \
  "${SOURCES[@]}" \
  -o "$APP_DIR/$APP"

cat > "$APP_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Kino</string>
  <key>CFBundleDisplayName</key><string>Kino</string>
  <!-- Stable forever: atvloadly treats a changed identifier as a different app,
       so an update would install beside the old build instead of replacing it. -->
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$APP</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$PLATFORM</string></array>
  <!-- The DT* block is not decoration. plumesign (atvloadly's signer) reads the
       platform from here; a plist without it gets the app treated as iOS, the
       App ID is registered for iOS, and Apple answers the profile request with
       8220 "Your team has no devices" — because the team's only device is a tvOS
       one. Xcode writes these keys into every archive; a hand-rolled bundle has
       to write them itself. -->
  <key>DTCompiler</key><string>com.apple.compilers.llvm.clang.1_0</string>
  <key>DTPlatformName</key><string>appletvos</string>
  <key>DTPlatformVersion</key><string>$SDK_VERSION</string>
  <key>DTPlatformBuild</key><string>$SDK_BUILD</string>
  <key>DTSDKName</key><string>appletvos$SDK_VERSION</string>
  <key>DTSDKBuild</key><string>$SDK_BUILD</string>
  <key>DTXcode</key><string>$XCODE_VERSION</string>
  <key>DTXcodeBuild</key><string>$XCODE_BUILD</string>
  <!-- tvOS apps carry this too: TVOS is part of the iOS platform family. -->
  <key>LSRequiresIPhoneOS</key><true/>
  <key>UIDeviceFamily</key><array><integer>3</integer></array>
  <key>UIRequiredDeviceCapabilities</key><array><string>arm64</string></array>
  <key>MinimumOSVersion</key><string>$MIN_TVOS</string>
  <key>UIUserInterfaceStyle</key><string>Dark</string>
  <!-- The names must match what actool puts in the catalog; on tvOS the icon
       group is called "App Icon & Top Shelf Image", not "App Icon". -->
  <key>CFBundleIcons</key>
  <dict>
    <key>CFBundlePrimaryIcon</key><string>App Icon</string>
  </dict>
  <key>TVTopShelfImage</key>
  <dict>
    <key>TVTopShelfPrimaryImage</key><string>Top Shelf Image</string>
    <key>TVTopShelfPrimaryImageWide</key><string>Top Shelf Image Wide</string>
  </dict>
  <!-- The NAS is on the LAN and answers on a self-signed certificate; without
       this exception the app cannot reach it at all. -->
  <key>NSLocalNetworkUsageDescription</key><string>Kino 在局域网里直接连接你的飞牛 NAS 读取照片，不经过任何中转服务器。</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key><true/>
    <key>NSAllowsLocalNetworking</key><true/>
  </dict>
</dict>
</plist>
PLIST

# The home screen icon and the Top Shelf placeholder live in an asset catalog;
# tvOS reads neither from a flat PNG. actool wants the group name, not the icon
# name: "App Icon & Top Shelf Image".
CATALOG="Resources/tvOS/Assets.xcassets"
if [ -d "$CATALOG" ]; then
  xcrun actool "$CATALOG" \
    --compile "$APP_DIR" \
    --platform appletvos \
    --target-device tv \
    --minimum-deployment-target "$MIN_TVOS" \
    --filter-for-device-model AppleTV \
    --app-icon "App Icon & Top Shelf Image" \
    --output-partial-info-plist /tmp/kino-icon-keys.plist >/dev/null
fi

plutil -lint "$APP_DIR/Info.plist" >/dev/null

if [ "$MODE" = "device" ]; then
  rm -rf "$OUT/Payload" "$OUT/$APP.ipa"
  mkdir -p "$OUT/Payload"
  cp -R "$APP_DIR" "$OUT/Payload/$APP.app"
  # -X drops extended attributes: the archive has to be the app and nothing else.
  ( cd "$OUT" && zip -qry -X "$APP.ipa" Payload )
  rm -rf "$OUT/Payload"
  echo "built $OUT/$APP.ipa ($(stat -f%z "$OUT/$APP.ipa") bytes)"
else
  echo "built $APP_DIR"
fi
