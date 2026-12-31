# The operation pipeline and the feature model

This page explains what a *generated* SDK does at runtime — the model
every target implements — and how features extend it. It is the concept
behind the `tm/<lang>/src/` runtime and the README "Explanation"
section. For the exact hook list, see the [hooks reference](../reference/hooks.md).

## Every operation is a pipeline

Each entity operation (`load`, `list`, `create`, `update`, `patch`, `remove`)
runs the same staged pipeline. Each stage fires a **feature hook** before
it executes, so behaviour can be observed or altered without forking the
SDK:

```
PrePoint → PreSpec → PreRequest → PreResponse → PreResult → PreDone
```

| Stage | Responsibility |
| --- | --- |
| **PrePoint** | Fires before the endpoint (the "point") is resolved. A hook can refuse the call here by placing an error in `ctx.out.point`. |
| **PreSpec** | Fires before the HTTP spec is built, so the spec does not exist yet. |
| **PreRequest** | Fires before the request is sent. The spec is complete; the response is not there yet. |
| **PreResponse** | Fires before the raw HTTP response is parsed. |
| **PreResult** | Fires before the business data is extracted from the parsed response. |
| **PreDone** | Fires before the call returns, on every exit; entity state (match, data) is updated after it on success. |

If a stage returns an error the pipeline short-circuits and the error is
returned to the caller (the exact shape is language-idiomatic — a tuple
in Python, a second return value in Go/Ruby/Lua, an exception elsewhere).
A failed operation fires **`PreUnexpected`** once. **`PreDone`** still runs
when a hook refuses the call, a step fails or a hook throws, last, as a
`finally` does. The [hooks reference](../reference/hooks.md) lists what each
stage can read.

