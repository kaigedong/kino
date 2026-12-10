# Building and sideloading

## Required first step: signing constants

The fnOS web client's key and API key are not in this repository. Create the
gitignored file once:

```bash
KINO_SIGN_KEY=<key> KINO_API_KEY=<api key> ./tools/setup-signer-key.sh
```

They can be extracted from your own server's web bundle; see
`docs/api-notes.md`. A missing `SignerKey.swift` fails the build with that
command in the error message.

## macOS

```bash
swift build                 # plain executable
./tools/bundle.sh           # release .app in build/Kino.app
./tools/bundle.sh debug     # debug build
```

`bundle.sh` writes the Info.plist, copies the binary and ad-hoc signs the app.

## Apple TV

```bash
./tools/tvos-ipa.sh         # device build -> build/KinoTV.ipa (unsigned)
./tools/tvos-ipa.sh sim     # simulator build -> build/KinoTV-sim.app
```

tvOS has no SwiftPM target: the script compiles `Sources/Kino/Net`,
`Sources/Kino/Model` and `Sources/KinoTV` as one module with `swiftc`, then
writes an Xcode-shaped Info.plist and, when present, compiles the asset
catalog. The `.ipa` is intentionally unsigned; a sideloading tool re-signs it
with your own certificate and team. The actual install flow, and the traps in
it, are in [install-apple-tv.md](install-apple-tv.md).

Deployment floor is 26.0. `KINO_TVOS_MIN=27.0` raises it, and the SDK version
is used for the `DT*` keys. If a build refuses to install on tvOS 26, check
that the floor was not raised.

## Simulator

The simulator build carries the `KINO_*` verification hooks:

- `KINO_COOKIE` + `KINO_BASE`: session and host, no login screen.
- `KINO_TAB=photos|albums|people|categories|trash|settings|search`: start on a tab.
- `KINO_OPEN=1|<n>`: open a photo; `KINO_VIDEO=1`: open a video.
- `KINO_ALBUM=<name>`: push an album; `KINO_SEARCH=<keyword>`: seed search.
- `KINO_IDLE=<seconds>`: idle timeout before the slideshow.
- `KINO_BAR=1`, `KINO_CONFIRM=1`, `KINO_CAROUSEL_SOURCE=...`: UI states for screenshots.

Hooks live under `#if DEBUG` except the cookie/base pair, which is documented
in `DebugSession.swift` because a sideloaded build has no debug flag and needs
a way to reach a server.
