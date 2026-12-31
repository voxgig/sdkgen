# Secret redaction

Every generated SDK masks its credentials in everything it emits: thrown
errors, explain records, log lines, debug traces, audit records, telemetry
spans and the serialised form of its own objects. The same mechanism keeps
a body of bytes out of all of them. This page explains how that works and
where its edges are.

## Two layers

**The value registry.** The SDK registers every secret it handles at the
moment it receives it. That is each option its record marks as a secret,
at whatever path the project's model gives it: the credentials (`apikey`,
`token`, `username`, `password`, `key.id`, `key.secret` and those named for
a scheme) and the exchange's `refresh`, `client.id` and `client.secret`. It
is also any option whose key name is sensitive (a custom auth header, a
feature credential), every value in `clean.values`, the Basic credential it
composes, the value a request sends under a scheme's name in a header, a
cookie or the query, whether a call passes it or an option holds it, every
value the `secrets` feature resolves or exchanges, and the credentials
embedded in a proxy URL.
A redirect to another origin reads the same registry, so none of these
values follows it.
Only field names count. The keys under `feature` name features, so the
`secrets` feature does not make its own settings secret. An `entity` block
holds per-entity settings and the records `SDK.test()` seeds, keyed by
entity name and id, and registration does not read it.
Each value is stored with its base64, percent-encoded and JSON-escaped
forms. Wherever a registered form appears in a string that leaves the SDK,
it is replaced by the mask. The SDK never has to guess what a secret looks
like, because it is the code that received it.

A signed storage link that a redirect names is a secret too, since whoever
holds it can fetch the file. In every bundled target but `c`, `cpp`, `zig`,
`ocaml`, `elixir`, and `rust` the call that met it registers it for itself:
the whole URL, the URL without its scheme, and its query. The registration
ends with the call, so a client that moves many files does not collect their
links. The URL of an upload session on another origin is the exception: the
SDK keeps it for the session, so the client keeps each of these masked for as
long as it lives. A query value is masked on its own where `clean.keys` covers
its name, or where it is 16 characters or longer, holds no white space, and is
not a media type. A shorter one, such as the `host` and `3600` that a link
states beside its signature, is masked only inside the URL, since a mask for
it alone would hide that word everywhere else in the call's record. In the
other targets the client registers the URL and every query value, and keeps
them for as long as it lives.

