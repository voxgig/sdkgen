# Design: credentials held in memory

Status: **investigated, not to be built** (2026-11-29). Issue #274, decision
D43 of `docs/design/issues-2026-12-plan.md`. No implementation follows from
this note. It recommends three smaller changes instead, at the end.

## The question

Issue #274 proposes that a generated SDK hold every credential XOR-masked
under a random key drawn per client instance, and unmask a value only at the
moment it is placed on a request. A credential that escapes through a route
`clean` does not cover would then escape masked. The question is what that
buys, in each of the twenty bundled targets and the three packaged ones,
beyond what `clean` (ADR-003) and the registry move of #491 already give, and
at what cost.

The short answer: it buys little against the threats it names, because the
plain value it masks is one copy among several that it cannot reach, and
every unmask makes another. The rest of this note shows where those copies
are.

## What `clean` and the registry move already give

`clean` is a choke point on egress. Every route that leaves the pipeline
passes through it: the error's message, stack, result and spec, the explain
record, the default serialisation of the context, the error and the client,
and every record a diagnostic feature emits. It masks by value (a registry of
every credential the SDK received, with its base64, percent-encoded and
JSON-escaped forms) and by key name (`clean.keys`, by normalised
containment). Inside the pipeline data stays raw on purpose: a hook reads the
real header so it can add its own.

