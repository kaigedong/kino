# Architecture

Two apps, one network and model layer. The macOS app is the reference
implementation and the data-layer test bed; the Apple TV app is the product.

```
Sources/
  Kino/            shared + macOS
    Net/           FnOSClient, Signer, Login, StreamProxy, SessionVault, Uploader
    Model/         Photo, Album, TimelineDay, categories, envelope
    Store/         AppModel (macOS state), Thumbnails (NSImage cache)
    Views/         macOS SwiftUI screens
    Design/        macOS theme
  KinoTV/          tvOS app
    RootView, LibraryTabs, TimelineScreen, PhotoGrid, DatedPhotoList
    ViewerScreen, SearchScreen, SettingsScreen, FilterRail, CarouselScreen
    TVTheme, RemoteImage, AmbientBackdrop, AppSettings
```

`Package.swift` declares only the macOS executable. tvOS has no SwiftPM target
on purpose: it is the portable half of `Sources/Kino` plus `Sources/KinoTV`,
compiled as one module by `tools/tvos-ipa.sh`. Adding a second target would
make every shared edit a two-manifest change.

## Request path

1. `FnOSClient` builds a path relative to the base URL. It never hardcodes
   `/p`: a public share mounts the same photo app under `/s/<id>/busapi/p`.
2. `Signer` adds `authx` for JSON endpoints. Streams need only the session
   cookie.
3. Responses are `{ code, msg, data }`; `code != 0` is an error even with HTTP
   200.
4. Models decode defensively: the server returns more than one list shape.

Self-signed certificates are trusted for the one host the user typed
(`HostTrust`). `AVFoundation` does its own TLS validation and cannot use that
delegate, so video and Live Photo motion are served through an HTTP/1.1
loopback proxy (`StreamProxy`). The proxy forwards the client's `Range`
verbatim; rewriting it breaks `AVFoundation` with a content-range mismatch.

## tvOS state

- `TimelineStore` owns the timeline (months/days), a per-day photo cache, the
  active client, and a `generation` counter. `reload()` is for a cold start
  (phase becomes `.loading`); `refresh()` is for writes (phase stays `.ready`,
  generation bumps, mounted lists re-fetch).
- `FocusRelay` carries focus destinations by identity: `.cell(group:index:)`
  for a grid position, `.control(key)` for a card. The viewer reports its
  origin on close; the matching grid takes the highlight.
- `PhotoGrid` is one list; `DatedPhotoList` puts one grid per day under a month
  and day header. The viewer receives the whole filtered run, so swiping crosses
  days, and the day grids consume a focus request by range.
- `AppSettings` is the only user-tunable state; it lives in `UserDefaults` and
  every default equals the behaviour that shipped before settings existed.
- `AmbientBackdrop` shows a blurred, colour-lifted copy of the focused photo
  behind the grid and viewer. It is built once per path and strength, cached,
  and never re-filtered per frame.

## Design rules worth keeping

- No fake entry points. A control that cannot do anything is removed, not
  disabled.
- Images open on the cached small rendition first, then fill in the original
  with a progress indicator.
- One row for the video read-out; arrows seek, a long press opens actions.
- Motions are defined once: `Photo.isVideo`, `Photo.isLivePhoto`,
  `Photo.thumbPath`, `Photo.videoPath`.
