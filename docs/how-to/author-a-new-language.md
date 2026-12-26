# How to author a brand-new language target

This is the most involved task in sdkgen: teaching it to emit a language
it doesn't yet support. Budget real time, and **work from an existing
target as your reference** — `ts` is the canonical one, `go` is the closest
reference for a statically-typed, non-class language.

Before starting, read
[Components vs templates](../explanation/components-and-templates.md) and
[The operation pipeline](../explanation/operation-pipeline.md). A target
is more than code generation: it must implement the same runtime pipeline
every other SDK implements.

## The three pieces

| Piece | Location | What you provide |
| --- | --- | --- |
| Target definition | `ts/project/.sdk/model/target/<lang>.aontu` | name, ext, comment token, module name, deps |
| Templates | `ts/project/.sdk/tm/<lang>/` | the language-neutral runtime, as real source |
| Components | `ts/project/.sdk/src/cmp/<lang>/` | API-specific generators (entities, main, tests, readme), and the language module, which states the language as the generator reads it |

Everything the generator knows of your language comes from these three
places. Its own source names no target, so a new language changes nothing
under `ts/src`, and a target in a package of your own is written the same
way as a bundled one.

## Step 1 — the target definition

Copy an existing one and adapt it:

```jsonic
// ts/project/.sdk/model/target/<lang>.aontu
main: kit: target: <lang>: {
  title: "<Language>"
  ext: <ext>
  comment: line: "<line-comment-token>"
  module: name: '$$name$$'

  deps: &: { kind: *'prod' | string }
  deps: {
    // language package dependencies
  }
}
```

If your target is a tool rather than a library SDK (like `go-cli`), add a
`phase` map to disable the per-entity / readme / test phases and run only
`Main`.

## Step 2 — the runtime templates (`tm/<lang>/`)

These are the parts that are the same for every API: HTTP transport,
the feature runtime, base classes, utilities. Port them from `tm/ts/`:

- `src/` — the operation pipeline (`Point`, `Spec`, `Request`,
  `Response`, `Result`, `Operation`, `Context`, `Control`).
- `src/feature/base/` — the **base feature class** implementing every
  hook (see the [hooks reference](../reference/hooks.md)). This defines
  the contract your generated entities call.
- `src/utility/` — request/response building, params, headers, auth.
- `test/` — the test runner and shared test utilities. The runner's
  matching logic comes from vendored @voxgig/omni — add a resolver mirroring `js/test/omni.js` rather than writing a runner.

Use placeholders where the SDK name appears: `ProjectName` for the
Pascal-case name, plus any language-specific token (e.g. `GOMODULE`).

## Step 3 — the components (`src/cmp/<lang>/`)

These generate the API-specific source. The language-neutral components
in this package **delegate** to yours by name, so the file and export
names matter.

### Required components

The neutral `Main`, `Entity`, and `Test` components require these (they
are loaded *without* `ignore`, so a missing one is a hard error):

| Neutral component | Requires | Called as |
| --- | --- | --- |
| `Main` | `cmp/<lang>/Main_<lang>` | `Main_sdk['Main']({ model, target, stdrep })` |
| `Entity` | `cmp/<lang>/Entity_<lang>` | `Entity_sdk['Entity']({ target, entity, entitySDK })` |
| `Test` | `cmp/<lang>/Test_<lang>` | `Test_sdk['Test']({ model, target, stdrep })` |

`Main_<lang>` typically composes sub-components you also write:
`Package_<lang>` (the manifest), `Config_<lang>`, `MainEntity_<lang>`,
`EntityBase_<lang>`, `SdkError_<lang>`, `EntityOperation_<lang>`, and
`EntityTypes_<lang>` (the typed-model emitter — see
[typed models](../reference/typed-models.md); give the language module its
`type` part first, and extend `canontype.test.ts` / `entitytypes.test.ts`
to cover it).

### The language module

`Language_<lang>.ts` exports `LANG`, which answers what the generator's
shared helpers and components ask of a language. Every part but the name is
optional, and a missing part reads as a neutral form or leaves its text out:

