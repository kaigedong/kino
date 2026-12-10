# Live Photos

A Live Photo is a still plus a short motion clip. The server exposes both, but
the marker differs by API.

## Detection

- Own library: `additional.thumbnail.videoUrl` is non-empty.
- Shared albums: the payload has no `additional` block at all; the marker is
  `isLive == 1`. In a 2000-row shared album, 1480 rows carried `isLive: 1`,
  174 were ordinary stills, 346 were videos (**measured**).
- Own-library rows use `isLive: 2` or `3` for Live Photos (and `0` otherwise),
  so treating only `1` as live does not misclassify them (**measured**).

The client therefore treats a photo as live when
`!isVideo && (videoUrl non-empty || isLive == 1)`.

## Two different URLs

- Still: `/p/api/v1/stream/p/t/<id>/o/<uuid>`. For a Live Photo this is the HEIC
  or JPEG still. Use it for the poster and for the picture.
- Motion: `/p/api/v1/stream/v/<id>`. For a Live Photo this is a QuickTime file;
  `UIImage` cannot decode it. For an ordinary still the same route often 404s.

Using `/stream/v/` as a fallback for a still is the bug that produces a broken
image for shared Live Photos. The still path must never fall back there.

## Playback

tvOS cannot validate a self-signed certificate inside AVFoundation, so the
motion is fetched through the loopback Range proxy and played with
`AVPlayer`. The still stays underneath; the motion layer fades in when the
first frame is ready, and the still is uncovered when the clip ends.

## Verification

Two screenshots one second apart should differ inside the picture area; after
the clip ends, the same area must be stable. A still photo must show zero
change and must not offer a “replay motion” action. This is how the current
implementation was checked, including a shared-album Live Photo with no
`additional` block.
