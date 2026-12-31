# Podcast Studio API server

The example API that generated SDKs are verified against for file upload and
download. A podcast studio holds shows and their episodes as JSON records,
and each record carries files: an episode's audio and transcript, a show's
artwork. The records hold only each file's metadata (`size`, `type`, `etag`,
`digest`, `modified`); the bytes live in a store of their own and move
through routes of their own.

It is a Fastify server written in TypeScript, with in-memory stores loaded
from `podcast.data.json` at start. Its OpenAPI definition is
`def/podcastdemo-1.0.0-openapi-3.0.0.yaml`.

## Running it

Node.js 24 or later.

```bash
npm install
npm test               # unit and integration tests, over real sockets
npm run server         # build, then listen on http://localhost:8903,
                       # with two more origins on ports 8904 and 8905
npm run validate       # check a running server against the definition
npm run validate:full  # start a server of its own, then check it
```

The server listens on a loopback host only, and refuses to start on any
other. These environment variables configure it:

| Variable | Default | Meaning |
| --- | --- | --- |
| `HOST` | `localhost` | `localhost`, `127.0.0.1` or `::1` |
| `PORT` | `8903` | Listening port |
| `PODCASTDEMO_SECOND_PORT` | `8904` | The second origin's port |
| `PODCASTDEMO_THIRD_PORT` | `8905` | The third origin's port |
| `PODCASTDEMO_FAULTS` | off | `1`, `true`, `yes` or `on` turns fault arming on |
| `PODCASTDEMO_TOKEN` | `podcastdemo-local-token` | The bearer credential |
| `PODCASTDEMO_MAX_AUDIO` | 64 MiB | Largest audio upload, in bytes |
| `PODCASTDEMO_MAX_ARTWORK` | 1 MiB | Largest artwork upload |
| `PODCASTDEMO_MAX_TRANSCRIPT` | 1 MiB | Largest transcript upload |
| `PODCASTDEMO_MAX_SESSIONS` | 32 | Open uploads at once, for each of the four kinds: sessions of the API, uploads at a link, sessions at a link, and uploads in parts |
| `PODCASTDEMO_SESSION_TTL_MS` | one day | Lifetime of an open upload |
| `PODCASTDEMO_LINK_TTL_MS` | 15 minutes | Lifetime of a link to one file or part |
| `PODCASTDEMO_PART_SIZE` | 1 MiB | Size of each part of an upload, but for the last |
| `DATA_PATH` | `podcast.data.json` | The seed data |
| `LOG_LEVEL` | `error` | Fastify log level |

`npm run validate` reads the same variables, so give it the ones the server
was started with.

## The credential

Every route requires `Authorization: Bearer <token>`. A missing or wrong
credential is a 401 with `WWW-Authenticate: Bearer realm="podcastdemo"`. The
default token is for local use only; set `PODCASTDEMO_TOKEN` for anything
else.

```bash
curl -H 'Authorization: Bearer podcastdemo-local-token' \
  http://localhost:8903/api/show
```

## Routes

