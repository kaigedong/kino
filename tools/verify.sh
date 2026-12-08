#!/bin/bash
# Build the data layer on its own (no SwiftUI) and run it against a real server.
#
#   tools/verify.sh <base-url> <cookie-header>
#
# Top-level code is only legal in a file called main.swift, so the harness is
# assembled into a scratch directory rather than compiled in place.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=/tmp/kino-verify-build
rm -rf "$OUT" && mkdir -p "$OUT"
cp Sources/Kino/Net/Signer.swift "$OUT/"
cp Sources/Kino/Net/FnOSClient.swift "$OUT/"
cp Sources/Kino/Net/AlbumQueries.swift "$OUT/"
cp Sources/Kino/Net/SearchQueries.swift "$OUT/"
cp Sources/Kino/Model/Models.swift "$OUT/"
cp tools/verify.swift "$OUT/main.swift"

xcrun swiftc -O "$OUT"/*.swift -o "$OUT/kino-verify" 2>&1 | grep -E "error:" | head -n 10 || true
"$OUT/kino-verify" "$@"
