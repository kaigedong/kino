#!/bin/bash
# Build the data layer on its own (no SwiftUI) and run it against a real server.
#
#   tools/verify.sh <base-url> <cookie-header>
#
# Top-level code is only legal in a file called main.swift, so the harness is
# assembled into a scratch directory rather than compiled in place.
#
# The compiler's output is not filtered and its exit status is not swallowed:
# this script used to pipe swiftc through `grep error: | head || true`, which
# reduced a failed build to a few stray lines and let the run continue to a
# binary that was never written.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=/tmp/kino-verify-build
BIN="$OUT/kino-verify"
rm -rf "$OUT" && mkdir -p "$OUT"
cp Sources/Kino/Net/Signer.swift "$OUT/"
# SignerKey.swift is generated and gitignored, but Signer.swift will not
# compile without it: the snapshot build has to run setup-signer-key.sh
# first, exactly like the app does.
cp Sources/Kino/Net/SignerKey.swift "$OUT/"
cp Sources/Kino/Net/FnOSClient.swift "$OUT/"
cp Sources/Kino/Net/AlbumQueries.swift "$OUT/"
cp Sources/Kino/Net/SearchQueries.swift "$OUT/"
cp Sources/Kino/Model/Models.swift "$OUT/"
cp tools/verify.swift "$OUT/main.swift"

xcrun swiftc -O "$OUT"/*.swift -o "$BIN"

[ -x "$BIN" ] || { echo "verify: no binary at $BIN — the build failed" >&2; exit 1; }
exec "$BIN" "$@"
