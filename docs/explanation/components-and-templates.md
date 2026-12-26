# Components vs templates: the two-layer generator

Every language target in `@voxgig/sdkgen` is produced from two distinct
layers. Understanding the split is the key to working on the generator
without getting lost.

| | **Templates** | **Components** |
| --- | --- | --- |
| Location | `ts/project/.sdk/tm/<lang>/` | `ts/project/.sdk/src/cmp/<lang>/` |
| What they are | Plain source files in the *target* language | TypeScript that runs at generation time |
| How they become output | Copied verbatim, with placeholder substitution | Executed; they *emit* source by walking the model |
| Depend on the specific API? | No | Yes |
| Example | The HTTP transport, base feature class, utilities | One file per entity, the SDK constructor, the README |
| Mechanism | `Copy()` | `cmp()` + `File()` / `Content()` |

## Why two layers?

Most of an SDK is identical no matter which API it wraps: the code that
builds an HTTP request, runs the feature pipeline, parses a response.
Writing that as a code *generator* would be painful and unreadable — it
is ordinary source code, so it lives as a **template** and is copied.

The rest of an SDK is a direct function of the API: there is one entity
class per entity, one operation method per operation, a README that lists
the real entities. That part *must* be generated from the model, so it is
a **component**.

The rule of thumb:

> If a file looks the same for every API, it is a template. If its shape
> depends on the entities/operations in the model, it is a component.

## Templates in detail

A template is just a file under `tm/<lang>/`. During generation it is
copied into the target directory, and a small set of placeholder tokens
is replaced:

| Token | Replaced with | Set by |
| --- | --- | --- |
| `ProjectName` | The Pascal-case SDK name (e.g. `Solardemo`) | `target add` (`model.const.Name`) |
| `$$name$$` | The SDK name, via model interpolation | aontu, in the target `.aontu` |
| `'BASE'` | The resolved template base path | `target add` |
| `FEATURE_Name` / `FEATURE_VERSION` | The feature's name / version | `feature add` |
| `GOMODULE` | The Go module path | generation (go target) |
| `CONSUMEDREL` | The path from a consumer target to the target it builds on | generation (py-data target) |

`ProjectName` alone appears ~800 times across the templates — it is the
workhorse substitution.

Four targets also write a name that every SDK would share, and generation
replaces it with the SDK's own, so that one program can hold two generated
SDKs. For an SDK named `acme`:

| Target | A template writes | The SDK holds |
| --- | --- | --- |
| `lua` | `require("core.context")` | `require("acme_sdk.core.context")` |
| `php` | `\Voxgig\Struct\Struct` | `\AcmeSDK\Struct\Struct` |
| `rb` | `VoxgigSekreto`, `VoxgigPlugin` | `AcmeSekreto`, `AcmePlugin` |
| `cpp` | `namespace sdk {` and `}  // namespace sdk` | the same, around an inline namespace `acme_sdk` |

A `cpp` template keeps the comment on its closing brace, because that is where
generation closes the inner namespace.

Templates are copied by the `Copy()` component. Trailing-tilde files
(`*~`) and anything matched by a target's `exclude` list are skipped.

## Components in detail

A component is a `cmp(...)`-wrapped function. When invoked inside a
generation run it receives `props` (with the injected `ctx$`, which
carries the `model`, `log`, `fs`, etc.) and emits output by calling the
jostraca tree functions:

```ts
import { cmp, each, File, Content, getModelPath, KIT } from '@voxgig/sdkgen'

const Entities = cmp(function Entities(props: any) {
  const { model } = props.ctx$
  const entity = getModelPath(model, `main.${KIT}.entity`)

  each(entity, (ent: any) => {
    File({ name: `${ent.name}.ts` }, () => {
      Content(`export class ${ent.Name}Entity { /* ... */ }\n`)
    })
  })
})
```

Components compose: a top-level `Main` component pulls in `Package`,
`Config`, per-entity components, the README, and the test suite. The
shared, language-neutral components (`Main`, `Entity`, `Test`,
`Readme*`, `FeatureHook`) are exported from **this package** and
delegate to per-language components via `requirePath(...)`.

### The delegation pattern

The language-neutral components are thin. For example, the exported
`Entity` component looks up and calls the language-specific one:

```ts
const Entity_sdk = requirePath(ctx$, `./cmp/${target.name}/Entity_${target.name}`)
Entity_sdk['Entity']({ target, entity, entitySDK })
```

Many README sections are *optional* per language. They are loaded with
`requirePath(ctx$, path, { ignore: true })`, which returns `undefined`
when the language has no such component — but **propagates real load
errors** so a broken template is never silently skipped. (See the
[API reference](../reference/api.md#requirepath).)

### What a shared component knows of a language

Nothing of its own. A shared component holds the structure of a section and
asks the target for the words. The target's language module,
`Language_<lang>.ts`, says how a type, a string, a call, and a package name
are written; its wording module, `Wording_<lang>.ts`, gives the text of a
section whose structure every target's document shares. The generator's own
source holds no table and no branch keyed by a target's name, so a target
from a package stands where a bundled one does, and a language is added
with no change to the generator.

A part a target leaves out reads as a neutral form, or its code is dropped:
a target that words no error handling example gets that section's prose and
no code. `ReadmeErrors_<lang>`, when the target has one, writes the section
whole in its place. The full list is in
[optional README components](../how-to/author-a-new-language.md#optional-readme-components),
and the parts of both modules are in the
[project layout reference](../reference/project-layout.md#the-language-module).

## How they reach a generated SDK

Editing a template or component in this repo does not change a generated
SDK by itself. The change must propagate:

```
edit ts/project/.sdk/tm/<lang>/...        (template)
  or ts/project/.sdk/src/cmp/<lang>/...   (component)
        │
        ▼  in the consumer .sdk/:  npm run add-target <lang>
merges the updated templates/components into the consumer's .sdk/
        │
        ▼  npm run generate
applies placeholder replacement and overwrites the target dir
```

`add-target` merges rather than replaces: a change the consumer made to its
own copy survives, and the update arrives beside it. See
[The copies in `.sdk` merge](./copies-merge.md). `generate` then overwrites
every file it writes, so a generated file always has its placeholders
replaced; see
[Regeneration is overwrite, not merge](./regeneration-overwrite.md).

## See also

- [Project layout](../reference/project-layout.md) — every directory mapped.
- [The operation pipeline](./operation-pipeline.md) — what the generated code does.
- [Author a brand-new language target](../how-to/author-a-new-language.md) — apply this model in practice.