One run can send more than one request. `retry` sends one again beneath the
pipeline, and a download with the `resume` plugin asks for the rest of its
file. In `ts` and `js`, a file
[behind a link](../reference/features.md#files-behind-a-link) is a second
request of the run that asked for the link: it goes out once that answer has
been read, between `PreResponse` and `PreResult`, so the last two stages see
the finished transfer.

A caller can cancel an operation through its control's `signal`, in the
idiom of each target: an `AbortSignal` in `ts` and `js`, a
`context.Context` in `go`, a `CancellationToken` in `csharp`, and
elsewhere a flag or function that the waits read. The pipeline hands the signal to the
transport, sends no request once it has cancelled, and reports a call that
failed after it as `request_aborted`, whatever the transport said. The
transport features that wait (`retry`, `ratelimit`, `netsim`, `timeout`)
end their waits on it. The
[features reference](../reference/features.md#cancelling-a-request) lists
the idiom of each target.

## Choosing the endpoint

An operation can declare several endpoints, each with the fields it
requires (`select.exist`) and, for a custom action, the `$action` that
names it. A required field that is one of the endpoint's path parameters
counts as given wherever the path takes its value from: the call's
argument, the entity's match or data, under the parameter's name or the
endpoint's alias for it, or the client's `params` option. Any other
required field counts as given only in the call's argument or in what the
entity holds for that operation.

An argument that the client sends by itself is not among those fields: its
own credential, or a header that the project gives every request. So where
each endpoint requires the key as a parameter, `list({ author_id: 'a1' })`
reaches `/authors/{author_id}/books` without it.
[The model reference](../reference/model.md#api-model-attributes) gives the
rule, and says where such an argument still chooses.

Of the endpoints a call satisfies, it takes the one with the most path
parameters that its own argument names; among equals, the endpoint
declared first. What the entity holds and the `params` option satisfy an
endpoint but do not draw the call to it. So a create given only an
account in the `params` option reaches `/accounts/{accountId}/items`
rather than a shorter route the model declares after it, and a list that
names `seat_id` reaches `/seats/{seat_id}/users` rather than a route
that every call satisfies.

A `load`, `list`, or `remove` can satisfy two endpoints of which one requires
all that the other does and more. If the call's own argument gives the rest, and
the endpoint with fewer fields declares no parameter of those names, the call
takes the one that requires more, even where its path holds fewer parameters. So
`remove({ id: 'p1' })` reaches `/payments/{id}`, and
`remove({ id: 'p1', type: 'invoice' })` reaches `/reconcile?id=p1&type=invoice`,
the only one of the two that takes a `type`.

The same holds where the other endpoint asks for the record's identity under the
name of its field. A record that keeps its identity in `sku` can be named by `id` or
by `sku`, so either reaches `/inventories/{sku}`. If the operation also has an
endpoint `/inventory` that requires a `sku` in its query, `load({ sku: 'A1' })`
reaches `/inventory?sku=A1`, and `load({ id: 'A1' })` reaches `/inventories/A1`. A
`create`, `update`, or `patch` follows this rule only where the model lists the
fields of the endpoint's body and the argument is none of them, since its other
arguments are the record's.

A call without `$action` that satisfies no endpoint takes the entity's
own endpoint among those it can fill. It fills one when it gives each
parameter of the path, also one that shares its segment with other text, as
in `/reports/{id}.csv` or `/forecast?city={city}`. When none can be filled,
the call fails with `point_no_match`, naming the missing path parameters. A
call that names an `$action` takes that action's endpoint. When the action
names an endpoint but the call lacks a field the endpoint requires, it fails
with `point_no_match` as well, naming the missing fields. Only an action that
no endpoint declares fails with `point_action_invalid`.

**Migration.** Before this release a call that named a declared action
but lacked a required field failed with `point_action_invalid`; it now
fails with `point_no_match`, and the message names the missing fields.

**Migration.** Before this release the first endpoint whose required
fields the call or the entity's selector held won, so a path parameter
given only in the entity's match or the `params` option did not count,
and a route every call satisfies could shadow one the call named. A call
that reached the wrong route that way now reaches the one its path
parameters fill.

## Choosing the response type

An endpoint declares the media types its response comes in. By default a
call asks for the JSON type alone, or for every declared type when none
is JSON; an `accept` in the client's `headers` option replaces that for
every call. A single call chooses one declared type with `accept` in its
control, `{ accept: 'text/markdown' }`, which wins over the client's
header. The type must be one the endpoint declares, compared without
regard to case: any other fails the call with `spec_accept_undeclared`
before anything is sent.

## What a call keeps of the response

Every target reads the response body as text, keeps that text on the
result as `text`, and parses `body` from it, so the body is read once and
the payload is there verbatim: key order, number spelling, and escapes as
the server sent them. A response with no body, such as a `204`, a `304`,
or a zero `content-length`, has the empty string as its `text`, as a
`direct()` result has. An endpoint whose response is raw text keeps that
text twice: in the record under `$body`, and as `text`. So does a call that
gets an event stream, a body of the type `text/event-stream`, where the
endpoint declares JSON. The response transform does not read that text, and
a `list` fails instead, since a stream is no list of records. A call reaches
the result through its control's `explain` record (`explain.result`), and
a failed call through the error's `result`. Both are cleaned copies:
cleaning masks a credential in the text and describes a body of bytes
rather than copying it. In `ts` and `js` it also masks the fields that a
[sensitive name](./secret-redaction.md#two-layers) covers in the text, and the
links to a file that the model says the answer hands out, as it does in `body`,
and leaves the rest of the text verbatim. A transport that offers no text, such
as the `test` feature's mock, leaves `text` unset in every target. A raw text
endpoint is the one exception: its codec reads the body itself, so even
in test mode its `text` is the text it keeps under `$body`.

**Migration.** Before this release, `ts` and `js` left `text` unset for
a response with no body, and in every other target a result in test
mode took the placeholder body the mock answered with, `not-used`, as
its `text`. No target set `text` for a raw text response, and the
cleaned copy of a result in `kotlin` and `scala` left it out. A
`direct()` result in test mode now has no `text` either. The parsed
`body` and `$body` do not change. The `text` field arrived in 4.53.0.
Before that, the result held the parsed `body` alone.

## An error a caller's fetcher raises

A transport supplied as `options.utility.fetcher` is the caller's own
code, so an error it raises stays reachable from the SDK error, typed as
the caller made it: through `Unwrap` in Go (so `errors.As` finds it),
the exception's cause in Java, Kotlin and Scala, `InnerException` in C#,
and `source()` in Rust, where the fetcher returns
`Error::with_cause`. The cause is kept only while its printed form holds
nothing the clean pass would mask, since a cause reaches every log: a
fetcher error quoting a URL that carries a query credential is dropped,
and the SDK error keeps its cleaned message alone. An error of the SDK's
own transport has no such
cause: its message is cleaned and nothing else of it is kept. In
TypeScript and JavaScript the error a fetcher throws is itself the error
the call fails with: its message is prefixed, then cleaned in place.

**Migration.** Before this release the Go SDK error had no `Unwrap`, and
the JVM, C# and Rust SDK errors no cause, so `errors.Is` and `errors.As`
on an SDK error now also match the caller's fetcher error.

## A 401 or 403 to a request without a credential

The server decides whether a request needs a credential, so the client
sends every request it is asked to send and reports the server's answer.
The auth step runs while the spec is built and puts the credential on the
request under the scheme's name, from the option the scheme reads, such as
`apikey` or `token`, unless the call passes one there itself. At its exit it marks the call's own context with what it did, in `ctx.out.credential`, the same per-call slot every
feature's mark uses. The C++ SDK keeps it in `out.extra`, and the C SDK in
`ctx_out_extra`. The mark holds `sent`, and where nothing was sent, `needs`,
the options the scheme takes, read from the scheme's facts in the generated
config; `unset`, those of them that are not set on the client as a non-empty
string; and `off`, true when the client has auth switched off.

When the response is a `401` or a `403` and the mark says nothing was sent,
the `request_status` error's message gains an ending, unless auth is on and
`unset` is empty. With auth on, it names the options in `unset`, and with
auth switched off it says so:

```text
request: 401: Unauthorized: the apikey option is not set
request: 403: Forbidden: the username and password options are not set
request: 401: Unauthorized: auth is switched off for this client
```

The ending states a fact about the client's options, not about what reached
the server. A credential the caller puts on the request another way, such as
under another name or by a transport of its own, does not change it.

The error keeps its code, its status, and its leading text. A call with no
mark reads as before. The auth step leaves none for an API with no scheme,
and for a spec that a `PreSpec` hook supplied. A signed request gets no
ending: the `hmac` feature writes the signature on each attempt, after the
auth step, so that step places nothing and decides nothing. Where the scheme
signs and the feature is off, the request goes unsigned and the message ends
`the hmac feature is not active`, and a scheme whose token the `secrets`
feature refreshes, with the feature off and no token set, names that feature in
the same way. The auth step leaves no mark for a client whose `secrets` or
`station` feature is active either: each places the credential after the
auth step, `secrets` at the transport in most targets and `station` in its
transport wrap, and neither writes a mark of its own. A
scheme that takes no option from the caller, such as a cookie the API sets
itself or an `oauth2` scheme, reads as before too. `direct()` returns a
`401` as a status with no error, so it carries no ending. Nor does the failure of a
binary handle's transfer, which its own step reports.

The mark is what the auth step did, and the request can change after it. A
credential that a hook of the project's own or a transport the caller
supplies adds later is not in it, so a `401` still names the options that
are not set. The request the `paging` feature sends to follow a `next` link,
under a scheme that places the credential in the query, carries the mark of
the call's first request. So does a request the transport redirects to
another origin, which may not carry the credential header.

A credential the caller sets under another name than the scheme's still gets
the ending. One under the scheme's own name, in the header, the cookie, or the
query parameter that carries its credential, counts as sent, so the message
is bare. It goes out as the caller wrote it while the client places no
credential of its own. Where the client places one, a value from its
`headers` or `params` option gives way to it, and so does a query argument
that the operation declares. Any other value that the call passes goes out in
its place, so the request carries one credential under that name. In a set of
several schemes the same holds for each, as
[the model reference](../reference/model.md#sets-of-schemes) describes.

## Beyond the pipeline: lifecycle and state hooks

Features can also hook points that are not part of a single request:

- **`PostConstruct`** — after the SDK client is constructed.
- **`PostConstructEntity`** — after an entity instance is constructed.
- **`SetData` / `GetData`** — when entity data is written/read.
- **`SetMatch` / `GetMatch`** — when entity match criteria are written/read.

The authoritative list is the base feature class shipped in each target
(`tm/<lang>/src/feature/base/...`). The TypeScript reference is
`BaseFeature.ts`.

## What a feature is

A feature is a small unit that implements one or more hooks. In each
language it takes the idiomatic shape:

- **TypeScript/JavaScript** — an object with a `name`, an `init` method
  and a method named after each stage it hooks.
- **Python / PHP / Ruby** — a class with methods named after the stages.
- **Go** — a type implementing the `Feature` interface.
- **Lua** — a table with hook functions.

Features are initialised in order, and hooks fire in that order, so a
later feature can override an earlier one. Built-in features are declared
in the model under `main.kit.feature` and shipped as templates; callers
add their own via the `extend` option at construction time. A feature
passed in `extend` is installed, and its hooks fire, only while it is
active: `feature.<name>.active` in the client options decides, as it does
for a built-in feature, and where the options do not set it, the
instance's own `active` flag does. It takes the slot the feature order gives its
name, so a `__before__` or `__after__` anchor that is absent leaves it
there rather than at the end.

### The two built-in features

| Feature | Purpose | Active by default |
| --- | --- | --- |
| **`log`** | Structured request/response logging | no: switched on by the caller or the project's model |
| **`test`** | In-memory mock transport so unit tests run offline | no: switched on by `SDK.test()` or by the caller |

A feature's `config.options` in the model are the defaults its options
start from at construction: the caller's own options for that feature sit
on top, key by key at every depth. So a feature whose model sets `active: true` is on
without a caller option, and a caller turns it off with `active: false`.

`test` is special: every generated target depends on it (the generated
test suite calls `SDK.test()`), so `target add` always ensures the
`test` feature is present even if the model does not list it.

## How hooks are declared in the model

A feature's model entry enables specific hooks:

```jsonic
main: kit: feature: log: {
  active: true
  hook: {
    PreRequest:  active: true
    PreResponse: active: true
    # ...
  }
}
```

Only hooks marked `active: true` fire. The generator's `FeatureHook`
component renders the per-stage dispatch and is careful to skip a feature
that does not declare the stage rather than crashing — see the
[hooks reference](../reference/hooks.md) and the `FeatureHook` entry in
the [API reference](../reference/api.md#featurehook).

## Direct and prepare: escaping the entity model

This section is about an API with paths. A client of a GraphQL API sends a
document of your own with `graphql(query, variables)`, which answers as
`direct()` does.


For endpoints the entity model does not cover, every SDK exposes two
low-level methods:

- **`direct(fetchargs)`** — build and send an HTTP request in one step.
- **`prepare(fetchargs)`** — build the request *without* sending it
  (useful for debugging or a custom transport).

Both accept a map with `path`, `method`, `params`, `query`, `headers`,
and `body`. A request whose headers name no `accept` asks for
`application/json`, the format the SDK reads. A `{name}` placeholder in
`path` that `params` leaves out takes the value the client's `params`
option gives that name, as an operation's own path parameter does; the
query is sent as given. `path` can hold a query too, such as
`/planet?page=2`: the parameters of `query` follow it, and a fragment stays
at the end of the URL.

`direct()` answers with `ok`, `status`, `headers`, `data`, the parsed
body, and `text`, the body as the transport read it before parsing, so a
caller can show a payload verbatim. A response with no body, such as a
`204`, a `304`, or a zero `content-length`, has the empty string as its
`text`. A body that is not JSON keeps its `text` beside the error that
says so. An event stream is no error: its text is the `data` as well. A
response that declares a type other than text, such as an image, has no
`text`, since bytes decoded as characters are not the payload. A failure
before any response, or a transport that offers no text, leaves `text`
unset. `graphql()` returns the same `text`.

**Migration.** Before this release a `direct()` result carried no
`text`. The field is new, and nothing that read the other fields
changes.

A file transfer is not a separate path. Each call of an entity's binary
handle is one run of this pipeline, on the slot's own operation and
endpoint, so it fires each hook once like any other call;
[Files in the entity model](./files-in-the-entity-model.md) shows where the
bytes move inside it.

## See also

- [Operation pipeline and feature hooks — reference](../reference/hooks.md)
- [Add a feature](../how-to/add-a-feature.md)
- [Components vs templates](./components-and-templates.md)
