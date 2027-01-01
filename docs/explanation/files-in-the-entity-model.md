# Files in the entity model

A generated SDK models an API as entities, each a record with operations.
Some APIs also keep a file beside a record: an episode has audio, a show has
artwork, a report has a rendered PDF. This page explains how the generator
fits those bytes into the entity model without bending the model, which
parts are core and which are the `binary` feature, and why a transfer keeps
the rules it does. The calls themselves are in
[Move files with a generated SDK](../how-to/move-files.md); the options and
codes are in [the `binary` feature](../reference/features.md#binary).

## A file is a slot beside the record

An entity has its data, its match, and zero or more named **binary slots**.
A slot is derived from the model and never declared: an action whose
endpoints answer or take a raw binary body is a slot named for the action,
and an entity whose own `load` answers bytes has an unnamed one. The bytes
of a slot never enter `data()`. They are reached through a handle,
`entity.binary(slot)`, which holds no bytes itself and names a slot.

The obvious alternative is a value inside the record, a lazy file object at
`episode.data().audio`. It reads well in one language and breaks three
things the rest of the SDK relies on. `data()` is plain data: it is cloned
on the way in and out and serialised by `toJSON`, and in `rust`, `c`,
`cpp`, `zig` and `ocaml` it is a closed value union with no variant for a
handle or a stream. Everything that leaves the pipeline passes through
`clean`, which would walk a file object as if it were a record. And every
operation resolves to the entity, whose record is what `data()` returns, so
a record holding bytes would carry them into every log line that prints a
record.

A child entity per file, `client.EpisodeAudio()`, keeps the record plain
but multiplies classes in every target, each needing a name that collides
with nothing, and turns one record into two. A slot costs none of that. The
record may still hold a slot's metadata, a size or a type, because that is
data.

A slot is therefore reached through its handle and nowhere else. A plain
`load` of a route that answers bytes is refused with
`binary_sink_required`, and the message names the handle. Passing a source
to `data()` is refused with `binary_source_refused`, and the record keeps
what it held. Both refusals are the price of the rule: a caller who reaches
for the familiar operation is told where the bytes went rather than handed
a record that silently lost them.

## A transfer is the entity's own operation

A file transfer is not a seventh operation. A read runs the entity's
`load` on the slot's action, and a write runs its `update`, else its
`patch`, else its `create`, so each handle call is one run of the
pipeline the entity already has. Every hook fires once, and every feature
applies as it does to a record: `rbac` can refuse, `metrics` can count,
`audit` can record. `put()` resolves to the entity, as the operation beneath
it does, and `bytes()` resolves to the bytes, which is what it names.

An API that keeps its files at a storage service answers with a link instead,
and a caller who had to fetch it by hand would lose every rule on this page.
So the `indirect` plugin keeps the slot: the call is still one run of one
operation, the one that hands out the link, and the file moves inside that
run. The accounts see one transfer under the slot's own name. That holds for a
large file as well, which goes to an
[upload session at a link](../reference/features.md#an-upload-session-at-a-link)
in many requests. The policies see two operations, the slot's and the one that
gives the link, since a caller who may not read the file must not reach it
through the link.
[Files behind a link](../reference/features.md#files-behind-a-link) states the
rules.

A handle takes no record, so a call through one has no place of its own for
the arguments its endpoint declares in the query, in a header, or in a
cookie. It takes them from the entity's match, which gives every operation
its path parameters. The match keeps them for the next call, so a second
read, or the rest of a download that broke, asks for the same file.

That leaves one weakness to close. If policy keys stopped at
`<entity>.<op>`, a caller allowed to read an episode's record could read
its audio too. So the [operation keys](../reference/features.md#operation-keys)
carry the action, `episode.load:audio`, and `rbac`, `metrics`, `audit`,
`cost` and the `allow.op` option all read them, most specific first.

## A string is content, never a path

A file to upload is a **source** built in the caller's own code:
`client.binary.bytes(...)`, a `Blob` or `File`, a stream through
`client.binary.stream(...)`, or a local file through
`client.binary.path(...)`. A string in a binary field is its own UTF-8
content, sent as it is, even when it looks like `/etc/passwd`.

The rule exists because the alternative has a long history of going wrong.
If a string could be a path, then anything that reaches the request data,
from an option, from the environment or from a value a server returned
earlier, could make the SDK open a file. Only the `fs` plugin's path source
reads a file, and only a path the caller handed it in code. The same
reasoning keeps the server out of the choice of a local filename:
`save(path)` writes where the caller says, and `saveInto(dir)` uses the
server's `Content-Disposition` name only after reducing it to a safe base
name inside the directory.

The source travels in the request data, under the binary field the model
declares, and the SDK lifts it out before any hook, transform, validation
or cleaning reads the data. In the five closed-union targets a source
cannot be a value of the union, so `create`, `update` and `patch` take the
sources as an argument beside the data. That is the same boundary the
`options.utility` seam has in those targets, for the same reason.

## Text is plain data

Not every raw body is a file. A transcript, a feed or a CSV export is text,
and the model says so by not marking the body binary. Text needs no slot:
it travels as a string under `$body` in the record, through the ordinary
operation, read into memory within `limit.buffer` and refused past it with
`response_too_large`. An event stream that a server sends where the API
declares JSON is read the same way. Only bytes are slots.

## What is core, and what is the feature

Encoding a body correctly is not a file feature. An API whose every body is
form-encoded cannot be called without a form encoder, and that has nothing
to do with files. So every target's core runtime carries the body codecs:
JSON, form, multipart and raw requests, and raw responses read into memory.
The handle is core too, in its thinnest form: `bytes()` reads a slot whole
within `limit.buffer`, and `put()` sends a source held in memory.

Everything past that is the `binary` feature, and its optional parts are
plugins, trimmed from an SDK that does not turn them on:

| Part | Adds |
| --- | --- |
| the feature | ranges, conditional reads and writes, progress, cancellation, verification of what is downloaded, `info()` |
| `stream` | stream sources, `stream()`, `open()` and `pipe()`: transfer at constant memory |
| `fs` | path sources, `save()` and `saveInto()` |
| `digest` | SHA-256 and SHA-512 checks of a download, and a digest sent with an upload |
| `indirect` | files behind a link that an answer hands out, in [the targets that move them](../reference/features.md#files-behind-a-link) |
| `session-tus`, `session-rufh`, `session-graph`, `session-google` | large files sent in one append after another, each by one dialect of upload session |
| `session-parts` | large files sent as numbered parts that the API joins, in the targets that have `indirect` |

The split keeps an SDK that never moves a large file free of the code that
does, and keeps a filesystem import out of an SDK built for a platform with
no filesystem: the `fs` plugin is the only part of a TypeScript or
JavaScript SDK that imports one, and `ts/test/codec.test.ts` scans the
templates for any other.

How far a target has come is its **codec tier**, declared as `codec.tier`
in its model and checked by `ts/test/tier.test.ts`:

| Tier | Promises |
| --- | --- |
| `encoded` | Every body kind sent as declared; bounded reads into memory; the handle's `bytes()` and `put()`; bodies described in every diagnostic. |
| `streamed` | All of `encoded`, and the `binary` feature with its plugins: sources and sinks at constant memory, ranges, conditions, progress, cancellation and verified downloads. |
| `resumable` | All of `streamed`, and the plugins that go on after a failure: `save()` continues a download that broke, and `send()` an upload. |

Every bundled SDK target has reached `resumable`, as its model file declares.
No tier covers files behind a link and uploads in parts, which not every
target moves yet:
[Files behind a link](../reference/features.md#files-behind-a-link) names
those that do. A target below `streamed` does not pretend: the handle's other
methods fail with `binary_feature_inactive`, and the target's generated
reference says that a binary body is sent from memory rather than streamed.

## Where the bytes move in the pipeline

An upload starts in `prepareBody`. For content held in memory it builds the
body as bytes, as it always has. For a stream or a file source it builds a
**body plan** instead: the encoder's literal bytes and the sources, in wire
order. The fetch definition then gets a readable body opened from the plan
for this attempt, a `content-length` when every part's size is known, and a
`reopen` that opens a fresh body for another attempt only when every source
can be read again. A stream can never be, and nothing buffers it to make it
so.

A download is copied inside the response step. The feature checks the
answer before taking a byte of it (status, encoding, media type, range,
declared length), then copies the body to its sink, counting the bytes and
hashing them as it goes, and fails on the last read when the count or the digest is wrong.
`PreResult` and `PreDone` therefore see final numbers, and a feature that
records bytes moved records what happened. `stream()` is the exception that
proves the order: it completes the operation when the headers arrive and
hands the caller the rest, so its verification raises on the caller's final
read.

Two transport features behave differently for a transfer, and both for the
same reason: a file is not a record. `timeout` gives a transfer no deadline
on the whole exchange, which would kill a large download that is moving
well; the feature's `connect` and `idle` limits bound it instead, whether
`timeout` is active or not. `retry` sends a streamed body again only from
the plan's fresh copy, and only on a method that may be repeated or under an
idempotency key; without a fresh copy the first failure is final, as
`binary_source_spent`. A download that fails inside its body is not
requested again by `retry`, which owns attempts that failed before one.

## The rules a transfer keeps

Each rule has a safe default. Where relaxing it is legitimate there is one
switch, and where it is not there is none.

| Rule | Default | To relax it |
| --- | --- | --- |
| A credential goes to the API's origins and nowhere else: the client's base, the servers an operation declares for itself, the origins that the model names for a link to a file, and the URL of a `direct()` call on a client without a base. A redirect to any other origin carries no authorization, cookie or secret-bearing header. | Always | Nothing relaxes it; `hosts` admits a host, never a credential. |
| An upload never follows a redirect to another origin, since a `307` or `308` would send the body there. A link that the API's own answer hands out is no redirect, and takes a file to another origin over `https`. | Refused | Name the host in the feature's `hosts`, which narrows links as well. |
| The client's own TLS trust, `tls.fingerprint` or `tls.ca`, judges the API's origins alone. The platform's trust store verifies any other server that a redirect or a link leads to. | Always | Nothing; a supplied `system.fetch` makes its own decision. |
| A capability URL, such as a signed storage link a redirect names, is a secret from the moment the SDK reads it: the whole URL and the secret values in its query are masked. A link that an answer hands out is one too, where the model says it stands. | Always | Only `clean.active: false`, which switches off all cleaning. |
| File bytes never reach a diagnostic. An error, explain record, log, audit record or trace holds a description, `{ binary$, size, type }`, never the bytes or a source's path. | Always | Only `clean.active: false`. |
| A transfer is complete or it failed: the body must be the length declared, and a partial answer the range asked for. Only a `200`, or a `206` to a range, carries a file. In a target that [moves files by a link](../reference/features.md#files-behind-a-link), a `202` that says when to ask again is waited for, and the file asked for again. | Always | Nothing; `acceptWhole` takes a whole file in place of a range, and still checks it. |
| Integrity is verified when the server offers a SHA-256 or SHA-512 digest, and a mismatch fails. MD5 and an `ETag` are not digests. | Verified with the `digest` plugin | Stricter: `digest.required` refuses a file with no digest. Without the plugin an offered digest is reported unverified. |
| An upload session at a link gets this call's file alone. One that holds bytes already may hold another file's, so nothing is sent to it. | Refused | `resume` with the token that the refused call leaves. |
| A save is atomic and never an overwrite: a temporary file beside the destination, owner-only, moved into place when whole, removed on failure; never through a link or onto a directory. | Always | `overwrite: true` on one call replaces an existing file. |
| A download is the type the operation declares, so an HTML error page is not saved as audio. | Refused | Nothing; a media type the operation declares as an alternative is accepted. |
| A file is not decompressed: the SDK asks for `identity` and refuses an encoded answer. | Refused | `identity: false` accepts an encoded answer, and still does not decode it. |
| Memory and disk are bounded: `limit.buffer` for a read into memory, `size.max` for a download of undeclared length. | 16 MiB and 1 GiB | Raise either option. |
| Reads and writes of bytes can be switched off, and policy can name a slot. | Both on | `read: false`, `write: false`, and action-aware rules. |

Two of these, bytes kept out of the record and out of every diagnostic, and
a string never read as a path, are the kind of decision that changes what
every SDK is. The content canary in every generated SDK's clean sweep, and
the scan for a file opened outside the `fs` plugin, are what enforce them.
[Secret redaction](./secret-redaction.md#bodies-of-bytes) describes how a
body is described rather than copied, and the
[operation pipeline](./operation-pipeline.md) the stages a transfer runs
through.

## Trade-offs

The slot costs a caller one thing to learn: the handle. A plain operation
on a file route is refused rather than silently reading the bytes into a
string, which is safer and is also a surprise the first time. In the
closed-union targets a source cannot ride in the data, so those targets'
writes take one argument more than the others'. And because `stream()`
completes at the headers, a short or corrupt file is reported only when the
caller has already read most of it; `bytes()`, `pipe()` and `save()` report
it before they resolve.

For the options and every error code, see
[the `binary` feature](../reference/features.md#binary).
