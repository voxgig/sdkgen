# How to add a feature

Features extend the operation pipeline (logging, auth, retries, test
transport) without forking the generated SDK. This guide adds an existing
feature, then shows how to author a new one.

## Add a built-in feature

From the project's `.sdk/` directory:

```bash
voxgig-sdkgen feature add log
# or:
npm run add-feature log
```

Twenty-two features ship with the generator, and each is implemented for
**every** bundled language target:

| | |
| --- | --- |
| **Resilience** | `retry`, `timeout`, `ratelimit`, `cache` |
| **Correct writes** | `idempotency` |
| **Large result sets** | `paging`, `streaming` |
| **Observability** | `telemetry`, `metrics`, `audit`, `debug`, `log`, `clienttrack` |
| **Governance** | `rbac`, `proxy`, `cost` |
| **Testing** | `test`, `netsim`, `validate` |
| **Credentials** | `secrets`, `hmac` |
| **Files** | `binary` |

Each one's options, defaults, recorded state and gotchas are in
**[the feature catalogue](../reference/features.md)** — read that to pick
the ones you want.

Every bundled feature is **inactive by default**, as
`config.options.active` in its model says. Enable one per SDK with
`feature: { <name>: { active: true } }` in the constructor options (plus
its tuning options), or in the project's own model with `main: kit:
feature: <name>: config: options: active: true`, which the constructor
starts from. Several at once:

```bash
voxgig-sdkgen feature add retry,timeout,cache
```

Then regenerate:

```bash
npm run build && npm run generate
```

> `test` is added automatically by `target add` — every target's
> generated test suite depends on it.

## Use a feature from another package

A feature reference takes the same forms as a target reference — a bare
name, a package-relative path, or an absolute path. The **last** path
element is the feature name; the rest locates its `.sdk`:

```bash
voxgig-sdkgen feature add @acme/sdkgen-iot/circuitbreaker
voxgig-sdkgen feature add ../my-features/circuitbreaker
```

Or, if the package declares a
[manifest](../reference/project-layout.md#an-sdkgen-package):

```bash
voxgig-sdkgen package add @acme/sdkgen-iot
```

**Aliasing is refused for features**, unlike targets: a feature's name is
part of the generated `options.feature.<name>` config key and of the hook
wiring in every target, so it cannot be renamed at install time.

An external feature may ship its own per-target source as an *overlay* —
`tm/<target>/…` inside the feature's package, for targets it supports but
does not provide. That overlay wins over the target's own copy of the same
feature. If both exist, `feature add` warns
(`point: feature-source-shadowed`) and carries on: the overlay is what
runs, but the files already copied from the target's tree are not
removed, so the project is left holding a mix. Do not reuse a built-in
feature's name.

Ordering matters if you are installing both: add **targets first**. A
feature's source is copied into the targets present at the time, so a
feature added before a target ships no source for it. `package add` does
this for you.

## Author a new feature

A feature is defined by a model file plus per-language template code.

### 1. Define the model

Create `ts/project/.sdk/model/feature/retry.aontu` (in this repo) or
`.sdk/model/feature/retry.aontu` (in a project):

```jsonic
main: kit: feature: retry: {
  title: "Retry failed requests with backoff"
  active: true
  version: '0.0.1'

  config: options: {
    active: *false | boolean
    retries: *2 | number
    statuses: *[429, 503] | [&: number]
  }

  hook: {
    PreRequest:  { active: true }
    PreResponse: { active: true }
  }

  # optional per-language runtime dependencies
  deps: ts: {
    # 'p-retry': { active: true, version: '^6', kind: prod }
  }
}
```

Choose hooks from the [hooks reference](../reference/hooks.md). Only hooks
marked `active: true` fire.

Write each default with a `*`, followed by the type it may take. A project can
then replace it in its own model. A plain `retries: 2` is fixed: a project that
sets another number cannot compile its model. A plain list is worse: a project
that sets only the first few of its values gets your whole list back, and
nothing reports it.

### 2. Register it

`feature add` appends the include to `feature-index.aontu` automatically.
If you created the model by hand, add the line yourself:

```jsonic
# Features
@"test.aontu"
@"log.aontu"
@"retry.aontu"
```

### 3. Provide the per-language implementation

Feature source lives wherever that language expects it. Put the
implementation where the built-in features already are, and the
generator finds it — it discovers feature source by walking the target's
template tree for directories named `feature`, rather than assuming one
layout:

```
ts/project/.sdk/tm/ts/src/feature/retry/RetryFeature.ts
ts/project/.sdk/tm/go/feature/retry_feature.go
ts/project/.sdk/tm/py/pkg/feature/retry_feature.py
ts/project/.sdk/tm/dart/lib/feature/retry/RetryFeature.dart
ts/project/.sdk/tm/swift/Sources/ProjectNameSDK/feature/RetryFeature.swift
# …one per target
```

The filename maps back to the feature: `<name>`, `<name>_feature.<ext>`,
`<Name>Feature.<ext>`, or a directory named `<name>`. Anything else in
those directories (`feature_options.go`, `mod.rs`, `support.rs`,
`__init__.py`) is shared machinery and is never treated as a feature.

Implement the hooks you enabled. The template placeholders
`FEATURE_Name` and `FEATURE_VERSION` are substituted at `feature add`.
Use the `log` feature's files as the closest reference.

### 4. Add corpus cases

Feature behaviour is pinned by the **shared corpus**, the same mechanism
the primary utilities use: language-neutral cases that every target runs
against a real generated SDK. Add a section for the new feature in
create-sdkgen, at `project/standard/.sdk/test/feature/<name>.aontu`, and
register it in `feature-test-index.aontu`:

```
basic: set: [
  {
    name: 'retries a 503 and succeeds'
    feature: [
      { name: 'netsim', active: true, fail: { times: 1, status: 503 } }
      { name: 'retry', active: true, count: 2, delay: { min: 1 } }
    ]
    op: [ { op: '#OP1' } ]
    out: { attempts: 2 }
  }
]
```

Everything in a case is data. Features are activated by name through the
generated config, options are plain JSON at their canonical names, `res`
scripts the transport, and `out` is asserted as a SUBSET of the client's own
record (`client._<name>`), so a case states only what it is about. A runner
also takes an option at the key an earlier release set it at, as cases
written before 5.0.0 do, and places it where the SDK sets it now. `#OP1` and
`#OP2` stand for two distinct operations; the runner discovers them from
the generated client, because no case may name an entity that only some
SDKs have.