| Method | Path | What it does |
| --- | --- | --- |
| `GET`, `POST` | `/api/show` | List shows; create one (JSON) |
| `GET`, `PUT`, `DELETE` | `/api/show/{show_id}` | Load, update, remove a show and everything beneath it |
| `GET`, `PUT` | `/api/show/{show_id}/artwork` | The artwork, `image/png` |
| `GET` | `/api/show/{show_id}/feed` | RSS of the published episodes, `application/rss+xml` |
| `GET` | `/api/show/{show_id}/episode` | List episodes |
| `POST` | `/api/show/{show_id}/episode` | Create an episode with its audio, `multipart/form-data` |
| `GET`, `PUT`, `DELETE` | `/api/show/{show_id}/episode/{episode_id}` | Load, update, remove an episode |
| `POST` | `/api/show/{show_id}/episode/{episode_id}/publish` | `{"publish": true}` or `false` |
| `GET`, `HEAD`, `PUT` | `/api/show/{show_id}/episode/{episode_id}/audio` | The audio, `audio/wav` |
| `GET`, `PUT` | `/api/show/{show_id}/episode/{episode_id}/transcript` | The transcript, `text/vtt` |
| `GET` | `/api/show/{show_id}/episode/{episode_id}/audio-download-link` | A link to the audio at the storage |
| `POST` | `/api/show/{show_id}/episode/{episode_id}/audio-upload-link` | A link that takes new audio |
| `POST` | `/api/show/{show_id}/episode/{episode_id}/audio-upload-complete` | Make the file that arrived there the episode's audio |
| `POST` | `/api/show/{show_id}/episode/{episode_id}/audio-session` | Open an upload session at a link, as Microsoft Graph does |
| `POST` | `/api/show/{show_id}/episode/{episode_id}/audio-resumable` | The same, as Google does |
| `POST` | `/api/upload` | Open a resumable upload session (JSON) |
| `GET`, `HEAD`, `PATCH`, `DELETE` | `/api/upload/{upload_id}` | Load it, read its offset, append to it, abandon it |
| `POST` | `/api/multipart` | Open an upload in parts (JSON) |
| `GET`, `DELETE` | `/api/multipart/{multipart_id}` | Load it, abandon it |
| `GET` | `/api/multipart/{multipart_id}/part` | The parts that the storage holds |
| `POST` | `/api/multipart/{multipart_id}/part/{part_number}` | A link that takes one part |
| `POST` | `/api/multipart/{multipart_id}/complete` | Join the parts |

The routes from `audio-download-link` to `audio-resumable` and those of an
upload in parts need the second origin, and are absent from an app built
without it.

### Files

A file download sends `ETag`, `Content-Length` and a SHA-256 `Repr-Digest`
(RFC 9530), and answers `If-None-Match` with 304. The audio also takes a
single byte `Range`, answered with 206 and `Content-Range`, or 416 when no
byte of it exists; `If-Range` keeps the range only while the strong tag
still matches. A multi-range request is answered with the whole file.

A file upload replaces the file whole. `If-Match` guards it with 412, and a
`Repr-Digest` sent with the audio is checked, with 400 on a mismatch. A body
over its cap is a 413 and a body of another media type a 415.

The multipart create takes the fields `title` and `number` and one file part
`audio` of type `audio/wav`. The part's file name is never used; the episode
gets an identifier the server generates, as every record does.

### Upload sessions

A session speaks the core of the tus 1.0.0 protocol, opened with a JSON
create:

```bash
T='Authorization: Bearer podcastdemo-local-token'
curl -H "$T" -H 'Content-Type: application/json' \
  -d '{"show_id":"studio","episode_id":"pilot","slot":"audio","size":1000}' \
  http://localhost:8903/api/upload
curl -I -H "$T" -H 'Tus-Resumable: 1.0.0' http://localhost:8903/api/upload/<id>
curl -X PATCH -H "$T" -H 'Tus-Resumable: 1.0.0' -H 'Upload-Offset: 0' \
  -H 'Content-Type: application/offset+octet-stream' \
  --data-binary @part.bin http://localhost:8903/api/upload/<id>
```

`HEAD` reads `Upload-Offset` and `Upload-Length`. `PATCH` appends at the
offset the session is at, or answers 409 with that offset; a missing or
different `Tus-Resumable` is a 412. When the offset reaches the size, the
bytes fill the slot the session names, `audio` or `transcript`. A `digest`
given at create is checked then, and a mismatch restarts the session from
zero.

Beyond the core, the session routes speak three tus extensions, which
`OPTIONS /api/upload` (and `OPTIONS /api/upload/{upload_id}`) list in
`Tus-Extension`, beside `Tus-Resumable`, `Tus-Version` and `Tus-Max-Size`:

