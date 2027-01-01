# How to move files with a generated SDK

An API that stores a file beside a record, such as an episode's audio or a
show's artwork, needs a client that can send those bytes and read them back
without treating them as JSON. A generated SDK does that through an
entity's **binary slots**. This guide shows how to send, read, save, and test
a file, and how to tighten or relax what a transfer may do.

The examples use the TypeScript SDK of an API with an `Episode` entity whose
`audio` action answers and takes `audio/wav` bytes, the shape the binary
and codec suites of a generated SDK drive, and most calls here are ones
those suites make. Other targets spell the same calls in their own idiom:
see their generated `REFERENCE.md`.

## What a slot is

A slot is an action whose endpoints answer or take a binary raw body: a
`load` point whose `rs` is `kind: raw` with `binary: true`, or an `update`,
`patch` or `create` point whose `rb` is. Its name is the action's. An entity
whose own `load` answers bytes has an unnamed slot as well. There is nothing
to declare: apidef marks the bodies from the API definition, and the
generator derives the slots from them
([Request and response bodies](../reference/model.md#request-and-response-bodies)).

A slot's bytes never enter the entity's `data()`. The entity reaches them
through `entity.binary(slot)`, or `entity.binary()` for the unnamed slot,
and each call of that handle is one run of the entity's own operation on
the slot's endpoint.

A raw body that is not binary, such as a transcript, is text. It is not a
slot: it travels as a string under `$body` in the record, through the
ordinary operation:

```ts
const transcript = await client.Episode().load({ id: 'e01', $action: 'transcript' })
const vtt = transcript.data().$body

await client.Episode().update({ id: 'e01', $action: 'transcript', $body: 'WEBVTT\n' })
```

An entity's own `create`, `update` or `patch` can also take a binary raw
body while its `load` answers a record, as an upload that makes a record
does. That body is not a slot either, because there are no bytes to read
back through a handle. It is sent as a source under `$body`, through the
ordinary operation:

```ts
const report = await client.Report().create({
  $body: client.binary.bytes(content, { type: 'application/pdf' }),
})
```

An entity that speaks an upload session dialect sends through `send()`
instead ([Send a large file in an upload session](#send-a-large-file-in-an-upload-session)).

## Send a record with its file

A `create` whose body is multipart carries its file fields beside the
record's fields. Pass the file as a source:

```ts
const made = await client.Episode().create({
  title: 'Two',
  audio: client.binary.bytes(new TextEncoder().encode('RIFF...'), { type: 'audio/wav' }),
})
```

The SDK takes the value of every field the model declares binary out of the
data before any hook, transform, or validation reads it. A source anywhere
else is refused with `binary_source_refused`, and so is a source passed to
`data()`. A string in a binary field is sent as its UTF-8 content: it is
never read as a path, whatever it looks like. An object that names a file, such as
a Java `Path` or a Python `pathlib.Path`, holds none of its content, so the call
fails with `request_body_encode`. In `js` and `ts`, so does one given a `Response` of
`fetch` or an open `FileHandle`. Pass what its `blob()` or its `readFile()` gives.

A source is built in your own code:

| Source | Built by | Read again for another attempt |
| --- | --- | --- |
| bytes, or a string's UTF-8 | `client.binary.bytes(data, { name, type })` | yes |
| a `Blob` or `File` | the platform | yes |
| a stream, or an async generator of chunks | `client.binary.stream(readable, { size, name, type })`, with the `stream` plugin | no |
| a local file | `client.binary.path(file, { name, type })`, with the `fs` plugin | yes |

`name` is sent as the multipart filename, base name only. A path source
checks its file when it is built and sends exactly the size it found then.

[File content](../reference/typed-models.md#file-content) lists the type that
the request types of each language give a file.

## Read and write a slot

With no feature at all, a slot answers `bytes()` and `put()` of content held
in memory. (One whose file stands [behind a link](#move-a-file-behind-a-link)
needs the `binary` feature.)

```ts
const episode = await client.Episode().load({ id: 'e01' })
const audio = episode.binary('audio')

const content = await audio.bytes()
await audio.put(client.binary.bytes(content, { type: 'audio/wav' }))
```

`bytes()` resolves to a `Uint8Array`, read within the client's `limit.buffer`
option (16 MiB by default); past it the call fails with
`binary_too_large`. `put()` resolves to the entity, as every operation
does. A plain `load` of the audio route, without the handle, is refused
with `binary_sink_required`, whose message names the handle to use.

Without the feature, `bytes()` still checks what it reads. It asks for the
bytes as stored, and fails with `binary_type_unexpected` when the answer
is compressed or of a media type the operation does not declare, and with
`binary_truncated` when the body is shorter or longer than its declared
length.

A handle takes no record. Each of its calls, a read or a write, sends the
arguments its endpoint declares from the entity's match. An entity that a
`load` returned already holds its identity there. On one you build yourself,
set the match first:

```ts
const episode = client.Episode()
episode.match({ id: 'e01' })
const content = await episode.binary('audio').bytes()
```

An endpoint can take more than the identity: a query parameter, a header, or
a cookie. Give those in the match as well. Where the audio route also
declares a query parameter `rendition`:

```ts
episode.match({ id: 'e01', rendition: 'low' })
const preview = await episode.binary('audio').bytes()
```

`match()` replaces the whole match, so name every argument the next call
needs. The match keeps them afterwards, for the calls that follow.
[The handle](../reference/features.md#the-handle) says where an argument comes
from when the match lacks it. Only a file behind a link takes more, in its
`args` option.

## Turn on the `binary` feature

Everything past a whole read and a whole write in memory is the `binary`
feature. It ships in the targets at the `streamed` codec tier, which is
every bundled SDK target
([`codec.tier`](../reference/model.md#mainkittargetname)). Add it to the
project from its `.sdk/` folder:

```bash
voxgig-sdkgen feature add binary
```

Then turn on the plugins you want in `.sdk/model/project.aontu`:

```aontu
main: kit: feature: binary: plugin: { stream: active: true, fs: active: true, digest: active: true }
```

| Plugin | Adds |
| --- | --- |
| `stream` | `client.binary.stream(...)` sources, `stream()`, `open()` and `pipe()` |
| `fs` | `client.binary.path(...)` sources, `save()` and `saveInto()` |
| `digest` | SHA-256 and SHA-512 checks of a download, and a digest sent with an upload |
| `indirect` | [Files behind a link](#move-a-file-behind-a-link) that the API hands out, `link()`, and `client.binary.link(...)` |
| `resume` | A `save()` that continues a download that broke, and the token that continues it later |
| `session-tus`, `session-rufh` | `send()`, `token()` and `resume()` on an upload session, in the `tus` 1.0.0 protocol or the IETF resumable upload draft |
| `session-graph`, `session-google` | `put()` to an [upload session at a link](#send-a-large-file-to-an-upload-session-at-a-link), as Microsoft Graph or Google's APIs open one |
| `session-parts` | `send()`, `token()`, and `resume()` on an [upload in parts](#send-a-large-file-in-parts) |

The first three ship in every bundled SDK target, and `indirect`,
`session-graph`, `session-google`, and `session-parts` in those that
[move files by a link](../reference/features.md#files-behind-a-link). A target
at the `resumable` codec tier has the others too.

A plugin left off is not generated, and a method that needs it fails with
`binary_feature_inactive`, naming the plugin. Then switch the feature on
when you build the client:

```ts
const client = new MyapiSDK({ feature: { binary: { active: true } } })
```

While it is inactive the handle behaves as in the previous section, and a
range, a stream or a save fails with `binary_feature_inactive`.

## Read part of a file

A range is `{ start, length }` or `{ last }`, one per call:

```ts
const head = await audio.bytes({ range: { start: 0, length: 44 } })
audio.info()?.range   // { start: 0, end: 43, total: <the file's size> }

const tail = await audio.bytes({ range: { last: 1024 } })
```

A range that is not one of the two forms fails with `binary_range_invalid`
before any request. A server that answers the whole file instead fails the
call with `binary_range_ignored`; pass `acceptWhole: true` to take the
whole file. A partial answer for a range other than the one asked for fails
with `binary_truncated`. So does an answer to `{ last }` that holds fewer of
the file's last bytes than were asked for.

## Read or write only a version you know

`info()` holds what the server said of the slot's last transfer, its `etag`
among it. Pass it back to make the next call conditional:

```ts
await audio.bytes()
const etag = audio.info()?.etag

await audio.put(client.binary.bytes(next, { type: 'audio/wav' }), { ifMatch: etag })
await audio.put(client.binary.bytes(next, { type: 'audio/wav' }), { ifNoneMatch: '*' })
```

`bytes()` takes `ifMatch`; `put()` takes `ifMatch` and `ifNoneMatch`. A
server that refuses the condition answers `412`, and the call fails with
the ordinary status error, `err.status` set to `412`.

Only a `200`, or a `206` to a range, carries a file. Any other answer below
`400`, such as a `304` to a read that sent `ifNoneMatch`, a `204`, or a
redirect still unanswered after the hop limit, fails with the ordinary
status error for that status before anything is written: a `304` to
`save(path, { overwrite: true })` leaves the existing file as it was.

## Save a download to disk

With the `fs` plugin, `save()` writes the file to the path you give it and
resolves to the entity:

```ts
await audio.save('./pilot.wav')
await audio.save('./pilot.wav', { overwrite: true })
await audio.saveInto('./downloads', { name: 'pilot.wav' })
```

What `save()` promises:

- Before any request, it refuses a path whose last part is a link, a
  directory or a special file (`binary_path_refused`), and an existing file
  unless `overwrite: true` is set (`binary_exists`).
- It writes to a temporary file beside the destination, created afresh
  with owner-only permissions, and moves it into place only when the
  download is whole and verified. A failed or cancelled save removes the
  temporary file and leaves the destination as it was.
- Without `overwrite`, the move never replaces a file that appeared in the
  meantime: it fails with `binary_exists`.
- The saved file has owner-only permissions, also when it replaces a file
  under `overwrite: true`.

`saveInto(dir)` names the file from the server's `Content-Disposition`,
reduced to a base name without control or reserved characters; a name that
is empty, `.` or `..` is refused unless the call gives `name`. The SDK never
unpacks, renames by extension, or marks executable what it saves.
`overwrite` covers a name you give. Under a name the server gave, `saveInto`
never replaces a file: it fails with `binary_exists`.

The reduction also removes the line and paragraph separators and every
format character, the bidirectional controls among them, which could make
a name display as something it is not, and the dots a name starts with,
so a server never writes a hidden file. A name that is only white space is
no name. An extended `filename*` is read
only in UTF-8; one that does not decode falls back to the plain `filename`.
A long name is cut, at a character, to fit the file system with the
temporary file's suffix.

A failure on the file system is reported with the SDK's own code and the
failure's kind, such as `ENOENT`, and never with the path: neither the
error, its serialised form nor a log line names a local directory or file.

## Stream a file

With the `stream` plugin, `stream()` resolves once the headers arrive, and
the body is read as you iterate:

```ts
for await (const chunk of await audio.stream()) {
  process(chunk)
}

await audio.pipe((chunk: Uint8Array) => { process(chunk) })
await audio.put(client.binary.stream(readable, { size }))
```

The operation completes at the headers, so the last read is where a short
body or a digest that does not match is reported, as the SDK's error with
its code. Audit and metrics record the exchange, not the reading: a
`stream()` is recorded as handed over, with no byte count. To stop early,
call `cancel()` on the stream: the response is let go whether or not you
read from it.

A stream source is read once: sending it again fails with
`binary_source_spent`, and nothing buffers it to make it repeatable, so
`retry` sends it again only when a fresh copy exists, which a stream never
has. The same holds where the API refuses an access token that `secrets` can
refresh: bytes and paths go out again, a stream fails the call, and the next
call carries the new token. Give `size` only where you know it, and not 0 for a length that is
unknown: a stream that holds fewer or more bytes than its `size` fails the
call with `binary_source_refused`.

## Follow progress and cancel

Every handle method takes a control object as its last argument. Its
`progress` callback is called with `{ slot, direction, count, total,
attempt, restarted }` at most every 100 ms and once at the end, and its
`signal` cancels the transfer:

```ts
const ctl = new AbortController()
await audio.save('./pilot.wav', undefined, {
  signal: ctl.signal,
  progress: (p: any) => console.log(p.count, 'of', p.total),
})
```

A `progress` callback reports on the transfer and cannot change it: an
exception it throws, or a promise it returns that rejects, is ignored. Use
the `signal` to stop a transfer. A cancelled transfer fails with
`request_aborted`, and a cancelled save removes its temporary file.

## Verify a download

A download is refused when its media type is not one the operation declares
(`binary_type_unexpected`), when it arrives compressed
(`binary_type_unexpected`: the SDK asks for `identity` unless the feature's
`identity` option is `false`, and never decodes a file), when the body is not the length the server declared
(`binary_truncated`), and when an offered SHA-256 or SHA-512 digest does not
match (`binary_digest_mismatch`, with the `digest` plugin). An MD5 or an
`ETag` is never treated as a digest. `info().digest` says which algorithm
was offered and whether it was verified. To refuse a download that offers
no digest at all, set `digest.required`:

```ts
const client = new MyapiSDK({ feature: { binary: { active: true, digest: { required: true } } } })
```

With `identity: false`, a compressed answer is not digest-verified:
`info().digest.reason` is `'coded'`, and `digest.required` refuses it.

## Resume a download that broke

With the `resume` plugin, a `save()` whose body breaks part-way asks again
for the rest and appends it, up to `attempts` times in all (five unless you
change it). Nothing changes in the call. A resume never joins two versions
of a file: it needs a strong `ETag`, and a file that changed on the server
restarts from zero, or fails with `binary_changed` when the feature's
`restart` option is `false`.

To carry on later, in another run of the program, ask a failed save to
keep its partial file, and keep the token its error carries:

```ts
let token: any
try {
  await audio.save('./pilot.wav', { keepPartial: true })
}
catch (err: any) {
  token = err.resume
}
```

The token is plain data that names the record, the slot, the partial file
beside the destination, and the SHA-256 of the bytes it holds. It holds no
bytes and no path, so it can be stored as JSON. (The token of a file from
`client.binary.link(url)` holds the URL as well, so store that one as a
secret.) Pass it back to a save of the same record to the same destination.
Another client can make that save. The match must hold what it held for the
first one, every argument included:

```ts
const later = client.Episode()
later.match({ id: 'e01' })
await later.binary('audio').save('./pilot.wav', { resume: token })
```

Before any request, the SDK opens the partial without following a link
and checks that it is the file the token names: a regular file with one
name, as long as the token's offset, holding the bytes the token binds. It
then takes
the server's answer only as the rest of that version. Anything else fails
with `binary_resume_invalid`, and the partial is left as it was. See
[Resuming a download](../reference/features.md#resuming-a-download) for
every check.

## Wait for a file that is not ready

An API that makes a file on request, such as a thumbnail, can answer `202`
with a `Retry-After` header until the file is there. In a target that
[moves files by a link](../reference/features.md#files-behind-a-link), a
handle waits as long as the header says and asks again, for each way to read a
slot, once the `binary` feature is on. After five requests it gives up, with
the code `request_status` and an `err.status` of `202`. To let it wait longer,
raise `attempts`, and `idle`, the longest single wait:

```ts
const client = new MyapiSDK({ feature: { binary: { active: true, attempts: 10, idle: 60000 } } })
```

[A file that is not ready](../reference/features.md#a-file-that-is-not-ready)
has the full rule.

## Send a large file in an upload session

An API that takes a large file in pieces can have an entity for the upload
itself, which the model marks as a session. Two other kinds of API answer with
a URL to send the pieces to, or take them as numbered parts: see
[Send a large file to an upload session at a link](#send-a-large-file-to-an-upload-session-at-a-link)
and [Send a large file in parts](#send-a-large-file-in-parts). The entity is
an ordinary one, with three more methods. `create` opens the session and
`send()` moves the file:

```ts
const up = await client.Upload().create({ episode_id: 'e01', slot: 'audio', size })
await up.send(client.binary.path('./big.wav'), undefined, { progress })
```

`send()` reads the offset the server holds, appends from it in chunks of
`session.chunk` bytes, and after a failed append reads the offset again and
carries on. It resolves only when the server confirms that the upload is
complete, and gives up after `session.attempts` failures in a row. A file,
bytes or a string is sent again from any offset. A stream is read once, so
an append that fails after its bytes left ends the call with
`binary_source_spent`.

An API can refuse a file once it has all of it, such as one of a type that it
does not take. In an IETF session, `send()` then fails with the API's own
status, and the session takes no more bytes. Open a new one with `create`.

To carry on in another run of the program, keep the session's token and
resume from it:

```ts
const token = up.token()

const next = client.Upload().resume(token)
await next.send(client.binary.path('./big.wav'))
```

The token lets its holder write to the session, so store it as you would a
credential: the SDK registers it as a secret and writes it nowhere. A
resumed session takes the same file or refuses it. A source of another
size, or one whose first bytes are not the bytes the server acknowledged,
fails with `binary_resume_invalid` before any append. See
[Upload sessions](../reference/features.md#upload-sessions) for what the
server's answers must be.

## Change the limits

| Limit | Option | Default | Fails with |
| --- | --- | --- | --- |
| A read into memory | client `limit.buffer` | 16 MiB | `binary_too_large` |
| A download whose length the server does not declare | `binary` `size.max` | 1 GiB | `binary_too_large` |
| From the start of a transfer to its first byte | `binary` `connect` | 10 s | `timeout`, `err.timeout.kind` `connect` |
| Between two bytes of a transfer | `binary` `idle` | 30 s | `timeout`, `err.timeout.kind` `idle` |

```ts
const client = new MyapiSDK({
  limit: { buffer: 64 * 1024 * 1024 },
  feature: { binary: { active: true, size: { max: 4 * 1024 ** 3 }, connect: 5000, idle: 60000 } },
})
```

`connect` and `idle` replace a deadline on the whole exchange, so a large
transfer that keeps moving runs as long as it needs; `0` switches either
off. `idle` measures the network, not the reader: it runs only while a
read of the download waits for bytes, so a slow sink or a stream read later
does not time out. Both hold whether the `timeout` feature is active or not.
In a `php`, `lua`, or `rust` SDK they do not hold a `system.fetch` of your
own, which has to end a late request itself
([`timeout`](../reference/features.md#timeout)).

## Move a file behind a link

Some APIs answer with a link to a file, such as a signed URL at a storage
service, in place of the file. The `indirect` plugin moves such a file for
you, in
[the targets that have it](../reference/features.md#files-behind-a-link). Turn
it on:

```aontu
main: kit: feature: binary: plugin: indirect: active: true
```

The handle's methods stay the same. The SDK asks the API for the link, then
downloads the file from there, or uploads it there:

```ts
const cover = episode.binary('cover')
await cover.save('./cover.png')
await cover.put(client.binary.bytes(image, { type: 'image/png' }), { args: { size: image.length } })
```

`args` holds what the operation behind the link takes beside the match, here
the size of the file to come. The storage service gets none of the client's
headers and no credential. A link that has run out is asked for again, once.

To let a browser or another process move the file, ask for the link alone:

```ts
const { url, method, headers, complete } = await cover.link('write', { args: { size: image.length } })
```

Keep the URL as you keep a password, since whoever holds it can use it. An API
that wants to hear of a finished upload has an operation for that, which
`put()` calls for you. After `link('write')`, call it yourself once the file
is there. `complete` holds what it takes, and is missing where the API has no
such operation:

```ts
if (null != complete) await episode.update(complete)
```

The operation can be a `create` or a `patch` as well: the Files section of the
entity in `REFERENCE.md` names it.

A program that already holds a URL moves the file with the same methods:

```ts
await client.binary.link(url).save('./cover.png')
```

A slot behind a link is in the entity's Files table in `REFERENCE.md`, with
the operation that hands out the link. Where it is missing, the definition
does not make plain that the answer holds a link: declare the link in the
project's guide, `.sdk/model/guide/guide.aontu`, as apidef's
[guide reference](https://github.com/voxgig/apidef/blob/main/docs/reference/guide.md#links-to-a-file)
describes. The full rules are in
[Files behind a link](../reference/features.md#files-behind-a-link).

## Send a large file to an upload session at a link

Some APIs, Microsoft Graph and Google's among them, answer with the URL of an
upload session, where a large file goes in pieces. In
[the targets that have the `indirect` plugin](../reference/features.md#files-behind-a-link),
`put()` sends the pieces for you. Turn on `indirect` and the plugin of the
session's dialect, here Microsoft Graph's:

```aontu
main: kit: feature: binary: plugin: { indirect: active: true, 'session-graph': active: true }
```

The call is the one for any file:

```ts
const content = item.binary('content')
await content.put(client.binary.path('./big.pdf'), {}, { progress })
```

`content.info()?.answer` then holds what the service said of the file, such as
the record of a new one.

An upload that fails can go on where it stopped. Keep the slot's token, and
pass it to the next `put()`, here in another run of the program:

```ts
const token = content.token()

const later = client.Item()
later.match(token.match)
await later.binary(token.slot).put(client.binary.path('./big.pdf'), { resume: token })
```

The token holds the session's URL, so store it as you would a credential. To
give up on the upload, end the session with `client.binary.abort(token)`.

An API can hand out a session that already holds a part of a file. Nothing
shows which file that is, so `put()` fails with `binary_session_conflict`. If
you know that it is this one, pass `content.token()` as `resume` to go on.
Otherwise end the session with the token, and call `put()` again.

`session-google` needs a server: a browser hides the answer that says how far
the upload has got. The two vendor plugins follow what each vendor documents,
and have not been run against its service yet, so try yours with a file you
can lose. The full rules are in
[An upload session at a link](../reference/features.md#an-upload-session-at-a-link).

## Send a large file in parts

Some APIs take a large file as numbered parts, and join them when you say that
all of them are there. In
[the targets that have the `indirect` plugin](../reference/features.md#files-behind-a-link),
`send()` does the whole of it. Turn on `session-parts`. Add `indirect` where
the API hands out a link for each part, and `digest` where it asks for a hash:

```aontu
main: kit: feature: binary: plugin: { 'session-parts': active: true, indirect: active: true, digest: active: true }
```

Open the upload with `create`, and send the file. `send()` resolves to the
entity that the API answers at the end, here the episode:

```ts
const up = await client.Multipart().create({ show_id: 'studio', episode_id: 'pilot', size })
const episode = await up.send(client.binary.path('./big.wav'), undefined, { progress })
```

A part that fails goes again by itself. To carry on in another run of the
program, keep the token of the upload, and store it as you would a credential:

```ts
const token = up.token()

const next = client.Multipart().resume(token)
await next.send(client.binary.path('./big.wav'))
```

The parts of an upload that you leave behind can cost storage. Give it up with
the operation that your API has for that, such as `await up.remove()`.

Where the entity has no `send()`, the definition does not make plain that it
takes a file in parts. Declare the upload in the project's guide,
`.sdk/model/guide/guide.aontu`, as apidef's
[guide reference](https://github.com/voxgig/apidef/blob/main/docs/reference/guide.md#uploads-in-parts)
describes. The full rules are in
[Uploads in parts](../reference/features.md#uploads-in-parts).

## Allow other origins


A download may follow an `https` redirect to another origin, such as a
storage service, and the SDK drops every credential on that hop. An upload
never follows a redirect to another origin. Name the hosts a transfer may
reach in `hosts`:

```ts
const client = new MyapiSDK({
  feature: { binary: { active: true, hosts: ['files.example.com'] } },
})
```

With `hosts` set, a download follows a redirect to another origin only on a
listed host, and an upload may follow one to a listed host. A
[link that the API hands out](#move-a-file-behind-a-link) needs no entry, but
with `hosts` set its host must be listed too. A refused hop fails with
`binary_redirect_refused`. The rule holds with a supplied `system.fetch` as
with the platform's: the SDK asks it not to follow redirects and decides each
hop itself. The whole rule, and how a signed URL is kept out of every error
and log, is in
[A file transfer and other origins](../reference/features.md#a-file-transfer-and-other-origins).

## Switch reads or writes off

`read: false` refuses every download of bytes, and `write: false` every
upload, with `binary_denied` and before any request. Both hold for a plain
operation that moves bytes, as well as for the handle:

```ts
const viewer = new MyapiSDK({ feature: { binary: { active: true, write: false } } })
```

To grant a record without its bytes, name the action in the policy. The
[operation keys](../reference/features.md#operation-keys) include it, so
`episode.load` and `episode.load:audio` are separate rules:

```ts
const client = new MyapiSDK({
  feature: {
    binary: { active: true },
    rbac: {
      active: true,
      permissions: ['episode:read'],
      rules: { 'episode.load': 'episode:read', 'episode.load:audio': 'episode:audio' },
    },
  },
})

const episode = await client.Episode().load({ id: 'e01' })   // allowed
await episode.binary('audio').bytes()                        // rbac_denied
```

The client option `allow.op` takes the same keys, and `metrics` counts the
bytes moved under each. A file behind a link keeps its slot's key, and its
caller also needs the permission of the operation that hands out the link.

## Test offline

The `test` feature keeps a byte store beside its records. Seed a slot under
the test options' `binary` key, the unnamed slot as `$body`:

```ts
const client = MyapiSDK.test({
  entity: { episode: { e01: { id: 'e01', title: 'Pilot' } } },
  binary: { episode: { e01: { audio: { data: 'RIFF....WAVE', type: 'audio/wav' } } } },
}, { feature: { binary: { active: true } } })

const episode = await client.Episode().load({ id: 'e01' })
const head = await episode.binary('audio').bytes({ range: { start: 0, length: 4 } })
```

The store answers ranges, conditions and digests as a server does, and a
`put()` or a multipart `create` fills it. A slot never written answers
`404`. Where the API hands out links to its files, the store signs links of
its own and answers at them. The
[`test` feature's binary slots](../reference/features.md#test) lists exactly
what it honours.

## Errors to branch on

Branch on `err.code`, never on the message:

| `err.code` | Cause |
| --- | --- |
| `binary_feature_inactive` | A method or source that needs the `binary` feature, or one of its plugins, which the SDK lacks or has not switched on. |
| `binary_denied` | `read: false` or `write: false` refused the transfer. |
| `binary_slot_unknown` | The entity has no such slot. |
| `binary_slot_direction` | The slot cannot be read, or cannot be written. |
| `binary_sink_required` | A plain operation on a route that answers bytes: use the handle. |
| `binary_source_refused` | A source outside a binary field or in `data()`, a path that is not a readable file, changed size or is no longer the file it named, a stream or file in a form body, a size that disagrees with the upload session's, a source that the session does not take, or a file that no size of a [part](#send-a-large-file-in-parts) suits. |
| `binary_source_spent` | A stream source sent a second time. |
| `binary_range_invalid` | A range that is neither `{ start, length }` nor `{ last }`. |
| `binary_range_ignored` | The server answered the whole file to a range, without `acceptWhole`. |
| `binary_truncated` | Fewer or more bytes than declared, or a partial answer for another range. |
| `binary_type_unexpected` | A media type the operation does not declare, or a compressed answer. |
| `binary_digest_mismatch` | The file does not match its SHA-256 or SHA-512 digest. |
| `binary_digest_required` | `digest.required` is set and the server offered no digest. |
| `binary_too_large` | Past `limit.buffer` in memory, or past `size.max` with no declared length. |
| `binary_exists` | `save()` onto an existing file without `overwrite`, or `saveInto()` under a name the server gave. |
| `binary_resume_invalid` | A resume token that is malformed, for another entity, record, dialect or origin, or of an upload that was refused, or a partial file or source that is not the file it names. |
| `binary_session_conflict` | An upload session stated an offset past the size or past what was sent, left out the offset it reached, did not confirm completion, marked the upload complete before its last byte, moved back more often than `session.attempts` allows, limits appends below 1024 bytes, answered a part without what the completion lists of it, or, at a link, held bytes before the call sent any. `err.status` is `409`, or `202` where the API still joins the parts of an upload. |
| `binary_session_expired` | The upload session answered `404` or `410`, or its token has run out. |
| `binary_parts_incomplete` | The API refused to complete an upload in parts, and does not hold the ones that the message names. |
| `binary_path_refused` | A link, directory or special file at the destination, or no usable name for `saveInto()`. |
| `binary_redirect_refused` | A redirect the transfer may not follow. |
| `binary_link_missing` | The API's answer holds no link to the file where the model says that it stands. |
| `binary_link_expired` | The link to the file is no longer accepted, nor is a new one: `401`, `403`, or `410`. |
| `binary_link_failed` | The link's URL answered with another status than the file's, or an upload session there refused the file; `err.status` holds the status. |
| `binary_link_refused` | A link that the transfer does not use, for its URL, its host, or its method. |
| `timeout` | The `connect` or `idle` limit passed; `err.timeout.kind` says which. |
| `request_aborted` | The caller's signal cancelled the transfer. |
| `response_too_large` | A text body past `limit.buffer`. |
| `request_body_encode` | A value in place of a file that is neither text, nor bytes, nor a source, and that JSON has no form for. |

An HTTP error, such as a `412` from a condition or a `404` from a missing
record, is the ordinary status error, with `err.status` set.

## See also

- [The `binary` feature](../reference/features.md#binary): every option,
  the handle's methods and what a download must be.
- [Files in the entity model](../explanation/files-in-the-entity-model.md):
  why a file is a slot, and the rules a transfer keeps.
- [Simulate network conditions in offline tests](./simulate-network.md).