An answer can hand out such a link itself: the URL to send a file to, or to
read one from. The model says where it stands, as
[`bn.link`](../reference/model.md#files-what-a-project-declares-and-reads).
Every bundled target but `c`, `cpp`, `zig`, `ocaml`, `elixir`, and `rust`
reads the links from the records of the call each time it cleans something,
and masks each one wherever it occurs: in the body, the text, and the headers
of the answer, in what the entity holds, and in what a later call of that
entity sends. The encoded forms are masked as well. Nothing is registered, so
a list of a thousand records adds nothing to the client. The entity holds each
link as the server sent it, since that is what the caller asked for. A link
can also state headers and form fields for the request that moves the file. In
the call that [moves it](../reference/features.md#files-behind-a-link) their
values are masked too. A media type, a word of fewer than eight characters,
and a number are masked there only where `clean.keys` covers the name. An
answer that only lists the link shows every value whose name it does not
cover. In the other targets such a link shows in what leaves the SDK, unless
its field has a sensitive name.

**The key-name layer.** `clean.keys` names fields whose values are masked
wherever they occur in a structure, whether or not the value is registered.
A name matches when the field name, lower-cased with `-` and `_` removed,
contains it: `key` covers `apikey`, `x-api-key` and `idempotency-key`;
`token` covers `private-token`, `access_token` and `refresh_token`; `cookie`
covers `set-cookie`. This is what masks a session token in a response
header the SDK never issued.

A field can also sit in a text: a result keeps the answer of the server as
`text` beside the `body` parsed from it. In every bundled target but `c`,
`cpp`, `zig`, `ocaml`, `elixir`, and `rust` this layer reads the JSON inside a
text and masks the same fields there, each where it stands, and the rest of
the text stays as the server wrote it. That holds for an event stream, for a
list of JSON lines, for JSON held in a JSON string, and for a text that is cut
short. JSON inside strings is followed eight strings deep. Inside the eighth,
a string with an escape is masked whole, since each string that is written
back doubles the backslashes inside it. In the other targets only registered
values are masked in a text, so an access token that the server sent under
`access_token` shows in `text` where `body` masks it.

## One choke point

The `clean` utility applies both layers, and every egress calls it:

- The error's message, stack, code, result and spec, and any error a feature
  hook throws, `PreUnexpected` included.
- The `ctrl.explain` record, on every stream path too. It is cleaned where it
  is, so a caller that kept the object it passed reads the masked record.
  The transport is handed the body already serialised, where a field
  cannot be masked by its name, so the record's `fetchdef` keeps `url`,
  `method` and `headers`, and `bodySize` in place of the body, counted as
  the [`debug` trace](../reference/features.md#debug) counts it. The
  payload stays readable in `spec.body`, masked field by field.
- The default serialisation of the context, the error and the client.
- The record each diagnostic feature hands to its sink, buffer, or logger,
  and the one `validate` hands to its sink.
- The error of each failed attempt that `retry` keeps in its record.

Inside the pipeline data stays raw. A hook must see the real header to add
its own beside it, and a transport wrapper must send the real credential.
The contract is about what leaves, not what exists.

What leaves is a plain-data copy. `err.result` and `err.spec` are masked
copies rather than the live objects, so masking them can never mask the
pipeline's own request. The context stays reachable on the error for a
debugger and is excluded from everything that prints it.

## Bodies of bytes

The payload of an upload is not a diagnostic, and neither is a file that an
operation is answered with. `clean` replaces a body of bytes with a
description of it, so a failed upload does not carry the file into the error
it throws, and a logged request or response does not hold it:

```json
{ "binary$": "bytes", "size": 1048576, "type": "audio/wav" }
```

| Key | Value |
| --- | --- |
| `binary$` | `bytes` for a body held whole. `stream` for a source that is read once, such as a stream, a reader or a file handle. |
| `size` | The number of bytes. Absent for a stream, and for a response body that the transport read into text, which no longer says how many bytes it was. |
| `type` | The media type, where it is known. |

Three rules decide what is described:

- **By type.** A value of a byte or stream type is described wherever it
  sits in what leaves. Which types those are depends on the language: they
  are the ones the target accepts as a raw request body.
- **By the model.** In an operation whose endpoint sends a raw body that
  the API definition marks as binary, the request body is described
  whatever carries it, and the description states the declared media
  type. This rule covers a string that holds the bytes, which is the only
  carrier in several targets.
- **By the response.** In an operation whose response is bytes, the
  response body is described whatever carries it, and the description
  states the media type that the response declared. A response is bytes
  when the API definition marks it as binary, or when the media type it
  declares is not text. A response that declares no type, a `text/` type,
  or a structured text format such as JSON or XML is text.

A raw body that the definition does not mark as binary is text. Text is
data: it stays in the copy, masked like any other string. The record of
an ordinary JSON call is unchanged.

A value under a sensitive key name is still masked, since the mask says
less than a description does. The request itself is untouched: the
transport is handed the body the caller passed.

## Configuration

The `clean` block of the client options, declared once in the model and
carried into every target by the generated `Schema` module:

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `true` | The one opt-out, for secrets and for bodies of bytes alike. Off means raw diagnostics, for local debugging only. |
| `keys` | `['key', 'secret', 'token', 'refresh', 'password', 'passwd', 'authorization', 'cookie', 'credential', 'signature']` | Field names whose values are masked, by normalised containment. |
| `values` | `[]` | Extra literal values to register. |
| `mask` | `[redacted]` | The replacement text. |
| `hint` | `0` | Trailing characters of a masked value left visible. |
| `min` | `4` | The shortest value the registry accepts. |

`keys` and `values` are lists, and `hint` and `min` integers, in every
target. A constructor refuses the comma-separated string or the number in a
string that releases before 5.0.0 took, naming the form to pass now. A project that extends the generated
config can give it a `clean` block too: the client's block is merged over
it, and the values both blocks list are registered.

```ts
const sdk = new ProjectSDK({
  apikey: process.env.PROJECT_APIKEY,
  clean: { values: [process.env.WEBHOOK_SECRET], hint: 4 },
})
```

The `debug` feature's `redact` option adds header names on top of
`clean.keys`; it is no longer a separate mechanism.

## Edges

- A value shorter than `min` is not registered. Masking three-letter
  strings would blank ordinary prose.
- A user payload value quoted in a message is masked only when it sits
  under a sensitive key or was registered through `clean.values`. The
  registry covers what the SDK handles, not what the caller sends.
- A text that is not JSON, such as a form-encoded answer, is masked by its
  registered values alone. The SDK does not search it for field names.
- A link in an answer is found by the name the model gives it. An ordinary URL
  under the same name, anywhere in the records of the same call, is masked as
  well. A link that names no host, names a scheme other than `http` and
  `https`, or holds more than eight URLs, is masked as a whole string and not
  inside a sentence. A `direct()` call and a call of another entity do not
  look for the link.
- `client.options()` returns the raw credential. It is the documented way
  to read it back, and it is neither a log nor an error. It returns only
  what the caller set: the registry is held beside the options, so a
  credential taken out of an option, by a broker that replaces the key with
  a placeholder, is not readable there in any encoded form. The `secrets`
  feature holds the credential it resolves, and each access token it refreshes,
  without writing either into the options.
- For an API that takes its key in the query string, the request carries
  the key and `entity.match()` does not. An entity records the query it sent
  as its match, less the parameter `prepareAuth` placed, whether the key
  went out under the declared name or under `auth.name`. Every other query
  parameter stays in the match.
- A Rust hook that panics is not caught. The process's panic hook prints
  the message where the panic happens, before any code could clean it, so
  a hook must not panic with a credential in its message.
- `clean` governs what the SDK emits, and a reader of the process's memory
  is outside its scope. A debugger, a heap snapshot or a core dump finds
  the credential wherever the SDK holds it: in the options, in the
  registry that masks it, in the `secrets` feature and in each request
  built from it, beside the copies the language runtime makes of its own.
  Against that reader, keep the credential short-lived or keep it out of
  the process. The `secrets` feature can exchange a refresh token, or a
  client id and secret, for short-lived access tokens, so an access token
  read from memory is worth its remaining lifetime, though the refresh token
  or the client secret stays held for the life of the client. A broker that replaces the key with a placeholder keeps
  the credential out of the process altogether, and the SDK then holds
  none to read.
- Raw values are also visible to a tool that annotates an exception where
  it is thrown. PHP's Xdebug, in develop mode, writes the arguments of
  every stack frame onto the exception after the SDK has cleaned it. The
  PHP sweep removes that annotation before it searches.

## The proof

Every generated SDK ships `test/clean.test.<ext>`. It constructs the client
with canary values in every credential slot, switches on every diagnostic
feature the SDK carries with a capturing sink, drives a real operation
through success, a 404, a 500, a transport failure and a body that is not
JSON, and searches every string that leaves for the canaries and their
encoded forms. It reads each entity's match back raw, as a caller does, and
searches that too. It also passes a credential of the wrong type to the
constructor, renames the credential at run time through `auth.name` unless
the client's set sends more than one scheme, adds feature hooks that fail
while quoting the request, and fails a raw
`direct()` call. Where the SDK allows it, one hook fails in `PreUnexpected`,
and streams fail part-way or succeed. Each explain record is read through
the object the sweep passed. It then switches `clean` off and confirms the
canary shows, so a sweep that could not see a leak fails instead of passing.
Where the SDK requires a value for a variable in the API's server URL, the
sweep passes the test option the SDK's other offline suites pass, which
fills the variable with a placeholder, so it can still build its clients.
The suite prints one line, `clean: swept N surface(s), 0 leak(s)`, and the
generator's own compile lanes require it.

A second sweep does the same for a body of bytes. It finds an operation
that sends a binary body, sends one holding a marker in every value type
the SDK accepts, through the same outcomes, and searches every surface for
the marker as text, as a list of byte values, as hex, and as base64. It
checks that the transport received the body whole and that the description
stands where the body was. With `clean` off the marker must show. It prints
`clean: content swept N surface(s), 0 leak(s)`, which the compile lanes
require as well. An SDK whose API has no such operation skips this sweep.

A third sweep answers a file transfer with a redirect to a signed link on
another origin and searches every surface for the link's path and signature.
It prints `clean: capability swept N surface(s), 0 leak(s)`. In every bundled
target but `c`, `cpp`, `zig`, `ocaml`, `elixir`, and `rust` it also counts
what the client still holds once the call has ended, and the calls whose mask
hid an ordinary word that the link states:
`clean: capability left N value(s) with the client, hid plain words in N call(s)`.
Both must be zero. An SDK whose API has no file slot skips this sweep.

In every bundled target but `c`, `cpp`, `zig`, `ocaml`, `elixir`, and `rust`,
a fourth sweep answers an operation with texts that state a marker under a
sensitive name: JSON, JSON in a JSON string, an event stream, JSON lines, and
a text cut short. It searches every surface for the marker and prints
`clean: answer swept N surface(s), 0 leak(s)`. The entity that the operation
returns holds the marker, since it is the caller's data.

A fifth, in the same targets, answers an operation with a link in each place
the model names, under a status of success and then under one of an error. It
searches every surface for the link in each form, and the client for what it
kept, and prints `clean: link swept N surface(s), 0 leak(s)`. An SDK whose API
hands out no link skips it.

## See also

- [Operation pipeline](./operation-pipeline.md)
- [Model reference](../reference/model.md)
- [Feature reference](../reference/features.md)
