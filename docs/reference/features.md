# Reference: the feature catalogue

A **feature** is a self-contained piece of client behaviour that plugs into
the generated SDK's operation pipeline: retries, caching, rate limiting,
tracing, an offline mock transport, and so on. Features are the answer to
"the SDK needs to do X on every call" that does not involve forking
generated code.

Twenty-two features ship with `@voxgig/sdkgen`. Each is implemented for
**every bundled language target**, so `retry` means the same thing in Go
as it does in TypeScript. A consumer target such as `seneca-provider` is
the exception: it delegates to the SDK it wraps rather than implementing
features itself.

Everything below is generated into *your* repo, under your license. There
is no runtime to install and no service to call.

- To **add** a feature to a project, see
  [Add a feature](../how-to/add-a-feature.md).
- For the **hooks** a feature can implement, see
  [Operation pipeline and feature hooks](./hooks.md).
- For the **concepts**, see
  [The operation pipeline](../explanation/operation-pipeline.md).

---

## The catalogue at a glance

| Feature | Does | Seam |
| --- | --- | --- |
| [`retry`](#retry) | Retries transient failures with exponential backoff, jitter, and `Retry-After` | transport |
| [`timeout`](#timeout) | Bounds each request with a deadline and aborts the transport | transport |
| [`ratelimit`](#ratelimit) | Keeps the client under a quota with a token bucket | transport |
| [`cache`](#cache) | Serves safe reads from a bounded per-client cache | transport |
| [`proxy`](#proxy) | Routes outbound calls through an HTTP(S) proxy | transport |
| [`netsim`](#netsim) | Injects latency, failures and outages for offline tests | transport |
| [`cost`](#cost) | Prices every call, attributes the spend, and stops on a budget | transport + hooks |
| [`test`](#test) | An in-memory mock API served from seed data | transport (base) |
| [`idempotency`](#idempotency) | Stamps `Idempotency-Key` on mutating calls | `PreRequest` |
| [`paging`](#paging) | Reads and writes pagination signals for list operations | `PreRequest`, `PreResult`, `PreDone` |
| [`streaming`](#streaming) | Consumes list results incrementally by async iteration | `PreResult` |
| [`rbac`](#rbac) | Denies disallowed operations before they reach the network | `PrePoint` |
| [`telemetry`](#telemetry) | Opens a span per operation, propagates W3C trace context | `PrePoint`, `PreRequest`, `PreDone`, `PreUnexpected` |
| [`metrics`](#metrics) | Counts calls and latency, in total and per operation | `PrePoint`, `PreDone`, `PreUnexpected` |
| [`audit`](#audit) | Emits a compliance record per operation: actor, outcome, correlation id | `PreDone`, `PreUnexpected` |
| [`debug`](#debug) | Captures a ring buffer of traces with redacted headers | `PrePoint`, `PreRequest`, `PreResponse`, `PreDone`, `PreUnexpected` |
| [`clienttrack`](#clienttrack) | Stamps `User-Agent`, client-session and per-request ids | `PostConstruct`, `PreRequest` |
| [`log`](#log) | Structured logging at every pipeline stage | every stage |
| [`secrets`](#secrets) | Resolves the API credential through a provider chain, and exchanges a refresh token or client credentials for short-lived access tokens | `PreSpec` + transport |
| [`hmac`](#hmac) | Signs each attempt with the API's HMAC scheme, a fresh nonce and timestamp each time | transport (sign) |
| [`validate`](#validate) | Checks payloads against the entity field types the model already carries | `PreSpec`, `PreDone` |
| [`binary`](#binary) | Moves an entity's file content through its binary handle: ranges, conditional requests, verified downloads, streams and files | `PreRequest`, `PreDone` |

Loosely, they group as **resilience** (`retry`, `timeout`, `ratelimit`,
`cache`), **correctness under retry** (`idempotency`), **large result sets**
(`paging`, `streaming`), **observability** (`telemetry`, `metrics`, `audit`,
`debug`, `log`, `clienttrack`), **governance** (`rbac`, `proxy`, `cost`),
**testing** (`test`, `netsim`, `validate`), **credentials** (`secrets`,
`hmac`), and **files** (`binary`).

---

## Turning a feature on

Two steps, and they are at different times.

**1. Generation time.** The feature's source has to be in the project.
From the project's `.sdk/`:

```bash
voxgig-sdkgen feature add retry,timeout,cache
npm run build && npm run generate
```

`feature add` copies the feature's model file and, for every active target,
that target's implementation of the feature. A project carries only the
features it asked for.

**2. Construction time.** A feature is on when its options say
`active: true`. Those options start from the feature's `config.options` in
the model, and the caller's options for the feature are laid over them key
by key at every depth: a map the caller sets is merged with the default map,
and any other value, a list among them, replaces the default whole. Every bundled feature is **off until you
switch it on**, in the constructor options or in the project's own model
with `main: kit: feature: <name>: config: options: active: true`, which the
bundled default `*false | boolean` gives way to. An added but inactive
feature is not even instantiated: it costs nothing.

The project's own model changes any other default the same way, and a list
it sets replaces the bundled list whole:

```aontu
main: kit: feature: retry: config: options: { retries: 5, statuses: [503] }
```

Every key is checked against the feature's declared options when the
client is constructed. A key the feature does not declare, such as a
misspelled `retires`, refuses construction with an error that names it. A
feature that takes keys of its own choosing declares `config.strict: false`
in its model; no bundled feature does.

**Migration.** Before this release a feature's options accepted any key,
so `feature: { retry: { active: true, retires: 5 } }` built a client that
retried with the default count and said nothing. Such a key now refuses
construction, naming it. A caller passing a key a feature does not declare
removes it or corrects its spelling; a project feature of its own that reads
undeclared keys declares them in `config.options` or `config.optspec`, or
sets `config.strict: false`. The targets whose constructor collected option
errors without acting on them (`go`, `java`, `kotlin`, `scala`, `swift`,
`rust`, `c` and `zig`) now refuse a mistyped option of any kind, as the
others already did. `swift`'s constructor trapped on the refusal until
5.0.0, when it began to throw it.

**Migration.** Before this release a feature's `config.options` in the
model were documentation only: every feature stayed off until the caller
switched it on, whatever the model said. They are now the defaults a
caller's options start from, so a caller that names a feature gets the
model's values for the keys it leaves out. A project whose own model
declares a feature active now gets it without a caller option. The bundled
`log` model, which said `active: true` without effect, now says `false`, so
no SDK starts logging.

```ts
const client = new MyapiSDK({
  apikey: process.env.MYAPI_APIKEY,
  feature: {
    retry:   { active: true, count: 4, delay: { max: 5000 } },
    timeout: { active: true, ms: 10000 },
    cache:   { active: true, ttl: 30000 },
  },
})
```

Each entry is that feature's options block. `active` is the only key every
feature shares; the rest are per-feature and documented below.

### Ordering, and why it matters

Six features work by **wrapping the transport**. Each one wraps whatever is
already installed, so the one initialised *last* ends up *outermost* and
handles the call first.

Given a map, the order is deterministic: `test` first (it installs the base
mock transport, so it must sit at the bottom of the chain), then the
remaining names **sorted alphabetically**. For the wrapping features that
resolves to:

```
call ──▶ timeout ──▶ retry ──▶ ratelimit ──▶ proxy ──▶ netsim ──▶ cache ──▶ transport
```

Read that as: with the default order, one `timeout` deadline covers the
*whole* retry sequence, not each attempt.

A signer is the exception: [`hmac`](#hmac) sits between the wrappers and
the transport whatever its position, so no order puts a wrapper inside it.
See [The signer](#the-signer-transport-sign).

To choose a different chain, pass `feature` as an **ordered array** instead
of a map. Array position is init order, so a per-attempt timeout looks like
this:

```ts
const client = new MyapiSDK({
  feature: [
    { name: 'timeout', active: true, ms: 2000 },   // innermost: per attempt
    { name: 'retry',   active: true, count: 3 },   // outermost: owns the loop
  ],
})
```

Both forms accept the same option keys; the array form just adds `name`.
A feature on by its model default that the array does not name is added
after the named ones, in the map order.

Hook dispatch follows the same order, so where two features both act at
`PreRequest` the earlier one runs first.

### Adding a feature instance at runtime

`options.extend` takes already-constructed feature instances, which is how
a host application injects a feature the generated SDK does not carry:

```ts
const client = new MyapiSDK({
  feature: { mine: { active: true } },
  extend: [new MyOwnFeature()],
})
```

An extended instance is installed, and its hooks fire, only while it is
active. `feature.<name>.active` in the options decides, as it does for a
configured feature; where the options do not set it, the instance's own
`active` flag decides. An inactive instance is left out, and none of its
hooks fire.

An instance whose name the feature order holds, but which the SDK was
generated without, takes that slot in the order. That is how an adapter
carried in `extend`, such as station's, sits at the base of the transport
features in live mode as well as in test mode. Other extended instances
are added after the configured ones. An instance can place itself
precisely by carrying `__before__`, `__after__` or `__replace__` in its
own `_options`, naming another feature; when the named feature is absent,
the instance keeps the place it would otherwise have:

```ts
class MyOwnFeature extends BaseFeature {
  name = 'mine'
  _options: any = { __after__: 'test' }   // sit just outside the mock transport
}
```

That positioning is read off the instance, so it is available to `extend`
only; a `__after__` key in the `feature` options map has no effect.

---

## The two seams

A feature attaches to the SDK in one of two places. Which one it uses is
declared by `transport` in its model file, and it determines what the
feature can see.

### Transport wrapping (`transport: 'wrap'`)

The feature replaces `utility.fetcher` in `init()` with a function that
calls the previous one. It handles **every HTTP attempt**, including attempts
made by another wrapper, and it can suppress, delay, repeat, or answer a
request without the pipeline knowing.

`retry`, `timeout`, `ratelimit`, `cache`, `proxy` and `netsim` work this
way, and none of them dispatches a pipeline hook: their model's `hook` block
is empty. That is why a single operation call can produce three HTTP
requests but exactly one `PreDone`.

Wrapping and hooking are **not** mutually exclusive, though, and the model
says which a feature does rather than inferring it from an empty `hook`
block. [`cost`](#cost) is the bundled feature that needs both: it wraps the
transport to price every attempt, and hooks `PrePoint`/`PreDone` to enforce
a budget and attribute the spend to one operation.

`test` is the special case, `transport: 'base'`: it *replaces* the
transport rather than wrapping one, so it belongs at the bottom of the
chain.

### The signer (`transport: 'sign'`)

A feature in the `sign` role wraps the transport too, but its place does
not follow the order: the constructor initialises it after the last `base`
feature and before every `wrap` feature. It therefore signs each attempt
as the transport sends it, and no wrapper changes a request after it is
signed. A retry is signed afresh, and a response the cache serves, which
never reaches the transport, is never signed. [`hmac`](#hmac) is the one
feature in this role.

### Pipeline hooks (`transport: 'none'`)

The feature implements named methods that the pipeline calls at each stage:

```
PrePoint → PreSpec → PreRequest → PreResponse → PreResult → PreDone
                                                             │
                                           (exception) → PreUnexpected
```

A hook runs per operation, not per HTTP attempt: one call, one pass. This
is the right seam for anything that reasons about *what the caller asked
for* rather than *what went over the wire*: `rbac` (deny at `PrePoint`,
before an endpoint is even resolved), `paging` (read the operation's
result), `metrics` and `audit` (one record per call, however many attempts
it took).

Only hooks the feature's model marks `active: true` are dispatched. See
[the hooks reference](./hooks.md).

### Connections are reused

Every default transport that can keep a connection open does so. The
generated SDK holds one client, or a small pool of started connections,
for the life of the process, so a run of requests to the same host pays
for the TCP and TLS handshake once rather than on every call.

| Targets | Default transport |
| --- | --- |
| `ts`, `js` | The global `fetch` of the runtime, which pools connections on its own. |
| `go` | `http.DefaultClient`, plus one cached client per proxy URL. |
| `java`, `kotlin`, `scala`, `csharp` | One `HttpClient` per proxy, built once. |
| `rust` | One `ureq::Agent` per proxy setting. |
| `py` | The standard library's `http.client`, through a pool of started connections keyed by scheme, host, port and proxy. A connection the server closed while it sat idle is dropped, and a `GET`, `HEAD` or `OPTIONS` is sent once more on a fresh one. It reads the proxy from `HTTP_PROXY`, `HTTPS_PROXY` and `NO_PROXY` when no feature sets one, and the package declares no runtime dependency. |
| `rb` | A pool of started `Net::HTTP` connections keyed by scheme, host, port and proxy. A connection the server closed while it sat idle is dropped and the request is sent once more on a fresh one, unless its body is read as it is sent. |
| `php` | One cURL handle, reset between calls so its connection cache survives. |
| `perl` | One `HTTP::Tiny` per proxy and redirect setting, which keeps its connection alive. An idempotent request whose connection broke is sent once more, unless its body is read as it is sent. |
| `swift`, `clojure`, `elixir` | `URLSession.shared`, the JVM keep-alive cache and the `:httpc` default profile pool on their own. |
| `lua` | LuaSocket opens a connection per request; it has no keep-alive to reuse. |
| `c` | The SDK's own HTTP/1.1 client, which opens a connection per request and keeps none. `https://` binds the platform's OpenSSL in a build made with it, and is refused in one made with `TLS=none`. |
| `cpp`, `zig`, `ocaml` | No default transport: the SDK sends nothing until `system.fetch` is supplied. |

The pool is per process, not per SDK instance, so two clients constructed
in one process share it, and it is never closed explicitly: an idle
connection is dropped by the library's own timeout or by the server.

The `py` target also ships a transport built on `requests`, for a
project that wants that library's connection handling. It is an opt-in:
install the package's `requests` extra and pass the transport as
`system.fetch`.

```python
from acme_sdk import AcmeSDK
from acme_sdk.utility.requests_fetch import requests_fetch

client = AcmeSDK({"system": {"fetch": requests_fetch}})
```

The module imports `requests` when it loads, so a missing package fails
at that import rather than at the first request. That library reads the
machine's `netrc` file: an entry for the API's host gives a request its
`Authorization` where the SDK sends none, and never replaces the SDK's own.

To use a client of your own, whether to tune its pool, share it with the
rest of an application or replace it in a test, set `options.system.fetch`
to a function taking `(url, fetchdef)` and returning the response map
(`status`, `statusText`, `headers`, `json`, `body`). Every live request then
goes through that function and the SDK opens no connection of its own. The
`fetchdef` carries `method`, `headers` and `body`, plus the `proxy` and
`redirect` annotations a transport feature adds, which a supplied client
is expected to honour the same way the default one does. It also carries
the caller's `signal`, described next.

An answer is read as JSON by calling its `json`. Its `body` says whether there
is anything to read, and may be left out: an answer that names no `body` is
read by its `json`, unless its status (`204` or `304`) or a `Content-Length` of
`0` says it is empty. An answer whose `body` is null has no content, and its
`json` is not called. In Lua, where a table holds no nil, that null is the
`null` of `dkjson`. In Elixir, `json` may give the language's own maps and
lists. An answer of status `400` or more is that HTTP failure even where its
`json` fails. Where the `json` of any other answer fails, an operation and
`direct()` report the error that
[Responses that are not JSON](../how-to/run-a-live-suite.md#responses-that-are-not-json)
lists. An entity can keep the value that `json` gives rather than a copy of it,
so give each answer a value of its own.

### Answers that break off

A connection can drop before the whole answer has come. The call then fails.
Where the transport reads the body before it hands the answer over, the error is
that of a request that got no answer. Where the SDK reads the body itself, the
error has the code `response_body_read` and names the status and the type.

In some targets, the HTTP library takes a body that breaks off for a whole one,
and reports nothing to the SDK:

| Body | Targets |
| --- | --- |
| Data in `gzip` or `deflate` that states no length and ends with the connection | `ts`, `js`, `csharp`, `swift`, `php` with cURL, and the `requests` transport of `py` |
| One that ends inside a chunk | `rust` |
| One that ends between two chunks | `swift` on Apple's systems |

JSON that ends so is not JSON, and fails with the code `response_json_invalid`.
A text ends early, without an error.

### Redirects are followed

A default transport follows a `301`, `302`, `303`, `307` or `308` answer to
a `GET` or `HEAD`, resolving a relative `Location` against the URL that
answered. A route its server answers with a redirect, such as one asked for
without the trailing slash the server expects, still reaches its record.

In most targets the SDK follows the redirect in its own loop, since the
HTTP client either follows none or offers no way to decide what a hop
carries: `ts`, `js`, `php`, `rb`, `lua`, `perl`, `c`, `swift`, `csharp`,
`rust`, `elixir`, `clojure`, `java`, `kotlin` and `scala`. There each hop
passes the GET-only guard first, and after five hops the last redirect
response is the answer. `go` and `py` leave the hops to their client and
decide what each one carries in the client's own redirect hook; `go` stops
after five hops in the same way, and `py` reports an error past its limit.

Whether a redirect that answers another method is followed is each client's
own rule, kept as it was. In `php`, `rb`, `lua`, `perl`, `c` and `swift` it
is not: the redirect response is the answer. In the other targets a `POST`
answered by a `301`, `302` or `303` becomes a `GET` without the body. Where
the SDK follows, a request rewritten to `GET` loses its `content-*` headers.

A credential stays on the API's origins. A hop that changes origin goes
without the `authorization`, `cookie` and `proxy-authorization` headers, and
without any header the SDK holds as a secret: one whose name `clean.keys`
covers, such as `x-api-key`, or one whose value holds a registered secret.
This does not depend on `clean.active`. A hop between two of the API's origins
keeps those headers. They are the client's base and the servers the operation
declares for itself; a `direct()` call counts the client's base, or, on a
client without one, the origin of the URL it was given. A request body is not
sent on to another origin either: a `307` or `308` that points a `PUT`
elsewhere is the answer, and the body goes nowhere. A hop on the same origin
keeps every header. In `go` the `Referer` header its client adds, which names
the URL the request came from, is dropped on a hop to another origin too.

In `ts` and `js` this holds outside a browser, where the SDK follows a
redirect itself. A browser does not show a script where a redirect points,
so there the SDK cannot drop anything on a hop. A request that carries a
body therefore refuses every redirect in a browser, and fails when it meets
one. A request without a body is left to the browser, which follows it by
its own rules.

A fetch definition whose `redirect` is `manual`, which a transport feature
sets under a hosts policy, is answered by the redirect response itself in
every target.

#### A file transfer and other origins

A request that moves a binary slot's bytes is a file transfer, and a redirect
that answers it follows a stricter rule. An upload never follows a redirect to
another origin, whatever its status: the call fails with
`binary_redirect_refused` and the other origin receives nothing. On its own
origin an upload follows a redirect that keeps its body only when the body can
be sent again: bytes are sent as they are, and a stream only from a fresh copy
the body plan supplies. A stream is never buffered to make it re-sendable. A
download may follow a redirect to another origin over `https`, without any
credential, as any request does. No hop of a file transfer goes from `https`
to `http`, and a hop to another origin over `http` is followed only between
two loopback hosts, such as `127.0.0.1` and `localhost`, which is what a local
test server needs.

The `hosts` option of the `binary` feature, a list of host names, narrows
this: when it names any, a download follows a redirect to another origin
only on those hosts, and an upload may follow one to them. A host is matched
by its name, or by its name and port.

An answer can also hand out a link to the file, where
[`bn.link`](./model.md#files-what-a-project-declares-and-reads) in the model
says so. With the `indirect` plugin, a read and a write may both go to such a
link on another origin over `https`: no redirect leads there, but the API's
own answer. A `hosts` that names any narrows these links as well. The request
carries what the link states and nothing of the client's: no header, no
cookie, and no credential. A link at one of the API's own origins, or at an
origin that the model names for the link, is asked as the API is, with the
client's credential. The call fails with `binary_link_refused` where the link
is neither `http` nor `https`, holds a user name or a password, or goes from
`https` to `http`. It fails the same way for another origin over `http`,
unless `hosts` names the host or both hosts are loopback ones.
[Files behind a link](#files-behind-a-link) describes such a transfer.

A `Location` on another origin, such as a signed storage link, is a secret
from the moment the SDK reads it: the URL, its query, and each secret value
in that query are masked in every error, explain record, and log of the call.
[Secret redaction](../explanation/secret-redaction.md) says which values
those are, and how long each stays masked. A request that is not a file
transfer keeps the earlier rule unchanged.

The rule holds whatever fetch sends the transfer. With a supplied
`system.fetch` the SDK asks it not to follow redirects, `redirect:
'manual'`, and decides each hop by the same rule; an answer that shows the
fetch followed a redirect itself, by its `redirected` flag or a final URL on
another origin, fails with `binary_redirect_refused`. A request whose body
was built from a binary source, a raw body or a multipart body with a file
part, never loses that body to a redirect: a `301` or `302` that would turn
it into a `GET` fails with `binary_redirect_refused`, and a `303` is
followed as before. A `307` or `308` that answers such a request follows the
upload rule: on its own origin, or to a host `hosts` names, the body is sent
again where it can be, and otherwise the call fails with
`binary_redirect_refused`. A redirect it does not follow, for want of a
usable `Location` or past the redirect limit, fails the same way, and is
never the call's answer.

The token exchange of the [`secrets`](#secrets) feature makes its own
request and follows no redirect: a redirect that answers it is a failed
exchange, unless `exchange.redirect` allows one on its own origin.

### Cancelling a request

Every bundled target lets a caller cancel a call, each in its own idiom.
The control of an entity operation takes a `signal`, which goes to the
transport as `fetchdef.signal`, and a request whose signal has already
cancelled is never sent. What the signal is depends on the target:

| Target | The signal | What it cancels |
| --- | --- | --- |
| `ts`, `js` | an `AbortSignal` | the request in flight, and every wait |
| `go` | a `context.Context` | the request in flight (`http.NewRequestWithContext`), and every wait |
| `csharp` | a `CancellationToken` | the request in flight, and every wait |
| `java`, `kotlin`, `scala` | a `Future`, cancelled once it is done | the request in flight, and every wait |
| `swift` | a function answering `true` once cancelled; a `Task` bridges its own cancel to it with `withTaskCancellationHandler` | the request in flight, and every wait |
| `py` | a `threading.Event`, or any object with `is_set()` | every wait, and a file transfer |
| `rb`, `php`, `perl`, `lua`, `elixir`, `clojure` | a function of no arguments answering `true` once cancelled | every wait, and a file transfer |
| `rust`, `c`, `cpp`, `zig`, `ocaml` | a function value answering `true` once cancelled, such as one over a flag another thread sets (`cancel_signal` in `c` and `zig`, `cancelSignal` in `cpp`) | every wait, and in `rust` and `c` a file transfer |

In `ts` and `js` the signal is `ctrl.signal` on an entity operation,
`fetchargs.ctrl.signal` on `direct()`, and `callopts.signal` on
`stream()`.

The default transports of `py`, `rb`, `php`, `perl`, `lua`, `rust`, `c`,
`elixir`, and `clojure` are synchronous, so a request already sent runs to
its end; the call then fails as cancelled, even when the response was a
success, and the next wait does not start. In `cpp`, `zig`, and `ocaml` the
transport is the caller's own `system.fetch`, which receives the signal in
`fetchdef.signal` and is the caller's to stop.

A [file transfer](#the-handle) that one of these default transports sends
ends at the signal, without running to its end. In `perl`, `lua`, and `rust`
that is when the next piece of the file moves, so the wait for a server that
has gone silent lasts until a time limit ends it. In `rust`, an upload held in
memory still runs to its end, and its call succeeds.

A cancelled operation fails with an error whose `code` is
`request_aborted`. In `ts` and `js` its `cause` is the signal's reason. Each
call gets an error of its own, so one signal can cancel several calls at
once. In `ts` and `js`, `direct()` returns that error as `err`, with
`ok: false`, and `stream()` ends without one, as it does when the signal
aborts between two items.

The transport wrappers that wait stop when the signal cancels. `retry`
makes no further attempt and ends its backoff, `ratelimit` ends the wait
for a token, and the simulated latency of `netsim` and of the `test`
feature's `net` block ends with it. `timeout` cancels its own request with
the signal where the target cancels a request in flight. A wait given an
injected `sleep(ms)` reads the signal before and after that sleep, since
only the injected function can end itself early.

A client supplied as `system.fetch` receives the signal in
`fetchdef.signal`, and is expected to stop when it cancels. In `ts` and
`js` it rejects with `signal.reason`, as `fetch` does.

---

## Operation keys

[`rbac`](#rbac), [`metrics`](#metrics), [`audit`](#audit) and
[`cost`](#cost), and the SDK's `allow.op` option, name an operation by a key.
A call that selects a custom action with `$action` in its request argument
has a more specific key than the operation it runs on, so a policy or a
count can tell the two apart. The keys, most specific first:

1. `<entity>.<op>:<action>`, as in `episode.load:audio`, for a call naming
   an action.
2. `<entity>.<op>`, as in `episode.load`.
3. `<op>`, as in `load`.
4. `*`.

The action is read from the request argument the operation takes: the match
for `load`, `list` and `remove`, the data for `create`, `update` and
`patch`. A response never supplies it. It is known before the endpoint is
resolved, so `rbac` still refuses at `PrePoint`.

A lookup takes the first key present, so a project that names no action
gets the lookups it had before: an action call falls back to the rule or
rate of its operation. Accounting files a call under its most specific key.
A call with no action keeps the `<entity>.<op>` name it always had; a call
naming an action is counted under `<entity>.<op>:<action>` and no longer
adds to `<entity>.<op>`, and `total` counts both. A consumer that wants the
old combined figure for an operation adds the `<entity>.<op>` bucket to
every bucket whose name starts `<entity>.<op>:`. A bucket's name and the
`rbac` record carry the action as cleaned, as a field named `action`: an
action holding a secret the SDK masks, or any action when `clean.keys`
names `action`, is filed and recorded under the mask, while rules and rates
still match the action as given.

An `allow.op` entry may take any of these forms. A call is admitted when
any of its keys is in the list, so `load` and `episode.load` admit every
action on that operation, and `episode.load:audio` admits that action and
nothing else.

A file [behind a link](#files-behind-a-link) is filed under its slot's own
key, as `episode.load:audio` for a read, whichever operation hands out the
link. So `metrics`, `audit`, and `cost` count the transfer where they count
one that the API makes itself. `rbac` and `allow.op` hold the call to both
operations, the slot's own and the one that hands out the link, and refuse it
where either is refused.

## Inspecting what a feature did

Every feature records its own activity on the client under `_<name>`. This
is deliberate and it is what the generated cross-feature test suite asserts
against, so it is stable enough to build on, and prefixed so it stays out
of the way of your API's own surface.

| Feature | Property | Shape |
| --- | --- | --- |
| `retry` | `client._retry` | `{ attempts, retries: [{ attempt, status, error, wait }] }` |
| `timeout` | `client._timeout` | `{ count, ms }` |
| `ratelimit` | `client._ratelimit` | `{ throttled, waitMs }` |
| `cache` | `client._cache` | `{ hit, miss, bypass }` |
| `proxy` | `client._proxy` | `{ routed, url }` |
| `netsim` | `client._netsim` | `{ calls, applied: [...] }` |
| `idempotency` | `client._idempotency` | `{ issued, last }` |
| `paging` | `client._paging` | `{ last: <paging> }`, and `result.paging` per call |
| `streaming` | `client._streaming` | `{ opened }` |
| `rbac` | `client._rbac` | `{ allowed, denied, last }` |
| `telemetry` | `client._telemetry` | `{ spans: [...], active }` |
| `metrics` | `client._metrics` | `{ total, ops: { '<entity>.<op>[:<action>]': {...} } }` |
| `audit` | `client._audit` | `{ records: [...] }` |
| `debug` | `client._debug` | `{ entries: [...] }` |
| `clienttrack` | `client._clienttrack` | `{ session, requests, clientName, lastRequestId }` |
| `cost` | `client._cost` | `{ currency, total, ops, actors, budget, last }` |
| `hmac` | `client._hmac` | `{ signed, refused }` |

`audit`, `debug` and `metrics` also take a callback, `sink`, and
`telemetry` takes `exporter`, so records can be forwarded as they happen
instead of polled.

Each list in the table is bounded by its feature's `max` option: 1000
records for `retry`, `telemetry`, `netsim` and `audit`, and 100 entries for
`debug`. Past that the oldest record goes first, and a `max` of zero or
below keeps none. The counts beside the lists, `attempts` and `calls`, count
every record, kept or not, and `sink` and `exporter` are given every one.

A record belongs to the client rather than to one call, so every request the
client makes updates the same record. Where requests run at once, each one
is still counted once, and a field that holds a last value (`last`,
`lastRequestId`, `ms`) holds the value of the request that updated the
record most recently, which need not be the request that started last. Read
a record once the requests it describes have returned.

### Deterministic tests

Every feature that measures time or invents an identifier takes an
injectable version of it, so an offline test asserts on exact numbers
rather than sleeping. The conventional names:

| Option | Replaces | Used by |
| --- | --- | --- |
| `now()` | the clock | `cache`, `metrics`, `audit`, `debug`, `telemetry`, `ratelimit`, `timeout` |
| `sleep(ms)` | the wait | `retry`, `ratelimit`, `netsim`, `streaming` |
| `idgen(kind)` / `keygen()` | id generation | `clienttrack`, `telemetry`, `idempotency` |
| `timer.set` / `timer.clear` | timer scheduling | `timeout` |

The `hmac` signer reads its clock and nonce from client options instead,
as plain data: `system.now` in seconds since the epoch and `system.nonce`
as a string, read in test mode only. See [`hmac`](#hmac).

Combined with `netsim` for the failure side, a resilience test needs no
network and no wall clock:

```ts
const sleeps: number[] = []
const client = new MyapiSDK({
  feature: [
    { name: 'test', active: true, entity: seed },
    { name: 'netsim', active: true, fail: { times: 2, status: 503 } },
    { name: 'retry', active: true, count: 3, delay: { min: 10 }, jitter: false,
      sleep: (ms: number) => { sleeps.push(ms) } },
  ],
})

await client.Product().load({ id: 'p1' })
// client._retry.attempts === 2, sleeps === [10, 20]
```

---

# The features

## `retry`

> Automatic retry of transient failures with exponential backoff

Wraps the transport so one operation call may make several HTTP attempts.
A failure counts as retryable when the transport throws or returns an
`Error`, returns nothing at all, or responds with a status in `statuses`.
Anything else, including a `404` or a `422`, is returned to the caller
immediately: retrying a request the server understood and rejected only
wastes time.

An error with which the SDK itself refuses the request is final too, because
the next attempt would meet the same refusal. The call fails with it at once,
and `client._retry` records nothing. `retry` knows such an error by its code:

| Code | Why the SDK refuses |
| --- | --- |
| `fetch_getonly_block`, `fetch_mode_block`, `fetch_test_block` | The run the client is part of allows no such request. |
| `fetch_tls` | The `tls` options cannot be honoured. |
| `fetch_invalid`, `fetch_no_client`, `fetch_no_transport` | The client has nothing that can send the request. |
| `binary_link_refused` | The file may not go by the link it was given. |
| `binary_redirect_refused` | The file may not go where the server redirects it. |
| `binary_source_refused`, `binary_source_spent` | The file cannot be read, or not a second time. |
| `hmac_secret`, `hmac_credential`, `hmac_body`, `hmac_digest` | The request cannot be signed. |
| `request_aborted` | The caller cancelled the call. |
| `request_body_encode` | The SDK's own transport cannot write a body of this type. |

An error with any other code, or with none, is retried. So is one that a
transport or a feature of your own raises, unless it carries a code of this
table.

The SDK refuses some calls before it asks the transport for anything, so `retry` has
nothing to repeat there. A call fails this way with the code `request_param_encode`
when a path, a query, a header, or a cookie would hold a value that has no text, such
as a function.

Backoff is `delay.min * factor ^ attempt`, plus a random jitter of up to
`delay.min`, capped at `delay.max`. A `Retry-After` header on the response
overrides the computed delay (still capped at `delay.max`), so a server that
states its own recovery time is believed rather than guessed at. The header
is read as RFC 9110 defines it: a whole number of seconds (`1*DIGIT`), or an
HTTP date in the IMF-fixdate form (`Sun, 06 Nov 1994 08:49:37 GMT`), which
waits until that time, or not at all when it has passed. Any other value,
such as `""`, `-5`, `0x10`, `1e3`, `1.5` or `nan`, is ignored and the computed
backoff applies.

**Seam:** transport wrapper. No pipeline hooks.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `count` | `2` | Maximum retries *after* the first attempt. |
| `delay.min` | `50` | Base delay in ms, and the jitter ceiling. |
| `delay.max` | `2000` | Upper bound on any single wait, in ms. |
| `factor` | `2` | Backoff multiplier. |
| `statuses` | `[408, 425, 429, 500, 502, 503, 504]` | Response statuses treated as transient. An empty list retries no status; only an absent or null value takes the default. |
| `jitter` | on | Set `false` for exact, testable delays. |
| `max` | `1000` | Records kept in `client._retry.retries`, oldest dropped first. It is no limit on retries, which is `count`. |
| `sleep(ms)` | `setTimeout` | Injectable wait. |

```ts
feature: { retry: { active: true, count: 4, delay: { min: 100, max: 5000 } } }
```

**Notes.** When the budget is exhausted, a *thrown* error is rethrown and a
failed *response* is returned, which preserves whatever the pipeline would
have done without retry. Pair `retry` with [`idempotency`](#idempotency)
before retrying writes. A request whose signal has cancelled is not
retried, and a cancel ends the backoff at once, in every target: see
[Cancelling a request](#cancelling-a-request).

A request whose body is a stream is sent again only from a fresh copy its body
plan supplies, and only on a method that may be repeated: `GET`, `HEAD`,
`OPTIONS`, `PUT`, `DELETE` or `TRACE`, or any method whose request carries the
idempotency key. Without a fresh copy the first failure is final, and the call
fails with `binary_source_spent`, its cause the failure itself. Where that
failure is an answer, its status and headers stay readable and its body is let
go unread. Nothing buffers a stream to make it re-sendable. `retry` owns an
attempt that failed before the response body; a download that fails inside its
body is not requested again. A file sent to [a link](#files-behind-a-link) by
a `POST` or a `PATCH` is not sent again either, since it could then be there
twice. Nor is an append to an
[upload session at a link](#an-upload-session-at-a-link), which goes on from
the offset that the session states.

## `timeout`

> Per-request timeout with transport abort

Races each transport attempt against a deadline. If the deadline wins the
call resolves to a `timeout` error instead of hanging. The deadline runs
from the request's start in every target: a response, or a transport
failure, after it is a `timeout` error however late the caller observes it. An
`AbortController` signal is attached to the request, so a live `fetch` is
genuinely cancelled rather than left running. In the targets that cancel
a request in flight (`ts`, `js`, `go`, `csharp`, `java`, `kotlin`, `scala`
and `swift`) the deadline also follows the caller's own signal, so either
one ends the request: see [Cancelling a request](#cancelling-a-request).

The deadline runs until the body has been read. Where a server stops in the
middle of a body, or sends it too slowly, the call fails with the same `timeout`
error. That holds for an operation, for `direct()` and `graphql()`, and for a
body of JSON, of a declared text, and of an
[event stream](./model.md#event-streams). How a late body ends depends on the
target:

| Target | A body that is late |
| --- | --- |
| `ts`, `js`, `go`, `java`, `kotlin`, `scala`, `csharp`, `swift` | The call fails at the deadline, whether the SDK's own transport sent the request or a `system.fetch` did. |
| `py`, `rb`, `php`, `perl`, `lua`, `c`, `rust`, `elixir`, `clojure` | The call fails at the deadline where the SDK's own transport sent the request. |
| `cpp`, `zig`, `ocaml` | The SDK has no transport of its own, and the deadline covers what `system.fetch` does before it returns. |

Outside the first row, a body that the answer of a `system.fetch` reads later,
in its `json` function for example, is under no deadline. Only `py` measures
that read, and fails the call once the body has been read.

The `stream()` of an entity reads the whole answer before it gives the first
item. So the deadline covers that read, and not the time the caller spends on
the items.

An attempt that is still running after its deadline has its answer dropped. In
`go`, `java`, `kotlin`, `scala`, `csharp`, `swift`, `cpp` and `clojure`, where
each attempt runs on a thread of its own, it works on a copy of the call: what
it writes there, such as the `netsim` entry of `explain`, reaches the call only
where its answer arrived in time.

The deadline does not stop a refresh of the [`secrets`](#secrets) feature. A
call whose deadline passes during one fails with the same `timeout` error, and
the refresh goes on: its endpoint may have taken the refresh token already, and
gives the next one only in its answer. The calls after it use what the refresh
brings. In `c`, `lua`, `ocaml`, `perl`, `php`, `py`, `rust` and `zig`, where the
refresh runs on the thread of the call, the call fails once the refresh has
ended, and in the other targets at the deadline. In `ts`, `js` and `py`, the
deadline starts once the feature has its token, so it covers the refresh that
follows a refusal, and not the first one or a renewal: the call waits for those.

**Seam:** transport wrapper. No pipeline hooks.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `ms` | `30000` | Deadline in ms. `0` or less disables the race. |
| `timer.set` / `timer.clear` | `setTimeout` / `clearTimeout` | Injectable scheduling, where the target races a timer. |
| `now()` | the clock | Injectable clock, where the target measures the deadline and the arrival itself. |

```ts
feature: { timeout: { active: true, ms: 10000 } }
```

**Notes.** Whether the deadline covers one attempt or a whole retry
sequence is a question of [ordering](#ordering-and-why-it-matters). With
the default map ordering `timeout` sits outside `retry` and bounds the
lot; put it first in the array form for a per-attempt deadline. An attempt
whose body is late then fails as any other, and `retry` sends the request again.

In `py`, the fetch definition that a `system.fetch` receives carries the limit
in two keys: `timeout`, the seconds the whole request has, and `deadline`, the
reading of `time.monotonic()` at which they end. The `requests` transport that
the SDK ships holds every read to it.

In `lua` the two keys are `timeout`, the milliseconds the whole request has, and
`deadline`, the reading of `socket.gettime()` at which they end. The SDK's own
transport holds every wait to it but the lookup of the host name, which
LuaSocket does not limit. Without LuaSocket the feature has only `os.time()`,
which counts whole seconds, and an answer up to a second late counts as in time.

In `php` they are `timeout`, the milliseconds the whole request has, and
`deadline`, the reading of `microtime(true)` at which they end.

In `perl` an alarm ends the request. Windows has none, so there the fetch
definition carries `timeout`, the milliseconds the whole request has, and
`deadline`, the reading of `Time::HiRes::time()` at which they end. The SDK's
own transport holds every wait to it but the lookup of the host name.

A Perl process has one alarm, and the feature leaves an application its own. An
alarm that the application has set rings at its time, during a call or after it,
and what its handler throws ends the request as it would without the feature. A
file transfer, which has the limits below, leaves it alone in the same way.

**A file transfer has no deadline.** A request that moves a binary slot's
bytes is bounded instead by two limits, whether `timeout` is active or not:
`connect`, from the start of the request to the first byte moved either way,
which is the request body starting to send or the response headers arriving;
and `idle`, the longest time between two bytes moved. While a download is
read, `idle` runs only when a read waits on the network: a reader that has not
asked for more, such as a slow `pipe()` sink or a `stream()` not yet read, is
not an idle network, and a server that has sent everything is never timed out
for it. Each limit fails the call with the `timeout` code, and the error's
`timeout` field names which one, `{ kind: 'connect' | 'idle', ms }`; in
`ocaml` its message does. The limits are options of the `binary` feature,
`connect` and `idle`, 10 and 30 seconds by default, `0` to switch one off. A
transfer that keeps moving runs as long as it needs.

Through the SDK's own transport, an upload held in memory goes out in pieces,
each of which counts as bytes moved. Nothing shows how far it has got where a
`system.fetch` sends it, or the platform's `fetch` of `ts` and `js`, as in a
browser. Its answer then has the `connect` limit and, for each 64 KB of the
upload, one `idle` limit, which is the one that the error names. Where `idle`
is `0`, it has no limit.

In `java`, `kotlin`, `scala`, `csharp`, `clojure`, `elixir`, `c`, `cpp`,
`zig`, and `ocaml`, an upload held in memory has `connect` for the whole of
it, as it has in `swift` with a `system.fetch`. Raise that limit for a large
one, or send it with `binary.path` or `binary.stream`.

The limits hold the SDK's own transport in every target that has one. Whether
they hold a `system.fetch` that the caller supplies depends on the target.
That goes for the wait for its answer and for each chunk of a body that it
streams:

| Target | A file transfer whose `system.fetch` is late |
| --- | --- |
| `ts`, `js`, `go`, `py`, `rb`, `perl`, `java`, `kotlin`, `scala`, `csharp`, `swift`, `clojure`, `elixir` | The call fails at the limit. |
| `c`, `cpp`, `zig`, `ocaml` | The call fails once the function has returned, since nothing can interrupt it. |
| `php`, `lua`, `rust` | Neither limit applies: the function has to end a late request itself. |

In `perl` on Windows, which has no alarm, the fetch definition carries both
limits as `limits`, and a function that does not read them is held to neither.

In `ts` and `js` under Node.js, a file transfer through the SDK's own
transport is sent by `node:http` or `node:https` rather than the platform's
`fetch`. A server that closes a body early, while the reader is behind,
could otherwise end the process from inside `fetch`; here it fails the call
with `binary_truncated`, and a `save()` with the `resume` plugin asks again
from where it stopped. A `system.fetch` the caller supplies, a request
through a proxy, and every request that is not a file transfer are sent as
before. A `Blob` sent as a file is streamed, never read whole first.

## `ratelimit`

> Client-side rate limiting via a token bucket

Each request consumes a token. The bucket refills at `rate` tokens per
second up to `burst` capacity; when it is empty the request waits for a
token rather than being rejected. This keeps a client under a published
quota by construction instead of discovering the quota through 429 responses.
A request takes its token before it waits, so requests that overlap on one
client are paced exactly as requests made one after another are: the second
of two simultaneous requests waits one token's time, the third two.

**Seam:** transport wrapper. No pipeline hooks.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `rate` | `5` | Tokens per second. |
| `burst` | `rate` | Bucket capacity, so the size of an allowed spike. |
| `now()` / `sleep(ms)` | wall clock | Injectable clock and wait. |

```ts
feature: { ratelimit: { active: true, rate: 10, burst: 20 } }
```

**Notes.** This is a per-client-instance budget, not a distributed one.
Two processes each get their own bucket. A cancelled call ends its wait
for a token and fails as `request_aborted`: see
[Cancelling a request](#cancelling-a-request).

## `cache`

> Per-client response caching for safe read requests

Serves a cached snapshot instead of hitting the network when the same
request was answered within `ttl` milliseconds. Only successful (2xx)
responses to cacheable methods are stored. A body that is not JSON is never
stored: it passes through, so the operation raises the same
`response_content_type` or `response_json_invalid` error it raises without
the cache, or gives the text of an event stream.

An operation whose answer hands out a link to a file, as
[`bn.link`](./model.md#files-what-a-project-declares-and-reads) in the model
says, goes to the API each time and counts as a `bypass`. Such a link is good
for a while, and perhaps for one use, so a stored one would answer the call
that asks for a new one. In a target that
[moves files by a link](#files-behind-a-link), the same goes for a `202` whose
`Retry-After` header says when to ask again: it is not stored, and counts as a
`bypass`.

The store is bounded twice, by its number of entries (`max`) and by the
text of the bodies it holds (`size.max`). An answer that would pass either
bound evicts the oldest entries until it fits. With a `max` of zero or
below nothing is stored, and each answer counts as a `bypass`.

Response bodies are one-shot streams, so a hit cannot simply replay the
original object. An entry keeps the text of the body, and each answer served
from it is parsed from that text afresh. So a hit gives what the miss gave,
and changing the value one call returned changes no other call's. In `zig`,
where an SDK never frees the values of a call, each hit adds a parsed body to
the memory the program holds.

A transport can also hand over values that its text does not give: the mock
of the [`test`](#test) feature, a `system.fetch` whose answer has only a
`json` reader, or a wrapper of your own that changes what `json` gives. The
entry then keeps a copy of the values, and each answer gets a copy of that
one, with every number and string as the transport gave it. Only maps and
lists are copied: any other object, such as an instance of a class, is
handed on as it is. In `ts` and `js`, an answer that has a `text` reader is
always kept as its text.

**Seam:** transport wrapper. No pipeline hooks.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `ttl` | `5000` | Freshness window in ms; a response's `max-age` can shorten it. |
| `max` | `256` | Maximum entries in this client's store before eviction. |
| `size.max` | `33554432` | Maximum length of the stored bodies together, before eviction. A body longer than that by itself is not stored. |
| `methods` | `['GET']` | Methods eligible for caching. An empty list caches nothing. |
| `now()` | `Date.now` | Injectable clock. |

```ts
feature: { cache: { active: true, ttl: 30000, max: 1000 } }
```

`size.max` counts a body by the length the language gives its text: UTF-16
code units in `ts`, `js`, `java`, `kotlin`, `scala`, `clojure` and `csharp`,
characters in `py`, and bytes in every other target. The three are equal for
text in ASCII. A copy of values counts as the length of its JSON text, so it
takes more memory than it counts. The headers an entry keeps are not
counted.

### The store and the key

The store belongs to one client instance. Two clients never share an
entry, and nothing is written outside the process.

An entry's key is the method, the full URL, and a digest of the request
headers. The digest covers every header, sorted by lowercased name, with
its value. It is a keyed hash under a secret drawn at random when the
client is built, so no header value appears in the key in plain form, and
two clients digest the same headers differently. Two requests that differ
only in a header, such as a tenant or a credential, never share an entry.

A header that a feature writes anew for each call is left out, since no two
calls would share an entry with it in the key: the request id of
[`clienttrack`](#clienttrack) and the three headers of
[`telemetry`](#telemetry), under the names your options give them. An answer
from the cache sends no request, so the ids of that call never reach the
server. The key that [`idempotency`](#idempotency) writes stays in the digest:
where `methods` names a write, two writes are two requests.

The keyed hash is HMAC-SHA256 wherever the standard library has it: `ts`,
`js`, `go`, `py`, `rb`, `php`, `perl`, `java`, `kotlin`, `scala`,
`csharp`, `clojure`, `elixir` and `zig`. Where it does not, the target
uses a keyed hash it does have:

| Target | Keyed hash |
| --- | --- |
| `rust` | The standard library's SipHash, under the random keys of a per-client `RandomState`. |
| `swift` | The standard library's `Hasher`, with its per-process random seed and a random per-client salt. |
| `ocaml` | HMAC-MD5, built over the standard library's `Digest`. |
| `c`, `cpp`, `lua` | SipHash-2-4, shipped in the feature, under a random per-client key. |

### Writes invalidate

A request whose method is neither GET nor HEAD, and is not listed in
`methods`, is a write. It passes through to the transport, and afterwards,
whether or not it succeeded, the cache drops two kinds of entry, matched
on the URL path with any query string ignored:

- every entry whose path is the path the write was sent to, or lies under it;
- every entry whose path is exactly that path's parent, the
  collection listing the write has made stale.

Nothing else is dropped, and in particular nothing else under the parent.
A `PUT /planet/p1` drops `/planet/p1`, `/planet/p1/moon` and every
`/planet` listing, but keeps `/planet/p2` and anything under `/moon`. A
`POST /planet` drops every `/planet` listing, everything under `/planet`
and the exact root listing, and keeps the other collections.

### `Cache-Control`

The response's `Cache-Control` header is read before anything is stored:

- `no-store`, `private` and `no-cache` prevent storing. The response is
  counted as a `bypass`.
- `max-age=N` caps the entry's lifetime at N seconds when that is shorter
  than `ttl`. It never extends `ttl`.

`Expires`, `ETag` and conditional revalidation are out of scope: the cache
does not read `Expires` and does not send `If-None-Match`. A `no-cache`
response may be stored only if it is checked with the server again before
reuse, and since that check is out of scope, the cache does not store it.

**Notes.** `client._cache` counts `hit`, `miss` and `bypass` (a request
that was cacheable by method but whose response was not stored).

One hazard remains. A client shared between tenants, where the tenant is
chosen per call by something that is not a request header, such as a path
segment the server ignores or an option never sent to the server, gets one
entry for every tenant. The key cannot tell those calls apart. Give each
tenant its own client, or send the tenant as a header.

**Migration.** Before this release the key was the method and URL alone,
no response header was read, and a write left the store untouched. A
repeat of a GET with different headers now goes to the network, a write
drops its own entries and its parent listing, and a response marked `no-store` or with
a short `max-age` is cached for less time or not at all. A consumer that
relied on a shared entry across credentials gets one entry per credential.

## `proxy`

> Outbound HTTP(S) proxy routing

Attaches proxy routing to each request. The proxy comes from `url`, or
from the standard environment variables when `env` is set. Hosts
matching `bypass` bypass it, including subdomain matches and `*` for
everything.

Constructing a concrete agent is dependency-specific, so the feature does
not pick one for you. Supply an `agent` factory (wrapping undici's
`ProxyAgent`, say) and its result is attached as both `dispatcher` and
`agent`; without one, the request is annotated with `fetchdef.proxy` for
the transport to honour.

**Seam:** transport wrapper. No pipeline hooks.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `url` | `''` | Proxy URL, e.g. `http://proxy.internal:8080`. Where it is empty, the environment names the proxy with `env` on, and there is none with it off. |
| `env` | `false` | Read `HTTPS_PROXY` / `HTTP_PROXY` / `NO_PROXY` (either case). |
| `bypass` | `[]` | List of the hosts reached without the proxy. Where it is empty, `NO_PROXY` names them with `env` on. |
| `agent(proxyUrl, url)` | none | Factory returning a transport-specific agent or dispatcher. |

```ts
import { ProxyAgent } from 'undici'

feature: {
  proxy: {
    active: true,
    env: true,
    agent: (proxyUrl: string) => new ProxyAgent(proxyUrl),
  },
}
```

## `netsim`

> Network behaviour simulation for offline testing

Injects realistic network conditions over whatever transport is beneath
it, live or mocked, so a test suite can exercise slowness, transient
failure, rate limiting, and total outage without a network.

Every mode is **counter-driven per client instance**, so simulations are
reproducible without mocking timers. `fail.rate` adds probabilistic
failures through a seeded generator when you want coverage-style testing
instead of a scripted sequence.

Conditions are evaluated in priority order: `offline`, then `error.times`,
then `ratelimit.times`, then the failure modes, then latency plus a real
call.

**Seam:** transport wrapper. No pipeline hooks.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `latency.min`, `latency.max` | `0` | Latency in ms, sampled uniformly between the two; the same for both is a fixed latency. |
| `fail.times` | `0` | First N calls return `fail.status`. |
| `fail.status` | `503` | The status those failures carry. |
| `fail.every` | `0` | Every Nth call fails. `0` never. |
| `fail.rate` | `0` | Probability 0..1 of a random failure. |
| `seed` | `1` | Seed for `fail.rate` and latency sampling. |
| `error.times` | `0` | First N calls fail at the connection level (`netsim_conn`). |
| `ratelimit.times` | `0` | First N calls return HTTP 429 with `Retry-After`. |
| `ratelimit.after` | `0` | Seconds advertised in that header. |
| `offline` | `false` | Hard outage: every call fails (`netsim_offline`). |
| `max` | `1000` | Records kept in `client._netsim.applied`, oldest dropped first. |
| `sleep(ms)` | `setTimeout` | Injectable wait. |
| `body` | none | Faults inside a body: `{ cut: { after, times }, stall: { after, ms, times }, corrupt: { at, times } }`. |

**Faults inside a body.** `body` breaks an answer after its headers, which
is where a download fails in practice. `cut` ends the body with a
`netsim_cut` error after `after` bytes; `stall` waits `ms` after `after`
bytes, through `sleep` when it is given; `corrupt` flips the byte at offset
`at`. Each applies to the next `times` answers to a file transfer, one by
default, that have a `2xx` status and a body; any other answer, such as a
JSON call's, passes untouched and leaves the count as it was. A value that
is not a whole number of zero or more takes its default, and each fault
composes with `retry`, `timeout` and a resumed `save()` like the other
faults. The `test` feature's `net` block
takes the same `body`, so a resume can be tested offline.

```ts
feature: {
  netsim: { active: true, latency: { min: 20, max: 80 }, fail: { times: 2 } },
}
```

**Notes.** `netsim` is how you test [`retry`](#retry),
[`timeout`](#timeout) and [`ratelimit`](#ratelimit) against simulated faults, so it wants
to sit *inside* them in the chain, which the default ordering already
does. The [`test`](#test) feature also accepts a smaller `net` block
directly for the common cases. See
[Simulate network conditions](../how-to/simulate-network.md). A cancelled call ends its simulated
latency and fails as `request_aborted`: see
[Cancelling a request](#cancelling-a-request).

## `test`

> In-memory mock transport for testing without a live server

Replaces the transport with a mock API served from seed data, so a
generated SDK's test suite runs with no server, no fixtures on disk, and
no network. Every SDK target carries it: `target add` installs it,
`feature remove test` is refused, and `generate` refuses a model without
it. `load`, `list`, `create`, `update`, `patch` and `remove` are all
served from the seed map, including writes: a `create` is readable by a following
`load` in the same test.

The mock is **model-aware**, which is the part that makes it worth using.
It rebuilds whatever envelope the operation's response transform unwraps,
so an API that answers `{ item: {...} }` is simulated as such rather than
as a bare entity. A list whose response transform is
`` ["`$EACH`", "body", { "`$MERGE`": "`.customer`" }] `` reads each record
out of an item of its own, so the mock answers it with each record wrapped
as `{ customer: {...} }`. It also seeds each record under the entity's real
identifier as the API names it, not a hardcoded `id`, so an API keyed on
`record_id` behaves like itself. Where the entity's own endpoint names its
parameter otherwise, as `/nova/{nova_id}` does, a record that is seeded or
created without `nova_id` holds its key there as well.

A `load`, `list` or `remove` answers only the seeded records that match the
call on `id` and on each parameter the operation's route requires, in its
path or its query. A seed for a list that requires `q` must carry the `q`
the call sends; a parameter the route does not require is not compared, and
neither is one that carries the client's own credential. An
`update` or `patch` finds its record by the same rule, read from the request
data: `id` or its alias, and each parameter its route requires, so an update
under another parent answers 404 rather than moving the record. Where the
entity declares a composite id (`id.parts`), a call whose data has no `id`
also matches each part the entity's stored match holds, and a part that
`id.from` locates in a nested field matches a record that keeps it there as
well as one that keeps it flat. An id is compared as text, so
`load({ id: 8 })` and `load({ id: '8' })` both find the record seeded under
`8`, and one that a `create` made with the number `8`, which its answer keeps
as a number. Every target applies the same rule.

An `update` or `patch` changes the fields that its data gives. A map in the data
is merged with the stored one, name by name. A list takes the place of the
stored one, so `{ tags: ['x'] }` leaves one tag, and `{ tags: [] }` none. The
same holds for a `create` whose action names a stored record.

Where an operation has several endpoints, as `GET /books` and
`GET /authors/{author_id}/books`, the mock also compares what the endpoint that
the call takes requires. It does so for a path parameter that the entity holds
rather than the call, as after `book.match({ author_id: 'a2' })`. Most seeds
name no parent, so this comparison leaves out only a record that holds another
`author_id`: one that holds none is still found.

The mock does not run a custom action. It takes a call that names an `$action`
as one on the record that its `id` names, and compares it with the entity's own
endpoint alone. A `load` or a `list` answers the record, an `update` or a
`patch` writes what the call passes into it, and so does a `create` whose `id`
names a stored record. A `remove` leaves the record, since the action removes
something else. The record never holds the `$action`.

While `test` is active, the live transport refuses to send anything
(`fetch_test_block`), so a mis-seeded test fails loudly instead of silently
calling production.

**Seam:** base transport. Also dispatches the lifecycle and pipeline hooks.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `entity` | `{}` | Seed data: `{ <entity>: { <id>: { ...fields } } }`. |
| `net` | none | Inline network simulation: `{ latency: { min, max }, fail: { times, status }, error: { times }, offline, sleep, body }`, each as in [`netsim`](#netsim). |
| `binary` | none | Seed bytes for binary slots: `{ <entity>: { <id>: { <slot>: content } } }`. |

Every generated SDK also exposes a static `test()` shortcut that switches
the feature on for you, so a test does not have to spell out the options
block:

```ts
const client = MyapiSDK.test({
  entity: {
    product: { p1: { name: 'Panel', price: 220 } },
  },
})

const p = await client.Product().load({ id: 'p1' })   // { name: 'Panel', ... }
```

The long form is the same thing, and is what you want when combining
`test` with other features:

```ts
const client = new MyapiSDK({
  feature: {
    test: { active: true, entity: { product: { p1: { name: 'Panel' } } } },
  },
})
```

**Binary slots.** The mock keeps the bytes of each entity's binary slots in
a store of its own, per entity, record and slot, beside the records and
never in one. A raw write to a slot stores the bytes with the media
type the request declares, and so does a binary field of a multipart
`create` or `update`, under the field's name. A read of the slot answers
them with `content-type`, `content-length`, a strong `etag` derived from the
content, `accept-ranges: bytes` and a SHA-256 `repr-digest`, as a stream in
chunks. It honours one `Range` of the form `bytes=a-b`, `bytes=a-` or
`bytes=-n` with a `206` and its `content-range`, answers an unsatisfiable
range with `416`, ignores any other range, and drops a range whose
`If-Range` names another `etag`. `If-None-Match` answers a read with `304`
and refuses a write with `412`; `If-Match` that does not match refuses
either with `412`. A write that sends a SHA-256 or SHA-512 `repr-digest`
that does not match its bytes is answered with `400`. A slot never written,
or of a missing record, answers `404`. A slot whose route has no path
parameter belongs to the entity's one record: the record with the first key
in sorted order where several are seeded, and none where none is, so a read
or a write then answers `404`. A text raw point is unchanged: it
travels as a string under `$body`. A binary raw body that is not a slot's,
on an entity whose own `load` answers a record, is answered as the
operation it is: a `create` makes a record, an `update` or `patch` changes
one, and the bytes are not kept.

A seeded slot's content is a string, sent as its UTF-8, bytes, a list of
byte values, or `{ data, type }`; the entity's unnamed slot is seeded under
`$body`. The feature's `slots()` describes what the store holds,
`{ <entity>: { <id>: { <slot>: { size, type, etag } } } }`, and an explain
record of a slot read or write carries the same description under
`test.slot`. Neither ever holds the bytes.

```ts
const client = MyapiSDK.test({
  entity: { episode: { e01: { title: 'Pilot' } } },
  binary: { episode: { e01: { audio: { data: 'RIFF', type: 'audio/wav' } } } },
})
```

A seed's `digest`, such as `{ data, type, digest }`, is answered as given
rather than computed, so a test can serve a file whose digest does not
match. A record that a `create` adds where nothing was seeded is kept, and a
following `load` in the same test finds it.

**Links to a file.** In a target that
[moves files by a link](#files-behind-a-link), the mock also puts into an
answer each link that the model says its operation hands out, at the place the
model names: a URL at `https://files.test.invalid` that lasts an hour and is
signed for one slot in one direction. An action's answer holds a new one each
time. A record keeps a link that it was seeded with, and gets none for a slot
with nothing to read. A request at such a link is answered from the byte
store, so a file put by a link is read from its slot, and a link that was
altered or has ended is refused with `403`. A client whose [`hosts`](#binary)
names any host names `files.test.invalid` as well, or the call fails with
`binary_link_refused`. What a test puts at a URL of its own, through
`client.binary.link(url)`, is read back from that URL, and `slots()` does not
list it.

A link that opens an upload session is put into an answer where the plugin of
its dialect is active. The mock takes the file at that URL as such a session
does, append by append, and the slot holds it once the last byte has arrived:
until then, a read finds what was there before. For `graph` and `google`, the
answer to the last append is the entity's record. A session that ran out or
was given up, and a URL that the mock did not hand out, answer `404`, so the
call fails with `binary_session_expired`.

**Uploads in parts.** With the plugin `session-parts` active, the mock takes
each part that `send()` gives it and puts the file together. Once the upload
is complete, the file is read from the slot that the model names for it. A
model that names none leaves the file nowhere. Where a `create` opens an
upload, its record holds what the operations that follow take from it, with
parts of 8388608 bytes, or of the model's `max` where that is less.

A completion of another entity answers the record that the upload names, as an
`episode_id` does, or else the first of that entity. Seed one: with none there,
the completion is refused with `400`. Where the operation that gives an upload
up is one of its own entity, it ends the upload, and later calls get `404`.
One of another entity goes unseen. The mock keeps the parts with the client,
so another client can't go on from a token. A program that calls an operation
of an upload by itself, without `send()`, gets the answer of any other call.

**Notes.** `feature add test` runs automatically as part of `target add`,
because every target's generated test suite depends on it. The inline
`net` block covers the common simulation cases; reach for
[`netsim`](#netsim) when you need `fail.every`, `fail.rate`,
`ratelimit.times` or per-call inspection.

## `cost`

> Cost tracking and spend budget for API calls

Prices every call, attributes the spend, and stops spending once a budget
you set is gone.

This is the one bundled feature that uses **both seams**, and it has to.
Money is spent per HTTP **attempt** (a retried call is charged again,
because the upstream API charges it again), but it is owed by an
**operation**. So the transport wrap prices each attempt, and `PreDone`
attributes the running total to the operation's
[key](#operation-keys) and to the caller.

The price of an attempt comes from the first source that answers:

1. **A response header** — `header` names it, `price` converts the reported
   figure to money. Read per attempt, and never from an answer on another
   origin than the [API's](#redirects-are-followed), so a redirect elsewhere
   cannot set the price.
2. **The rate table** — `rates`, looked up by the
   [operation keys](#operation-keys), most specific first, as
   [`rbac`](#rbac) looks up its rules.
3. **The flat `unit`** — a single price for any call.

A **body** figure is different, and is read at `PreDone` from the parsed
result rather than at the transport seam: response bodies are one-shot
streams, and consuming one in the wrapper would leave the pipeline with
nothing. `path` is a dot path into the body (`usage.total_tokens` for an
LLM API, `extensions.cost.actualQueryCost` for Shopify GraphQL), priced by
`price`. Because such a figure describes the whole call, it **replaces**
the per-attempt estimate rather than adding to it.

Every record carries its `source`, and the totals keep `reported` and
`estimated` apart: "the server reported it" and "it was guessed from a price list"
are different claims and should not be silently summed.

A request for a file at [a link](#files-behind-a-link) on another origin is no
attempt, since the API does not bill it. Nor is any to an
[upload session](#an-upload-session-at-a-link) there. The request for the link
is one, and `rates` looks up the operation that it runs.

**Seam:** transport wrapper **and** `PrePoint`, `PreDone`, `PreUnexpected`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `currency` | `'USD'` | Label for the amounts. No conversion is done. |
| `unit` | `0` | Flat cost per attempt, when nothing else applies. |
| `rates` | `{}` | Cost per attempt, keyed by [operation key](#operation-keys). |
| `header` | `''` | Response header carrying a reported usage figure. |
| `path` | `''` | Dot path into the response body carrying a usage figure. |
| `price` | `0` | Price per reported unit. Multiplies a header or body figure. |
| `budget` | `0` | Spend limit, checked against spend SO FAR. `0` means no limit. |
| `overrun` | `'warn'` | `'warn'` records the overrun, `'deny'` refuses the call. |
| `actor` | `'anonymous'` | Default actor for attribution. |
| `sink(record)` | none | Called with each finished record. |

```ts
feature: {
  cost: {
    active: true,
    rates: { 'report.generate': 0.05, '*': 0.001 },
    budget: 25,
    overrun: 'deny',
  },
}
```

Per-call attribution uses the same control key as [`audit`](#audit):

```ts
await client.Report().generate({ id: 'r1' }, { actor: 'user:42' })

client._cost.total          // { calls, attempts, amount, reported, estimated }
client._cost.ops['report.generate']
client._cost.actors['user:42']
client._cost.budget         // { limit, spent, remaining, exceeded }
```

An actor is any string, `__proto__` and `constructor` included: each gets an
entry of its own and nothing outside `client._cost` changes. In ts and js the
`ops` and `actors` tables have no prototype, so read them by key, with
`Object.keys`, or with `Object.hasOwn`, not with a `hasOwnProperty` method.

### The budget

`budget` is checked at `PrePoint`, before an endpoint is even resolved, so
a refused call costs nothing and never touches the network. With
`overrun: 'deny'` it raises `cost_budget`; with the default `'warn'` it
sets `budget.exceeded` and lets the call through.

**It is a cutoff, not a hard cap, and the difference matters.** The check
asks *is the budget already spent*, not *would this call exceed it*.
What a call costs is generally not known until after it has been made — a
reported header or body figure arrives with the response, and a retried
call is charged per attempt — so the last admitted call can carry total
spend well past the limit:

```ts
// budget 2, but one call prices at 5
feature: [{ name: 'cost', active: true, unit: 5, budget: 2, overrun: 'deny' }]

await client.Report().generate({ id: 'r1' })   // admitted: nothing spent yet
client._cost.total.amount                      // 5 — the limit is already passed
await client.Report().generate({ id: 'r2' })   // refused: cost_budget
```

So `budget` bounds a run; it does not enforce a maximum. Size it with
that overshoot in mind — one call's worth, or one retried call's worth,
below the number you actually cannot exceed.

That shape is still the useful one for agent traffic, which is bursty,
repetitive and prone to tight retry loops: a cutoff in the client stops a
loop that would otherwise run until the invoice arrives.

**Notes and limits.**

- **Order matters, and the default gets it wrong.** `cost` must sit
  **inside** the cache, or a response served from cache is charged for
  money that was never spent. Alphabetical map ordering puts `cache`
  innermost and `cost` outside it, so use the array form:

  ```ts
  feature: [
    { name: 'cost',  active: true, unit: 0.002 },   // inner: real calls only
    { name: 'cache', active: true, ttl: 30000 },
  ]
  ```

  Being *inside* `retry` is already correct under the default order, which
  is what makes the retry multiplier visible: `total.attempts` against
  `total.calls` is what your retry policy actually costs you.
- **It is an estimate, not an invoice.** What you think you spent; the
  bill is authoritative.
- **The budget is per client instance**, like [`ratelimit`](#ratelimit).
  Two processes get two budgets and neither knows about the other. It
  stops this client, not your account.
- **Spend is known after the fact** unless the API reports a pre-flight
  price, so `deny` enforces against spend-so-far, not against the call you
  are about to make. See [The budget](#the-budget) for what that costs you
  in overshoot.
- **A failed call still costs.** A rejecting transport is charged per
  attempt, and an operation that throws commits its spend through
  `PreUnexpected` rather than being lost. Otherwise a run of
  connection-level failures under `retry` would spend real money and record
  nothing, and no budget could stop it.
- **A call that timed out still costs.** An attempt the [`timeout`](#timeout)
  feature gave up on is charged as its operation ends, at the price in `rates`
  or at `unit`, because no answer has priced it. An answer that arrives later
  changes nothing. An attempt sent after that end, by a `retry` inside the
  deadline, adds its spend to the same operation and counts no second call.
- **`direct()` and `graphql()` are counted too.** Those call the transport
  without dispatching pipeline hooks, so their spend is committed at the
  transport seam and attributed to `_.direct`. They are counted, but they
  cannot be gated before the fact, because there is no `PrePoint` to refuse
  at.
- No currency conversion. `currency` is a label.
- **A failing `sink` is ignored.** A `sink` that throws, or returns an
  error, never changes the outcome of the operation it reports on, as
  with `metrics` and `audit`.

## `idempotency`

> Idempotency keys for safe retries of mutating operations

Adds an `Idempotency-Key` header to unsafe requests so a server can
de-duplicate a write that was retried. The key is generated once, at
`PreRequest`, before the request is built, which means it stays **stable
across transport-level retries of the same call**: that is what the key
is for, and it is why this is a hook rather than a transport wrapper. A key
the caller supplied is never overwritten.

An operation counts as mutating if its HTTP method is in `methods`, or its
operation name is in `ops`.

**Seam:** `PreRequest`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `header` | `'Idempotency-Key'` | Header name. |
| `methods` | `['POST', 'PUT', 'PATCH', 'DELETE']` | Methods treated as mutating. An empty list names none. |
| `ops` | `['create', 'update', 'remove']` | Operation names treated as mutating. An empty list names none. |
| `keygen()` | 24 random hex digits | Injectable key generation. |

```ts
feature: { idempotency: { active: true }, retry: { active: true } }
```

**Notes.** Turn this on whenever `retry` is on and the API supports it.
Retrying a `POST` without an idempotency key is how one order becomes
three.

A server answers a second request under a known key with the first one's
answer, and does nothing else, so a key that goes out twice loses a write
without an error. The default takes each key from the system's random source,
which no program seeds and no process inherits. In `ts` and `js` that is
`crypto.getRandomValues`, with `Math.random` only where the platform has none.
A `keygen` of your own has to return a new key for each call too, in every run
and in every process.

## `paging`

> Pagination signals for list operations

On the way out, stamps page and limit (or a cursor) into the request. On
the way back, reads whatever pagination signal the server actually sent
and normalises it onto `result.paging`, so calling code does not have to
know which convention this API picked.

The cursor, the page number, and the page size go out under the names that the
model records for the endpoint, and as `cursor`, `page`, and `limit` where it
records none. The options `param.cursor`, `param.page`, and `param.limit` each
set a name in place of the model's. A name goes into the request body where the
operation's endpoint declares a body field of that name, as a search sent as a
`POST` can, and into the query otherwise.

Signals understood:

- `Link: <...>; rel="next"`
- `X-Page`, `X-Total-Count`, `X-Next-Page` headers
- `next`, `cursor`, `nextCursor`, `nextPage`, `hasMore` in the body, and
  the underscore spellings `next_cursor`, `next_page`, `has_more`; when a
  body carries both spellings, the first form wins, and beside a
  `nextCursor` or a `next_cursor`, even an empty one, a `cursor` is that of
  the page at hand and is not read
- GraphQL Relay connections, read from the `pageInfo` beside the nodes the
  operation returns: at `data.issues` for a response path of
  `body.data.issues.nodes`, unless the model records a `connpath`
- the places the model records for the list
- a page count, or a page size beside a total, where the answer has no place
  for the next page

An empty or blank text is none of these: no cursor, no link, no page number and
no total. A next cursor or a next page of `0` or `false` is none either, since
some servers end a list with one. In a GraphQL answer, `endCursor` is none where
it is empty or `null`. An object or a list is a cursor only where the endpoint's
body declares the cursor's name, since a query cannot carry one.

The model holds those places as `page` in the `transform` of the list's
endpoint. apidef writes there each part of a page that it recognizes in the
definition's response, and the project's guide can set one that has another
name or another place:

```
guide: entity: trace: path: "/traces/query": op: list: transform: page: {
  cursor: "`body.next_request.arguments.cursor`"
}
```

| Part | Holds |
| --- | --- |
| `cursor` | The cursor of the next page. |
| `more` | `true` or `false`, whether another page follows. |
| `next` | The next page, read as a body `next` is. |
| `total` | The number of records. An `X-Total-Count` header comes first. |
| `pages` | The number of pages. |
| `size` | The number of records in a full page. |

A part that the model records is read at its place and nowhere else in the
body. Each other part is read under the usual names. So where `cursor` is that
of the page at hand, and the last answer leaves `next_cursor` out, the guide
names the place of the next one, as ``cursor: "`body.next_cursor`"``.

A name in a place can hold dots, as in ``next: "`body.@odata.nextLink`"``. The
feature reads the whole rest of a place as one name first. Where the answer holds
nothing under it, the name ends at the first dot, and the rest is read beneath it.

The same `page` record says how the endpoint is asked for a page. apidef writes
that from 11.10.0 on, where the definition gives a parameter another name than
`cursor`, `page`, or `limit`, or counts its pages from zero:

| Key | Holds |
| --- | --- |
| `param.cursor` | The name of the parameter that takes the cursor. |
| `param.page` | The name of the parameter that takes the page number. |
| `param.limit` | The name of the parameter that takes the page size. |
| `start` | The number of the first page, where it is not 1. |

The project's guide sets each of these as well:

```
guide: entity: file: path: "/files": op: list: transform: page: param: cursor: 'pageToken'
```

Normalised result:
`{ page, totalCount, nextPage, next, cursor, foreign, hasMore, unreachable }`.

The `Link` header always holds a link. A body `next` is read by what it holds:

| What `next` holds | Is read as |
| --- | --- |
| A URL or a path starting with `/` | A link to the next page. The record holds it as `next`. |
| An object with a text under `href`, `url` or `uri` | That text, as a link. |
| `true` or `false` | Whether another page follows, as `has_more` is. |
| A whole number, or text of digits alone, where the endpoint declares a page number and no cursor | The number of the next page. The record holds it as `nextPage`. |
| Any other text or number | A cursor. The record holds it as `cursor`. |

The `next` option changes how a text or a number is read: `'cursor'` reads each
as a cursor, for an API whose cursors can start with `/`, and `'url'` reads each
text as a link. A link in `nextPage` or `next_page`, or an object that holds
one, is followed as in `next`, and digits there are a page number under each
value of the option.

A relative link is resolved against the URL of the request that returned it,
by the rules of RFC 3986: `?page=2` keeps that request's path, `items?page=2`
replaces its last segment, and the record holds the result as a path and
query. Where that request had followed a link to another of the API's servers
than the one the operation is sent to, the record holds the whole URL, so the
next page is asked of the same server.

A link to another origin than the [API's](#redirects-are-followed) is never
followed: the record holds it as `foreign`. Where the answer gives nothing
else to ask with, `hasMore` is false, so the walk ends there and the caller
can see where the server pointed. A link to one of the servers the operation
declares for itself is followed on that server.

The request keeps the link's path as the server wrote it, with any double
slash in it, and each value of a name that its query repeats, as in
`?tag=a&tag=b`. Where `base` names no host, as `/api` does in a web page, the URL
starts with one slash however many the path starts with, because a browser
reads `//other.example/items` as a URL on another host.

After every list operation the record is written back into the call's
control argument as `ctrl.paging`, so the object the caller passed in
carries it once the call returns. Passing the same control object to the
next call continues from where the last one stopped, by the first of these
that the record holds and the endpoint can be asked with:

1. A `cursor` is sent under the cursor's name.
2. A `next` link, relative or on one of the [API's
   origins](#redirects-are-followed), becomes the next request: its path and
   its query replace the operation's own, and a credential sent in the query
   is kept.
3. A `nextPage` is sent as the page number.

A cursor or a page number whose name the endpoint does not declare comes last,
because a server can ignore such a name and send its first page again.

A walk does not repeat a request. A cursor, a link, or a page number that the
page at hand was asked for with is passed over for another part of the answer,
and leaves the record. One case is asked for again: a cursor that comes back
unchanged, from an endpoint that declares it, where the answer holds nothing
new. A scroll is asked for that way, with one id until a page holds no records.

Where the answer says that another page exists, as `has_more: true` does, and
gives no cursor, no link and no page number, `nextPage` is the page after the
one asked for, if the endpoint declares a page number.

Some answers state how many pages or records there are and name no next page.
Where the endpoint declares a page number and the request asked with one, the
feature counts. `nextPage` is then the page after the one asked for, as long as
the pages asked for so far, from the first one on, are fewer than the page count.
In an answer without a page count, they must hold fewer records than the total, at
the page size that the answer states. The page size that the request asked for is
not used, because a server can send fewer records than that. A page without
records ends the walk, whatever the count says.

The page count is read under `totalPages`, `pageCount`, `lastPage`, `numPages`,
or `pages`, and the page size under `pageSize`, `perPage`, `itemsPerPage`, or
`limit`, with the underscore spelling of each. Neither is read where the answer
has a place for the next page, even an empty one: a `Link` or an `X-Next-Page`
header, one of the body names of a cursor, a next page, or `hasMore`, or a place
that the model records for one of these. So the search of GitHub, which counts
more records than it serves, ends at the page whose `Link` names no next one.

Where the answer says that another page exists and nothing new can ask for it,
`hasMore` is false and the record holds `unreachable: true`. The walk ends, and
the caller can tell that the server holds more. A walk that ends at a `foreign`
link sets it as well. No other record holds the key.

A call with no such record asks for the first page. It sends that page's number
where the endpoint declares a page number, in its query or its body: the `start`
option, else the `start` that the model records, else 1. Where the endpoint
declares none, the call sends none, because a server can refuse a parameter that
its API does not declare.

A definition can leave out a page number that its server needs. Set `start` or
`param.page`, and the first call sends the number there too, unless the endpoint
takes a cursor: it declares the cursor's name, or the model records the place of
its cursor.

**Seam:** `PreRequest`, `PreResult`, `PreDone`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `param.page` | unset | Query parameter or body field for the page number. Unset, the name that the model records, else `page`. |
| `param.limit` | unset | Query parameter or body field for the page size. Unset, the name that the model records, else `limit`. |
| `param.cursor` | unset | Query parameter or body field for a cursor. Unset, the name that the model records, else `cursor`. |
| `start` | unset | First page number. Unset, the one that the model records, else `1`. |
| `next` | `'auto'` | How a body `next` is read: `'auto'`, `'cursor'` or `'url'`. |
| `limit` | unset | Page size to send. Omitted entirely when unset. |
| `ops` | `['list']` | Operation names treated as list operations. An empty list names none, so nothing is paged. |
| `variable.after` | `'after'` | GraphQL variable carrying the cursor. |
| `variable.first` | `'first'` | GraphQL variable carrying the page size. |

```ts
feature: { paging: { active: true, limit: 100 } }

const ctrl = { paging: {} }
const items = await client.Product().list({}, ctrl)
ctrl.paging
// { page: 1, totalCount: 240, nextPage: 2, next, cursor, hasMore: true }
```

An operation returns its items, so the normalised signals are read from
the **control** argument, the second parameter of every operation. Pass
the same object again to fetch the next page; the loop ends when the
server reports no more:

```ts
while (ctrl.paging.hasMore) {
  items.push(...await client.Product().list({}, ctrl))
}
```

Targets that copy the control argument into a typed `Control` (go, java,
kotlin, scala, csharp, swift, rust, c, cpp, zig, elixir, lua, perl, py, rb)
share the `paging` map by reference and refill it in place, so the caller
must supply one, as `paging: {}` in the preceding example, to receive the
record. PHP passes
arrays by value, so there the record is read from
`$client->_paging['last']` and passed on by hand as `['paging' => $last]`.

In the dynamically typed targets (ts, js, py, rb, lua, perl, php, elixir)
`client._paging.last` still holds the record from the most recent call on
the client, whichever entity made it; `py-data` reads it for its
auto-iteration.

**The control object is per operation.** Every operation that is not given
one builds a fresh control of its own, so the record written back reaches
the caller exactly when the caller supplied the object to receive it, and
two independent calls never share a cursor. Continuation is therefore
something a caller opts into by passing the same control twice, in every
target and whatever its control is made of. A call that passes none starts
from the first page.

**Notes.** `hasMore` distinguishes a *stated* answer from an *inferred*
one. A final page typically carries both an end cursor and
`hasNextPage: false`; inferring "more" from the cursor there would loop
forever, so an explicit `hasMore` from the server always wins over the
inference. GraphQL paginates through operation variables rather than the
query string, and only variables the operation actually declares are
bound, or the server rejects the document.

## `streaming`

> Incremental streaming of list results via async iteration

Attaches `result.stream()` to list results so a caller can consume items
one at a time instead of materialising the whole array. Every generated
entity also has a `stream(action, args, callopts)` method that runs the
full pipeline and yields items, falling back to the materialised result
when this feature is off, so calling code does not branch on whether
streaming is enabled.

**Seam:** `PreResult`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `chunk.size` | `0` | Yield batches of this size. `0` yields single items. |
| `chunk.delay` | `0` | Ms between chunks, for simulating paced delivery in tests. |
| `ops` | `['list']` | Operation names that get a stream. An empty list names none. |
| `sleep(ms)` | `setTimeout` | Injectable wait. |

```ts
feature: { streaming: { active: true } }

for await (const product of client.Product().stream('list')) {
  console.log(product.name)
}
```

A result that carries an error gets no stream, so when the body is cut
off partway the entity's `stream()` raises the same error, such as
`response_body_read`, that `list()` raises. A whole body yields every item,
and an empty list yields none, without error.

**Notes.** The entity-level `stream()` also takes an `AbortSignal` in
`callopts.signal`, which cancels the request as well as ending the
iteration. It sends no request body of its own: a `body` in `callopts` is
not read.

What the feature streams is the records of an answer that has arrived. It
reads no event stream from a server: an answer of the type
`text/event-stream` gives its whole text at once, as
[Event streams](./model.md#event-streams) describes.

## `rbac`

> Client-side role/permission enforcement

Checks the permission required for an entity and operation against the
permissions the client holds, at `PrePoint`, before an endpoint is even
resolved. A disallowed call short-circuits with an `rbac_denied` error and
never touches the network.

Required permissions are looked up in `rules` by the
[operation keys](#operation-keys), most specific first:
`'<entity>.<op>:<action>'`, then `'<entity>.<op>'`, then `'<op>'`, then `'*'`.
The first rule present decides. When no rule matches, `deny` decides: allow by
default, or default-deny if you set it. A file moved
[by a link](#files-behind-a-link) needs the permissions of two operations: the
slot's own, and the one that hands out the link. Under `deny`, each of the two
needs a rule. Held permissions come from `permissions`, where `'*'` grants
everything. A permission is held only when `permissions` names it, so a
required permission spelled like a built-in property, such as `constructor`,
is not held by default.

**Seam:** `PrePoint`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `permissions` | `[]` | Permissions the client holds. `'*'` grants everything. |
| `rules` | `{}` | Required permission, keyed by [operation key](#operation-keys). |
| `deny` | `false` | Deny operations that match no rule. |

```ts
feature: {
  rbac: {
    active: true,
    deny: true,
    permissions: ['product:read'],
    rules: { 'product.list': 'product:read', 'product.remove': 'product:write' },
  },
}
```

A custom action has a rule of its own. Here a caller may read an episode's
record but not its audio:

```ts
feature: {
  rbac: {
    active: true,
    permissions: ['episode:read'],
    rules: { 'episode.load': 'episode:read', 'episode.load:audio': 'episode:audio' },
  },
}

await client.Episode().load({ id: 'e1' })                     // allowed
await client.Episode().load({ id: 'e1', $action: 'audio' })   // rbac_denied
```

**Notes.** This is client-side enforcement: it gives fast, local
failures and keeps a UI from offering actions the caller cannot perform.
It is not a security boundary, and it does not replace server-side
authorization.

## `telemetry`

> Distributed tracing spans with W3C trace-context propagation

Opens a span per operation at `PrePoint`, propagates the trace context to
the server as a W3C `traceparent` plus `X-Trace-Id` and `X-Span-Id`
headers at `PreRequest`, and closes the span on completion or failure. One
span per operation, whatever the transport did underneath.

**Seam:** `PrePoint`, `PreRequest`, `PreDone`, `PreUnexpected`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `exporter(span)` | none | Called with each finished span. |
| `headers` | `{ trace: 'X-Trace-Id', span: 'X-Span-Id', parent: 'traceparent' }` | Header names. |
| `idgen(kind)` | random | Injectable trace/span id generation; `kind` is `trace` or `span`. |
| `max` | `1000` | Finished spans kept in `client._telemetry.spans`, oldest dropped first. |
| `now()` | `Date.now` | Injectable clock. |

```ts
feature: {
  telemetry: { active: true, exporter: (span) => otelBridge.record(span) },
}
```

A finished span is
`{ traceId, spanId, correlationId, name, start, end, durationMs, ok }`,
where `name` is `<entity>.<op>` and `correlationId` is the operation's own
id, the one its `audit` record and `debug` entry carry.

By default the trace id is 32 and the span id 16 lowercase hex digits from
the platform's random source, never all zeros, as W3C Trace Context requires
of a `traceparent`. An `idgen` of your own replaces both, and its ids are sent
as given, so they must keep that form for a W3C propagator to accept them.

An `exporter` that throws, or returns an error, is ignored, so a failing
exporter never changes the outcome of the operation whose span it was given.

## `metrics`

> Statistics capture: per-operation counters and latency

Counts every call and times it from endpoint resolution to return: a
total, plus a breakdown keyed by the most specific
[operation key](#operation-keys): `<entity>.<op>`, or
`<entity>.<op>:<action>` for a custom action. Each bucket is
`{ count, ok, err, totalMs, maxMs }`. Once a file transfer has been recorded
in a bucket, it also holds `bytes: { read, written }`, the bytes moved by the
transfers counted there. Once [a link](#files-behind-a-link) has moved one of
them, it holds `via: { link }` too, the number that links moved.

**Seam:** `PrePoint`, `PreDone`, `PreUnexpected`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `now()` | `Date.now` | Injectable clock. |
| `sink(counters)` | none | Called with a copy of `{ total, ops }` after each operation. |

```ts
feature: { metrics: { active: true, sink: (m) => exporter.export(m.total) } }

// ... after some calls
client._metrics.total          // { count: 12, ok: 11, err: 1, totalMs: 840, maxMs: 210 }
client._metrics.ops['product.list']   // the same shape, for one operation
```

In ts and js, `ops` has no prototype, as `client._cost.ops` has none.

**Notes.** A non-2xx result reaches `PreDone` before the pipeline throws,
so `PreUnexpected` then fires for the same operation. The feature records
once per operation and classifies by the actual result, so a failed call
counts as one `err`, not one `ok` and one `err`, and the sink is called once
for it. The sink receives a copy passed through the SDK's redaction, so
changing it changes nothing the feature holds. A `sink` that throws, or
returns an error, is ignored, as audit's is, so a failing exporter never
changes the outcome of an operation.

## `audit`

> Structured audit trail of operations

Emits one record per operation: who (actor), what (entity and operation),
the outcome, the status, and a correlation id, which is the shape a
compliance log wants. Records accumulate on `client._audit.records`,
bounded by `max`, and are pushed to `sink` as they happen when one is
supplied.

The actor comes from a per-call `ctrl.actor` if present, else the `actor`
option, else `'anonymous'`.

**Seam:** `PreDone`, `PreUnexpected`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `actor` | `'anonymous'` | Default actor recorded on each operation. |
| `max` | `1000` | Maximum retained records. |
| `sink(record)` | none | Called with each record, e.g. to forward to a SIEM. |
| `now()` | `Date.now` | Injectable clock. |

```ts
feature: { audit: { active: true, actor: 'svc-billing', sink: (r) => siem.send(r) } }

await client.Invoice().remove({ id: 'i1' }, { actor: 'user:42' })
```

A record is
`{ seq, ts, actor, entity, op, outcome, status, correlationId }`, plus
`action` when the call named a [custom action](#operation-keys). The record
of a file transfer also holds `slot`, the slot's name, and `bytes`, the count
of bytes it moved, and `via: 'link'` where [a link](#files-behind-a-link)
moved them. A plain operation's record holds none of these, and no record ever
holds the bytes themselves.

**Notes.** Exactly one record per operation: a `PreDone` followed by
`PreUnexpected` on a non-2xx does not double-log. The mark that says so is
kept on the call's own context, so the feature holds nothing once a call
ends, however long the client lives. A throwing `sink` is swallowed, so
audit forwarding can never take down a call.

## `debug`

> Request/response capture ring buffer for debugging

Records a bounded ring buffer of per-operation traces: operation, method,
URL, headers, response status, duration, and any error. With `trace` on,
each entry also holds what the call built on its way to the transport.
Every entry passes through the SDK's
[secret redaction](../explanation/secret-redaction.md), and header names in
`redact` are masked on top of that, so a captured trace can be pasted into
a bug report without leaking a token.

**Seam:** `PrePoint`, `PreRequest`, `PreResponse`, `PreDone`, `PreUnexpected`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `max` | `100` | Maximum retained entries. |
| `redact` | `authorization`, `cookie`, `set-cookie`, `api-key`, `apikey`, `x-api-key`, `idempotency-key` | Header names to mask, added to `clean.keys`. |
| `trace` | `false` | Add the context, the spec and the fetch definition to each entry. `active: true` alone leaves it off. |
| `sink(entry)` | none | Called with each finished entry, e.g. to stream to a console. |
| `now()` | `Date.now` | Injectable clock. |

```ts
feature: { debug: { active: true, trace: true, sink: (e) => console.error(e) } }
```

An entry is
`{ op, correlationId, method, url, headers, start, status, ok, durationMs, error }`,
where `correlationId` is the operation's own id, as on its `telemetry`
span and its `audit` record, so one call's three records can be joined.

With `trace` on, an entry also has `trace`, with one part per step that
built something. Each part is copied at the first hook after its step:

| Part | Copied at | Holds |
| --- | --- | --- |
| `context` | `PrePoint` | `op` and `entity`, and the key names of the entity's `match` and `data` and of the call's `reqmatch` and `reqdata`, sorted. Names only, never values. |
| `spec` | `PreRequest` | `method`, `url` once one is set, `path`, `params`, `query`, `headers` and `body`, the payload as the call built it. |
| `fetchdef` | `PreResponse` | What the transport was handed: `url`, `method` and `headers`, and `bodySize` in place of the body. |

A part shows its value at its own step, so a header that a later
`PreRequest` hook adds is in `fetchdef` and not in `spec`. A part the call
never reached is absent: a call whose URL cannot be built has `context`,
`spec` and its `error`, and no `fetchdef`. With `trace` on the entry opens
at `PrePoint`, so a call refused or failed before its request is recorded
too, with `context` alone; without it an entry opens at `PreRequest`.

The trace passes through the same redaction as the rest of the entry: a
credential in a header, the query or the URL is masked, so is a field of
`spec.body` under a sensitive name, and a body of bytes is described
rather than copied. The transport is handed the body already serialised,
a JSON or form-encoded string in which redaction can mask a registered
secret but not a field by its name, so `fetchdef` never copies it. Its
`bodySize` is the length of that body: the bytes of a byte value, and
the characters of a string, except in `go`, `php`, `rust`, `c`, `cpp`,
`lua`, `zig`, `elixir` and `ocaml`, whose strings are bytes and count as
bytes. It is absent for a stream, a form-data object or a call with no
body. A trace copies each call's `spec.body`, so `max` bounds what the
buffer holds.

**Notes.** The feature prints nothing: `sink` is how an entry reaches a
console. `trace` is an option like any other, read when the client is
constructed, with no build flag. Replacing `redact` replaces only the
feature's own additions; the SDK's `clean` rules still apply to every
entry. A throwing `sink` is swallowed.

## `clienttrack`

> Client identity and per-request correlation headers

Establishes a stable session id when the client is constructed and stamps
identifying headers on every request: a `User-Agent`, an `X-Client-Id`
carrying the session, and a fresh `X-Request-Id` per call. That gives a
server two correlation levels: all traffic from one SDK instance, and each
individual call.

**Seam:** `PostConstruct`, `PreRequest`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `name` | `'<ProjectName>-SDK'` | Product token in the `User-Agent`. |
| `version` | `'0.0.1'` | Version in the `User-Agent`. |
| `session` | generated | Fixed session id, e.g. for tests. |
| `headers` | `{ agent: 'User-Agent', client: 'X-Client-Id', request: 'X-Request-Id' }` | Header names. |
| `idgen(kind)` | random | Injectable id generation; `kind` is `session` or `request`. |

```ts
feature: { clienttrack: { active: true, name: 'acme-portal', version: '2.4.0' } }
```

**Notes.** `User-Agent` and `X-Client-Id` do not overwrite a value the
caller already set, so a custom `User-Agent` survives. `X-Request-Id` is
always refreshed: it identifies this call, so a stale one would be wrong.

## `log`

> Structured request and response logging

Logs at every pipeline stage, with the operation, spec, and context
attached, after [secret redaction](../explanation/secret-redaction.md): the
credential in the spec's headers is masked before the record reaches the
logger. The logger is the `logger` option if given, else a built-in logger.
Both are what the language offers:

| Target | The built-in logger writes | `logger` takes |
| --- | --- | --- |
| `ts`, `js` | one JSON line per record on standard output, with the level numbers 10 (`trace`) to 60 (`fatal`) | an object whose `info` method is called with the record; to log through pino, pass `logger: pino()` |
| `go` | a line of `slog` text on standard error | a `*slog.Logger` |
| `java`, `kotlin`, `scala` | a line through the `java.util.logging` logger named after the SDK's class, as `AcmeSDK.log` | a `java.util.logging.Logger` |
| `py`, `lua` | `[INFO] hook=PrePoint op=list` on standard error | a dict or table whose `info` function is called with the line |
| `rb` | the same line | an object with `puts`, such as an `IO` |
| `php` | the same line | an open stream, or a callable given the line |
| `perl` | the same line | a file handle, or a code reference given the line |
| `csharp`, `swift` | `level=INFO name=log msg=hook hook=PrePoint …` on standard error | a function given the level, the message and the record's fields |
| `rust`, `c`, `zig` | `name=log hook=PrePoint op=list spec=…` on standard error | a function value given the record |
| `cpp` | `AcmeSDK.log INFO: hook=PrePoint op=list …` on standard error | a function value given the level and the record |
| `elixir` | `[INFO]` and the record as JSON on standard error | a function of the record, or a map whose `info` is one |
| `clojure`, `ocaml` | `[INFO] hook=PrePoint op=list` and the record as JSON on standard error | a function of the record; in `clojure` also a map whose `info` is one |

The feature builds a record only for a line the built-in logger writes. It
asks a supplied logger too, where the logger can answer: in `ts` and `js`
through its `isLevelEnabled` method, as pino's, or else the `level` it
exposes, in `go` through its handler, and in `java`, `kotlin` and `scala`
through `isLoggable`. Every other supplied logger is called for every record.

**Seam:** every lifecycle, entity-state and pipeline hook.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `level` | `'info'` | The lowest level the built-in logger writes: `trace`, `debug`, `info`, `warn`, `error` or `fatal`. `silent` writes nothing. |
| `logger` | the built-in logger | Supply your own logger instead. |

```ts
feature: { log: { active: true, level: 'debug' } }
```

Every hook logs at `info`, so `trace`, `debug` and `info` write one line per
hook, and `warn`, `error`, `fatal` and `silent` write none. Each client keeps
its own level, and a logger you supply filters for itself.
`ts/test/generatedcompile.test.ts` counts the lines each value writes in a
generated SDK of every target.

A name outside those seven is refused at construction in `ts` and `js`, and read as `info` in every other target.

**Notes.** It needs no package: every target writes its log lines with its
standard library alone, so an SDK installed alone can load, log, and pass
its own tests. It is verbose by design, so it is a development and diagnosis tool rather than a
production logger; for production, prefer [`telemetry`](#telemetry),
[`metrics`](#metrics) or [`audit`](#audit), which emit structured records
at a rate you control.

---

## `secrets`

> Secret access: resolve the API credential through a provider chain, and
> exchange a refresh token or client credentials for short-lived access tokens

Two jobs, one concern — *obtain the credential the transport sends*.

**Resolution.** The option the API's scheme reads its credential from
(`apikey`, `token`, `username` or `key.id`) keeps its meaning, but becomes
ONE SOURCE among several: when the feature is active the credential is
resolved through a [sekreto](https://github.com/voxgig/sekreto) provider
chain in which that option, when set, is the FIRST provider, so it still
wins — by sekreto's own first-hit rule rather than by special-case logic.
With the option unset, the remaining providers (env, a `.env` file, a vault)
are asked in order for the option's id, which an `env` store reads as
`APIKEY`, `TOKEN`, `USERNAME` or `KEY_ID` under its prefix, and moving a
credential out of code becomes a configuration change.

**Exchange.** Some APIs will not take a long-lived credential at all: what
the chain resolves is a REFRESH token, which the SDK exchanges at a token
endpoint for a short-lived ACCESS token, and the access token expires. With
`exchange.active`, the resolved secret is POSTed to the token endpoint, the
feature holds the access token that comes back and every request carries it,
and a response in `exchange.statuses` refreshes the access token and retries
the request once. An upload of bytes, or of a file at a path, then goes out
whole again. One whose stream can be read only once does not: the access token
is refreshed for the calls that follow, and the call fails with
`binary_source_spent`, its cause the refusal.

The token endpoint is `exchange.path`, relative to `base`, so a templated
server URL's account or tenant segment is already in it. A token server on
another host is named by `exchange.url` instead, an absolute `http` or
`https` URL: when it is set it is the endpoint, and `exchange.path` is not
read. Any other `url` is refused when the client is constructed, with an
error that names `feature.secrets` and quotes the `url`, so no token
request goes to a relative address.

When the token response states `expires_in`, the feature renews the token
a minute before it expires, and no sooner than a second after the refresh:
the first request at or past that point refreshes the token before it is
sent, so the API is not asked to refuse one first. A response in
`exchange.statuses` still refreshes it, and a renewal that fails leaves the
token in place for the API to judge. Without `expires_in` a token is
replaced only on a refusal. Both grants renew this way.

An endpoint can answer a refresh with a new refresh token, and refuse the old
one from then on. The feature sends the new one at its next refresh. It reads
the field of the answer that `exchange.request` names, else `refresh_token`,
and only where the name in `exchange.request` holds `refresh`: an exchange
that sends an API key or a password under a name of its own sends the same
value each time. The feature holds the new refresh token in memory alone,
masked like every other secret, and writes it to no store. So a client that is
made later starts from the token its chain resolves, and an application that
has to keep the new one across a restart reads it from the endpoint's answer in
a `system.fetch` of its own. A store whose value changes wins: with `cache` off
the chain is asked on every call, and a token other than the one it gave last
takes the place of the one held.

An application that ends a call itself, for example with `Timeout.timeout` in
Ruby or with `alarm` in Perl, can end the refresh that the call is making, and
the new refresh token is then lost. Set the limit with the [`timeout`](#timeout)
feature instead, which lets a refresh finish. In Ruby, the refresh then runs on a
thread of its own, so a `system.fetch` that carries it finds none of the calling
thread's local values.

In `java`, `kotlin`, `scala`, and `clojure`, a call runs a lookup of the chain,
or a refresh, on its own thread, with two exceptions:

- A call on a worker of a fork-join pool, such as the common pool behind
  `supplyAsync` and parallel streams, starts a thread for it. There, a provider
  of your own, or a `system.fetch` that carries the refresh, finds no
  `ThreadLocal` value of the calling thread, and cannot take a lock that it
  holds. It does find that thread's context class loader, its inheritable
  thread-locals, and, in Clojure, its bindings. An interrupt of the calling
  thread reaches it too.
- With [`timeout`](#timeout) active, both run on the thread of the attempt. In
  `java`, `kotlin`, and `scala`, that thread has nothing of the calling one's.

By default the exchange follows no redirect. A `3xx` from the token
endpoint is a failed exchange, reported as `secrets: token exchange failed:
307 from <url>`, and nothing is sent to its `Location`, whichever origin
that names. The refresh token is the longest-lived credential the SDK
holds, so it goes to the token endpoint and nowhere else. A
`system.fetch` the caller supplies is handed `redirect: 'manual'` in the
fetch definition.

A token endpoint that answers with a redirect to its own origin needs
`exchange.redirect: 'same-origin'`. A `307` or `308` whose `Location`
resolves to the exchange's own origin, which is the origin of `exchange.url`
when that is set and of `base` otherwise, is then asked again there, with
the same request, for five hops at most. Nothing else is followed: a redirect
to another origin stays a failed exchange, and so does a `301`, `302` or
`303`, which would turn the request into a `GET` without the token. In a
browser the option has no effect, since a script cannot read where a
redirect points. In `ocaml`, `cpp` and `zig` the client the exchange ships
with reports no response headers, so the option takes effect there only
with a `system.fetch` of the caller's own, and without one the exchange
refuses as it does by default.

The refresh goes through the SDK's own transport, beneath every feature that
wraps it, so it is held to what that transport refuses. A GET-only live run
(`VOXGIG_GETONLY_GUARD=TRUE`) refuses it with `fetch_getonly_block` before
anything is sent, redirect hops included, and a client with the `test` feature
active refuses it with `fetch_test_block`, so an offline suite never refreshes
a real token; either refusal is the operation's error. A `system.fetch` you
supply carries the refresh unguarded, as it carries every other request. `cpp`,
`zig` and `ocaml` are the deliberate exception: their core ships no HTTP
client, so the refresh goes out through the vendored sekreto client, which only
the GET-only guard is applied before. The refresh has its own 30-second limit;
the timeout feature's wrappers do not see it. A `system.fetch` you supply finds
that limit in the fetch definition. With `timeout` active, `clojure`, `elixir`,
`perl` and `rb` hold a `system.fetch` that does not read it to the same 30
seconds, or to the `ms` of `timeout` where that is longer. Elsewhere a refresh
lasts as long as the `system.fetch` that carries it, and the calls that need its
token wait for it. In `cpp`, `zig` and `ocaml` the vendored client's own
10-second limit applies instead. A vault provider's own
requests meet the same guard: the feature hands it to sekreto, which asks it
before each request a provider sends, so a GET-only run refuses a provider's
login or other POST with `fetch_getonly_block` before anything is sent, and
that refusal is the operation's error as well.

Set `name` to the refresh secret when exchanging — `name` is what the chain
is asked for.

**A set of several schemes.** The chain is asked for each option the
client's set reads, by the option's id, and each scheme sends what the chain
resolved for its own option. `name` takes the place of the id only where the
set holds one scheme: a client whose set holds several, and that sets
`name`, is refused at construction with `secrets_name`, naming the set.

**Client credentials.** With `exchange.grant: 'client_credentials'` the
exchange makes the client-credentials grant that RFC 6749 defines in section
4.4, in place of the refresh token. The chain is asked for `client.id` and
`client.secret`, which an `env` store reads as `CLIENT_ID` and
`CLIENT_SECRET` under its prefix, and the `client.id` and `client.secret`
options given in code are seated first, as the `refresh` option is. The
refresh sends the pair as HTTP Basic client authentication: each half
form-encoded, the two joined by a colon, and the result base64-encoded, as
section 2.3.1 says. Its body is form-encoded: `grant_type=client_credentials`,
and `scope` when the `client.scope` option is set or the generated config
gives one.
The access token comes back in `exchange.response`, as for the refresh
grant, and `name` is not asked for. Where the client's set holds a scheme
that refreshes its token, the scheme's own options are the ones read: the id,
secret and scope its records name, and its `token` option as the starting
access token, used before anything is refreshed. The exchange the definition
declares for that scheme is the default beneath the caller's own
`exchange` options. The renewal on `expires_in`, the
redirect rule, the GET-only guard, the `test` feature's block and test mode
apply to this grant as they do to the refresh grant. The client id, the
client secret and the Basic value join the clean registry, so none of them
reaches `options()`, an error, or a log line.

**From the definition.** An API definition whose `oauth2` security scheme
declares a client-credentials flow sets the exchange up in the generated
config: `grant: 'client_credentials'`, the flow's scopes in `scope`, and its
token URL in `path` when that URL lies under the server URL and in `url`
when it does not. A definition that declares no flow, but whose token
operation apidef recognises by its shape, sets `path`, `method` and
`response` the same way, with `request` when apidef recognises the
credential field. Either way the exchange stays off: the project switches
it on with `exchange.active: true` under
`main: kit: feature: secrets: config: options:` in its own model, so a
regeneration never starts an exchange the project did not choose. A caller
then supplies the client id and secret alone, as the `client.id` and
`client.secret` options. An `exchange` passed in code is merged with the
configured one key by key, so a caller names only the fields it changes.

**Auth off.** The feature places a credential only where `prepareAuth` places
one: the generated config declares auth, and the caller has not set
`auth.active` to `false`. The config declares none for an API whose spec
declares no authentication, unless the project switches auth on. Where auth is
off, the feature asks the chain for nothing, refreshes no access token, and
retries no refusal; `sdk.secrets()` still answers arbitrary lookups. The secret
keeps its name: with `name` empty it is the id of the option the declared
scheme reads, with auth on or off, so a `refresh` given in code is seated in
the chain under it as usual. Where the config declares no auth, it declares no
scheme either, and an empty `name` names no secret: construction goes ahead,
and a `refresh` given in code stays out of the chain unless `name` is set.

**The message of a refusal.** Where the feature is active, a `401` or `403`
reads as the server sent it, with no ending added to the message. The
feature places the credential after the auth step, at the transport in most
targets, so the auth step, which decides the ending, leaves no mark of whether
one went out.

**HTTP Basic.** The value the chain resolves, or the access token the
exchange refreshes, is the user half of the pair, as the `username` option is.
The feature writes the header `prepareAuth` writes for it: `Basic` and the
base64 of the value joined to the `password` option by a colon, so the
password survives a token refreshed on a refusal.

**Where the credential goes.** The value the chain resolves, and a token the
exchange refreshes on a refusal, go where `prepareAuth` places a credential for
the scheme the API declares: the header the scheme names, a parameter of the
query, or a pair in the `cookie` header beside the request's other cookies. The
request sent again after a refusal carries the new token there, and no longer
the one refused. A set whose every scheme signs has no place for a token, so
with the exchange on, its client refreshes none, and the `hmac` feature signs
each request.

**A credential the caller sets.** A call can pass the scheme's credential
itself, in the header, the cookie or the query parameter that the scheme
names: as a header or cookie argument its operation declares, in the `headers`
of its control argument or of `direct()`, or in the `query` or the path of
`direct()`. It goes out as passed. The feature neither replaces it nor removes
it, and refreshes no token when the API refuses it. Where that scheme is the
client's whole set, the feature asks the chain for nothing on such a call. A
value of that name in the client's `headers` or `params` option, or in a query
argument that the operation declares, goes out while the feature holds no
credential for the scheme, and with auth off, and gives way to a credential
the feature holds.

**A signing scheme.** The signature the [`hmac`](#hmac) feature writes is
the credential of a scheme that signs, so this feature writes no credential
header for such a scheme, whatever its chain resolves.

**What `prepare()` shows.** `prepare()` builds the request a call would send
and runs no transport, so the request it returns carries what the feature
places only where the auth step already has it. In `ts`, `js` and `py` it
asks the chain first, as a call does, so the request carries the credential
the chain resolves, or the token the feature holds; where the exchange is
on, that can refresh a token. In `rb` and `php` the auth step reads what the
feature holds, so the request carries a value resolved, or a token refreshed,
for an earlier call, and the credential option before any call. In the
other fifteen targets it carries the credential option alone. Where the
caller sets that option, every target shows it, since a value given in code
is the chain's first provider.

**Seam:** `PreSpec` (awaited), plus a transport wrapper installed only when
`exchange.active`. Resolution is async and the auth header is built
synchronously inside `makeSpec`, so `PreSpec` is the one place a lookup can
happen and still land in time, and the one place a token past its
`expires_in` is renewed. A refusal, by contrast, is only ever discovered
from a RESPONSE, which is why the exchange needs the transport seam as well.

**Applicability:** `needs: { sekreto: true }` — the feature is a thin layer
over a vendored sekreto port, so it reaches only targets whose feature
container carries one. That is **20 targets**: c, clojure, cpp, csharp,
elixir, go, java, js, kotlin, lua, ocaml, perl, php, py, rb, rust, scala,
swift, ts, zig.

### Provider kinds: the built-ins, and the plugin groups

**Every provider kind sekreto ships is available to a generated SDK.** Which
ones are actually built in is a project decision, taken in the model.

Four kinds are BUILT IN and always present when the feature is active:
`env`, `memory`, `dotenv`, `file`. They ship with the feature core because
the vendored sekreto imports them unconditionally — they could not be
trimmed without breaking the compile.

Every other kind belongs to a **plugin group**, and a group ships only when
it is activated:

| group | provider kinds | `needs` |
| --- | --- | --- |
| `vault` | `hashicorp`, `boru` | `fs`, `fetch` |
| `cloud` | `gcpsecrets`, `azuresecrets` | `fetch` |
| `saas` | `onepassword`, `doppler`, `infisical` | `fetch` |
| `aws` | `awssecrets`, `awsparams` — with SigV4 request signing | `fetch`, `crypto` |
| `secretspec` | `secretspec` — a CLI bridge over a child process | `fs` |

A group is activated in `.sdk/model/project.aontu` — the model file a project
owns, which regeneration does not overwrite — alongside the chain itself:

```
main: kit: feature: secrets: {
  active: true
  plugin: vault: active: true
  config: options: {
    name: 'univec'
    providers: [{ kind: 'boru', namespace: 'sdk' }]
  }
}
```

**The two are separate on purpose, and that is the one trap.** `providers`
says what the chain asks, in order; `plugin.<group>.active` says what the SDK
carries. Name a kind in the chain whose group is not active and the SDK has
no code for it — the failure is at run time, when the chain is built, not at
generation. A `c` or `cpp` SDK built on Windows has no plugin group's code
either, since the HTTP client those kinds share needs a Unix system. So a chain
that names one of them fails there the same way, and the error lists the kinds
the SDK has.

**Why not ship everything.** Before the split, one import reached every
provider, so an SDK whose chain was `[dotenv, env]` still linked AWS request
signing and seven HTTP vault clients. The feature trim removes an inactive
group exactly as it removes an inactive feature — the same walk, one level
deeper — so an inactive group costs nothing at all. In `c` and `ocaml` the
trim reaches the build itself: an `[env, memory]` chain compiles the sekreto
and voxgig/plugin cores alone, and links the C standard library alone, with
no OpenSSL.

A group also declares what it needs of the runtime (`fs`, `fetch`,
`crypto`), so a target that cannot provide it is refused at generation
rather than at the consumer's first lookup.

Some files belong to NO group and always ship with the feature core — the
shared HTTP helper eight kinds import, and in `java`, `scala`, `c` and
`ocaml` a handful of helpers whose symbols cross group boundaries. Each one
is listed in the model, with the reason beside it; the cost is stated there
rather than hidden.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `providers` | `[]` | The chain, in first-hit order. Each entry is a sekreto `ProviderSpec` (`{ kind, name, ... }`) or a provider object. A kind outside the built-in four needs its plugin group activated too — see [Provider kinds](#provider-kinds-the-built-ins-and-the-plugin-groups). |
| `name` | `''` | The secret to resolve. Empty asks for the credential by its option's id, such as `apikey` or `token`, the name it keeps with auth off, and names none where the config declares no auth. Set to the refresh secret when exchanging with the refresh grant. Refused where the client's set holds several schemes, each of which is asked by its own option's id. |
| `cache` | `true` | Off means every `resolve()` asks the chain again. |
| `exchange.active` | `false` | Turn the access-token exchange on. Inert when off: the feature then behaves exactly as it always did. |
| `exchange.grant` | `'refresh_token'` | The grant the exchange makes. `'refresh_token'`: the resolved refresh token, sent as JSON. `'client_credentials'`: the client's own id and secret, sent as HTTP Basic with a form-encoded body. |
| `exchange.path` | `'auth/token'` | Token endpoint, RELATIVE to `base`. Not read when `exchange.url` is set. |
| `exchange.url` | `''` | Token endpoint on another host, an absolute `http` or `https` URL, used in place of `exchange.path`. Construction refuses any other value. |
| `exchange.method` | `'POST'` | |
| `exchange.request` | `'refresh_token'` | JSON field the refresh credential is sent in, under the refresh grant. Where its name holds `refresh`, a new refresh token is read from the same field of the answer, else from `refresh_token`. |
| `exchange.response` | `'access_token'` | JSON field the access token comes back in. |
| `exchange.statuses` | `[401]` | Statuses meaning "your access token is spent". |
| `exchange.retries` | `1` | Refreshes and retries per request. One: a second refusal on a token refreshed moments ago is a real failure. |
| `exchange.redirect` | `'refuse'` | What the exchange does with a redirect. `'refuse'`: a redirect is a failed exchange. `'same-origin'`: a `307` or `308` is followed while it stays on the exchange's own origin. |

Four client options serve the exchange. A caller sets them at the top level
of the options, beside the credential, and not under `feature.secrets`:

| Option | Default | Meaning |
| --- | --- | --- |
| `refresh` | `''` | An explicit refresh token, given in code. First in the chain, so it wins, until the endpoint answers with a new one. The credential option cannot serve here: with an exchange configured it means "an access token already held". |
| `client.id` | `''` | The client id of the client-credentials grant, given in code. First in the chain, so it wins over a `client.id` a provider holds. |
| `client.secret` | `''` | The client secret of the client-credentials grant, given in code. First in the chain, so it wins over a `client.secret` a provider holds. |
| `client.scope` | `''` | The `scope` the client-credentials grant asks for, sent only when set. |

```ts
feature: {
  secrets: {
    active: true,
    name: 'refresh_token',
    providers: [{ kind: 'dotenv', file: '.env' }, { kind: 'env' }],
    exchange: { active: true, path: 'auth/token' },
  },
}
```

The client-credentials grant, with `ACME_CLIENT_ID` and `ACME_CLIENT_SECRET`
in the environment:

```ts
const client = new MyapiSDK({
  client: { scope: 'read' },
  feature: {
    secrets: {
      active: true,
      providers: [{ kind: 'env', prefix: 'ACME_' }],
      exchange: { active: true, grant: 'client_credentials', path: 'oauth/token' },
    },
  },
})
```

**Notes.** A provider ERROR (an unreachable vault, bad credentials) fails the
operation rather than falling through to an unauthenticated request —
sekreto's miss-vs-error rule. Calls at once share one lookup and one token
refresh, with its token or its error, so four of them do not open four token
requests. A call that the API refuses for its token takes the one that another
call's refresh has brought since, and refreshes only where there is none. A
call that needs no refresh is not held up while one runs. Neither a provider
nor a `system.fetch` that carries the refresh can make a request on the same
client: that request would wait for the refresh, and the refresh for it. In
TEST MODE nothing is refreshed: the credential becomes the deterministic
`test-<response-field>`, the same answer `makeOptions` gives a required server
variable, so offline suites need no token endpoint. `sdk.secrets()` returns the
live `Sekreto` for arbitrary lookups and redaction.

In `c`, sekreto frees what it looked up with the client, not with the call. With
`cache` off, each call adds about 60 bytes to what the client holds. A client
that had the feature leaves about 1.3 KB behind when it is freed, however many
calls it made.

## `validate`

> Payload validation against the model's own field types

Checks what you are about to send, and optionally what came back, against
the entity field types the model already carries. No schema is written for
it: every field in the model has a canonical type — `string`, `integer`, a
nullable union — and those are the same vocabulary the vendored `struct`
library validates with, so the generator maps them once and emits the
result beside the SDK.

Outbound, at `PreSpec`, the payload is checked against the operation's
request shape: the same policy that decides what the generated
`ProductCreateData` type requires. A failure short-circuits with a
`validate_failed` error and never reaches the network. Inbound, at
`PreDone`, each returned record is checked against the entity's own field
types.

A call that selects an action with `$action` is held to what that action's
own route takes, so it needs no field that only the plain operation needs,
and `strict` knows the fields of its own body. A `put()` on a file's handle
is such a call wherever the file has a route of its own.

**Seam:** `PreSpec`, `PreDone`.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `request` | `true` | Check outbound payloads. |
| `response` | `false` | Check returned records. |
| `strict` | `false` | Reject keys the model does not declare. |
| `mode` | `'throw'` | `'throw'` rejects the operation; `'report'` collects and continues. |

| Option | Type |
| --- | --- |
| `sink` | function |

```ts
feature: {
  validate: {
    active: true,
    response: true,
    mode: 'report',
    sink: (r) => console.warn(r.entity, r.op, r.direction, r.errs),
  },
}
```

**Response checking is off by default, and that is deliberate.** A server
that adds a field is not breaking its clients, and the model is a snapshot
of what the API spec declared rather than a promise about every response.
Turned on everywhere, an unannounced addition would become an error for
every caller at once. Turn it on in tests and staging, where that is news
worth having, and leave it off in production unless you want it.

**What it does not check.** The model carries no array element types, no
nested object schemas, and no enums, string formats or numeric bounds — so
neither does this. It catches a number where a string belongs, a required
field left out, and — with `strict` — a misspelled key. It is not a
substitute for the server's own validation.

A body field may be given under its canonical name or under the API's
original name, and the check reads it the way the request body does. Where
the point's request transform maps each body field to one field of the
request data, a field given only under its original name is checked as its
canonical field, and given both ways the canonical value is the one
checked. So a required field given under its original name is present, its
type is checked, and `strict` accepts the original spelling of a declared
field while it still refuses a key that is neither spelling of one. The
check reads a copy, so neither the caller's data nor the request it sends
changes. A point whose transform has another shape is checked by the
canonical names alone.

**A binary field is file content.** The value of a field the operation
declares binary has left the data before this check, so it is checked as
file content: a binary source, bytes or a string, or a list of them for a
list field. Anything else fails as `validate_failed`. The field's declared
type is not applied to it, and a required binary field left out still
fails. A binary source in a field that is not binary never reaches this
check: the call is refused with `binary_source_refused` first.

**What `sink` receives.** One call for each request, or for each returned
record, that fails, in either `mode`. The record holds the `entity`, the
`op`, the `direction` (`request` or `response`), every error in `errs`, a
wrong file among them, and the checked `data`. The data is a copy: file
content is described by its kind, size and type, never by its bytes, and
[a sensitive value is masked](../explanation/secret-redaction.md). `zig` and
`ocaml` take no `sink` here. Their errors reach the caller through the
operation's error alone.

One more gap worth naming: a field that is both required and nullable
(`string | null`) also passes when the key is absent. A stored null and a
missing key cannot be told apart here, and a nullable field that rejects
null would be the worse of the two failures.

**Order it first if you validate responses.** Features are added in the
order you activate them, and hooks fire in that order. Under the default —
`test`, then names sorted — `validate` runs last, so `audit`, `cost`,
`debug`, `metrics` and `telemetry` will already have recorded the operation
as a success before the response is checked. Activate features as an
ordered array to put it where you want it:

```ts
feature: [
  { name: 'validate', active: true, response: true },
  { name: 'metrics', active: true },
]
```

The entity itself is safe either way: a rejected response is cleared before
it can be absorbed into the entity's state.

A `sink` that throws is ignored: the operation goes on as `mode`
says, as if the callback had returned.

**Availability.** Every bundled language target. The generated schema module
this feature reads is emitted everywhere — it is what each SDK validates its
own options against — and each target now carries an implementation of the
feature beside it.

## `binary`

> Files in the entity model

An entity whose model has a binary slot reaches its bytes through
`entity.binary(slot)`, never through its data. Without this feature the
handle answers `bytes()` and a `put()` of content held in memory, and refuses
everything else with `binary_feature_inactive`. That `bytes()` still asks for
the bytes as stored and refuses a compressed answer, a media type the
operation does not declare and a body that is not its declared length, with
the codes the feature uses. With it on, every handle
call is still one run of the entity's own operation on the slot's endpoint,
so every hook fires and every other feature applies, and the call gains
ranges, conditional requests, progress, cancellation, and a verified download.
A slot whose file stands [behind a link](#files-behind-a-link) needs the
feature for every call but `info()` and `token()`.

The feature ships in every bundled SDK target. Its optional parts are plugins,
each trimmed from an SDK that does not turn it on:

| Plugin | Adds | Needs |
| --- | --- | --- |
| (none) | `bytes()` with a range, `put()`, `info()`, progress, cancellation, verification | an HTTP client |
| `stream` | `client.binary.stream(...)` sources, `stream()`, `pipe()` | nothing more |
| `fs` | `client.binary.path(...)` sources, `save()`, `saveInto()` | a file system |
| `digest` | SHA-256 and SHA-512 checks of a download, and a digest sent with an upload | a hash function |
| `indirect` | [files behind a link](#files-behind-a-link) that an answer hands out, `link()`, `client.binary.link(...)`, and `client.binary.abort(...)`, in the targets named there | nothing more |
| `resume` | a `save()` that continues a broken download, and its resume token | nothing more |
| `session-tus` | `send()` on an upload session that speaks `tus` 1.0.0, and with the `indirect` plugin a `put()` to [one at a link](#an-upload-session-at-a-link) | nothing more |
| `session-rufh` | the same for the IETF draft "Resumable Uploads for HTTP", revision 16 | nothing more |
| `session-graph`, `session-google` | a `put()` to an [upload session at a link](#an-upload-session-at-a-link) of Microsoft Graph or of Google's APIs | the `indirect` plugin |
| `session-parts` | `send()` on an [upload in parts](#uploads-in-parts), in the targets that have `indirect` | `indirect` where a part goes to a link, and `digest` where the API asks for a hash |

A method or source constructor whose plugin the SDK lacks fails with
`binary_feature_inactive`, and the message names the plugin. A project turns
a plugin on in its model:

```aontu
main: kit: feature: binary: plugin: { stream: active: true, fs: active: true }
```

**Seam:** `PreRequest` (the headers of a transfer, and the read and write
switches for every operation that moves bytes), `PreDone` (what
the answer to an upload says of the new version). The response body is copied to its sink
inside the response step, so `PreResult` and `PreDone` see final counts,
except for `stream()` and `open()`, whose body is read after the operation
completes. A file behind a link moves inside that step as well.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |
| `read` | `true` | `false` refuses every download of bytes with `binary_denied`, before any request. |
| `write` | `true` | `false` refuses every upload of bytes with `binary_denied`, before any request. |
| `size.max` | `1073741824` | The cap on a download whose length the server does not declare. |
| `digest.required` | `false` | Refuse a download that offers no SHA-256 or SHA-512 digest. |
| `identity` | `true` | Ask for `accept-encoding: identity`, and refuse a compressed answer. |
| `hosts` | `[]` | Hosts a file transfer may reach on another origin. When it names any, a download follows a redirect only to those, an upload may follow one to them, and a [link](#files-behind-a-link) may name no other. See [A file transfer and other origins](#a-file-transfer-and-other-origins). |
| `connect` | `10000` | Milliseconds from the start of a file transfer to its first byte moved, in either direction. `0` is no limit. |
| `idle` | `30000` | Milliseconds a file transfer may move no byte. `0` is no limit. Both limits replace a deadline on the whole exchange: see [`timeout`](#timeout). Also the longest wait for [a file that is not ready](#a-file-that-is-not-ready), or for an [upload session](#upload-sessions) that names a time to wait. |
| `attempts` | `5` | Attempts of one `save()` with the `resume` plugin, the first included. Also bounds the [links](#files-behind-a-link) of one call, and its waits for [a file that is not ready](#a-file-that-is-not-ready). |
| `restart` | `true` | A file that changed between attempts restarts from zero; `false` fails with `binary_changed` instead. |
| `session.chunk` | `8388608` | Bytes an upload session sends per append, or an [upload in parts](#uploads-in-parts) per part where the API fixes no size. A server's declared maximum lowers it, and some [dialects](#an-upload-session-at-a-link) take a multiple of their own. |
| `session.attempts` | `5` | Appends of an upload session, or requests of an [upload in parts](#uploads-in-parts), that may fail in a row before `send()`, or a `put()` to [one at a link](#an-upload-session-at-a-link), gives up, and times the server may move its offset back in one call. |

```ts
const client = new ProjectNameSDK({ feature: { binary: { active: true } } })
const episode = await client.Episode().load({ show_id, id })
const audio = episode.binary('audio')

const head = await audio.bytes({ range: { start: 0, length: 44 } })
await audio.save('./pilot.wav')                       // fs plugin
for await (const chunk of await audio.stream()) { }   // stream plugin
await audio.put(client.binary.path('./pilot-v2.wav'), { ifMatch: audio.info()?.etag })
```

### The handle

| Method | Resolves to | Options |
| --- | --- | --- |
| `bytes(opts, ctrl)` | the bytes, within `limit.buffer` | `range`, `acceptWhole`, `ifMatch` |
| `stream(opts, ctrl)` | a stream of chunks for `for await`, with `info` and `cancel()` | as `bytes` |
| `open(opts, ctrl)` | the same stream as `stream()` | as `bytes` |
| `pipe(sink, opts, ctrl)` | the entity; `sink` is a `WritableStream` or a function | as `bytes` |
| `save(path, opts, ctrl)` | the entity | as `bytes`, and `overwrite`; with the `resume` plugin, `keepPartial` and `resume` |
| `saveInto(dir, opts, ctrl)` | the entity | as `save`, and `name` |
| `put(source, opts, ctrl)` | the entity | `ifMatch`, `ifNoneMatch`, `digest`; `args` for a file [behind a link](#files-behind-a-link), and `size`, `chunk`, and `resume` for an [upload session](#an-upload-session-at-a-link) there |
| `link(way, opts, ctrl)` | the link that moves the slot's file, `way` being `read` or `write`; with the `indirect` plugin | `args` |
| `info()` | what the server said of the last transfer of this slot | |
| `token()` | the resume token of this slot's last kept partial, or of its unfinished [upload session](#an-upload-session-at-a-link), if any | |

No method takes a record, but for the `args` of a file
[behind a link](#files-behind-a-link): a call through a handle takes the
arguments its endpoint declares from the entity's match. Each is found under
the name the model gives it, or else under the name it is sent by, and is sent
once, under the latter. For each place an argument travels in, the first of
these that has a value gives it:

| Argument | Given by |
| --- | --- |
| path | the entity's match, its data, the client's `params` option |
| query | the entity's match, the client's `params` option |
| header, cookie | the headers in the call's control, the entity's match, the client's `headers` option |

An argument no source gives is left out. Where a named slot shares its
operation with other endpoints, a call that lacks a required argument fails
with `point_no_match` before any request. A header or cookie argument stands in
for a credential the client sends under the same name, and a query argument
gives way to it, as an argument that a `load` passes does.

A call leaves the match as it was, so the next one sends the same arguments
until `match()` replaces them. A `save()` that asks again for the rest of a
file, and each request of a `send()`, sends them too. The entity's data gives
no query, header or cookie argument, and an operation called without a
handle takes those from its own record alone.

A `range` is `{ start, length }` or `{ last }`, one per call. A range the
server answers with the whole file fails with `binary_range_ignored` unless
`acceptWhole` is set. The control (`ctrl`) takes the caller's `signal`, and a
`progress` callback called with `{ slot, direction, count, total, attempt,
restarted }` at most every 100 ms and once at the end. The callback reports
on the transfer and never changes it: one that throws, or returns a promise
that rejects, is ignored, and the transfer goes on and ends as it would
have. The SDK never awaits it, and a transfer is cancelled only through the
`signal`. The last report comes after `info()` holds the transfer's answer.
An upload reports nothing once its call has ended, even where the transport
still had a read of the source under way. `send()` on an upload session takes
the same callback by the same rule. For an
[upload in parts](#uploads-in-parts), the callback also gets `part`, the
number of the part under way, and `count` counts whole parts. A cancelled or
failed `save` removes its partial file.

`stream()` and `open()` complete the operation when the headers arrive and
hand the body to the caller: `audit`, `metrics` and the explain record see
the exchange, not the reading. The transfer record says the bytes were
handed over (`streamed: true`) and carries no byte count, so `metrics` adds
nothing to its byte totals for it and an `audit` entry has `streamed: true`
in place of `bytes`. The length and the digest are verified on the last
read; a failure there is the SDK's error, with its code and the operation's
message prefix, and reaches no hook. A stream does not resume. Its
`cancel()` lets the response go whether or not a chunk was read, and a
second `cancel()` does nothing more.

A source is built in the caller's code: `client.binary.bytes(data)`, a
`Blob` or `File`, `client.binary.stream(readable, { size })`, or
`client.binary.path(file)`. A string is always content and never read as a
path. A stream source is read once, and sending it again fails with
`binary_source_spent`; nothing buffers it to make it repeatable. Each piece is
taken as the stream gives it, so a program may fill one buffer again for the
next.

The `size` of a stream source is the length of the whole stream. A stream that
breaks while it is sent, or that gives fewer or more bytes than its `size`,
fails the call with `binary_source_refused`. Its request is then cut short, or
is not sent, so that a server does not take a part of the stream for the
whole. To that end, the last of the bytes that `size` states go out when the
stream has ended, and a call waits for a stream that stays open after them. A
stream whose `size` is 0 is read before the request.

A server may answer an upload before it has read the whole of it, and then
close the connection. Its answer is the call's, a success as well as a
refusal, and the rest is not sent. A server that closes at once, rather than
in stages, resets the connection, which can take the answer with it. The call
then fails as one whose connection broke. It does so after any such answer in
`rust`, `c`, and `csharp`, in `elixir` for a stream, and in `swift` on Linux
for a success.

### Files behind a link

Some APIs keep a file elsewhere and answer with a link to it: a signed URL at
a storage service, good for a while. The model says where an operation's
answer holds such a link, as
[`bn.link`](./model.md#files-what-a-project-declares-and-reads). The
`indirect` plugin makes the slot that the link names work as any other:

```ts
const cover = episode.binary('cover')
await cover.save('./cover.png')                                 // fs plugin
await cover.put(content, { args: { size: content.length } })
```

**Targets.** The targets that move files by a link are `ts`, `js`, `go`, `py`,
`php`, `rb`, `perl`, and `lua`. They are also those that send a file to an
[upload session at a link](#an-upload-session-at-a-link), that send an
[upload in parts](#uploads-in-parts), and that wait for
[a file that is not ready](#a-file-that-is-not-ready).

A call runs the operation that hands out the link and then moves the file at
the link's URL, all in one run: each hook fires once, and `PreResult` and
`PreDone` come after the file has moved. The option `args` is a plain object
with the fields that the operation takes beside the arguments it gets from the
match. Where several operations hand out a link to one slot, an action comes
first, then the `load`, then the `create`, and every link that takes the file
itself comes before one that opens an
[upload session](#an-upload-session-at-a-link). A slot whose bytes the API
also answers or takes itself is moved directly, and `args` then has no effect.
There are two exceptions. A `put()` goes by the link where the size of its
source is known and larger than the `bn.max` of the direct write, and where it
is given a token to `resume`.

**Reading.** A `range` goes to the link's URL, and `ifMatch` and `ifNoneMatch`
go to the API with the request for the link. The file may be of any media
type, or its server may state none, unless the link's `media` in the model
names one. With the `digest` plugin, a SHA-256 or SHA-512 digest that the link
states is checked over the whole file.

An action is asked for a link at each call. A link that stands in the record
the entity holds is used as it is while the end that it states is more than a
minute away, or where it states none. A link whose end stood in a header, or
was given as a number of seconds, is asked for again. The record of a `create`
or an `update` may be the only place that holds one: such a link is never
asked for again, and a condition fails with `binary_link_refused`.

A link may be relative to the URL of the answer that holds it. One that starts
with `/` is used as any other. One such as `take.bin` is relative to the path
too, so a link in the record the entity holds is asked for again: the record
may be one of a list, whose URL differs. After a `create` or an `update` the
SDK makes the URL of that operation again from what the entity holds. Where an
argument of its route is missing there, the call fails with
`binary_link_refused`.

**A refused link.** An answer from `400` to `499` at the link's URL, other
than `413`, `416`, and `429`, makes the SDK ask for a new link and try that
one, for a write only where its source can be read again. A second such answer
fails the call: with `binary_link_expired` for a `401`, a `403`, or a `410`,
and else with `binary_link_failed`. `err.status` is the status that the link's
URL answered. A resumed `save()` goes on by the same link, or by a new one
where the first is about to end. The `attempts` option bounds the links of one
call. An answer without a link fails with `binary_link_missing`, which names
the place where the model puts it.

**Writing.** The method is the link's own, else that of `send` in the model,
else `PUT`, or `POST` for a form. Only `PUT`, `POST`, and `PATCH` write a
file. The type is the first of these: the link's own `Content-Type` header,
that of `send`, the source's type, the media type that the model declares for
the slot, and `application/octet-stream`. Where the link states form fields,
or `send` names the part that holds the file, the body is a multipart form:
the fields, then the file, under that name or `file`. A stream passed without
`client.binary.stream()` is read into memory first, within `limit.buffer`.
`digest` fails with `binary_link_refused`, since it sends a header that the
link does not state.

A link in the model can name the operation that ends the upload, as
`complete`. The SDK calls it once the file is there, with the fields that the
answer gave for it. That is a call of its own, with its own hooks, its own
idempotency key, and its own `rbac` rule. The entity takes the answer as its
record only where it is the same record. Where the call fails, `put()` fails,
although the file has moved.

**The link itself.** `link('read')` and `link('write')` move no byte, and
leave the entity's record as it was. They resolve to
`{ url, method, headers, fields, file, expires, complete }`, for a program
that hands the transfer to a browser or to another process. `fields` and
`file` are there only for a form, and `expires` only where the link states its
end. A link that opens an upload session has a `session` in place of the
`method`. Where an operation ends the upload, `complete` holds what that
operation takes, and the program calls it once the file is there:

```ts
const { url, method, headers, complete } = await episode.binary('audio').link('write')
// A browser sends the file to the URL.
await episode.create(complete)
```

Whoever holds the URL can use it, so keep it as you keep a password.

**A link of your own.** `client.binary.link(url, opts)` gives a file at a URL
that the program already holds the methods of a handle, except `link()`:

```ts
await client.binary.link(url, { type: 'image/png' }).save('./cover.png')
```

| Option | Meaning |
| --- | --- |
| `method` | The method of a write, `PUT` unless given. |
| `headers` | Headers to send with the request. |
| `type` | The media type that a read must have, and the type of a write whose source states none. |
| `digest` | The SHA-256 or SHA-512 digest that a read must have. |
| `expires` | When the link ends, as a time or as a number of seconds from now. A later call fails at once with `binary_link_expired`. |
| `session` | The dialect of the [upload session](#an-upload-session-at-a-link) that the URL opens. `method` then has no effect. |

No operation stands behind such a link, so no hook fires and the first refusal
is final. The client's `allow` options hold its calls as they hold `direct()`.
`JSON.stringify` gives `{"binary$":"link"}` for it, never the URL.

**Other features.** [Operation keys](#operation-keys) says how `rbac`,
`allow.op`, `metrics`, `audit`, and `cost` name the call. `allow.method` holds
the method of the request at the link as well as the operation's; a `HEAD`
that reads the offset of an upload session passes where `GET` is allowed. The
deadline of `timeout` holds the request for the link, while `connect` and
`idle` hold the file. The idempotency key goes with the request for the link
alone, and a link asked for again goes under a new key. A `401` at another
origin starts no token refresh in `secrets`, nor does one to a link that
states a credential of its own. A fetch wrapper of your own that adds a header
to every request makes a request to another origin fail with
`binary_link_refused`: that request goes as it was built, or not at all.

### Upload sessions

An entity the model marks as a session (its `session` fact names a dialect,
the operation that appends and the one that reads the offset) is an ordinary
entity: `create` opens it, `load` reads it and `remove` abandons it. A session
of the dialect `parts` names other operations, and has rules of its own for
its requests and its token: see [Uploads in parts](#uploads-in-parts). The
entity also gains three methods:

```ts
const up = await client.Upload().create({ show_id, episode_id, slot: 'audio', size })
await up.send(client.binary.path('./big.wav'), undefined, { progress })
const token = up.token()
await client.Upload().resume(token).send(client.binary.path('./big.wav'))
```

`send(source, opts, ctrl)` reads the offset the server holds, appends from it
in chunks, and after a failed append reads the offset again and carries on,
until the session holds the whole source; it resolves to the entity. Each
offset read and each append is one run of the entity's own operation, so
every hook and feature applies, and each sends the query, header, and cookie
arguments its endpoint declares from the entity's match, as
[a handle](#the-handle) does. The dialect's own headers are the plugin's
to send: a caller never supplies them. A `409` answer is a failed append:
the next append starts from the offset an offset read then states, never from
the `409`'s own header. In a target that
[moves files by a link](#files-behind-a-link), `send()` first waits as long as
a `Retry-After` header on a `429` or a `503` says, `idle` at most. Every
offset the server states is checked: it has to be a whole number within the
size and within what this call has sent. Else `send()` fails with
`binary_session_conflict` (`err.status` is `409`) and never takes the claim.
An append answer must state the offset it reached. With the IETF dialect, an
answer that carries `Upload-Complete` and no offset took the whole append, and
the answer to the final append may carry neither. An offset short of what was
sent is taken as stated: the next append starts from it, and an append the
server takes no bytes of counts as a failure. An answer of `404` or `410` ends
the call with `binary_session_expired`. Bytes, a `Blob`, a string, and a file
source are sent again from any offset; a stream source is read once, so an
append that fails after its bytes left ends the call with
`binary_source_spent`.

`send()` resolves only when the server confirms the upload complete: with
`tus`, an answered `Upload-Offset` equal to the size; with the IETF dialect,
the answer to the final append, which carries `Upload-Complete: ?1`, when
it confirms completion or states the size as its offset without denying
it, and else an offset read that says the upload is complete at the size. `session.attempts`
bounds the whole call as well as the failures in a row: each time the
server moves its offset back behind bytes it acknowledged counts against
it, a later success does not clear it, and the call fails with
`binary_session_conflict` when the count reaches `attempts`. A server's
`max-append-size` below 1024 bytes, while more than that is left to send,
fails the call before any append with `binary_session_conflict`, naming the
limit; a `max-append-size` of `0` is no limit. `send()` lets the caller's
source go on every exit, success included: a stream is returned or
cancelled, and a file's handle closed.

With the IETF dialect, an error that carries `Upload-Complete: ?1` comes from
the resource that the file was for, which refuses it. `send()` fails at once
with that error, and the upload is over: a later `send()` fails with
`binary_session_conflict` before any request, the token holds the status as
`refused`, and `resume()` refuses such a token with `binary_resume_invalid`.
Where the answer to the final append is lost, `send()` resolves on an offset
read that says the upload is complete, which does not say whether the resource
took the file. Parameters on the values of the dialect's headers are ignored.

`token()` returns plain data: the entity, its match (a list or map in it is
left out), the offset, the size, the session URL where the server gave one,
`refused` where the upload was refused, and `sha256`, the base64 SHA-256 of
the bytes the server has acknowledged, where the runtime has SHA-256 and the
source could be hashed from its start. It is a capability, registered as a
secret when it is made, and the SDK writes it nowhere. `resume(token)` returns
a new instance of the entity, ready to send; a token for another entity or
dialect, or one that is malformed, fails with `binary_resume_invalid`. So does
a token whose URL carries a user name or password, is not `http` or `https`,
or is on an origin that is neither the API's own nor a host in `hosts`, and
one whose offset is past its size.

A resumed session takes the same file or refuses it: when the source's size,
the `size` option, the token's size and the size the server states disagree,
`send()` fails with `binary_resume_invalid` before any append, and a source
that can be read from its start is hashed up to the token's offset and
compared with its `sha256`. A stream source cannot be read again, so a stream
resumed at an offset is taken on the caller's word. On a session that was not
resumed, a size disagreement fails with `binary_source_refused`. Every request
of such a session goes to the route the API's definition gives for it, and
none goes to the session URL: that URL is checked and kept in the token, and
never followed. A session whose URL is on an origin other than the
[API's](#redirects-are-followed) is refused before any append unless its host
is in `hosts` (`binary_redirect_refused`), and a `Location` an answer gives on
another origin is registered as a secret as the answer arrives. Without the
dialect's plugin, `send()` fails with `binary_feature_inactive`, naming the
plugin.

### An upload session at a link

Some APIs answer with the URL of an upload session, and a large file goes
there in one append after another. In a target that
[moves files by a link](#files-behind-a-link), `put()` sends a file this way
where the model names the dialect of that session, as the `session` of the
slot's [`bn.link`](./model.md#files-what-a-project-declares-and-reads):

```ts
const content = item.binary('content')
const file = client.binary.path('./big.pdf')                    // fs plugin
try {
  await content.put(file)
}
catch (err) {
  const token = content.token()
  if (null == token) throw err
  await content.put(file, { resume: token })
}
```

It needs the `indirect` plugin and the plugin of the session's dialect:

| `session` | Plugin | Where the file goes |
| --- | --- | --- |
| `graph` | `session-graph` | Microsoft Graph |
| `google` | `session-google` | Google's APIs |
| `tus` | `session-tus` | a server that speaks `tus` 1.0.0 |
| `ietf` | `session-rufh` | a server that speaks the IETF draft "Resumable Uploads for HTTP", revision 16 |

`session-graph` and `session-google` follow what each vendor documents. Their
tests run against a local server that answers so, and neither has been run
against the vendor's own service. `session-google` does not run in a browser,
which hides the answer that states the offset: `put()` fails there with
`binary_feature_inactive`.

The URL is held to the rules of [any link](#files-behind-a-link): the hosts it
may name, the headers and the credential that a request there carries, and
what the other features do with it.

**One call.** A `put()` runs the operation that hands out the link once, with
every request at the URL inside that run. Each hook fires once, and `metrics`
and `audit` record one transfer with all its bytes. The SDK reads the offset
before its first append and again after a failed one, with the checks, the
waits, and the `session.attempts` of [`send()`](#upload-sessions). `retry` may
repeat an offset read, but never an append. Where the API also takes the
slot's file directly, the size decides between the two ways, as for any link.

| `put()` option | Meaning |
| --- | --- |
| `args` | The fields that the operation which hands out the link takes. |
| `ifMatch`, `ifNoneMatch` | A condition on the request for the link. |
| `size` | The size in bytes of a source that does not state its own. Of a longer source, the first `size` bytes are sent. |
| `chunk` | Bytes for each append, in place of `session.chunk`. |
| `resume` | The token of an unfinished upload, to go on from. |

`graph` and `google` need the size before the first request, and `graph` takes
no empty file: the call fails with `binary_source_refused` otherwise. Every
append but the last is a multiple of 327,680 bytes for `graph`, 62,586,880 at
most, and of 262,144 bytes for `google`. The SDK rounds the chunk down to such
a multiple, or up to the first where the chunk is smaller.

**A session that holds bytes already.** An API can hand out a session that
another call began, and its bytes may be those of another file. So `put()`
fails with `binary_session_conflict` before it sends any. Where the session
holds a part of a file, `token()` then answers. Given as `resume`, that token
makes the file follow those bytes, on the caller's word that they are its
beginning. Given to `client.binary.abort()`, it ends the session.

**The answer.** `info()` holds the status, the size, and the `ETag` of the
last answer, and as `answer` the JSON that it held, where that is no more than
64 KiB. The `id` of a new file may stand nowhere else, since the entity takes
nothing from that answer. It is as the server sent it, so it can hold a signed
link of its own.

**The token.** `token()` answers from the first offset read until the file has
arrived, inside `progress` as well. The token is plain data that survives
JSON. It holds the session's URL, so whoever has it can write there: keep it
as you keep a password. It names the entity, the `slot`, and the `match` that
the call used, and it states the `size` and the `offset`. Its `sha256` is the
base64 SHA-256 of the bytes that the session holds, where the runtime has
SHA-256 and the source could be hashed from its start, and its `expires` the
end that an answer stated. In a later run of the program:

```ts
const later = client.Item()
later.match(token.match)
await later.binary(token.slot).put(file, { resume: token })
```

A resumed `put()` asks the API for no link, and takes no `ifMatch` or
`ifNoneMatch`. It reads the offset at the token's URL and goes on from there.
A token of another entity, slot, record, or dialect fails with
`binary_resume_invalid`, and one past its end with `binary_session_expired`,
both before any request. A source that does not begin with the bytes that
`sha256` names fails with `binary_resume_invalid` before any append. A header
that an answer stated for the link is not in the token, so a session that
needs one on each request cannot be resumed.

**An upload that fails.** An answer of `404` or `410` fails the call with
`binary_session_expired` and leaves no token. Where the last bytes had been
sent before it, the file may have arrived, and the message says so. Any other
refusal that outlasts the attempts fails with `binary_link_failed`, and
`err.status` holds the status. The token then stays, as it does where the
operation that ends the upload fails: a resumed `put()` calls that operation
again. The SDK opens no second session by itself.

**Ending a session.** `client.binary.abort(token, ctrl)` sends a `DELETE` to
the session's URL, and the slot then forgets the token. An answer of `404`,
`410`, or `499` counts as ended, and any other refusal fails with
`binary_link_failed`. No hook fires. `write: false` refuses the call, and
`allow.op` holds it as it holds the operation that hands out the link. Google
asks for a `Content-Length` of `0` on that request, which the SDK's own
transport sends; Node's `fetch` leaves it out, so a client whose
`system.fetch` wraps that sends none. The token of an
[entity that is itself a session](#upload-sessions) fails with
`binary_resume_invalid`: that session ends by an operation of its own, such as
`remove()`.

**The link itself.** `link('write')` resolves to
`{ url, session, headers, expires }`, without a `method`, since no single
request sends the file.

**A session of your own.** `client.binary.link(url, { session: 'tus' })` gives
a session's URL that the program already holds the same `put()`, `token()`,
and `info()`. Such a link cannot be read.

### Uploads in parts

Some APIs take a large file as numbered parts, and join them once they are
told that all have arrived. The model marks such an upload as a session of the
dialect `parts`, and names the operations that take a part and complete the
upload: see
[what a project declares](./model.md#files-what-a-project-declares-and-reads).
In a target that [moves files by a link](#files-behind-a-link), its entity has
the three methods of an [upload session](#upload-sessions):

```ts
const up = await client.Multipart().create({ show_id, episode_id, size })
const episode = await up.send(client.binary.path('./big.wav'))  // fs plugin
episode.data()
```

This needs the `session-parts` plugin. Where the API takes each part at a
[link](#files-behind-a-link), it needs `indirect` as well, and where the API
asks for a hash of a part or of the file, `digest`. Without one of them,
`send()` fails with `binary_feature_inactive` before any request.

**The parts.** They go one after another, and each is one run of the operation
that takes it. So are each request for a link and the completion, and every
hook and feature applies to each. What the API asks to hear of a part is the
SDK's to state: its number, its range, its size, and its MD5, SHA-1, SHA-256,
or SHA-512. Any other argument that an operation of the upload takes comes
from the match of the entity, or else from what `create()` was given. One that
the operation requires can come from the record of the upload as well, unless
the match names another upload. A key for idempotency that `create()` was
given goes with that request alone. The sizes that have to agree, the waits,
`session.attempts`, and the release of the source are those of any
[`send()`](#upload-sessions), with a part in the place of an append.

A part that is answered with `408`, `425`, `429`, or a `5xx`, or gets no
answer, goes again, and asks for a new link where it goes to one. A `404` or a
`410` from the API fails the call with `binary_session_expired`. Any other
refusal ends the call at once with the API's error, and the token stays.

**The size of a part.** An API can fix it by its definition or by the record
that opened the upload. Every part but the last then has that size. Else the
`chunk` option of the call gives it, or `session.chunk`, within the limits
that the model states: the least and the most that a part may hold, a number
of bytes that each is a multiple of, and how many parts there may be. A file
that no such size suits fails with `binary_source_refused` before its first
part, and so does an empty file where the API asks for the range of each part.

A part no larger than `limit.buffer` is read into memory, so a stream outlives
the failure of a part. A larger one is sent from the source itself, which has
to be one that can be read again: a stream fails with `binary_source_refused`.

**What `send()` resolves to.** The entity whose record the completion answers.
Some APIs answer with the finished file, which is another entity: `send()`
then resolves to a new instance of that one, and the entity of the upload
keeps its own data. The generated types name the class. Another `send()` of a
completed upload makes no request, and resolves to the same entity.

**The completion.** An API that still joins the parts answers `202` with a
`Retry-After`. `send()` then waits, `idle` at most, and asks again, fewer
times than `session.attempts`. After that it fails with
`binary_session_conflict`, and `err.status` is `202`. A `202` without a time
to wait counts as done.

An API can refuse to complete an upload because it lacks a part. Where it has
an operation that lists the parts it holds, `send()` reads that list after a
`4xx` other than `401`, `403`, `404`, and `410`, sends the missing parts once
more, and completes again. It reads each page of the list that
[`paging`](#paging) finds, and without that feature the first alone. A part on
a page that it does not read goes again. A second refusal fails with
`binary_parts_incomplete`, which names the parts. So does the first one where
the source is a stream, which can give no part but its last again. In every
other case the API's refusal is the error.

**The token.** Beside what the token of [any session](#upload-sessions) holds,
`token()` states `part`, the size of the parts, and `parts`, what the
completion lists of each, such as its number, its entity tag, or its record.
It holds no link. Its match also has what the operations took from the record.
No request asks the API how far the upload has come. So an entity without a
token begins with the first part, and a resumed one goes on after the last
part that its token counts.

**Giving an upload up.** The parts of an upload that is never completed can
cost storage, and the SDK gives none up by itself. Call the operation that
does, such as the entity's `remove()`. `client.binary.abort()` ends a session
[at a link](#an-upload-session-at-a-link) alone. It fails with
`binary_resume_invalid` for the token of an entity, and names that operation.

### What a download must be

A download is refused when its media type is not the one the operation
declares (`binary_type_unexpected`), when it arrives compressed with
`identity` on (`binary_type_unexpected`), when a partial answer is not the
range asked for or the body is not the length declared
(`binary_truncated`), when it passes `limit.buffer` in memory or `size.max`
undeclared (`binary_too_large`), and when an offered SHA-256 or SHA-512
digest does not match (`binary_digest_mismatch`). MD5 and an `ETag` are
never treated as digests.

Only a `200`, or a `206` to a range, carries a file. Any other answer below
`400`, a `304` to a read that sent `ifNoneMatch`, a `204`, a `300` or a
redirect left after the hop limit, fails as the ordinary status error,
`request_status` with `err.status`, before a sink exists, so a `304` to
`save(path, { overwrite: true })` leaves the existing file whole. A
`Content-Range` is read digits only, within a safe integer, and must be the
range asked for: a suffix range needs the total, and no range may end at or
past it. A `{ last }` range is answered by the file's last bytes, all of
them, or by the whole file when it is shorter: a partial answer that holds
fewer of the last bytes than were asked for fails with `binary_truncated`.
A `Content-Length` that is not all digits is undeclared, and one
too large for a safe integer fails with `binary_too_large`. A `Repr-Digest`
or `Content-Digest` that offers SHA-256 or SHA-512 with a value that is not
base64 fails with `binary_digest_mismatch`; of a key given twice, the last
counts. A body that stops before its declared length fails with
`binary_truncated`, the transport's own failure kept as an unseen cause. An
error answer to a file point is read to 64 KiB for its preview, and the
rest is never read.

With `identity: false`, an answer whose `Content-Encoding` names a coding
other than `identity` is taken decoded, and no digest is compared: both
digest fields cover the coded bytes, and the SDK receives them decoded.
`info().digest` then says `{ algorithm, verified: false, reason: 'coded' }`,
and under `digest.required: true` the transfer fails with
`binary_digest_required` before anything is placed. A `Content-Encoding`
listing only `identity`, in any case and any number of times, is no coding.

Two bounds are as follows today, and are open questions. `size.max` bounds a
download of undeclared length only: a declared length, however large, is
taken at its word and checked byte for byte. A transfer that keeps moving,
even one byte inside each `idle` window, runs as long as the server sends:
there is neither a floor on its rate nor a ceiling on its whole duration.

`save` writes a temporary file beside the destination, created afresh with
owner-only permissions, and moves it into place only when the download is
whole. The temporary file's name holds the destination's base name cut to
232 bytes at a character, so every name a destination may have fits. The saved file keeps the temporary file's owner-only mode, also
when it replaces an existing file under `overwrite: true`. It does not
replace an existing file without `overwrite: true` (`binary_exists`), and
never writes through a link or onto a directory (`binary_path_refused`).
`saveInto` uses the server's `Content-Disposition` name only after reducing
it to a base name without control or reserved characters, and refuses one
that is empty, `.` or `..` unless the call gives `name`. `overwrite` applies
only to a name the caller chose: under a name the server gave, `saveInto`
never replaces a file, and fails with `binary_exists` naming that name and
saying it came from the server. The SDK never unpacks, renames by extension or
marks executable what it saves.

The destination's directory must exist and the destination must be absent,
or a regular file with `overwrite`: a link, a directory or a special file,
such as a pipe or a device, is refused before any request. `saveInto` also
removes the line and paragraph separators, every format character (the
bidirectional controls, the zero-width space and the byte order mark among
them) and the dots a name starts with, refuses a name that is only white
space, reads the header parameter by parameter, so that a `filename*` inside
a quoted `filename` value is part of that value and `xfilename` is not
`filename`, reads an extended `filename*` only in UTF-8, and cuts a long
name at a character
so that it fits beside the temporary file's suffix. A failure on the file
system fails with the SDK's code, `binary_path_refused` for the destination
and `binary_source_refused` for a path source, naming the failure's kind
and never a path; so does a caller's stream source that fails while it is
sent, whose own message is not repeated.

### A file that is not ready

An API that has still to make a file can answer `202` with a `Retry-After`
header, which says when to ask again. In a target that
[moves files by a link](#files-behind-a-link), a download then waits that long
and sends the same request again. This holds for the request for the file, for
a `GET` that asks for a [link](#files-behind-a-link) to it, for the request at
the link's URL, and for each request of a [resumed](#resuming-a-download)
`save()`.

The header is read as [`retry`](#retry) reads it. One wait lasts at most
`idle`, or as long as the header says where `idle` is `0`. The waits of one
call are fewer than `attempts`, wherever in the call they come: four by
default, and none where `attempts` is `1`. The call's `signal` ends a wait
with `request_aborted`. The hooks fire once for the call, and see only the
last answer.

A file that is still not ready then fails the call: with `request_status` and
an `err.status` of `202`, with `binary_link_missing` where a link was asked
for, and with `binary_link_failed` at the link's URL. A `202` without a time
to wait fails at once, and so does one to a method other than `GET`, since a
second `POST` could start the work a second time. An upload answered `202` is
complete, but for an append to an
[upload session](#an-upload-session-at-a-link), whose dialect says when the
file is whole.

### Resuming a download

With the `resume` plugin, `save()` survives a body that breaks after its
first byte. It asks again for the rest, with `Range` from the offset written
so far and `If-Range` naming the file's `ETag`, and appends the answer when
it is the rest of the same version. It does so up to `attempts` times in
all, each request passing through `retry`, `timeout` and the other transport
wrappers like the first; `retry` answers a request that fails before its
body, and the resume answers one that fails inside it.

A resume never joins two versions of a file. An answer of the whole file,
because the file changed or the server ignored the range, restarts the
download from zero, truncating what was written, and progress reports
`restarted: true`; with `restart: false` it fails with `binary_changed`
instead. Within one `save()`, a partial answer that is not the rest of the
same version (another or a missing `ETag`, another first byte, another
total, or a range that stops before the end) fails with `binary_truncated`.
Where the first answer declared no length, the file's length is the total
the partial answer declares, or the end of its range where it declares
none, and the body is held to that length. Every partial answer is held to the
checks the first answer passes: a media type the operation does not
declare, or a compressed answer with `identity` on, fails with
`binary_type_unexpected`, and nothing of it is written. A file whose
`ETag` is weak, or that has none, is not resumed: the first failure is
final. The declared length is checked over the whole file.

A `Content-Digest` on a partial answer covers that part: it is compared
with the part's bytes, a mismatch fails with `binary_digest_mismatch`, and
it never marks the file verified. `info().digest.verified` is `true` only
when a digest of the whole file was verified over the whole file: within
one `save()`, the first answer's digest, its state carried across
attempts; from a token, the partial answer's `Repr-Digest`, over the
partial's bytes and the rest. Under `digest.required`, a resume from a token
whose answer offers no digest of the whole file fails with
`binary_digest_required` before anything is placed, and the partial is left
as it was.

On a final failure the partial file is removed, unless the call passed
`keepPartial: true`. Then the call's error carries plain data that resumes
it later, in another client or another process, as `err.resume`:
`{ binary$: 'resume', entity, match, slot, part, offset, size, etag, sha256 }`,
where `part` is the base name of the partial beside the destination and
`sha256` the SHA-256 of the bytes it holds, kept as they were written. It
holds no bytes, no path, and no link that an answer handed out. The token of a
file from `client.binary.link(url)` also holds that `url`, since nothing else
could find the file again: it is as secret as the URL, and a new link to the
same file, signed anew, continues it. `handle.token()` returns the slot's last
one only as a convenience, and a later transfer of the slot does not clear it
unless it resumed that partial. Pass it back as
`save(path, { resume: token })`: a token for another slot or entity, for
another match than the entity now holds, or without a strong `ETag`, fails
with `binary_resume_invalid` before any request. The copy on the error masks a
match value held under a sensitive name, such as a key, and both forms are
accepted. The SDK writes no state file of its own.

A resume from a token opens the partial before any request, never through
a link, and checks the open file: a regular file with one name, of the
process's user where the platform reports one, of the token's offset in
size and with the bytes the token binds. Its `part` must be a partial of
that destination. Anything else fails with `binary_resume_invalid`, and
nothing is written or truncated. The answer is taken only as the
continuation: a partial answer with the token's strong `ETag`, from its
offset, to the end of its size. Any other partial answer fails with
`binary_resume_invalid`, and a whole answer restarts the file only where
`restart` is on; with `restart: false` it fails with `binary_changed` for
another version and `binary_resume_invalid` for the same one. Either way
the partial is left as it was. The file moved into place is checked to be the partial
that was written: one replaced meanwhile is refused and never moved. On a
platform without file identities or a no-follow open, the content hash is
what binds the partial. `stream()`, `pipe()` and `bytes()` do not resume,
and without the plugin a `resume` option fails with `binary_feature_inactive`.

**Recorded state.** `handle.info()` returns `{ status, name, size, type,
etag, digest: { algorithm, verified, reason }, range }`, each where the
answer stated it, for the slot's last completed transfer: a convenience, as
the token is. After a `put()` from memory, `size` is the bytes sent. After one
to an [upload session at a link](#an-upload-session-at-a-link) there can be an
`answer` too. `info()` and `token()` on a slot the entity does not have fail
with `binary_slot_unknown`. During the call the context carries
`ctx.transfer`, with the slot, the direction and the counts, and with
`via: 'link'` for a file behind a link, for any hook to read.

**Ordering.** The feature has no transport role: it runs inside the
pipeline, so `retry`, `timeout` and the other transport wrappers wrap the
requests it makes. The fetch definition carries the transfer as
`fetchdef.transfer`, and a body streamed from a source carries
`fetchdef.reopen` only when every source can be read again.

### Errors

Each refusal has a code of its own, the same in every target that carries
the feature; the HTTP status of an answer the server refused stays on
`err.status`, as for any operation.

| `err.code` | Raised when |
| --- | --- |
| `binary_feature_inactive` | A method or source constructor needs the feature, inactive, or a plugin the SDK lacks; the message names the plugin. Also an offered digest under `digest.required` without the `digest` plugin, and `session-google` in a browser. |
| `binary_denied` | `read: false` or `write: false` refuses a download or an upload of bytes, by the handle or by a plain operation, before any request. |
| `binary_range_invalid` | A `range` that is neither `{ start, length }` nor `{ last }` in whole bytes, before any request. |
| `binary_range_ignored` | The server answered the whole file to a range, without `acceptWhole`. |
| `binary_truncated` | The body is not the length declared, or a partial answer is not the range asked for, or answers a request for the whole file. |
| `binary_type_unexpected` | A media type the operation does not declare, or a compressed answer with `identity` on. |
| `binary_digest_mismatch` | An offered SHA-256 or SHA-512 digest does not match. |
| `binary_digest_required` | `digest.required` is set and no SHA-256 or SHA-512 digest is offered. |
| `binary_too_large` | Past `limit.buffer` in memory, or past `size.max` with no declared length. |
| `binary_exists` | `save` or `saveInto` onto an existing file without `overwrite`, or `saveInto` under a name the server gave. |
| `binary_path_refused` | A link, directory or special file at the destination, a `saveInto` directory that does not exist, or no usable filename. |
| `binary_source_spent` | A stream source sent a second time, or a stream body whose request failed, or was refused for its access token, and that has no fresh copy to send again. |
| `binary_source_refused` | A path that is not a readable file or changed size, or a path source that is no longer the file it named (another file, or not a regular file), a stream that failed while it was sent or gave more or fewer bytes than its `size`, a stream or path source in a form body, a digest asked for over a stream, a size that disagrees with an upload session's, a source that the session's dialect does not take, a file that no size of a [part](#uploads-in-parts) suits, or a stream in parts larger than `limit.buffer`. |
| `binary_resume_invalid` | A token that does not fit: slot, entity, record, `ETag`, the partial file (a link, a second name, another size or other content), another destination, or an answer that is not its continuation. For an upload session, a token for another entity, slot, record, dialect or origin, or of an upload that was refused, one whose parts do not add up to its offset, or a source that is not the file the session holds. Also a `resume` option for a slot that no session writes. |
| `binary_changed` | Under `restart: false`, the file changed between attempts of a `save()`, or since a token's partial was kept. |
| `binary_session_conflict` | An upload session stated an offset past the size or past what was sent, left out the offset it reached, did not confirm completion, marked the upload complete before its last byte, moved its offset back more often than `session.attempts` allows, limits appends below 1024 bytes, or answered a part without what the completion lists of it. Also a `send()` on an upload that was refused, and a session at a link that held bytes before the call sent any. `err.status` is `409`, or `202` where the API still joins the parts of an [upload](#uploads-in-parts) after the last wait. |
| `binary_session_expired` | The upload session answered `404` or `410`, or its token is past the end that it states. |
| `binary_parts_incomplete` | The API refused to complete an [upload in parts](#uploads-in-parts), and the list of those it holds lacks the ones that the message names. `err.status` holds the status of the refusal, and `err.cause` the refusal. |
| `binary_sink_required` | `pipe()` given neither a `WritableStream` nor a function. |
| `binary_redirect_refused` | A redirect the transfer may not follow; see [A file transfer and other origins](#a-file-transfer-and-other-origins). |
| `binary_slot_direction` | The slot is not read or not written in the way asked, by its own endpoints or by a link. |
| `binary_link_missing` | The answer that should hand out the link to a file, or the record that the entity holds, has none where the model says that it stands. |
| `binary_link_expired` | The link's URL answered `401`, `403`, or `410`, for a new link as well, or the link is past the end that `client.binary.link()` was given. |
| `binary_link_failed` | The link's URL answered with another status than the file's, or an upload session there kept refusing what was sent or could not be ended; `err.status` holds the status. |
| `binary_link_refused` | A link that the transfer does not use, for its URL, its host, its method, or its `session`, or a call with an option that no request at a link can carry. |
| `request_aborted` | The caller's signal cancelled the transfer; a `save` removes its partial file. |

Each generated SDK ships suites that drive most of these refusals case by
case. In `ts` and `js`, the binary suite is
`test/feature/binary/Binary.test.ts`. Beside it, `Link.test.ts` drives those
of a link and `LinkSession.test.ts` those of an upload session at one, in an
SDK with the `indirect` plugin, and `PartsSession.test.ts` those of an upload
in parts, in one with `session-parts`. `LinkCorpus.test.ts` and
`PartsCorpus.test.ts` run the cases that the project's shared corpus,
`.sdk/test/test.json`, holds for them, and skip a section that the corpus
lacks. The guide [Move files with a generated SDK](../how-to/move-files.md)
shows each method in use, and
[Files in the entity model](../explanation/files-in-the-entity-model.md)
explains the rules behind them.

## `hmac`

> Request signing: each attempt carries an HMAC of the request, keyed by
> the client's secret

Some APIs authenticate each request by a signature rather than by a
credential sent as it is. The client hashes parts of the request, among
them a nonce, a timestamp and a hash of the body, keyed by a shared secret,
and sends the result in a header. The API recomputes it, and refuses a
request whose signature does not match or whose nonce it has seen.

**Where the scheme comes from.** The format is part of the API, not of
the feature. The project's apidef guide declares the scheme, apidef
records it in the model with an `hmac` block, and the generator compiles
that block once into the generated config. The generator reads it from
`main.kit.info.security`, or among its `alternatives`, which it derives
from `main.kit.info.scheme` where apidef 9 built the model; see
[`main.kit.info`](model.md#mainkitinfo-from-apidef). The feature has no format of its own.

| `hmac` key | Values | Meaning |
| --- | --- | --- |
| `header` | a header name | Where the signature is sent. |
| `value` | a template | The header's value. It must name `{signature}`. |
| `sign` | a template | The text that is signed. It must not name `{signature}`. |
| `digest` | `sha256`, `sha512` | The hash the HMAC uses. |
| `key` | `utf8`, `hex`, `base64` | How the `key.secret` option is read as the key. |
| `output` | `hex`, `base64`, `base64url` | How the signature is written. |
| `body` | `{ digest, output }` | The hash of the body, and how it is written. |
| `nonce` | `{ bytes, output }` | How many random bytes a nonce has, and how they are written. |
| `time` | `unix`, `unixms`, `iso` | How the timestamp is written. |
| `path` | `path`, `path+query` | What `{path}` stands for. |

A template's tokens are `{method}`, `{path}`, `{query}`, `{host}`,
`{contenttype}`, `{nonce}`, `{timestamp}`, `{bodyhash}`, `{id}` and
`{signature}`. Generation fails, naming the scheme, on a token outside that
set, on braces that do not pair, and on a value the table does not list.

**Credentials.** The `key.id` option is the key id, which `{id}` sends, and
the `key.secret` option is the key, or the options named for the scheme
where several schemes sign. A live request without both fails with
`hmac_credential`, naming the option that is not set. Where the project sets `main.kit.config.auth.required`,
a client built outside test mode without both is refused at construction
instead, as any client of a credential scheme is there. With
[`secrets`](#secrets) active, the signer takes each of the two as the chain
resolves it, asked by the option's id, and the option where the chain has
none.

**Choosing the scheme.** The `auth.scheme` client option names the set of
schemes the client sends, as [the model reference](model.md#mainkitinfo-from-apidef)
describes: a scheme the API sends alone by its declared name, schemes sent
together by their names joined by `+`, or a kind that only one scheme has.
Without it, the set of the server the client chose decides, the first
server's when the client gives neither a `server.name` nor a `base`, else the
first set whose every option holds a value, and else the API's first set. A
client whose set signs is refused at construction unless the feature is
active, outside test mode, only where the project requires its credential.
Elsewhere such a client is built, and sends its requests unsigned.

**The message of a refusal.** A `401` or `403` to a signed request reads as
the server sent it: the feature writes the signature on each attempt, after
the auth step, so that step places nothing and decides nothing. A request
that went unsigned because the feature is off ends by naming it, unless the
client's `secrets` or `station` feature is active:
`request: 401: Unauthorized: the hmac feature is not active`.

**Seam:** transport, in the `sign` role (see
[The signer](#the-signer-transport-sign)). Each attempt that reaches the
transport is signed with its own nonce and timestamp, onto a copy of the
request that no diagnostic reads.

**Bodies.** A JSON, form, text or byte body is hashed as the transport sends
it, after the SDK has serialised it. A stream or a multipart body is
refused with `hmac_body`, naming its kind, because hashing it would mean
buffering it; the request is not sent. A file is no exception: one given as
bytes is hashed as it is sent, and one the SDK reads while it sends, from a
stream or a path source of the [`binary`](#binary) feature, is a stream body
and is refused. So is every append of an upload session, whatever it is cut
from, but for one that goes to another origin by
[a link](#an-upload-session-at-a-link), which is not signed. A
[part](#uploads-in-parts) that `limit.buffer` holds is bytes, and is signed
where it is the whole body. In a form it is refused.

**The body's type.** Where a template names `{contenttype}` and the
request sets no `Content-Type`, the signer sets the type the target's HTTP
client would send with the body, then signs it, so the request carries the
type its signature covers. In `ts` and `js` that is a `Blob`'s own type,
`text/plain;charset=UTF-8` for a string, and
`application/x-www-form-urlencoded;charset=UTF-8` for `URLSearchParams`; in
`csharp`, `application/json; charset=utf-8` for a string; in `rb` and `php`,
`application/x-www-form-urlencoded` for a string; in `perl`,
`application/octet-stream` for a body that is not empty; in `elixir`,
`application/json` for a body that is not empty, sent with `POST`, `PUT`,
`PATCH`, or `DELETE`; in `swift`, `application/json` for a string and
`application/x-www-form-urlencoded` for bytes sent with `POST`. The clients
of the other targets add no type, so there a body without one is signed
with none.

**Pinning a signature in a test.** In test mode the client options
`system.now`, in seconds since the epoch, and `system.nonce`, a string,
replace the clock and the nonce, so a test can assert an exact header. Outside test
mode both are ignored. A test client without its credentials sends its
requests unsigned.

| Option | Default | Meaning |
| --- | --- | --- |
| `active` | `false` | Enable the feature. |

| Error | When |
| --- | --- |
| `hmac_credential` | A live request has no key id or no key, as with `secrets` active and no `key.secret` option. |
| `hmac_secret` | The `key.secret` option does not decode as the scheme's `key` says. |
| `hmac_body` | The request's body is a stream or multipart. |

Each is the operation's error, counted under `refused` in `client._hmac`.
The signature's header is masked by name in everything the SDK emits, as a
credential header is. One refusal comes at construction instead:
`hmac_digest`, when the target's signer does not carry the digest the chosen
scheme uses, which `rust`, `c`, `cpp`, `swift`, `ocaml`, and `lua` can
meet, since they sign with SHA-256 alone.

**Redirects.** Where the SDK follows a redirect itself, it signs each hop
again, with a new nonce and timestamp, over the hop's own method, path, and
body, but only while every request of the chain is on the first request's
origin or on the [API's origins](#redirects-are-followed). A hop off them goes
unsigned and without credentials, and so does every later hop, even one that
comes back. Where the hop never reaches the SDK, nothing signs it again: it is
sent with the signature of the request that drew it, and an API that verifies
it refuses the hop. That is so in a browser, which follows a redirect without
showing it to the SDK, and in `cpp`, `ocaml`, and `zig`, whose requests go
through the fetch the client is given, which follows redirects on its own.

**Applicability:** `needs: { sign: true }`. Every bundled target provides
`sign`; the language pack's targets gain it when the pack is updated, and
a client of a signing scheme in a target without `sign` sends its key id as
a bearer credential.

## Combining features

The features are designed to compose, and a few combinations are worth
naming.

| Goal | Features | Why |
| --- | --- | --- |
| Survive a flaky API | `retry` + `timeout` + `idempotency` | Bounded attempts, bounded waits, and writes that de-duplicate. |
| Stay inside a quota | `ratelimit` + `cache` + `paging` | Fewer calls, and the ones you make are paced. |
| Production observability | `telemetry` + `metrics` + `audit` | Traces to correlate, counters to alert on, records to keep. |
| Diagnose an integration | `debug` + `log` | A redacted trace buffer, and full detail while you are looking. |
| Test resilience offline | `test` + `netsim` + `retry` | Scripted failures over a mock API, with injectable clocks. |
| Enterprise deployment | `proxy` + `clienttrack` + `rbac` | Egress through the corporate proxy, identifiable traffic, local policy. |
| Know what it costs | `cost` + `audit` | Spend per operation and per actor, with an audit record beside it. |
| Stop a runaway agent | `cost` + `retry` + `timeout` | A spend cutoff around bounded, bounded-wait attempts. |
| Retry a signed write | `idempotency` + `retry` + `hmac` | One idempotency key across the attempts, and a fresh signature on each. |

Two ordering rules cover most of it: `test` first, because it is the base
transport, and the wrapping features in the order you want them to nest.

## Language parity

Every bundled language target implements every feature. The behaviour, the
option names, and the recorded state are the same across languages; only
syntax and idiom differ,
including how an error reaches the caller (see
[Idiomatic error returns](./hooks.md#idiomatic-error-returns)).

Each target also ships a cross-feature test suite exercising the features
its project selected, so parity is enforced by tests rather than asserted
in prose. `target add` copies source only for features the model selected,
so a project that asked for `retry` alone does not carry the other
twenty-one. See
[Trimming the feature set](../how-to/add-a-feature.md#trimming-the-feature-set).

### How parity is proved

A cross-feature suite written per language proves each language against
itself. What proves them against *each other* is the **shared corpus**:
language-neutral cases in create-sdkgen's
`project/standard/.sdk/test/feature/<name>.aontu`, compiled into the
`test.json` that ships with every project, and executed by each target's
own runner against a real generated SDK.

That is the same route the primary utilities take, and it is deliberately
not a harness: the feature is an ordinary class in ordinary compiled
source, built through the generated config, installed by the generated
constructor, and driven by a real entity operation. What is asserted is
what ships.

A case is entirely data. It names the ordered feature list, the options of
each feature, the client's own options, the scripted transport responses,
the operations to run, any raw request to send in place of one, what the
transport must receive, and the expected subset of `client._<name>`. The one thing each language writes for itself
is the few lines that turn scripted responses into a fetcher, and the
function it passes where a case writes `#SINK` for a callback option, which
keeps every value the feature hands it so the case can list them. Two
things are therefore out of reach and are covered per-language instead: a
function whose own behaviour is the subject (an injected clock or a custom
logger), and anything about a language's own idiom.

Eight targets run the corpus today: `ts`, `js`, `go`, `py`, `rb`, `php`,
`perl` and `java`. The cases script the transport through
`options.utility.fetcher`, the documented seam, so a target that ignores it
cannot run a case at all.

That seam exists exactly where the options container is dynamically typed.
`lua`, `elixir`, `clojure`, `csharp`, `kotlin`, `scala` and `dart` carry
options in a map that holds any value, so a key naming a real utility member
replaces it there (`swift` honours `fetcher`, whose type it can name). In
`rust`, `c`, `zig`, `ocaml` and `cpp` the options are a CLOSED value union
whose only function shape is the struct library's own, so no caller can put a
transport into them at all - c's header says plainly that widening a
general-purpose struct library to hold SDK objects would be wrong. For those
five the transport seam is `system.fetch` or a transport feature, and it is a
design boundary rather than an omission.

Running the corpus found defects every prior test had passed over, and it
found them in each language it reached. In ts and js, a `TypeError` in
place of the SDK error on **every** pipeline short-circuit, and a refused
operation counted as a call by `cost`. In php, an `actor` the control
object never carried, so per-actor attribution silently read
`anonymous` for both `cost` and `audit`, and an error `status` assigned as
a dynamic property, deprecated in PHP 8 and fatal in PHP 9, on every error
path. In seven targets, an `options.utility` override that was shelved in a
map nothing read. All are fixed.

## See also

- [Add a feature](../how-to/add-a-feature.md) — install one, or author your own.
- [Operation pipeline and feature hooks](./hooks.md) — the hook contract.
- [The operation pipeline](../explanation/operation-pipeline.md) — the concepts.
- [Simulate network conditions](../how-to/simulate-network.md) — `netsim` in practice.
- [Model schema → features](./model.md#mainkitfeaturename) — the model fields.