```ts
// ts/project/.sdk/src/cmp/<lang>/Language_<lang>.ts
import type { Language } from '@voxgig/sdkgen'

const LANG: Language = {
  name: '<lang>',

  // One type name per model type, for the typed models and the tables.
  type: {
    canon: { STRING: 'string', INTEGER: 'int', NUMBER: 'float', BOOLEAN: 'bool',
      NULL: 'null', ARRAY: 'list', OBJECT: 'map', ANY: 'any',
      // The content of a file, where the language's string does not hold bytes.
      BINARY: 'bytes' },
    any: 'any',
  },

  // How a string is written in source.
  string: { literal: JSON.stringify },

  // Words an example's variable cannot be named.
  reserved: new Set(['class', 'end']),

  // The fence its code blocks carry in a document.
  fence: '<lang>',
}

export { LANG }
```

Your components import it and pass it to the helper they call:
`canonToType(field.t, LANG)`, `safeVarName(name, LANG)`,
`stringLiteral(LANG, text)`. A shared component loads it for your target
by itself. Helpers only your target needs, such as the form of its module
path, live in the same file as plain functions.

`Wording_<lang>.ts` is optional and exports `WORDING`: the text of the
README sections whose structure every target shares, in your language's
words. The [project layout reference](../reference/project-layout.md)
lists each part of both modules and how a missing one reads.

### Optional README components

A target may leave these out and add them one at a time. Generation
carries on without each one, and the SDK's code is complete either way.
Only its documentation differs.

Each of these fills one section, so generation warns when a target lacks
it, naming the section left empty and the file to write:

`ReadmeIntro_<lang>`, `ReadmeInstall_<lang>`, `ReadmeQuick_<lang>`,
`ReadmeEntity_<lang>`, `ReadmeHowto_<lang>`, `ReadmeExplanation_<lang>`,
`ReadmeRef_<lang>` (which writes `REFERENCE.md`), and for the top-level
README: `ReadmeTopQuick_<lang>`, `ReadmeTopTest_<lang>`,
`ReadmeTopHowto_<lang>`. A `ReadmeRef_<lang>` writes its client options
table by calling the shared `ReadmeRefOptions`, and its feature notes by
calling `ReadmeRefFeatures`, so neither is written per language.

These replace or extend a shared default, so a target without them gets
the default and no warning: `ReadmeModel_<lang>` and
`ReadmeFeatures_<lang>` replace the README's model summary and features
section, `AgentGuide_<lang>` adds a section to the target's agent
guide, and `ReadmeErrors_<lang>` writes the error handling section, which
otherwise shows code only where the target's wording module words it. It
receives the target,
the example `entity` with its `op` and `idF` (null when no entity has an
operation) and the `route` a `direct()` example calls.

Each is a file `<Name>_<lang>.ts` in the target's components folder,
exporting a component named `<Name>`, with one exception.
`ReadmeIntro_<lang>.ts` exports `ReadmeIntroBody`, which writes only the
paragraphs that describe this language's client. The shared `ReadmeIntro`
writes the title and tagline before it and, after it, the note that names the
other surfaces the project generates, read from its active targets. A file
that still exports a whole `ReadmeIntro` writes the introduction itself, as
before. `introOps(model)` gives the operation names an introduction lists.

### Component skeleton

```ts
// ts/project/.sdk/src/cmp/<lang>/Entity_<lang>.ts
import { cmp, each, File, Content } from '@voxgig/sdkgen'

const Entity = cmp(function Entity(props: any) {
  const { entity } = props
  File({ name: `${entity.name}.<ext>` }, () => {
    Content(`// ${entity.Name} entity\n`)
    // …emit operations from entity.op
  })
})

export { Entity }
```

Reuse the shared helpers where they apply: `collectDeps` (dependency
lists), `buildIdNames` and `getMatchEntries` (test id setup),
`isAuthActive` (gate auth code), `FeatureHook` (per-stage dispatch). See
the [API reference](../reference/api.md).

## Step 4 — exercise it

```bash
# in sdkgen/ts
npm run build && npm test
npm run lanes -- <lang>   # the toolchain lanes of the new target

# in a scaffolded project's .sdk
voxgig-sdkgen target add <lang>
npm run build && npm run generate

# in the generated target
cd ../<lang> && <build-and-test>
```

Iterate with the propagation workflow in
[Customize templates and propagate the change](./customize-and-propagate-templates.md),
and keep comparing against the `ts`/`js` reference for parity.

## See also

- [Components vs templates](../explanation/components-and-templates.md)
- [Operation pipeline and feature hooks](../reference/hooks.md)
- [Programmatic API](../reference/api.md)
