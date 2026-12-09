#!/bin/bash
# Build the video harness and run it against a real server.
#
#   tools/verify-video.sh <base-url> <cookie-header>
#
# As with verify.sh, the compiler's output is kept whole and its exit status is
# the script's: filtering it through `grep error: | head || true` hid build
# failures behind a missing binary.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=/tmp/kino-video-build
BIN="$OUT/kino-video"
rm -rf "$OUT" && mkdir -p "$OUT"
cp Sources/Kino/Net/Signer.swift Sources/Kino/Net/FnOSClient.swift \
   Sources/Kino/Net/StreamProxy.swift Sources/Kino/Model/Models.swift "$OUT/"
cp tools/verify-video.swift "$OUT/main.swift"

xcrun swiftc -O "$OUT"/*.swift -o "$BIN"

[ -x "$BIN" ] || { echo "verify-video: no binary at $BIN — the build failed" >&2; exit 1; }
exec "$BIN" "$@"