- `creation`: a `POST /api/upload` with no body, carrying `Tus-Resumable`,
  `Upload-Length` and `Upload-Metadata` (`show_id`, `episode_id`, and
  optionally `slot`, `type` and `digest`, each base64 as tus defines; other
  keys, such as `filename`, are ignored), answers 201 with `Location`.
- `expiration`: `Upload-Expires` on the creation, `HEAD` and `PATCH` answers.
- `termination`: `DELETE` with `Tus-Resumable` answers 204 with it.

These extensions, the second origin and the fault routes are outside the
definition, so a generated SDK sees only the JSON create.

### Links to the storage

Object stores hand out signed URLs, and here the second origin is that
store. A URL carries an expiry and a signature in its query, needs no other
credential, takes one method, and works until its time is up:

| Route | Answer |
| --- | --- |
| `audio-download-link` | 200 `{"url", "expires_at", "size", "type", "sha256"}`, with `Cache-Control: no-store`; the digest is hexadecimal |
| `audio-upload-link` | 201 `{"url", "method", "headers", "expires_at", "upload_id"}`; the `PUT` has to carry those headers |
| `audio-upload-complete` | takes `{"upload_id"}` and answers with the episode; 400 while no file has arrived |

A file that has arrived stays with its upload until `audio-upload-complete`
takes it. The upload, and its file with it, ends after
`PODCASTDEMO_SESSION_TTL_MS`, or with its episode.

```bash
curl -H "$T" http://localhost:8903/api/show/studio/episode/pilot/audio-download-link
curl -o pilot.wav '<url>'
```

### Upload sessions at a link

`audio-session` answers in Microsoft Graph's names, `uploadUrl`,
`expirationDateTime`, and `nextExpectedRanges`; `audio-resumable` answers as
Google does, with an empty body and the URL in `Location`. The URL is at the
second origin, and the last byte makes the file the episode's audio:

| At the URL | Graph's way | Google's way |
| --- | --- | --- |
| `PUT` with `Content-Range: bytes 0-9/100` | 202 with the ranges still expected and a later expiry | 308 with the bytes held in `Range` |
| the last append | 201 with the episode, and the session is gone | 200 with the episode |
| each append but the last | a multiple of 320 KiB | a multiple of 256 KiB |
| an append at another offset | 416 | bytes held already are ignored, and a gap is a 400 |
| the state | `GET` | `PUT` with `Content-Range: bytes */100` |
| `DELETE` | 204 | 499 |

A session that ran out, or was ended, is a 404. The two imitate those
services; a run against them is another matter.

### Uploads in parts

`POST /api/multipart` takes `show_id`, `episode_id`, `size`, and optionally
`slot`, `type`, and `digest`, and answers with the `part_size` to cut the
file by. Each part has a link of its own at the second origin, and the
`ETag` that answers its `PUT` is what the completion states, its quotes
included:

```bash
curl -H "$T" -H 'Content-Type: application/json' \
  -d '{"show_id":"studio","episode_id":"pilot","size":1000}' \
  http://localhost:8903/api/multipart
curl -X POST -H "$T" http://localhost:8903/api/multipart/<id>/part/1
curl -i -X PUT --data-binary @part.bin '<upload_url>'
curl -H "$T" -H 'Content-Type: application/json' \
  -d '{"parts":[{"part_number":1,"etag":"\"<tag>\""}]}' \
  http://localhost:8903/api/multipart/<id>/complete
```

The completion answers with the episode. It is a 400 that names the numbers
where a part has not arrived, is left out, or is stated with another tag,
and a 400 as well where a part has another size than its place asks for or
the whole does not match the `digest` given at the start. The upload then
stays open, so the part can be sent again.

### What a project states in its guide

The definition alone tells apidef about the download link, the upload link,
the Graph-like session, and a part's link. Three facts are the project's to
state in `guide.aontu`:

- the operation that ends a write by `audio-upload-link` is
  `audio_upload_complete`, which takes the link's `upload_id`;
