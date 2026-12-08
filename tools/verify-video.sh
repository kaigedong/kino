#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=/tmp/kino-video-build
rm -rf "$OUT" && mkdir -p "$OUT"
cp Sources/Kino/Net/Signer.swift Sources/Kino/Net/FnOSClient.swift \
   Sources/Kino/Net/StreamProxy.swift Sources/Kino/Model/Models.swift "$OUT/"
cp tools/verify-video.swift "$OUT/main.swift"
xcrun swiftc -O "$OUT"/*.swift -o "$OUT/kino-video" 2>&1 | grep -E "error:" | head -n 5 || true
"$OUT/kino-video" "$@"