Where the feature acts on some operations alone, as `paging` acts on lists,
name them in an `ops` option with a default in its model. Where it acts on
some requests alone, as `cache` acts on a `GET`, name their methods in a
`methods` option. The runner then takes both tokens from operations that every
feature of the case acts on. In an SDK that has none it skips the section, by
name, and it skips a case that needs more of them than the SDK has.

Three conventions matter:

- **The feature list is ordered.** Array position is add-order, and
  add-order is nesting order for anything that wraps the transport. A
  case that depends on ordering (cost inside cache) must state it.
- **A callback is written `#SINK`.** A function does not survive
  compilation to JSON, so a case writes `#SINK` where an option takes one,
  or `#FAILSINK` for one that fails on every call, and lists what it
  received under `sink`. A subject that needs a function of its own, such
  as `featureInit` itself, cannot go here: say so in the fixture with a
  `partial:` note and cover it per-language.
- **A request is pinned by what the transport receives.** A case's
  `options` are client options beside its features, such as a credential
  or a test seam. A step written `direct: { method, path, body }` sends a
  raw request in place of an operation, and fails unless it answers 2xx.
  An entry of `sent` may name `headers`, `null` for one that must be
  absent, and the `body` as the text sent. `#HMAC` names the API's signing
  scheme; a case that also carries `format` runs only where that scheme
  compiles to exactly that format, and skips by name elsewhere.

