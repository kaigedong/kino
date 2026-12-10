# fnOS API notes

Reusable conclusions from probing a live server. These hold for any fnOS
install; this document contains no host, account, or library data.

Labels: **measured** means the request was sent and the reply read; **code**
means it came from the shipped web client; **unproven** is a hypothesis.

## Envelope and signing

Every JSON response is `{ code, msg, data }`; `code != 0` is an error even when
the HTTP status is 200. Most write endpoints answer `data: null`.

`authx` is required for JSON endpoints. The web client's formula (**measured**):

```
payload = md5(decoded(canonicalQuery))   // GET
payload = md5(rawBody)                   // POST
sign    = md5(KEY _ path _ nonce _ timestamp _ payload _ APIKEY)
authx   = "nonce=<6 digits>&timestamp=<ms>&sign=<md5>"
```

`path` excludes the query string; the query is sorted, percent-encoded with
spaces as `%20`, then decoded again before hashing.

### Signing constants

`KEY` and `APIKEY` are constants of the fnOS web bundle, not per-user secrets.
They are **not** committed here; `tools/setup-signer-key.sh` writes the
gitignored `Sources/Kino/Net/SignerKey.swift` from `KINO_SIGN_KEY` and
`KINO_API_KEY`. Extract them from your own server's web client (the values are
obfuscated with a byte XOR in the bundle). Possessing them grants nothing:
requests still need a valid session cookie.

## Login

There is no HTTP login endpoint. `POST /p/api/v1/login` answers 501. The web
client logs in over `wss://<host>/websocket?type=main`; see `login.md`.

Session cookies are `osrt` + `ost` (**measured**): only `ost` gives
`code 5000 invalid sign`, only `osrt` gives 401, both together work.

## Endpoints that lie

1. `gallery/getList?album_id=N` silently ignores the album for someone else's
   album and returns the whole library. The endpoint that really scopes to an
   album is `GET /p/api/v1/album/baby/getList?albumId=N&startTime=...&endTime=...`
   (space-separated date format `yyyy:MM:dd HH:mm:ss`). The name suggests growth
   albums; it serves any album, including shared ones (**measured**).
2. Every filter on `gallery/getList` (`file_type`, `keyword`, `category`, …) is
   accepted and ignored: `code 0`, no filtering. The only endpoint that really
   filters is `POST /p/api/v2/search/results` with
   `{"keyword":"","filters":[{"filterName":"file_type","filterValue":"video"}],"antiFilters":[]}`.
   It under-reports: a library with 778 videos answered 410 for `video`.
3. A scene is not a filter. The web client sends the scene name as the keyword
   to `POST /p/api/v1/magic-search/do {"keyword":"婚礼"}`. Results can be a
   superset of the category page. The AI endpoint intermittently answers
   `50300 rpc call failed` (**measured**), so callers need a retry path.

## Streams

- `/p/api/v1/stream/v/<id>` is the video, and for a Live Photo it is the motion
  clip. For a normal still it may 404; the still lives at the thumbnail
  endpoint.
- `/p/api/v1/stream/p/t/<id>/<size>/<uuid>` with `size` in `xs|s|m|o` serves
  stills. `o` is the largest (HEIC or JPEG); `m` is a fast JPEG and is what
  grids and placeholders use.
- Streams need only the cookie, not `authx` (**measured**).
- `HEAD` answers 501; probe length with `Range: bytes=0-0` (**measured**).
- `Range: bytes=-N` (suffix form) returns wrong bytes; use an explicit start
  (**measured**). fnOS answers 416 when an explicit end runs past EOF, so an
  open-ended range must stay open-ended across any proxy hop.
- A 206 response may omit `Content-Range`; reconstruct it from the request range
  and the total, or AVFoundation rejects the asset.

## Photos and Live Photos

The payload carries a ready-made `additional.thumbnail` block with `mUrl`,
`sUrl`, `xsUrl`, `originalUrl`, `videoUrl`. Prefer those URLs over composed
paths: they already carry the right mount point (`/p` vs `/s/<id>/busapi/p`).

A Live Photo is marked either by a non-empty `additional.thumbnail.videoUrl`
(own library) or by `isLive == 1` (shared albums, which drop `additional`
entirely). The still must come from the `.o` thumbnail; `/stream/v/` for a Live
Photo is a QuickTime file and will not decode as an image.

## What is not solved

- Upload: the session lacks the credential the upload endpoint expects.
- Creating shares: not confirmed.
- Exact counts: the search endpoint under-reports and the timeline count is the
  server's own number; do not treat either as authoritative.
