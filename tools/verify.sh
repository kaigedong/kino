#!/bin/bash
# Build the data layer on its own (no SwiftUI) and run it against a real server.
#
#   tools/verify.sh <base-url> <cookie-name> <cookie-value>
#
# Top-level code is only legal in a file called main.swift, so the harness is
# assembled into a scratch directory rather than compiled in place.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=/tmp/kino-verify-build
rm -rf "$OUT" && mkdir -p "$OUT"
cp Sources/Kino/Net/Signer.swift "$OUT/"
cp Sources/Kino/Net/FnOSClient.swift "$OUT/"
cp Sources/Kino/Model/Models.swift "$OUT/"
cp tools/verify.swift "$OUT/main.swift"

sed -i '' 's#FnOSClient(base: base, token: args\[3\], cookieName: args\[2\])#FnOSClient(base: base, token: args[3], cookieName: args[2], streamBase: "/s/579144fcb339482792/busapi/p")#' "$OUT/main.swift"
xcrun swiftc -O "$OUT"/*.swift -o "$OUT/kino-verify"
"$OUT/kino-verify" "$@"
