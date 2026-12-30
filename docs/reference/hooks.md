# Reference: operation pipeline and feature hooks

This is the authoritative list of hooks a feature can implement. The
runtime source of truth is the base feature class shipped with each
target (TypeScript: `ts/project/.sdk/tm/ts/src/feature/base/BaseFeature.ts`).
For the concepts behind it, see
[The operation pipeline](../explanation/operation-pipeline.md), and for
what the shipped features actually do with these hooks, see
[the feature catalogue](./features.md).

> Hooks are only **one** of the two seams a feature can attach to. A
> feature that declares `transport: 'wrap'` also replaces the transport in
> `init()`. Most wrapping features dispatch no hooks at all; `cost` does
> both. See [The transport seam](#the-transport-seam) below.

## Hook groups

### Lifecycle

| Hook | Fires |
| --- | --- |
| `init(ctx, options)` | When the feature is initialised. |
| `PostConstruct` | After the SDK client is constructed. |
| `PostConstructEntity` | After an entity instance is constructed. |

### Entity state

| Hook | Fires |
| --- | --- |
| `SetData` | When entity data is written. |
| `GetData` | When entity data is read. |
| `SetMatch` | When entity match criteria are written. |
| `GetMatch` | When entity match criteria are read. |

### Operation pipeline (in order)

Each stage hook fires before its step runs, so it can read what the earlier
steps built and nothing of its own step yet.

| Hook | Fires before | What the context holds |
| --- | --- | --- |
| `PrePoint` | Endpoint resolution | The operation, its arguments and the entity's match and data. No point yet. A hook may refuse the call by placing an error in `ctx.out.point`, as `rbac` and `cost` do. |
| `PreSpec` | Building the HTTP spec | The resolved point. No spec yet: a hook cannot read the URL, method or headers here. |
| `PreRequest` | Sending the request | The spec, with URL, method, headers, query and body, and the auth step's mark in `ctx.out.credential`: whether it put a credential on the request, absent where the client's `secrets` or `station` feature is active. Not the wire response: `ctx.out.request` is set by the step that follows. |
| `PreResponse` | Parsing the response | The transport's answer in `ctx.out.request`, and the fetch definition it was handed in `ctx.out.fetchdef`. |
| `PreResult` | Extracting result data | The parsed response: the body as `result.body`, and as the text it was parsed from as `result.text`. |
| `PreDone` | Returning to the caller | The result, or the error the call failed with. Runs once on every exit. |
| `PreUnexpected` | (on a failed operation) | The error, in `ctx.ctrl.err`. Fired once per failed operation: for the SDK's own error, and when an exception or panic escapes the pipeline. |

Where the model gives a plain path to the record, `result.resdata` is the
record inside `result.body` itself, not a copy of it. A hook that writes into
one writes into the other, except in PHP, whose arrays are values. What it
writes reaches the entity.

In a target whose calls take values of any type, what a hook sets goes out as
what a call passes: the record in `ctx.reqdata`, the match in `ctx.reqmatch`, and
the call's own headers at `PreSpec`, and the query and the path parameters of the
spec at `PreRequest`. So a date goes out as its ISO 8601 text, and a set as a
list. A header that a hook writes into the spec's own headers can reach the
transport as it is, so write its text there. What a call passes and what a hook
sets both fail the call when they have no text, with the code
`request_param_encode`.

A `PreRequest` hook that writes a header whose value is new for each call adds
the header's name to the list in `ctx.out.percall`, as `clienttrack` and
`telemetry` do. The `cache` feature then leaves that header out of
[its key](./features.md#the-store-and-the-key), where it would keep any two
calls from sharing an answer.

`PreDone` runs on every exit path, as a `finally` does: after a success,
after an HTTP error, after a hook refuses the call at `PrePoint`, after a
step fails, and after a hook throws. On a path that reaches it in order,
such as an HTTP error, it runs before `PreUnexpected`. On a path that
leaves earlier, such as a refusal or a throw, it runs last, after
`PreUnexpected`. What a hook throws from such a late `PreDone` replaces the
error on its way out, cleaned.

```
PrePoint → PreSpec → PreRequest → PreResponse → PreResult → PreDone
                                                              │
                                        (failed result) → PreUnexpected

any stage: refusal, failed step or throw → PreUnexpected → PreDone
```

These are the hooks the base schema lists for a feature, and
`voxgig-sdkgen package check` reports a feature hook outside them as an
error. The schema also lists `PreTarget` and `PostOperation`, which no
target fires.

## Which shipped feature uses which hook

The features that ship with the generator, and the hooks each one declares.
An empty row means the feature works at the transport seam instead.

| Feature | Hooks |
| --- | --- |
| `rbac` | `PrePoint` |
| `validate` | `PreSpec`, `PreDone` |
| `metrics` | `PrePoint`, `PreDone`, `PreUnexpected` |
| `telemetry` | `PrePoint`, `PreRequest`, `PreDone`, `PreUnexpected` |
| `idempotency` | `PreRequest` |
| `clienttrack` | `PostConstruct`, `PreRequest` |
| `paging` | `PreRequest`, `PreResult`, `PreDone` |
| `streaming` | `PreResult` |
| `debug` | `PrePoint`, `PreRequest`, `PreResponse`, `PreDone`, `PreUnexpected` |
| `audit` | `PreDone`, `PreUnexpected` |
| `cost` | `PrePoint`, `PreDone`, `PreUnexpected` (**and** wraps the transport) |
| `log` | every lifecycle, entity-state and pipeline hook |
| `test` | every lifecycle and pipeline hook (plus the base transport) |
| `retry`, `timeout`, `ratelimit`, `cache`, `proxy`, `netsim` | none — transport seam |
| `hmac` | none — transport seam, innermost (`sign`) |

`cost` is the one bundled feature that uses both seams: it wraps the
transport to price every HTTP attempt, and hooks the pipeline to enforce a
budget before the call and attribute the spend after it.

## The transport seam

A feature whose model says `transport: 'wrap'` takes over
`utility.fetcher` in `init()`, calling the previous one:

```ts
init(ctx: Context, options: FeatureOptions) {
  const inner = ctx.utility.fetcher
  ctx.utility.fetcher = async (ctx2, url, fetchdef) =>
    this._wrap(ctx2, url, fetchdef, inner)
}
```

That seam handles **every HTTP attempt**, where a hook handles one operation.
It is the right place for anything that suppresses, delays, repeats or
answers a request: a single operation call can make three HTTP attempts
and still fire exactly one `PreDone`.

| `transport` | Meaning |
| --- | --- |
| `'none'` | Uses pipeline hooks only. The default. |
| `'wrap'` | Wraps the current transport. May also dispatch hooks (`cost` does). |
| `'base'` | *Replaces* the transport (the `test` feature's mock). |
| `'sign'` | Wraps the base transport, inside every `'wrap'` feature, whatever its position (the `hmac` signer). |

Because each wrapper wraps whatever is already installed, **init order is
nesting order**: the feature initialised last is outermost. Order is
deterministic (`test` first, then names sorted) and can be set explicitly
by passing `feature` as an array. See
[Ordering](./features.md#ordering-and-why-it-matters). A `'sign'` feature
is the exception: the constructor initialises it after the last `'base'`
feature and before every `'wrap'` feature, wherever the order puts it.

## Enabling a hook

A hook only fires if the feature's model entry marks it active:

```jsonic
main: kit: feature: myfeature: {
  active: true
  hook: {
    PreRequest:  { active: true }
    PreResponse: { active: true, await: true }   # await async work
  }
}
```

| Field | Default | Meaning |
| --- | --- | --- |
| `hook.<Name>.active` | `false` | Whether this hook is dispatched for the feature. |
| `hook.<Name>.await` | `false` | Whether the dispatcher awaits the hook (async). |

## Dispatch

At generation time the `FeatureHook` component (see the
[API reference](./api.md#featurehook)) renders the per-stage dispatch. At
runtime the feature-hook utility calls each feature's matching method by
name, collecting any returned promises. A feature that does not implement
a stage is simply skipped.

## What a feature emits, it cleans

Inside a hook the context is raw: the spec holds the real credential, so a
feature can add a header beside it or rewrite it. Anything the feature
sends OUT, to a logger, a sink, an exporter, a buffer a caller reads, or a
record on the client, passes through `ctx.utility.clean(ctx, value)` first.
The shipped `log`, `debug`, `audit`, `telemetry`, `cost` and `proxy`
features do this; a feature you add must too. `clean` also replaces a body
of bytes with a description of it, so a record that includes the spec or
the response carries neither an upload nor a file that the operation was
answered with. See
[secret redaction](../explanation/secret-redaction.md).

## Idiomatic error returns

When a stage returns an error, the pipeline short-circuits. How the error
reaches the caller is language-idiomatic:

| Target | Error surface |
| --- | --- |
| Python | second element of the return tuple |
| PHP | second element of the return array |
| Ruby / Lua | second return value |
| Go | returned `error`; a panic triggers `PreUnexpected` |
| TypeScript / JavaScript | thrown exception; `PreUnexpected` before propagating |

## See also

- [The feature catalogue](./features.md) — every shipped feature, its
  options and what it records.
- [The operation pipeline](../explanation/operation-pipeline.md) — concepts.
- [Add a feature](../how-to/add-a-feature.md) — apply this in practice.
- [Model schema → features](./model.md#mainkitfeaturename) — the feature fields.
