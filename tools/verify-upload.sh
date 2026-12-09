#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
command -v ffmpeg >/dev/null 2>&1 || { printf '%s\n' 'FAIL  ffmpeg is required'; exit 1; }
command -v swiftc >/dev/null 2>&1 || { printf '%s\n' 'FAIL  swiftc is required'; exit 1; }

tmpdir=$(mktemp -d /tmp/kino-upload.XXXXXX)
cleanup() {
    case "$tmpdir" in
        /tmp/kino-upload.*) rm -rf "$tmpdir" ;;
        *) printf 'FAIL  refusing to remove unexpected path: %s\n' "$tmpdir" >&2 ;;
    esac
}
trap cleanup EXIT

photo="$tmpdir/KinoUploadVerification-$(uuidgen).jpg"
binary="$tmpdir/verify-upload"
ffmpeg -v error -f lavfi -i color=c=red:s=64x64 -frames:v 1 -q:v 3 -y "$photo"
printf 'Generated test JPEG: %s\n' "$photo"

swiftc -parse-as-library -swift-version 5 -module-name KinoUploadVerification \
    -o "$binary" \
    "$root/Sources/Kino/Net/FnOSClient.swift" \
    "$root/Sources/Kino/Net/Signer.swift" \
    "$root/Sources/Kino/Net/SignerKey.swift" \
    "$root/Sources/Kino/Model/Models.swift" \
    "$root/Sources/Kino/Net/Uploader.swift" \
    "$root/tools/verify-upload.swift"

: "${KINO_COOKIE_FILE:?set KINO_COOKIE_FILE to your session cookie file}"
# `:` only proves the variable is set. The binary used to be handed to the
# colon builtin instead of being run, so this check passed without uploading
# anything. Run it now, with the cookie exported where it can read it.
export KINO_COOKIE_FILE
"$binary" "$photo"