- `audio-resumable` hands out its link in the `Location` header, for an
  upload session in Google's dialect;
- a finished upload in parts fills the episode's audio.

## Faults

With `PODCASTDEMO_FAULTS` set, the server takes a request that arms a fault
for the next matching call to an `/api` route, or to a signed URL of the
second origin; the fault is then spent. Unset, the `/debug/fault` routes do
not exist (404) and no fault can fire. The routes take no credential.

```bash
curl -X POST http://localhost:8903/debug/fault \
  -H 'Content-Type: application/json' \
  -d '{"fault":"cut","match":{"method":"GET","path":"/api/show/studio/episode/pilot/audio"},"after":1000}'
```

| Request | Answer |
| --- | --- |
| `POST /debug/fault` | 201 with the armed fault: `id`, `fault`, `match`, `count`, `params`; 400 on any key or value it does not take |
| `GET /debug/fault` | 200 `{"armed": [...], "fired": [{"id", "fault", "method", "path"}]}`, with `"origin": "second"` on one that fired there |
| `DELETE /debug/fault` | 204; disarms everything and clears `fired` |

The body is `fault`, an optional `match`, an optional `count` (a positive
integer, default 1: the number of matching calls it fires on), and the
fault's own parameters at the top level. `match.method` is a method in any
case; `match.path` is a request path without its query, exact, or a prefix
when it ends in `*`; `match.origin` is `api`, the default, or `second`.
Without `match` the next call to any `/api` route matches. A request refused
for its credential, or for the signature or expiry of its URL, neither fires
nor spends a fault, and when several faults match, the one armed first
fires.

A fault acts at one of four points: before the request body is read
(request), after it is read and before the route runs (answer), once a
file download is planned (download), or as the storage keeps a file
(store). A download fault matches only a file `GET` or `HEAD`, and one
marked with a body below only a download that sends a body, so a `HEAD` or a
304 passes it by.

| Fault | Point | Parameters | What the server does | Rule |
| --- | --- | --- | --- | --- |
| `cut` | download, body | `after` (bytes, default 1024) | Declares the full `Content-Length`, sends `after` bytes, and destroys the connection | S10, resume |
| `stall` | download, body | `after` (bytes, default 0), `ms` (default 30000) | Sends the headers and `after` bytes, then nothing, keeping the connection open for `ms` | S18 |
| `status` | answer | `status` (400 to 599, default 503), `retryAfter` (seconds) | Answers that status with a JSON error, and `Retry-After` when given | retry |
| `corrupt` | download, body | `at` (byte of the body sent, default its middle) | Flips that byte; `Repr-Digest` still names the true content | S11 |
| `norange` | download | none | Ignores `Range` and `If-Range`, and answers 200 with the whole file | S10 |
| `retag` | download | none | Replaces the file with different content of the same size, so the tag and digest change, then answers the request against the new file | S12 |
| `redirect` | download for `GET` and `HEAD`, request otherwise | `status` (302, 307 or 308, default 307), `to` (`same`, `second` or `third`, default `same`) | Answers with `Location`: the same URL, or a new `/files/{id}` on the other origin, holding the file for a download and empty for an upload; an upload's body is not read. At the second origin, `Location` is the same signed URL at the origin named, which takes it | S5, S7, S8 |
| `shortlength` | download, body | `by` (non-zero bytes, default 1) | Sends the whole body with a `Content-Length` of its size plus `by`, then closes: more declared than sent when positive, less when negative | S4, S10 |
| `gzip` | download, body | none | Sends the body gzip-coded with `Content-Encoding: gzip`, whatever `Accept-Encoding` said | S17 |
| `badname` | download | `variant` (`traversal`, `absolute`, `windows`, `control` or `backslash`, default `traversal`), `name` (overrides it) | Sends `Content-Disposition: attachment` with that file name, as `filename` with control characters replaced and as `filename*` in full | S2 |
| `wrongtype` | answer | `type` (default `text/html`), `status` (default 200), `body` (default an HTML error page) | Answers with that media type and body instead of the route's own | S15 |
| `notready` | answer | `retryAfter` (seconds, default 1) | Answers 202 with `Retry-After` and `{"state": "pending"}`, as for a file that is still being made | the wait for a download |
| `partlost` | store, second origin only | none | Acknowledges a file or a part with its `ETag`, and does not keep it | uploads in parts |
| `early` | request | `status` (default 413) | Answers with a JSON error and `Connection: close` before reading the request body | upload errors |
| `stallread` | request | `ms` (default 30000) | Never reads the request body and never answers; closes the connection after `ms` | S18, upload idle limits |

