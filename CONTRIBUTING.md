# Contributing

Thanks for looking. This is a small, deliberately boring Swift codebase; the
rules below keep it that way.

## Build and verify

```bash
./tools/bundle.sh debug          # macOS
./tools/tvos-ipa.sh sim          # tvOS simulator binary
```

The signing constants are required and intentionally absent from the repo:

```bash
KINO_SIGN_KEY=... KINO_API_KEY=... ./tools/setup-signer-key.sh
```

Data-layer changes must be verified against your own server:

```bash
./tools/verify.sh "https://<your-host>:5667" "$(cat "$KINO_COOKIE_FILE")"
```

The script prints PASS/FAIL and exits non-zero on failure. Optional real-library
checks are enabled with `VERIFY_GROWTH_ALBUM`, `VERIFY_SHARED_ALBUM` and
`VERIFY_PHOTO_ALBUM`; without them those checks are reported as skipped.

## Hard rules

- Never commit a session cookie, token, password, `/tmp` path, internal host,
  real person or album name, media hash, `.ipa`, `.app`, or signing material.
  `SignerKey.swift` is generated and gitignored; keep it that way.
- Do not add third-party dependencies.
- Swift language mode stays v5 (see `Package.swift`).
- Do not add fake entry points. If an endpoint cannot do something, the UI must
  not pretend it can. This is the product's oldest rule.
- Keep the two image caches separate. tvOS has no AppKit; the divergence is
  intentional.

## Evidence style

Claims in code comments and PRs say how they were established:

- **measured** — sent the request, read the reply, or ran the UI and compared
  screenshots.
- **code** — derived from the shipped web client or this repository.
- **unproven** — a hypothesis that has not been tested yet.

Numbers need units and the machine they came from. “Faster” without a run is
not evidence.

## Pull requests

Small and single-purpose. Include the `verify.sh` output (never the cookie),
the build commands you ran, and screenshots or AX dumps for focus changes.
Interface discoveries are welcome as docs; put reusable conclusions in
`docs/api-notes.md`, not only in a PR comment.