The registry move (#491, D2 of the plan) took that registry out of the
options. It is now held on the client's root context as `cleancfg`, built in
`makeOptions` before validation and inherited by every child context:

- ts: `MakeOptionsUtility.ts` builds it with `makeCleanConfig` and sets
  `ctx.cleancfg`; `Context.ts` inherits it from the base context;
  `cleanConfig` in `CleanUtility.ts` reads it.
- c: `make_options.c` builds it with `clean_make_config` and sets
  `ctx->cleancfg`; `core/context.c` inherits it; `clean.c` reads it through
  `config_block`.

Every bundled target refers to `cleancfg` (or its spelling) in its
templates. So `client.options()` returns the caller's options and nothing
the registry holds.

Several of the routes the issue lists are already closed by these two:

| Route in #274 | State today |
| --- | --- |
| Serialising the client object | Closed. In ts the client's `toJSON` returns `{ name }`, `toString` and `inspect.custom` print that, and `_options`, `_rootctx` and `_features` are non-enumerable (`Main.fragment.ts`). |
| `entity.match()` with a query credential (#254) | Closed. The match leaves out the parameter `prepareAuth` placed, in every target, and the sweeps read it back raw. |
| `client.options()` | Raw by decision: ADR-003 names it the documented way to read the credential back. Since #491 it carries no registry. |
| A project hook that emits without `clean` | Open, and masking would not close it: the hook sees the raw spec, whose header holds the unmasked value. |
| A debugger, Xdebug, a heap snapshot, a core dump | Open. These read memory, not output. The rest of this note is about them. |

## Where a credential sits in memory today

Five places hold a credential the SDK knows about, and the language runtime
adds its own copies to each.

**The options.** The caller's `apikey`, `secret`, any option under a
sensitive key name, and the proxy URL with its userinfo (ts reads it from
`feature.proxy.url`, or from `HTTPS_PROXY` in the environment,
`ProxyFeature.ts`). `makeOptions` clones the caller's map, but a clone of an
immutable string in ts shares the string, so the clone adds no bytes.

**The registry.** Each value plus up to three encoded forms, sorted longest
first (`forms` and `cleanAdd` in ts, `forms` and `clean_add_cfg` in c). It
is append-only: nothing ever removes an entry. With the secrets feature's
exchange on, every access token the client has bought stays in the registry
for the life of the client, so a stale token stays masked if it turns up in
later output.

**The secrets feature.** Where the resolved or bought credential lives
differs by target, which is a parity finding of its own:

- ts, js and py write it into the live options map: ts and js assign
  `this._client._options.apikey` in `SecretsFeature`, and py assigns
  `self._client.options["apikey"]` in `secrets_feature.py`. Since ts's
  `options()` returns `struct.clone(this._options)`, a ts client with the
  exchange on returns the bought access token from `client.options()`.
- go, java, kotlin, scala, swift, csharp, php, rb, lua, perl, elixir, ocaml,
  rust, c, cpp, zig and clojure hold it in a field of the feature (`cred` or
  `_cred`; c's `SecretsFeature.cred` is commented "injected at the seam,
  never written into the options map"), and read the caller's `apikey`
  from the options only as a starting value.

**The request.** `prepareAuth` (generated per target as
`PrepareAuth_<lang>.ts`) reads `apikey` from the options and writes it into
the spec: a new header string such as `prefix + ' ' + apikey` in ts, a
query parameter, or a cookie. For HTTP Basic it composes
`base64(apikey:secret)` on every call and registers the result. The
transport then copies the header or URL into its own buffers.

**The caller.** The value the caller passed is the caller's: an environment
variable, a configuration object, a string literal. The SDK cannot mask or
release it.

Then the runtime. No bundled target zeroes a credential anywhere: a search
of every template tree for `zeroize`, `explicit_bzero`, `SecureZeroMemory`,
`memzero`, `SecureString` and `GuardedString` finds nothing outside the
vendored libraries. And c's runtime header states a never-free discipline
for the pipeline (`core/sdk.h`, "MEMORY MODEL"): values are retained, never
released. In c, then, every header string, every Basic composite and every
encoded form a request or a `clean` call built stays on the heap until the
process exits.

## What a memory read or a heap dump would expose

A reader with the process's memory (a debugger, a V8 heap snapshot, a JVM
heap dump, a core file) sees today, for an SDK with a header credential
after one request:

- the caller's string, wherever the caller keeps it;
- the same string in the options and as the first entry of the registry,
  plus its base64, percent-encoded and JSON-escaped forms;
- the header value built for that request, and the transport's copy of it;
- with the exchange on, the refresh token in the feature and every access
  token bought, in the registry.

With masking as #274 describes it, the reader sees the key and the masked
values beside it, plus everything in that list the SDK does not own. The
issue concedes the dump case already: a full dump captures the key with the
masked value. What remains is a partial capture that takes the options but
not the key, which is the serialisation route `clean` and the client's
`toJSON` already cover.

There is a sharper problem. In every managed runtime the unmask produces a
new immutable string, so a masked store creates a fresh plain copy on every
request, where today one shared string serves them all. Between collections,
masking can leave more plain copies in a heap snapshot than there are now.

## What masking would and would not change, per language

| Targets | Strings | What masking could promise |
| --- | --- | --- |
| ts, js | Immutable; one V8 heap. A closure or `#private` field hides the key from code and serialisers, not from a heap snapshot. | Nothing against a snapshot. Each unmask adds a string. |
| py | Immutable `str`; no private attributes. HTTP clients take `str` headers. | As ts. |
| rb, php, perl | Mutable or copy-on-write scalars, copied on assignment; Xdebug writes frame arguments onto exceptions (handled in the PHP sweep). | Masked at rest; copies on every use. |
| lua | Immutable and interned: Lua 5.4 interns every short string (40 bytes or fewer), which covers most API keys. | Nothing for a short key: the plain value is in the string table once it exists. |
| java, kotlin, scala, clojure | Immutable `String` on a compacting GC, which can leave the bytes of a moved object behind. A `char[]` can be zeroed, but HTTP clients take `String` headers. | Cannot promise erasure. |
| csharp | Immutable `string`, compacting GC; `SecureString` is not recommended by its own platform for new code. | Cannot promise erasure. |
| go, swift, elixir, ocaml | Immutable or value-typed strings; ocaml's minor collection copies live values to the major heap. | Cannot promise erasure. |
| rust, cpp, zig | Owned buffers that could be zeroed on drop, but the options are a closed value union that copies strings in and out (rust's secrets feature returns `Value::str(cred.clone())`; zig's `cred` is a `[]const u8`). | Erasure of the store only, after an audit of every copy. |
| c | Could zero buffers; the pipeline never frees them. | Nothing until the memory model changes. |
| dart, haskell, lean (packaged) | Not checked out here; not verified. dart and GHC strings are immutable, and lean's are reference-counted values. | Presumed as the managed rows. |

The four targets that could make a real promise (rust, cpp, zig, c) are
those whose options are a closed union with no slot for an opaque handle
(question 3 of the issue), so the masked store would live beside the options
there, as the registry does. Even in those four, the request and its
transport copy the plain bytes into buffers the SDK does not own.

## The registry (question 1 of the issue)

`clean` finds a credential by substring search over what leaves
(`cleanString` in ts, its counterpart in c), so it needs each form in
searchable form. The two options the issue names:

- **Unmask on every `clean` call.** Every egress (each error, each log line,
  each explain record) materialises every registered form in plain. That is
  more plain copies than holding them, and in c every one of them is kept.
- **Store something searchable that is not the value.** A keyed digest of
  each form with its length, and a scan that digests every window of each
  registered length in each egress string. That is one keyed hash per
  character per distinct length: for a 1 KB error message and eight forms,
  about eight thousand digests per string, against eight substring searches
  now. It rewrites the most-tested function in twenty-three ports and the
  case table `ts/test/clean.test.ts` pins.

Neither is attractive, and the second exists only to protect a list whose
plain counterpart already sits in the options.

## Cost

**Per operation.** The XOR itself is negligible beside a network request.
The cost is the extra plain copy per unmask in the managed targets, above,
and in the registry the cost of whichever search replaces substring
matching.

**Parity.** Six surfaces in every target: the store and key on the client
(`Main.fragment`), registration in `make_options`, the read in
`PrepareAuth_<lang>`, the secrets feature's credential and refresh token,
the proxy feature's URL, and `clean`'s registry. That is about 140 file
changes across twenty-three targets, plus a second sweep per target that
reads the stored state from outside and finds no plain value (question 5),
with its negative control. Outside rust, cpp, zig and c, the sweep could
not assert what the change set out to prove, because the runtime keeps
copies the sweep cannot see.

**The contract.** Question 2 of the issue: `client.options()` returning the
masked form or a handle breaks the documented way to read a credential back
(ADR-003, Consequences). Keeping it raw means a caller who prints it prints
the key, which is the first route the issue lists.

## Alternatives

**Shorter-lived credentials.** The secrets feature already exchanges a
refresh token for access tokens (`exchange` in
`model/feature/secrets.aontu`), buys another on a 401, and in every target
sends its exchange request without following a redirect. A captured access
token is then worth its lifetime. This exists, is ported everywhere, and is
covered by each target's secrets suite. The refresh token is still held, in
the feature, for the life of the client.

**Keeping the credential out of the process.** The explanation of secret
redaction already names a broker that replaces the key with a placeholder:
the SDK then holds no credential to dump. Of every option in this note, it
alone defeats a memory read, and it costs the SDK nothing, since #491 means
the placeholder is all `client.options()` and the registry see.

**OS keychains.** The vendored sekreto has no keychain provider. Its
plugins are `aws`, `azuresecrets`, `boru`, `doppler`, `gcpsecrets`,
`hashicorp`, `httpjson`, `infisical`, `minivault`, `onepassword` and
`secretspec`, and its built-in providers read the environment, a dotenv
file, a file and memory. A keychain provider (macOS Keychain, libsecret,
Windows DPAPI) would keep the long-lived credential out of environment
variables and dotfiles at rest. In memory it is a credential like any other
once resolved. It is an upstream sekreto change, then a re-vendor.

**`memfd_secret` and locked pages.** Linux 5.14 and later can map memory
the kernel hides from other processes and from core dumps. Only c, cpp,
rust and zig could use it directly, only on Linux, and the bytes still go
through the request and transport buffers. It would make four targets
diverge from the other nineteen for a partial gain.

## Recommendation

Do not build per-instance XOR masking. Against the routes `clean` does not
cover it protects one copy of a value whose other copies it cannot reach,
in the caller, the request, the transport and the runtime, and in most
targets it adds a plain copy on every request. A full dump defeats it by
the issue's own account, and a partial capture of the options is the
serialisation route `clean` already covers. The prototype the issue
proposes would measure `clean`'s speed and the canary sweep, neither of
which is the deciding question: the deciding question is the threat model,
and that is settled above without a prototype.

What the note recommends instead, each its own small issue:

1. **Parity: the secrets feature writes into the options in ts, js and py.**
   Move the resolved and bought credential into a field of the feature, as
   the other seventeen bundled targets hold it, so that `client.options()`
   returns what the caller set, as the secret-redaction explanation states.
   Pinned by a secrets-suite case that runs the exchange and finds the
   bought token absent from a serialised `client.options()`.
2. **State the threat model.** Add an edge to the secret-redaction
   explanation: `clean` governs what the SDK emits, and a reader of the
   process's memory is out of its scope. Point that reader at short-lived
   tokens through the exchange and at a broker that keeps the credential
   out of the process.
3. **Upstream: a keychain provider for sekreto**, then a re-vendor at the
   next checkpoint, for credentials at rest.

The registry's growth with every bought token is a decision to keep, not a
defect: a token that has expired can still appear in a later error, and the
registry is what masks it there.