The `variant` names stand for `../../../etc/passwd`, `/etc/passwd`, `CON`,
`line\nbreak\u0000nul\u0007.wav` and `..\..\windows\evil.wav`. `ms` is at
most 600000; closing the server ends every held connection.

`status` at the second origin stands for what a storage answers when a link
has run out (403), was used up (410), or fails for a moment (500 or 503):

```bash
curl -X POST http://localhost:8903/debug/fault \
  -H 'Content-Type: application/json' \
  -d '{"fault":"status","status":403,"count":2,"match":{"origin":"second"}}'
```

## The second origin

A second server on its own port stands for any other origin a redirect or a
presigned URL could name. It takes no credential, and records the method,
path, query and headers of every request it receives, which is what a test
reads to see whether a credential crossed. Nothing it answers repeats a
request header or query, except the record itself.

| Request | Answer |
| --- | --- |
| `GET`, `HEAD /files/{id}` | The stored bytes with their media type; 404 when there are none |
| `PUT`, `POST /files/{id}` | Stores the body under `id` (letters, digits, `-` and `_`); 201 `{"id", "size", "type"}` |
| `GET`, `PUT /object/...` | A file of the API by a signed URL: ranges and conditions as at the API, but no `Repr-Digest`; a `PUT` answers 200 with an `ETag` and no body |
| `PUT`, `GET`, `DELETE /session/{id}` | An upload session at its URL |
| `GET /debug/requests` | 200 `{"requests": [{"method", "path", "query", "headers"}]}`, oldest first |
| `DELETE /debug/requests` | 204; clears the record |

A signed URL is refused with 403 when its signature does not match, and one
of `/object/` when its time is up. `/object/` refuses a request that carries
an `Authorization` header as well, with 400, as object stores do, since the
URL is the credential; so does an upload session in Graph's way, with 401.

Requests to `/debug/` are not recorded.

A third origin, on a port of its own, serves the same signed URLs of
`/object/` and its own `/files/{id}`, and records its requests as well. It
is where the second origin's `redirect` fault can point, as a storage sends
a client on to another host.

`npm run server` starts both beside the main server; `buildApp({ second:
true })` builds them for a test, which listens on them.

## Seed data

`podcast.data.json` holds two shows and two episodes. The seed audio is not
stored anywhere: it is a WAV header and samples computed from a seed number,
so an episode of any size is served, ranged and digested without a fixture
or the bytes in memory. The seed artwork is a PNG computed the same way.

## Layout

```
src/
  server.ts       buildApp, main, the seed loader
  config.ts       environment and limits
  auth.ts         the bearer check
  transfer.ts     downloads: ranges, conditions, and the intercept seam
  faults.ts       fault arming and the faults themselves
  second.ts       an origin that records its requests: the second, the third
  storage.ts      signed URLs and upload sessions at the second origin
  content/        WAV and PNG generators, digests, range and tag parsing
  store/          records, file slots, open uploads
  routes/         show, episode, upload, link and multipart routes
test/
  unit/           generators, parsers and stores
  integration/    every route, over a socket on an ephemeral port
  defsync.test.ts the design copy of the definition matches def/
validate.ts       the server checked against the definition
```