Recompile the corpus so `test.json` matches, or the guards in
create-sdkgen's `test/corpus.test.ts` will say so.

### 5. Add and generate

```bash
cd <project>/.sdk
voxgig-sdkgen feature add retry
npm run build && npm run generate
```

The generated suite runs the corpus section for every feature the SDK was
generated with, and skips the rest.

## How a feature reaches the runtime

`feature add` copies the feature model and, for every active target, that
feature's source into the project. The generator then wires it into the
per-stage dispatch via the `FeatureHook` component. At construction time,
callers can also pass extra features through the `extend` option; each is
installed only while it is active, by `feature.<name>.active` or, where the
options do not set it, by its own `active` flag.

Only features the model declares **and activates** get source. `target
add` copies the rest of the template tree without them, so a project
carries exactly the features it asked for — see
[Trimming the feature set](#trimming-the-feature-set).

## Trimming the feature set

`target add` copies a target's template tree minus the source of every
shipped feature the model did not select. Generation repeats the trim for a
feature the model declares but leaves off: `feature add` copies a feature's
source and tests whether the model activates it or not, and neither reaches
the generated SDK until the feature is switched on. Two things follow from
the trim:

- **A template that statically references every feature stops
  compiling.** Each target declares those in its own model as
  `feature: { fullset: [...] }` — in practice the cross-feature test
  suite, which constructs every shipped feature type by name. They are
  dropped along with the features they exercise, and kept when a project
  selects the full set.
- **Aggregate indexes must be generated, not templated.** `rust`'s
  `feature/mod.rs` names every module in the crate, so it is emitted by
  `Main_rust` from the model rather than shipped as a template.

- **The shared test harness must survive the drop.** go and csharp keep
  it in `feature_harness_test.go` / `FeatureHarness.cs`, because
  `pipeline_test.*` uses the same helpers — leaving them inside the
  cross-feature suite took the whole test package down with it.

A target whose templates are not ready for any of that says
`feature: { trim: false }` and keeps the complete feature set. Among the
bundled targets that is currently `clojure` (every feature lives in one
module, so there is no per-feature file to leave out), `scala` (the
cross-feature tests share the single test entry point) and `zig`
(`root.zig` imports every feature module, and `build.zig` names the
feature test explicitly). In the language pack, `haskell` and `lean` say
the same, because each keeps every feature in one module.

## A target that carries some features

A target that does not yet implement every feature names the ones it does,
in its own model:

```aontu
main: kit: target: acme: feature: carries: {
  test: *true | boolean
  log: *true | boolean
  retry: *true | boolean
}
```

A feature set to `true` makes the map the whole list, so a feature added
later, by sdkgen or by a package, stays out of that target until its model
names it. A feature set to `false` stays out whatever the rest of the map
says, which lets a project switch one feature off for one target in its own
model. Write each entry as a default, `*true | boolean`, as the example
does: a default gives way to a project's `false`, where a plain `true`
conflicts with it. A target that names no feature carries every one.

An SDK target must carry `test`, which its generated tests and test mode
need, so generation refuses one whose map leaves it out.

An active feature the target does not carry generates nothing for it: no
source, no entry in its configuration, and no mention in its README or
REFERENCE. Generation warns `feature-not-applicable`, naming the target and
the feature. `feature add` still copies the source it finds for the target,
so a project that names the feature later needs no second add. Where it
finds none for a target that does not carry the feature, or that does not
provide what the feature needs, it says so at info level instead of warning
that the source is missing.

`voxgig-sdkgen package check` warns about a name in the map that neither
the package nor sdkgen defines, since a name with a typo leaves that
feature out.

## See also

- [The feature catalogue](../reference/features.md) — what each shipped
  feature does, in detail
- [Operation pipeline and feature hooks](../reference/hooks.md)
- [The operation pipeline (concepts)](../explanation/operation-pipeline.md)
- [Customize templates and propagate the change](./customize-and-propagate-templates.md)
