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
                       # and the second origin on http://localhost:8904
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
| `PODCASTDEMO_FAULTS` | off | `1`, `true`, `yes` or `on` turns fault arming on |
| `PODCASTDEMO_TOKEN` | `podcastdemo-local-token` | The bearer credential |
| `PODCASTDEMO_MAX_AUDIO` | 64 MiB | Largest audio upload, in bytes |
| `PODCASTDEMO_MAX_ARTWORK` | 1 MiB | Largest artwork upload |
| `PODCASTDEMO_MAX_TRANSCRIPT` | 1 MiB | Largest transcript upload |
| `PODCASTDEMO_MAX_SESSIONS` | 32 | Open upload sessions at once |
| `PODCASTDEMO_SESSION_TTL_MS` | one day | Lifetime of an upload session |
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
| `POST` | `/api/upload` | Open a resumable upload session (JSON) |
| `GET`, `HEAD`, `PATCH`, `DELETE` | `/api/upload/{upload_id}` | Load it, read its offset, append to it, abandon it |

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

## Faults

With `PODCASTDEMO_FAULTS` set, the server takes a request that arms a fault
for the next matching call to an `/api` route; the fault is then spent.
Unset, the `/debug/fault` routes do not exist (404) and no fault can fire.
The routes take no credential.

```bash
curl -X POST http://localhost:8903/debug/fault \
  -H 'Content-Type: application/json' \
  -d '{"fault":"cut","match":{"method":"GET","path":"/api/show/studio/episode/pilot/audio"},"after":1000}'
```

| Request | Answer |
| --- | --- |
| `POST /debug/fault` | 201 with the armed fault: `id`, `fault`, `match`, `count`, `params`; 400 on any key or value it does not take |
| `GET /debug/fault` | 200 `{"armed": [...], "fired": [{"id", "fault", "method", "path"}]}` |
| `DELETE /debug/fault` | 204; disarms everything and clears `fired` |

The body is `fault`, an optional `match`, an optional `count` (a positive
integer, default 1: the number of matching calls it fires on), and the
fault's own parameters at the top level. `match.method` is a method in any
case; `match.path` is a request path without its query, exact, or a prefix
when it ends in `*`. Without `match` the next call to any `/api` route
matches. A request refused for its credential neither fires nor spends a
fault, and when several faults match, the one armed first fires.

A fault acts at one of three points: before the request body is read
(request), after it is read and before the route runs (answer), or once a
file download is planned (download). A download fault matches only a file
`GET` or `HEAD`, and one marked with a body below only a download that sends
a body, so a `HEAD` or a 304 passes it by.

| Fault | Point | Parameters | What the server does | Rule |
| --- | --- | --- | --- | --- |
| `cut` | download, body | `after` (bytes, default 1024) | Declares the full `Content-Length`, sends `after` bytes, and destroys the connection | S10, resume |
| `stall` | download, body | `after` (bytes, default 0), `ms` (default 30000) | Sends the headers and `after` bytes, then nothing, keeping the connection open for `ms` | S18 |
| `status` | answer | `status` (400 to 599, default 503), `retryAfter` (seconds) | Answers that status with a JSON error, and `Retry-After` when given | retry |
| `corrupt` | download, body | `at` (byte of the body sent, default its middle) | Flips that byte; `Repr-Digest` still names the true content | S11 |
| `norange` | download | none | Ignores `Range` and `If-Range`, and answers 200 with the whole file | S10 |
| `retag` | download | none | Replaces the file with different content of the same size, so the tag and digest change, then answers the request against the new file | S12 |
| `redirect` | download for `GET` and `HEAD`, request otherwise | `status` (302, 307 or 308, default 307), `to` (`same` or `second`, default `same`) | Answers with `Location`: the same URL, or a new `/files/{id}` on the second origin, holding the file for a download and empty for an upload; an upload's body is not read | S5, S7, S8 |
| `shortlength` | download, body | `by` (non-zero bytes, default 1) | Sends the whole body with a `Content-Length` of its size plus `by`, then closes: more declared than sent when positive, less when negative | S4, S10 |
| `gzip` | download, body | none | Sends the body gzip-coded with `Content-Encoding: gzip`, whatever `Accept-Encoding` said | S17 |
| `badname` | download | `variant` (`traversal`, `absolute`, `windows`, `control` or `backslash`, default `traversal`), `name` (overrides it) | Sends `Content-Disposition: attachment` with that file name, as `filename` with control characters replaced and as `filename*` in full | S2 |
| `wrongtype` | answer | `type` (default `text/html`), `status` (default 200), `body` (default an HTML error page) | Answers with that media type and body instead of the route's own | S15 |
| `early` | request | `status` (default 413) | Answers with a JSON error and `Connection: close` before reading the request body | upload errors |
| `stallread` | request | `ms` (default 30000) | Never reads the request body and never answers; closes the connection after `ms` | S18, upload idle limits |

The `variant` names stand for `../../../etc/passwd`, `/etc/passwd`, `CON`,
`line\nbreak\u0000nul\u0007.wav` and `..\..\windows\evil.wav`. `ms` is at
most 600000; closing the server ends every held connection.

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
| `GET /debug/requests` | 200 `{"requests": [{"method", "path", "query", "headers"}]}`, oldest first |
| `DELETE /debug/requests` | 204; clears the record |

Requests to `/debug/` are not recorded. `npm run server` starts it beside
the main server; `buildApp({ second: true })` builds it for a test, which
listens on it.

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
  second.ts       the second origin
  content/        WAV and PNG generators, digests, range and tag parsing
  store/          records, file slots, upload sessions
  routes/         show, episode and upload routes
test/
  unit/           generators, parsers and stores
  integration/    every route, over a socket on an ephemeral port
  defsync.test.ts the design copy of the definition matches def/
validate.ts       the server checked against the definition
```
