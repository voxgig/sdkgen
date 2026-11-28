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
`finally` does. The [hooks reference](../reference/hooks.md) lists what
each stage can read.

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
on top, key by key. So a feature whose model sets `active: true` is on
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

For endpoints the entity model does not cover, every SDK exposes two
low-level methods:

- **`direct(fetchargs)`** — build and send an HTTP request in one step.
- **`prepare(fetchargs)`** — build the request *without* sending it
  (useful for debugging or a custom transport).

Both accept a map with `path`, `method`, `params`, `query`, `headers`,
and `body`. A request whose headers name no `accept` asks for
`application/json`, the format the SDK reads.

## See also

- [Operation pipeline and feature hooks — reference](../reference/hooks.md)
- [Add a feature](../how-to/add-a-feature.md)
- [Components vs templates](./components-and-templates.md)
