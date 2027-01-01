# Reference: programmatic API

`@voxgig/sdkgen` exports a generator factory, the per-language component
toolkit, and a set of helpers. Import from the package root:

```ts
import { SdkGen, cmp, File, Content, getMatchEntries } from '@voxgig/sdkgen'
```

The package is CommonJS (`"type": "commonjs"`), targets ES2021, and ships
its own type declarations.

---

## Generator

### `SdkGen(opts) → instance`

Create a generator instance.

```ts
const sdkgen = SdkGen({ fs, folder: '/path/to/project', dryrun: false })
```

`SdkGen` is a **factory function** — call it directly, not with `new`.

#### `SdkGenOptions`

| Field | Type | Description |
| --- | --- | --- |
| `folder` | `string` | Working folder. Defaults to `'../'`. |
| `fs` | `fs`-like | File system API. Defaults to `node:fs`. |
| `root` | `string?` | Path to a compiled Root component module (used by `generate`). |
| `def` | `string?` | API definition path (metadata). |
| `model` | `{ folder, entity }?` | Model location metadata. |
| `meta` | `{ name }?` | Build metadata. |
| `debug` | `boolean \| string?` | Debug level. |
| `pino` | `Pino?` | Provide a logger instead of constructing one. |
| `now` | `() => number?` | Clock injection (used in tests for deterministic timestamps). |
| `existing` | `{ txt?, bin? }?` | Existing-file merge policy passed to jostraca. |
| `dryrun` | `boolean?` | If true, plan but write nothing. |

#### Instance methods

| Member | Signature | Description |
| --- | --- | --- |
| `generate` | `(spec) => Promise<{ ok, name }>` | Run a generation. `spec = { model, config, root? }`. Resolves the Root component (from `spec.root` or `config.root`), runs jostraca, merges output, returns `{ ok: true, name: 'sdkgen' }`. |
| `action` | `(args: string[]) => Promise<void>` | Dispatch a CLI-style action, e.g. `['target','add','ts']`. |
| `target.add` | `(targets: string[]) => Promise<ActionResult>` | Scaffold targets (the code API behind `target add`). |
| `feature.add` | `(features: string[]) => Promise<ActionResult>` | Scaffold features (the code API behind `feature add`). |
| `pino` | logger | The underlying logger. |

`ActionResult` is `{ jres: JostracaResult }`.

### `SdkGen.makeBuild(opts) → build`

Returns an async `build(model, build, ctx)` function for use as a step in
a larger model build. This is the entry point `@voxgig/model` calls to
run generation:

```ts
const build = await SdkGen.makeBuild({ root, def, model, meta })
await build(model, buildCtx, ctx)   // internally calls sdkgen.generate(...)
```

The step writes through the model build's `fs` and honours its `dryrun`, so
`voxgig-model --dryrun` and `npm run dry-generate` change no file: the
generated sources are neither written nor pruned. An `fs` or `dryrun` passed
to `makeBuild` itself takes precedence over the model build's.

`generate` runs the Root once for the files that belong to no target, then
once per target, writing each target's files before it defines the next, so
the memory a run needs is that of its largest target rather than the sum. Each
pass reads the whole model. A pass admits the children of the Root's
`Project` that are a folder named after its target, or a component given that
target as `target`; a Root that places its targets anywhere else is generated
in one pass.

---

## Component toolkit

These are re-exported from `jostraca` so per-language components can
import everything from one place.

### Structure components

| Export | Purpose |
| --- | --- |
| `Project` | Root of a generated file tree. |
| `Folder` | A directory. |
| `File` | A file; children emit its content. |
| `Content` | Append literal text to the current file. |
| `Copy` | Copy a template file/dir, with placeholder replacement and `exclude`. |
| `Fragment` | Reusable inline source fragment. |
| `Inject` / `Slot` | Insert content at a named slot. |
| `Line` | Emit a single line. |
| `List` | Render a list of items. |

### Generation helpers

| Export | Purpose |
| --- | --- |
| `cmp(fn)` | Wrap a function as a component. The wrapper injects `ctx$` (carrying `model`, `log`, `fs`, …) into `props`, and passes a single function child as `[child]`. It also names the node after `fn`, which is how `generate` traces each file it writes to the component that wrote it, and so removes the file once that component runs and no longer writes it. A file a component made with jostraca's own `cmp` writes is traced to the nearest component made with this one. |
| `each(subject, spec?, fn?)` | Iterate arrays/objects deterministically (sorted by key). Injects `key$`/`val$`/`index$`. |
| `names(base, name)` | Populate case variants (`Name`, `NAME`, …) on `base`. |
| `snakify` / `camelify` / `kebabify` | Case conversions. |
| `cmap` / `vmap` / `omap` | Map over component/value/object structures. |
| `get` / `getx` / `template` | Path access and templating into the model. |
| `indent` | Indent a block of source. |
| `deep` | Deep merge/clone. |

> These come from `jostraca`; see its documentation for full semantics.
> The re-exports exist so component files import a single package.

### SDK components

Language-neutral components that delegate to the per-language
implementation in `ts/project/.sdk/src/cmp/<lang>/`:

`Main`, `Entity`, `Feature`, `Test`, `Readme`, `ReadmeTop`,
`ReadmeInstall`, `ReadmeQuick`, `ReadmeIntro`, `ReadmeModel`,
`ReadmeEntity`, `ReadmeHowto`, `ReadmeExplanation`, `ReadmeRef`, and
`FeatureHook`.

`ReadmeOptions` is still exported and writes nothing. The constructor's
options table is in the section `ReadmeModel` writes and in the
`## Client options` section of `REFERENCE.md`, both from `optionDocs`, which
reads the option records. No bundled target ships a `ReadmeOptions_<lang>`
component, and generation loads none that a package ships.

#### `ReadmeRefOptions`

```ts
ReadmeRefOptions({ target, omit: ['extend', 'utility'] })
```

Writes the `## Client options` section of `REFERENCE.md`: every option the
client takes, with its type, the default the client starts from, and one line
of meaning, as [`optionDocs`](#optiondocsmodel-omit--optiondoc) gives them.
Each bundled target's `ReadmeRef_<lang>` calls it before its features
section, and its constructor's entry points to it. `omit` names, by record
id, options the target cannot honour, and a block's id leaves out all of its
members. The targets whose options are a closed value union (`c`, `cpp`,
`ocaml`, `rust`, `zig`) omit `extend` and `utility`, since that union holds
no feature instance or function. With no row to list it writes nothing, not
even the heading. The rules the rows follow, and their order by group, are
in [the model schema](./model.md#the-client-options-table).

#### `ReadmeIntro`

Opens every language README. It writes the title and tagline, then the
target's own `ReadmeIntroBody`, then a note naming what else the project
generates: other languages, the CLI, and the MCP server, read from the active
targets. A project that declares `main: kit: target: 'go-mcp': active: false`
is not promised an MCP server, and a project with one target gets no note. A
per-language file that exports a whole `ReadmeIntro` instead writes the
introduction itself, unframed.

#### `ReadmeRefFiles` and `ReadmeEntityFiles`

An entity's binary slots in a target's documents. A per-language `ReadmeRef`
calls `ReadmeRefFiles({ target, entity, lang })` inside the entity's section
of `REFERENCE.md`: the slot table, the handle's methods and a read and a
write example. A per-language `ReadmeEntity` calls
`ReadmeEntityFiles({ target, entity, lang })` for the first entity with a
slot: the slots and one example. `lang` holds the target's own spelling: its
code fence, the handle expression, a row per handle method, and the two
examples. Both write nothing for an entity with no slot, except that `ReadmeRefFiles`
first lists the header and cookie arguments of the entity's operations, and
says which of them a handle takes from the entity's match.
`fileMethods(model, target)` answers which handle methods the target's SDK
carries, as `{ feature, plugins, methods, links, sessions, parts }`: the two of core,
then what the `binary` feature and its active plugins add. `links` is there
where the target ships the active `indirect` plugin: the ways, `read` and
`write`, in which a handle moves a file
[by a link](./features.md#files-behind-a-link).
`sessions` stands beside it: the dialects in which a link can open an
[upload session](./features.md#an-upload-session-at-a-link), one for each
active plugin that speaks one. `parts` holds the model's entities where the
target ships the active `session-parts` plugin. `lang.far` and
`lang.farOptions` then say how that language names a file at a URL that the
program holds, and `lang.upload` how it resumes and ends an upload session at
a link.

#### `ReadmeRefFieldUse`

```ts
ReadmeRefFieldUse({ entity })
```

The table of an entity's section of `REFERENCE.md` that marks, for each field,
the operations whose call takes it, which each per-language `ReadmeRef` writes
after the field table. It says nothing of what an operation returns, since the
model does not record that. An entity gets the table where one of its fields
has a type or a need of its own in some operation, and where some operation
takes a field.

#### `ReadmeRefActions` and `ReadmeEntityActions`

```ts
ReadmeRefActions({ target, entity, words, call: (op, args) => rubyCall(op, args) })
```

An entity's actions in a target's documents: the endpoints that a call uses
only when it names one with `$action`. Each bundled `ReadmeRef` calls
`ReadmeRefActions` inside the entity's section of `REFERENCE.md`, after the
tables of its fields. The section lists each action with its operation, its
endpoint, and the arguments that the endpoint requires, then shows one call.
Where the model does not say which fields of a body are required, the section
points to the API definition for them. A model that an apidef before 11.4.0
wrote does not say it, and one from before 11.6.0 does not say it of a GraphQL
input. `call` writes the call in the target's language, from the operation's
name and the arguments to pass, each as `{ name, type, text }`: its name, its
canonical type, and the text to show where its type holds a text.

With `words` the section also says what body an action takes. It gets an
operation's name and returns how a caller of the target gives a body:

| Key | Value |
| --- | --- |
| `values` | The types that hold a body of bytes or of text, in words. |
| `tier` | What `codecTier(target)` returns. |
| `feature` | Whether the SDK has the `binary` feature. |
| `once` | The type among `values` that can be sent only once, if there is one. |
| `source` | How a caller makes a part of a form that is a file. |
| `binary` | `false` for a target that sends no bytes. |

Each bundled `ReadmeEntity` calls `ReadmeEntityActions({ entity })` after the
table of operations, to say that the entity has actions and to link to
`REFERENCE.md`. Both write nothing for an entity without an action.
`actionUses(entity)` returns what the section lists, so a target whose
reference has no section for each entity can tell which one needs a heading.

#### `ReadmeRefServers`

The servers section of a target's `REFERENCE.md`, which each per-language
`ReadmeRef` writes after the constructor's options. It lists each server the
API declares, by the name the `server.name` option takes and with its URL, from the
`servers` fact. Where the model declares one server or none, it writes nothing.

#### `ReadmeRefEvents`

```ts
ReadmeRefEvents({ target, data: '`data()`', direct: '`direct()`' })
```

The section of a target's `REFERENCE.md` that says what a call gives when the
server answers it with an event stream, a body of the type `text/event-stream`,
where the API declares JSON. Each bundled `ReadmeRef` writes it before the
entities' sections, and the component of a target whose SDK does not read such
an answer as text leaves it out. `data` says how the target reads an entity's
data and `direct` names its `direct()` call, both as the Markdown to print.

#### `ReadmeHowtoGraphql` and `ReadmeRefGraphql`

```ts
if (graphqlApi(model)) {
  ReadmeHowtoGraphql({ target })
}
```

How a program sends a GraphQL document of its own, with the client's
`graphql()` method. `graphqlApi(model)` is true for a GraphQL API, where a
request to a path says nothing. Each bundled `ReadmeHowto` then writes
`ReadmeHowtoGraphql` in place of its guides on `direct()` and `prepare()`, and
each bundled `ReadmeRef` calls `ReadmeRefGraphql({ target })`, which writes the
entry of `graphql()`, before the section on event streams. The words of the language
are the `graphql` part of
[the wording module](./project-layout.md#the-wording-module). Both write
nothing for a target without it.

Two functions serve the tables. `graphqlRow(model, target)` gives the line of
`graphql()` for the table of the client's methods, and nothing for another API.
`pathLabel(model)` names what an entity's own endpoint is: `GraphQL field` or
`API path`.

#### `ReadmeErrorsValues` and `ReadmeErrorsGraphql`

```ts
ReadmeErrorsValues({ target })
ReadmeErrorsGraphql({ target, kinds: true })
```

The parts of the README's error section that a target with a `ReadmeErrors`
component of its own calls from it. `ReadmeErrorsValues` writes the table of what
the SDK's error holds, from `errors.error` of
[the wording module](./project-layout.md#the-wording-module).
`ReadmeErrorsGraphql` writes what a GraphQL API's errors mean, where `kinds` is
true, and what the raw `graphql()` request does with a failure. It writes
nothing for another API, so the component writes its own words on `direct()`
only where `graphqlApi(model)` is false.

#### `ReadmeRefValues`

```ts
ReadmeRefValues({
  target,
  forms: [['a `Date`', 'its ISO 8601 text']],
  formless: 'an object that holds itself',
  direct: '`direct()`',
  names: 'an object or a `Map`',
})
```

The section of a target's `REFERENCE.md` that lists the values a call takes
beyond JSON's own types, each with the form it goes out in. Each bundled
`ReadmeRef` whose SDK takes a value of any type writes it after the section on
event streams. `forms` pairs a type of the language with its JSON form,
`formless` names a value that has none, and `names` says from what the raw call,
named by `direct`, takes its headers, its query, and its path parameters. `body`
adds a sentence on the raw call's body. All are the Markdown to print.

#### `TargetLicense` and `TargetVersion`

A port's own `LICENSE` and `VERSION` files, which a per-language `Main` writes
into the target's directory on every `generate`. The licence is the project's
MIT text, with the year and the publisher the root `LICENSE` names; the
version file holds the target's `publish.version`. A template copied at
`target add` would keep the year and the version of the day it was copied.

`LICENSE_EXCLUDE` and `VERSION_EXCLUDE` go in the `exclude` list of the
`Main`'s copy of its template tree, so a `LICENSE` or `VERSION` left in a
project's `.sdk/tm/<target>/` by an older add cannot replace the file these
components write.

#### `FeatureHook`

```ts
FeatureHook({ name: 'PreRequest' }, () => { /* per-feature emission */ })
```

Renders the per-stage hook dispatch. For each **active** feature that
declares the named hook as active, the children are invoked once with the
feature as the argument. Features that do not declare the stage (or have
no `hook` map) are skipped — never a crash.

`Jostraca` (the engine constructor) is also re-exported.

---

## Helpers

### `requirePath(ctx$, path, flags?)`

Require a module resolved at `<ctx$.folder>/.sdk/dist/<path>`.

- With no flags, a missing module throws.
- With `{ ignore: true }`, a **genuinely missing** module logs a
  `require-missing` warning, naming the path it looked for, and returns
  `undefined`. A module that
  resolves but throws while loading (syntax error, bug, missing nested
  dependency) still propagates — so a broken optional template is never
  silently skipped.

```ts
const Quick = requirePath(ctx$, `./cmp/${target.name}/ReadmeQuick_${target.name}`, { ignore: true })
if (Quick) Quick['ReadmeQuick']({ target })
```

### `isAuthActive(model) → boolean`

True unless the model opts out of auth. The project's own config decides
when it says so explicitly; otherwise the spec-derived signal governs:

1. `main.kit.config.auth.active` set to `true` or `false` (per-SDK, in
   `config.aontu`)
2. `main.kit.info.auth === false` (apidef: the spec declares no
   authentication)

The generated credential code, documents, and examples all follow it, so
the SDK of a public API places no credential and documents none. An API
whose spec omits its security schemes (GitHub's official OpenAPI does) gets
a credential only when the project sets
`config: auth: { active: true, prefix: 'Bearer' }`.

### `clientOptions(model) → ClientOption[]`

The rows of a client options table, as
[`optionDocs`](#optiondocsmodel-omit--optiondoc) gives them: every option
the records hold, under its path. Until 5.0.0 the rows were
`{ name, kind, desc }`, from a fixed list; a component that prints `kind`
reads `type` now.

### `optionPath(model, id) → string | null`

Where a caller sets an option: the path its record gives, read by id, or
`null` where the record is retired or the model has none. A component that
prints an option's key in prose reads it here, so the text follows a
project's rename.

### `optionPairs(model, values) → OptionPairs`

Values placed at their options' paths, for a component that prints a
client's options as code. Each entry of `values` is `[id, value, note?]`: a
value is the code to print, or the pairs of a map nested under its key, and a
note is a comment a renderer may print before the key. Options whose paths
share a block share its pairs, and an option the model does not have is left
out. `jsObject(pairs, indent?)` prints the pairs as a JavaScript object
literal: on one line, or, given an `indent`, one key per line, each note a
comment on the line before its key.

### `clientPairs(model, target, language, values, on?, write?) → OptionPairs`

What a client that a document builds outside test mode passes: `values`, as
`optionPairs` takes them, then each option that
[`requiredOptions`](#requiredoptionsmodel-target-on--id-value) lists and
`values` leaves out, its value written in the `language`. `on` names the
features the example switches on. `write` wraps the text of each value added, as
`(code) => ({ code })` does for `optionMap`.

### `optionLines(pairs, line) → OptionPairs`

`pairs` with each map of the second level written as one piece of code by
`line`, for a target whose writer puts every nested map on lines of its own. A
client that switches many features on then takes one line for each.

### `requiredOptions(model, target, on?) → [id, value][]`

The options a live client of `target` is refused without, by id, each with the
value [an example gives it](./model.md#what-an-example-gives-a-required-option).
An option of a feature is among them where the model starts the feature or `on`
names it. One with no value to write is left out; the `required` fact lists
those too.

### `optionVariables(model, target, on?) → OptionVariable[]`

For a program that wraps an SDK, as `go-cli` does: the environment variable it
takes each option of [`requiredOptions`](#requiredoptionsmodel-target-on--id-value)
from. Each entry holds the option's `id` and `path`, the variable's `name`, and
the `example` that `requiredOptions` gives. Its `text` is true where the
variable's text is the value, and false where the program reads it as JSON. An
option that the program reads from another variable already, such as the base
URL, is among them.

### `credentialIds(model) → string[]`

The ids of the options the primary security scheme reads, its credential's
first: `apikey`, `token`, `username` and `password`, or `key.id` and
`key.secret`, unless the project binds others. Empty where the model takes
no credential. A component that prints a client's credential reads its id
here, and its path through `optionPath` or `optionPairs`.

### `serverVariableOption(model) → string`

The id of the option a caller passes the server URL's variables in:
`server.variable` where the model has that record active, else
`server.name`.

### `guardModel(model, log?) → model`

Prepare a model before anything reads a fact from it. It renames an entity
name no target can hold, a leading digit or two names that meet once case is
ignored, together with the model's references to that name. It also switches
off a flow step whose call the runtime would refuse. Given a `log`, it reports
each change.

`generate()` applies it and then the fact pass, `applyFacts(model)`. A tool
that reads facts from a model `generate()` did not prepare, such as docgen
running alone over `sdk.json`, applies both in that order. Applying it to a
prepared model changes nothing.

### `deriveSecurity(model) → model`

Write `main.kit.info.security` on a model that apidef 9 built, from its
`info.scheme` and `info.requirement`, in the shape apidef 8 writes, and
return the model. A model with no `info.requirement` is left as it is, and
a key already under `info.security` keeps its value.
[The model reference](./model.md#mainkitinfo-from-apidef) gives the rule.

`generate()` applies it before `guardModel`, and the fact pass applies it
again, so a tool that calls `applyFacts(model)` needs no call of its own.

### `infoSecurity(info) → object | undefined`

The value `deriveSecurity` writes, computed from one `main.kit.info` and
returned without changing it: the scheme a client sends alone, with its
`alternatives` and its `exchange`. It returns `undefined` where `info` has
no `scheme` map, or no set in `requirement` that names only schemes the map
holds. A tool that reads the compiled `sdk.json` directly calls it, since
that file holds what apidef wrote.

### `unsignedDigests(model) → UnsignedDigest[]`

List each digest a declared signing scheme needs that an active target's
signer lacks, as `{ target, scheme, digest }`. A target declares the digests
its signer carries in its model, as `sign: digest: [...]` beside
`provides: sign`; one that declares none is left out. The generated client of
a listed target refuses that scheme at construction with `hmac_digest`,
naming the digest.

### `warnUnsignedDigests(model, log) → UnsignedDigest[]`

Report what `unsignedDigests(model)` finds as one warning on `log`, naming
each target and the digest it lacks, and return the list. `generate()` calls
it once per run, after the fact pass.

### `targetLanguage(ctx$, target) → Language`

What a target says about the language it writes. A target supplies it as the
`LANG` that `src/cmp/<target>/Language_<target>.ts` exports, and a helper
that writes source in a language takes that value. A shared component loads
the language of the target it renders for with `targetLanguage`. The parts a
`Language` can hold are listed under
[the language module](./project-layout.md#the-language-module).

A helper below that takes `lang` takes that value. The name of a bundled
language is accepted in its place, so a component written before a target
carried its own module still runs.

### `targetWording(ctx$, target) → Wording`

How a target's language words the sections every target's documents share:
the `WORDING` that `src/cmp/<target>/Wording_<target>.ts` exports. A shared
component loads it for the target it renders for. The parts are listed under
[the wording module](./project-layout.md#the-wording-module).

### `JSON_LANG`

The `Language` of JSON, the notation the generator writes data in. A
component passes it as `lang` to `stringLiteral`, `sourceString` or
`templateSafe` for text it embeds in JSON, whatever language the target
writes.

### `sourceString(lang, text) → string`

The inside of a double-quoted string literal in the language `lang` that
holds `text`, with every `$` written as that language's escape. A component
prints text from the spec in generated source through it, so the template
pass never reads a `$$` in the text as a model path. It throws for a language
whose module holds no `string.dollar`.

### `stringLiteral(lang, text) → string`

The whole string literal, quotes included, that holds `text` in the source of
the language `lang` (or `JSON_LANG`). Every quote, backslash, control
character and interpolation form of that language is escaped, so text from
the API definition, such as a route that holds a quote or a backslash,
compiles as the string it is. Each bundled SDK target's test components write
such text through it. It throws for a language whose module holds no
`string.literal`.

### `templateSafe(lang, text) → string`

Source already formatted for the language `lang` (or `JSON_LANG`), with the `$` of
each `$$` run written as that language's escape and every other character as
it was. A component passes formatted data that holds text from the spec
through it, so the template pass reads no model path in that text, and a lone
`$`, such as a type sentinel, is unchanged. Each `$$` in the source must lie
inside a string literal.

### `envLocalAt(ctx$, target) → string`

Where `.env.local` goes, as a target's own README states it: every generated
live test reads the file from the project directory. It answers
`at the project root`, unless the target is generated in another repository:
then it names the SDK project that generates the target, with the path back
to it from the target's directory. A `ReadmeHowto_<lang>` component ends its
"Create a `.env.local` file" sentence with it.

### `registryNote(model, targetName) → string`

The sentence a target's install section states its registry with, read from
the target's registry state: published to the registry, not yet published to
it, not published to it, or not published to any package registry. A
`ReadmeInstall_<lang>` component writes it where the section turns to a
release tag or a source checkout.

### `readerDir(target) → string` and `cdTarget(target) → string`

A target's directory as its own documents name it. For a target generated
in a folder of the repository, `readerDir` answers that folder, so a command
the README gives from the repository root enters it, and `cdTarget` answers
`cd <folder> && `. A target generated at the project root or in another
repository is the directory its README sits in: `readerDir` answers `.` and
`cdTarget` answers an empty string. The per-language `ReadmeHowto` and
`ReadmeInstall` components build every `cd` line and checkout path with them.

### `collectDeps(model, targetName, targetDeps) → DepEntry[]`

Collect target-language dependencies from features and from the target's
own `deps` block, applying the active-flag rules:

- **feature deps** are included when `dep.active === true` (default off);
- **target deps** are included when `dep.active !== false` (default on).

A feature dependency that says `optional: true` is left out: the SDK can
use it and does not require it, so a manifest built from this list does
not make the SDK's install resolve it.

```ts
type DepEntry = {
  name: string
  version: string
  source: 'feature' | 'target'
  owner: string      // the feature, feature.plugin or target that declared it
  optional: boolean
  raw: ModelDep      // original dep object (for replace/kind/etc.)
}
```

### `optionalDeps(model, targetName, targetDeps) → DepEntry[]`

The feature dependencies that `collectDeps` leaves out because they say
`optional: true`, under the same active-flag rules, for a manifest that
can name a dependency without requiring it: Composer's `suggest`. A name
that another declaration requires is not optional, and is in
`collectDeps` instead.

### `stationLibrary(model, targetName) → string | undefined`

The station library package the generated main module loads for
self-registration with [voxgig/station](https://github.com/voxgig/station)
(station design §6.2 path 1): only when it is installed, except in go,
which imports it outright. Defined only when the model carries an
**active** `station` feature (installed via
`package add @voxgig/sdkgen-station`) that declares an **active** dep for
`targetName` in its `deps.<target>` block — the entry that gives the
generated manifest its station dependency, so the two cannot name
different libraries. It counts when it says `optional: true` as well,
though the manifest then names it without requiring it, or not at all.
`undefined` means: emit no registration.
Perl is the exception: its station feature carries the library in its own
source rather than declaring a dep, so a perl main registers whenever that
feature applies to the target.

### `buildIdNames(entity, flow) → string[]`

Build the placeholder id names a test populates into `setup.idmap`: the
entity's own ids (`<entity>01..03`), the ids of every ancestor entity
`paramAncestors` gives, and every literal string referenced by
`step.match` / `step.data` across the flow. `$`-suffixed sentinels are
skipped and the result is de-duplicated.

### `flowOwnIdParams(entity, step) → string[]`

The names a flow step's match binds that a route of the step's operation
ends in, other than `id`: the entity's own id under the name the route gives
it, as in `DELETE /star/{star_id}`. A generated flow test fills each one from
the record the flow created, never from the id map, which holds the ids of
parents and of records the fixture seeds.

### `flowRemoveChecked(entity, step) → boolean`

Whether a generated flow test checks a remove step by a load of the same
match: the entity has an id, and a load that gives `id` and the names the
step binds reaches a route. Run offline, the test then loads the record
before the remove and expects a load after it to fail as not found, so a
remove that removes nothing, or removes another record, fails the test. A
live run makes neither load: an API may keep a removed record readable, or
answer for it with another status.

### `paramAncestors(entity) → string[][]`

The chains of `entity.relations.ancestors`, each reduced to its links by
path parameter and given as the references the model holds. A string link
counts, and so does a record of kind `param`, which gives its `entity`. A
link of any other kind is left out, and a chain left with no link is
dropped. An entity with no `relations` gives `[]`. The
[model reference](./model.md#what-an-entity-belongs-to-relations) lists the
kinds, and `ts/test/helpers.test.ts` pins the reading for both forms.

### `hasParamAncestors(entity) → boolean`

Whether `paramAncestors(entity)` gives a chain, which is when a route of the
entity needs another entity's id. Each quick-start component picks its
nested entity with it.

### `getMatchEntries(step) → [string, any][]`

The user-facing entries of a flow step's `match` object — keys ending in
`$` (jostraca/aontu sentinels) are filtered out.

### `alongsideNote(model, targetName) → string`

The note the shared `ReadmeIntro` ends a language introduction with, naming
what the project generates beside that target: other languages, the CLI, and
the MCP server, read from the active targets. It returns an empty string when
the project generates nothing else. A per-language component that writes its
whole introduction itself can call it for the same note.

### `seriesList(items) → string`

The items as a series: `a`, `a and b`, `a, b, and c`. Each language's quick
start heads its step over the entity's writes with it, naming only the
operations the entity has.

### `entityItemsPhrase(name) → string` and `entityListVar(name, lang) → string`

The two forms a document uses for more than one entity, so that no
generated text appends `s` to an entity name. `entityItemsPhrase('Status')`
is `the Status items`, for prose such as a comment over a `list` call.
`entityListVar(itemVar, lang)` names the variable that holds a `list`
result, from the variable for one of its items: `statusList`, or
`status_list` or `status-list` where the language's `words` part says
`snake` or `kebab`.

### `entityOpPhrase(op, name) → string`

What an example's call does to one record, for the comment over it:
`entityOpPhrase('create', 'planet')` is `Create a new planet`, and any other
operation reads as `Update a specific planet` does.

### Example helpers

What a target's language and wording modules build an example from:

- **`entityName(ent) → string`** — the entity's `Name`, or its name with a
  capital first letter where none is derived yet.
- **`exampleParts(lang, x) → { v, factory, arg }`** — the parts of the
  example a shared section shows for the entity `x.ent` and the operation
  `x.op`: the variable `v`, the `factory` call that makes the entity and the
  argument `arg` of the operation, written by the `call` part of the
  language's module. It throws for a language that has none.
- **`exampleValue(grammar, type, placeholder?) → string`** — the literal the
  `grammar` of a `call` part writes for a value of the canonical `type`; a
  string holds `placeholder`, which defaults to `example`.
- **`ownFetchLoad(model) → { at, ent, idF } | null`** — what a README's test
  calls on a client that a block gives a transport of its own: `ent`, the
  first active entity whose `load` keeps the JSON of its answer whole as its
  record, with its id field, and `at`, the path of the `system.fetch` option,
  in keys. `null` where the SDK has no such `load`, or the project retired the
  option.
- **`introCall(lang, x) → PrimaryCall | null`** — the call the root README's
  first example makes on the entity `x.entity`, as `{ expr, resultVar,
  isVoid }`, or `null` where `x.op` is not `list`, `load`, `create`,
  `update` or `patch`.
- **`mockExample(ent, op, lit, more?) → { key, record, call }`** — a
  test-mode example of the operation `op`: the `record` it seeds under `key`
  and what its `call` sends to find that record, each a list of `[name,
  literal]` pairs. `lit` writes the literal of one member, `{ name, type, id,
  text }`, where `id` says that the member holds the key and `text` is what a
  string holds; it returns `null` to leave the member out. `record` is `null`
  for a `create`, which reads no record, and `call` is `null` where the call
  takes no argument. `more` adds that many of the fields a create requires to
  the record.
- **`fieldsComment(op, opname, open, close?) → string`** — the comment line
  that ends the example of an `update`, `Fields to update`, or of a `patch`,
  `Only the fields to change`, between `open` and `close`. It is `''` where
  the operation declares no request body, so has no field to name.
- **`optionMap(pairs, spell) → string`** — the option pairs that
  `optionPairs` returns as one map literal, nested as they are. `spell`
  gives the `open`, `close` and `sep` text and the functions `key` and
  `str` that write a key and a string value. A value given as `{ code }` is
  printed as it is. The result is `''` for no pairs.

### Wording helpers

The paragraphs every target's documents share, each taking the words that
differ by language, so a wording module supplies the words alone:

- **`errorsDirectLead(call, fails, returns) → string`** — the opening of
  the error handling section's paragraph on `direct`: the name of the
  `call`, the verb for failing (`throw`, `raise`) and what the call returns.
- **`explainFeatureClass(lang, point, spec, extra?) → string`** — the
  paragraph that says a feature is a class of the language named `lang`,
  with `point` and `spec` as two of its hook methods.
- **`explainState(op, fence, code, make) → string`** — the paragraph on
  entity state after `op`, with the example `code` in a block tagged
  `fence` and the name of the `make` call.
- **`explainDirect(direct, prepare) → string`** — the paragraph on the two
  low-level calls, by the names the language gives them.

### `directRoute(model) → DirectRoute`

The route a `direct()` or `prepare()` example calls, as `{ path, method,
param }`: a route with one path parameter that no generated method reaches,
else an active entity's own, else the placeholder `/api/resource/{id}` when
the model has neither. Each language's how-to, quick reference, and error
section call it, so every example names a route the API has.

### `directPoint(entity, opname) → point`

The route an entity's generated direct test calls for `load` or `list`: the
operation's primary route when examples fill its required parameters, else
the first route that examples fill, else the primary route. Every target with
a live direct test calls it, offline and live, so a test never blocks on a
parameter that another route of the operation does not need.

### `featureDocs(model, target?) → FeatureDoc[]`

The features a target's documents describe: every active feature of the
model that applies to the target, leaving out `base`, sorted by name.
Without a target, every active feature. Each entry carries the feature's
name, its class name, its version, its title (inline, and escaped for a
table cell), its transport role, whether it is on by default, the path a caller
switches it on or off at, its active hooks, and its option rows. The shared
README and REFERENCE feature sections read it, and a per-language component that
lists features calls it so that it lists the same ones.

### `activationNote(features) → string`

The line that a REFERENCE writes before a client with these `featureDocs` entries
switched on. It names the `feature` option where every switch is set there, and
the client options where the project moved one out.

### `optionDocs(model, omit?) → OptionDoc[]`

The rows of the client options table, by group and then by name, each as
`{ name, id, group, type, typeCell, value, desc, credential }`: the path a
caller sets, the id and group of the record set there, the type as
`struct.validate` names it, and again escaped for a table cell, the default
as a code span escaped for a cell (`''` where there is none), and the
description escaped for a cell, which is the record's `when.required.desc`
where the project requires its credential and the record has one. The row of
the option that takes the server URL's variables also names them. It reads
the `optdoc` fact, which the fact pass builds from the option records, and
leaves out a row that fact marks unlisted and every row whose record id is
in `omit`, or under one.
`ReadmeRefOptions` prints it; a package's own reference component calls it to
list the same rows.

### `configOptions(model) → object`

The options a generated config holds, which every client starts from beneath
the caller's own: `base` from the first server, `server.variable` with each
URL variable's default, `''` where it has none, `auth` where the client
takes a credential, and the project's `headers`. `configDefinition`
writes it as the config's `options`, and the client options table reads its
defaults from it. For a target that reads its options through the table,
`configDefinition` moves each default to its option's path, and leaves out a
default whose option is off.

### `configPlaced(model, targetName) → boolean`

Whether the option records move a default the target's config holds, or
switch one off. The literal form of a config writes each default at its id,
so a target's `Config` component writes the data form where this is true.
It is `false` for a target that does not read its options through the table.

### `optionTable(model, targetName) → OptionEntry[]`

The entries a target's generated `Schema` module carries as `OPTION`, in id
order: one per record the target carries, active or not, each with its
`slot`, `path`, the earlier paths a caller is refused at (`was`), and its
`active`, `required` and `secret` flags. An entry the model moves also holds
the generator's path for it, as `home`. An entry whose option is off also
holds the value read in its place, as `default`, and `retired`, the record's
`reason`, where the generator has the option on. A required entry holds the
value the generated tests give it, as `example`, where there is one. A
feature's option names the feature and the key its source reads. The
[model reference](./model.md#targets-that-read-options-through-the-table)
says what construction does with each.

### `consumedTarget(model, target, sdkrel) → Consumed`

The installed target that a consumer such as `go-cli` builds on, which the
consumer's model names with `consumes`, and where that target is. `sdkrel` is
the path from the consumer's folder back to the project, which `Main` gives a
component as `ctx$.stdrep.SDKREL`. It throws an `SdkGenError` that names
`voxgig-sdkgen target add` when the model has no target of that origin, and one
that names the switch when the model has one but switches it off.

- `name`: the target's installed name, the origin or an alias of it.
- `path`: the path from the consumer's folder to the target's.
- `dir`: the target's folder in the repository the two share, `''` when they
  share none.
- `away`: whether the target is generated into a repository of its own, and
  `url`, that repository's address when the model names one.

### `copiedFiles(ctx$, from, exclude?) → string[]`

The files that a `Copy` of the folder `from` writes, in sorted order, each by
its path inside that folder. Pass the `exclude` list the `Copy` gets. A name
that ends in `-jostraca-off` is left out, as are the build and editor leftovers
that no copy carries. The `lua` target's `Main` calls it to list the copied
modules in the rockspec, and a target of your own can use it for any manifest
that names each file.

### Body codec helpers

What a component reads about bodies that are not JSON. The model reference
describes [the bodies themselves](./model.md#request-and-response-bodies).

- **`modelCodecs(model)`** — which body codecs the model's active points
  need: `form`, `multipart`, `raw`, and `slots` when an entity has a binary
  slot.
- **`codecsUsed(model)`** — the same answer keyed by codec name, with
  `handle` standing for the slots.
- **`codecSuite(model) → boolean`** — whether the SDK ships its codec
  suite: the model uses a codec, or an active point sends or answers a raw
  body. A raw request body needs no codec source, so a suite shipped for one
  alone finds none of them.
- **`codecExcludes(model) → RegExp[]`** — the patterns a target's `Copy`
  excludes: the source of each codec the model does not use, and the codec
  suite when `codecSuite` says no.
- **`cleanSkips(model) → { body, raw, answer }`** — what a target's clean
  suite leaves out. `body` says why no write sends a body of bytes, and is
  empty where one does; `raw` lists the operations that answer a plain call
  with text or bytes, by `entity.op`; and `answer` says why no other operation
  answers. Each text names the operations the suite cannot use.
- **`entitySlots(entity)`** — the entity's binary slots, sorted by name. A
  slot is an action whose points answer or take bytes, and the entity's own
  bytes are the slot with the empty name. Each holds its `name`, the
  operation that reads it as `read`, and the one that writes it as `write`,
  where it has one.
- **`slotMedia(entity, slot)`** — what a slot's points declare, as
  `{ read?, write?, max? }`: the media type it answers, the one it takes,
  and the smallest declared size bound.
- **Slots behind a link** — `modelCodecs`, `codecsUsed`, `codecExcludes`,
  `entitySlots` and `entityMatchItems` take `{ links }` as their last
  argument, with the ways in which the target's SDK moves a file by a link:
  pass the `links` of `fileMethods(model, target)`. The slots that a `bn.link`
  names then count, and each holds the operation and the action that hand out
  its link as `link.read` and `link.write`. A link that opens an upload
  session counts where `{ sessions }`, given beside `{ links }`, lists its
  dialect, and `link.write.session` then lists the dialects of that link.
  Without the option they answer as before.
  **`linkedSlotOptions(model, target) → { links, sessions, parts? }`** — that
  option for a target whose handles move a file by a link: both ways, and each
  dialect that a plugin of the target's SDK speaks. `parts` is there where one
  of them uploads in numbered parts: the model's entities, since a part or the
  completion can be an operation of another entity.
  **`slotsInSession(slots)`** — of the slots that `entitySlots` answers, the
  ones that a handle writes in an upload session at a link.
- **`slotMatchItems(ent, slot, way)`** — the members an example gives the
  entity's match before it calls the slot's handle, where `way` is `read` or
  `write`: the id, then each argument the slot's endpoint requires, in the
  path, the query, a header or a cookie.
  **`slotArgsItems(ent, slot, way)`** — what the same example gives in the
  call's `args` option: where a link moves the slot's bytes, each field that
  the operation which answers with the link requires in its body.
  **`sessionMatchItems(ent)`** — the same for the `send` of an upload
  session, without the path parameters, which the record that its `create`
  answered gives. With `{ parts }` it answers for an upload in parts: what the
  operations of the upload require beyond the values that the SDK states.
  **`fileCallItems(ent, op)`** — the members a file example passes to an
  operation itself: the id, then what else the call requires.
- **`fileExampleText(ent, item)`** — the text a file example gives one of
  these members whose type is text: `<entity>_id` for the id, `*` for the
  `If-Match` header, and the member's own name for any other.
- **`CODECS`** — the codec names: `form`, `multipart`, `raw` and `handle`.
- **`CODEC_DIR`** — `codec`, the directory a target keeps one source per
  codec in.
- **`CODEC_TIERS`** — the tiers in order: `none`, `encoded`, `streamed` and
  `resumable`.
- **`codecTier(target)`** — the tier a target's model declares as
  `codec.tier`, or `none`.
- **`atTier(target, tier) → boolean`** — whether the target has reached that
  tier.

### Typing helpers

The typed-model subsystem (full picture:
[typed models](./typed-models.md)) exports:

- **`canonToType(sentinel, lang) → string`** — map a canonical type
  sentinel (`` `$STRING` ``, …, or the `['`$ONE`', [members]]` union
  form) to a concrete type name in `lang`, from the `type` part of its
  module. An unknown sentinel reads as the language's `type.any`, and a
  language with no `type` part as `any`; it never throws. `` `$BINARY` ``,
  which `opTypeShape` gives to the content of a file, reads as the language's
  `STRING` where the module names none.
  **`canonKey(sentinel) → string`**
  normalizes a sentinel to its bare key (`'`$STRING`' → 'STRING'`).
- **`OP_SUFFIX`** / **`opTypeName(Name, op) → string`** — the generated
  request-type name scheme (`<Name>LoadMatch`, `<Name>CreateData`, …).
- **`opRequestShape(ent, op) → { items, fromParams }`** — an op's request
  members with the required/optional decision applied (the partiality
  policy). A body member that only some of the op's endpoints send is
  optional, and its `requiredBy` lists the endpoints that send and require
  it, each as `METHOD /path`. Where the definition names no member of the
  body, the entity's fields stand in for it, each optional and marked
  `assumed`. **`opParams(op)`** is the underlying param
  merge (dedupe by name; required = intersection across points; `$action`
  points excluded). Where the routes differ in path and no parameter is
  required on all of them, both take the entity's own route alone: the one
  that ends in a parameter, else the one with fewest segments. Examples,
  generated tests and the quick start use this pair, so that each call they
  show reaches one route. A query parameter that carries the client's own
  credential is never required, and its item is marked `credential`. The
  client sends it, so no example and no generated test passes one.
- **`opTypeShape(ent, op)`** / **`opTypeParams(op)`** — the same for an
  op's request type and its validate spec, which every `EntityTypes_<lang>`
  component and the spec builder use. Every parameter of every route a call
  can select is a member, required only where every such route requires
  it, and otherwise optional with `requiredBy` naming the routes that
  require it. The client's own credential is optional there, and
  `requiredBy` names only a route that a call reaches by passing it. Where
  routes give a parameter different types, it takes either, as a `$ONE`
  union. The members are `opRequestShape`'s, in its order, then the
  parameters only other routes declare, then the body that a list, load or
  remove sends, then the headers and cookies, so a member the type had keeps
  its position. An item of that body, a header or a cookie says where it goes
  (`in`), and the last two the name they have there (`wire`). Where
  `opRequestShape` gives the entity's fields because the own route declares
  no parameter, the type keeps those fields. `actions` holds the shape of
  each action of an op that has a plain route beside them: its name
  (`action`), its `items`, and whether its body is raw bytes (`raw`).
  `open` is true for a create, update or patch whose definition names no
  field of a JSON body, so that a call may give any name. `closed` is true for
  a GraphQL operation that takes no argument and has no action, so that a call
  may give none.
- **`pointSelect(point) → { exist?, unless?, $action? }`** — what a call
  chooses a point by: its `q`, whose `exist` leaves out what
  [the client sends by itself](model.md#api-model-attributes), and in `unless`
  the names with which a call takes another point instead. A component
  that compares points, or reads which names one requires, calls this and
  never reads `q.exist`.
- **`entityMatchItems(ent) → { name, types }[]`** — what an entity's match
  holds: each active field of its record, then each path parameter of its
  active points, then each query, header and cookie argument of the points
  that a slot's handle or an upload session calls, with every type the name is
  given. A header or cookie the client sends its own credential in is left
  out.
  **`matchTypeNames(entityColl, key, rule?) → Record<string, string>`** —
  the name of the type for it, by entity: `<Name>Match`, numbered from 2
  (`<Name>Match2`) where a generated type or class already has the name. A
  target's language module calls it under its own `key`, with a `rule` that
  adds what its language declares beside the types: `held(entityColl)` lists
  further names, and `typeName(ent, entityColl)` gives the data type's name
  where the language renames one.
  **`tsMatchTypeName`**, **`goMatchTypeName`** and **`pyMatchTypeName`**
  (each `(ent, entityColl) → string`) are the bundled forms for those three
  targets, kept for a component written before the targets carried their
  own.
- **`entityClassName(ent, entityColl) → string`** — collision-free entity
  class name (`<Name>Entity`, disambiguated when it would clash with a
  generated type name).
- **`constructorNames(entityColl, key, form) → Record<string, string>`** —
  the constructor of each entity's class, by entity, as `form` writes it
  from the class name, numbered (`NewLicenceEntity2`) when it would meet a
  generated type or class name, such as the class of a `new_licence` entity
  beside `licence`. **`entityConstructorName(ent, entityColl) → string`** is
  the bundled form `New<Class>`, kept as the three match-type names are.
- **`entityNames(entityColl) → string[]`** — the names of the collection's
  entities, sorted.
  **`safeNames(all, taken, reserved, suffix, fold?) → Record<string, string>`**
  — the name each of `all` takes: one `reserved(name)` is true for gains
  `suffix`, then the lowest number from 2 that leaves it clear of `taken`
  and of the names already given, compared without regard to case where
  `fold` is true.
  **`typeNames(entityColl, key, reserved, fold?) → Record<string, string>`**
  — the data type each entity declares, keyed by the entity's `Name`, where
  `reserved` marks a name the language or the SDK already has: such a type
  is `<Name>Type`, numbered when another entity's data or request type has
  that name.
  **`memberNames(names, form) → string[]`** — the member a type declares for
  each of `names`, in their order, as `form` writes a name in the language: a
  name that is its own form keeps it, and any other takes its form, or the
  form with the lowest number from 2 that no other member has.
  **`omittedMembers(log, target, why) → { skip(typeName, name), report() }`**
  — counts the members a target's type module leaves out for their names:
  `skip` logs one at debug level, and `report` logs their count in one line,
  with `why`, or nothing where there are none.
- **`entityTypeCollisions(entityColl) → string[]`** /
  **`warnEntityTypeCollisions(entityColl, log, lang)`** — detect (and
  warn about) duplicate generated type names across entities.
- **`entityIdField(ent)`** / **`entityDataIdField(ent)`** — the id-like
  key of the load match / of the data type (they differ; doc generators
  must pick the right one). **`entityOps(ent)`** — active op names of the
  six the bundled targets generate, in canonical order, leaving out an op
  whose every route is an action;
  **`introOps(model)`** — the op names of those six a README introduction
  lists, across every active entity, in canonical order, and none when no
  active entity has one;
  **`entityPrimaryOp(ent)`** — the representative op for a single example;
  **`pickExampleEntity(entityColl)`** — the entity a README example should
  use, preferring one whose example call reaches a route.
- **`opReachable(op, given) → boolean`** — whether a call that gives these
  parameter names, and no `$action`, reaches a route of the op, by the rule
  the runtime point choice applies: only a route without an action that the
  call fills and that does not answer bytes. **`opNeedsAction(op) → boolean`**
  — whether every route of the op is an action, a lone one included, so a
  call must name one with `$action`. **`opNeedsHandle(op) → boolean`** —
  whether every route a plain call of the op can select answers bytes, which
  are read through the entity's binary handle.
  **`routeParams(op) → { name, type, value }[]`** — the path parameters of the
  op's first route without an action, when its path is all a call needs to
  reach it, and none otherwise, each with a test value a URL shows; a
  generated test names them on the entity and in the data.
  **`routeDirectPath(model, op) → string`** — that route's path as the API
  writes it, when a `direct()` call of it can take each placeholder from those
  parameters in the `params` option under the model's names, because no other
  of them stands for the same placeholder on any route of the model; else an
  empty string.
  **`routeCall(op) → { rest: { name, value }[], rivals }`** — what a call
  gives beside those parameters to reach that route, each with a test value,
  and the names among them that are a path parameter of another route. Where
  there are any, a call reaches the first route only when it names that
  route's own parameters too: on the entity, or in the `params` option, they
  give way to a route the call names. Only a route among several needs
  anything beside its path parameters.
- **`opReachableAt(op, given, action) → boolean`** — whether a call that
  gives these parameter names and names this action reaches a route of the
  op; `''` is the plain route. A file flow's step is reached this way, since
  its content travels through a slot or an action.
  **`opReadsRecord(op, given) → boolean`** — whether the plain route that such a
  call reaches answers a record, and not a text or a file, which leaves the
  entity without data. A generated test reads the record only then.
  **`fileContentDigest(content, size, seed) → string`** — the SHA-256, as
  hex, of the content a file flow step describes (`bytes` or `text`), by the
  rule the model states. A generated test compares what it read with this.
  **`leftWrites(flow) → string[]`** — each write that the test of a file flow
  leaves out, with the reason, as the test prints it.
- **`activeArgs(g) → object`** — a point's arguments by kind, without those
  the model switches off (`a: false`), such as the headers an upload
  session's dialect sends itself. **`liveArgs(point) → object`** — the ones a
  live call of the point passes: it leaves the client's own credential to the
  client, unless that is what chooses the route.
  **`pointCredentials(ctx$, point) → { in, name, scheme? }[][]`** — where such
  a call may carry that credential: the alternatives the operation's own
  security names, and last the place the client puts its key in.
  **`entitySession(entity)`** — the upload session an entity is, by its model
  fact (`dialect`, the `append` operation and the `offset` one), or
  `undefined` when it is none the bundled plugins speak. With `{ parts }` it
  answers for an [upload in parts](./features.md#uploads-in-parts) as well:
  the operations `part`, `complete`, `abort`, and `held`, each found in the
  model, with the `size` of a part and the `slot` that the file ends in.

---

## Options in a template

The `ts`, `js`, `go`, `py`, `rb`, `php`, `perl`, `java`, `rust`, `c`, `cpp`,
`clojure`, `swift`, `lua`, `csharp`, `ocaml`, `kotlin`, `elixir`, `scala` and
`zig` targets read their options through the table, so a template or component
written for one of them, a package's included, reads an option the same way.
It then reads the option wherever a project sets it. The names below are those
of `ts` and `js`.
A `go` template takes each from the generated `core` package, in Go's
casing: `core.OPTION`, `core.Option(ctx, entry)` and so on. In `py` they are
in snake case, the `Schema` module is `schema.py` and the helpers are in
`utility/option.py`. An `rb` template calls them in snake case on the
`ProjectNameUtilities` module, which `utility/option.rb` extends, with
`secrets_active?` for `secretsActive`:
`ProjectNameUtilities.option(ctx, ProjectNameSchema::OPTION["base"])`, where
`schema.rb` holds the entries. [A `java` template](#in-a-java-template),
[a `php` template](#in-a-php-template),
[a `perl` template](#in-a-perl-template),
[a `rust` template](#in-a-rust-template),
[a `c` template](#in-a-c-template),
[a `cpp` template](#in-a-cpp-template),
[a `clojure` template](#in-a-clojure-template),
[a `swift` template](#in-a-swift-template),
[a `lua` template](#in-a-lua-template),
[a `csharp` template](#in-a-csharp-template),
[an `ocaml` template](#in-an-ocaml-template),
[a `kotlin` template](#in-a-kotlin-template),
[an `elixir` template](#in-an-elixir-template),
[a `scala` template](#in-a-scala-template) and
[a `zig` template](#in-a-zig-template) have names of their own.

### `OPTION`

Exported by the generated `Schema` module: the entries
[`optionTable`](#optiontablemodel-targetname--optionentry) returns, keyed by
id. An entry is what the accessor takes.

### `option(ctx, entry) → any`

Exported by the generated `utility/OptionUtility` module, with the helpers
below. The value of the option the entry names, from the table the client's
context carries: `option(ctx, OPTION.base)`, or
`option(ctx, OPTION['auth.prefix'])`. A read makes no copy, and costs no
more than a property read of the options map. A context built by hand
carries no table. The accessor then reads the context's `options` map at
the entry's path, as construction would, and without one it reads the table
of the context's client, or else that client's `options()`.

- `featureOption(ctx, name, key)`: a feature's option, by the key the
  feature's source reads.
- `featureOptions(ctx, name)`: a feature's options keyed as its source
  reads them, which is the map the feature's `init` receives.
- `optionAt(ctx, path)`: the option a caller sets at `path`, as the
  config's `needs` names a credential.
- `configOption(ctx, entry)`: the option's default as the generated config
  holds it.
- `secretsActive(ctx)`: whether the `secrets` feature places the
  credential.
- `DERIVED`: the entries of the values construction derives, which the
  accessor reads as it reads an option: `featureorder`, `testmode`,
  `scheme`, `allowmethod` and `allowop`. `option(ctx, DERIVED.testmode)`
  says whether the client is in test mode.

### In a `java` template

The generated `core/Schema.java` returns the entries from `Schema.option()`,
and `utility/Option.java` holds them as `Option.OPTION`, keyed by id, beside
the same accessors as static methods: `Option.option(ctx,
Option.OPTION.get("base"))`, `Option.featureOption`, `Option.featureOptions`,
`Option.optionAt`, `Option.configOption` and `Option.secretsActive`, with
the derived entries in `Option.DERIVED`.
`Option.path(id)` gives the path a caller sets an option at, which a message
that names the option prints.

### In a `csharp` template

The generated `core/Schema.cs` holds the entries in `SdkSchema.Option`,
keyed by id. `utility/Option.cs` holds them as `SdkOption.OPTION`, beside the
accessors as static methods of `SdkOption`, declared in
`ProjectNameSdk.Util`, where `ProjectName` is the SDK's name:
`SdkOption.Option(ctx, SdkOption.OPTION["base"])`, `FeatureOption`,
`FeatureOptions`, `OptionAt`, `ConfigOption` and `SecretsActive`, with the
derived entries in `SdkOption.DERIVED`:
`SdkOption.Option(ctx, SdkOption.DERIVED.TestMode)` says whether the client
is in test mode. `SdkOption.OPTION[id]` is `null` where the target carries
no record of that id. `SdkOption.Path(id)` gives the path a caller sets an
option at, and `SdkOption.FeaturePath(name, key)` the same for a feature's
option, which a message that names the option prints.

### In a `kotlin` template

The generated `core/Schema.kt` holds the entries as `Schema.option`, and
`utility/Option.kt` holds them as `Option.OPTION`, keyed by id, beside the
accessors as functions of the `Option` object: `Option.option(ctx,
Option.OPTION["base"])`, `Option.featureOption`, `Option.featureOptions`,
`Option.optionAt`, `Option.configOption` and `Option.secretsActive`, with
the derived entries in `Option.DERIVED`: `Option.option(ctx,
Option.DERIVED.testmode)` says whether the client is in test mode.
`Option.path(id)` gives the path a caller sets an option at, and
`Option.featurePath(name, key)` the path of a feature's option, which a
message that names the option prints.

### In a `scala` template

The generated `core/Schema.scala` holds the entries as `Schema.option`, keyed
by id, and `utility/Option.scala` holds them as `OptionUtility.OPTION`
beside the accessors, as methods of the object `OptionUtility`:
`OptionUtility.option(ctx, OptionUtility.OPTION.get("base"))`,
`featureOption`, `featureOptions`, `optionAt`, `configOption` and
`secretsActive`, with the derived entries in `OptionUtility.DERIVED`:
`OptionUtility.option(ctx, OptionUtility.DERIVED.testmode)` says whether the
client is in test mode. The object is not named `Option`, since that name
would hide Scala's own `Option` in the SDK's package. `OptionUtility.path(id)`
gives the path a caller sets an option at, and
`OptionUtility.featurePath(name, key)` the same for a feature's option, which
a message that names the option prints.

### In a `php` template

The generated `schema.php` returns the entries from
`ProjectNameSchema::option()`, keyed by id, where `ProjectName` is the
SDK's class prefix. `utility/Option.php` holds the accessors as static
methods of `ProjectNameOption`: `ProjectNameOption::option($ctx,
ProjectNameOption::entry('base'))`, `featureOption`, `featureOptions`,
`optionAt`, `configOption` and `secretsActive`. `entry($id)` gives an
option's entry, and `derived($name)` a derived one:
`ProjectNameOption::option($ctx, ProjectNameOption::derived('testmode'))`
says whether the client is in test mode. `path($id)` gives the path a
caller sets an option at, and `featurePath($name, $key)` the path of a
feature's option, which a message that names the option prints.

### In a `perl` template

Every package of a `perl` SDK takes the SDK's name as a prefix, written
`<Name>` here. The generated `schema.pm` returns the entries from
`<Name>Schema::option()`, and `utility/option.pm` holds them as
`%<Name>Option::OPTION`, keyed by id, beside the accessors as functions of
the package `<Name>Option`, in snake case:
`<Name>Option::option($ctx, $<Name>Option::OPTION{base})`, `feature_option`,
`feature_options`, `option_at`, `config_option` and `secrets_active`, with
the derived entries in `%<Name>Option::DERIVED`. An entry's `path` is where
a caller sets the option, and `feature_path($name, $key)` gives the same for
a feature's option, which a message that names the option prints.

### In a `rust` template

The generated `core/schema.rs` holds the entries as `OPTION`, a slice in slot
order, and `utility/option.rs` holds the accessors as functions, in snake
case: `option(ctx, entry("base"))`, `feature_option`, `feature_options`,
`option_at`, `config_option` and `secrets_active`, with the derived entries
in `DERIVED`: `option(ctx, &DERIVED.testmode)` says whether the client is in
test mode. `entry(id)` gives an option's entry, or `None` where the target
carries no record of that id. A read returns a copy of the value the table
holds, since generated code changes the maps it reads. `path(id)` gives the
path a caller sets an option at, and `feature_path(name, key)` the path of a
feature's option, which a message that names the option prints.

### In a `c` template

The generated `core/schema.c` holds the entries in `OPTION_ENTRIES`, in
slot order, with `OPTION_COUNT` beside them, and `option_entry(id)` gives
an option's entry by its id. `utility/option.c` holds the accessors:
`option_value(ctx, option_entry("base"))`, `feature_option`,
`feature_options`, `option_at`, `config_option` and `secrets_active`, with
the derived entries in `DERIVED`: `option_value(ctx, DERIVED.testmode)`
says whether the client is in test mode. Each read returns a reference the
caller holds. The accessor is not named `option`, since the SDK's header
renames each name it declares, and that name would rename the
`struct option` of `getopt` in a program that includes the header.
`option_path(id)` gives the path a caller sets an option at, and
`feature_path(name, key)` the path of a feature's option, as a string the
caller frees, which a message that names the option prints.

### In a `cpp` template

The generated `core/schema.hpp` holds the entries, and `util::OPTION(id)`
gives the one for an id. The accessors are functions in `sdk::util`:
`core/types.hpp` declares `option`, `featureOption` and
`OPTION`, and `utility/option.hpp` declares `featureOptions`, `optionAt`,
`configOption` and `secretsActive`. A read is
`util::option(ctx, util::OPTION("base"))`, and `util::DERIVED()` holds the
derived entries: `util::option(ctx, util::DERIVED().testmode)` says whether
the client is in test mode. `util::optionPath(id)` gives the path a caller
sets an option at, and `util::featurePath(name, key)` the same for a
feature's option, which a message that names the option prints.

### In a `clojure` template

The generated `src/sdk/schema.clj` holds the entries as JSON, and
`src/sdk/option.clj`, which `sdk.core` loads, parses them into `OPTION`,
a map keyed by id. The accessors are functions of `sdk.core`,
in kebab case, and each takes the context atom:
`(core/option ctx (core/OPTION "base"))`, `feature-option`,
`feature-options`, `option-at`, `config-option` and `secrets-active?`, with
the derived entries in `DERIVED`: `(core/option ctx (core/DERIVED
"testmode"))` says whether the client is in test mode. An entry's `:path`
is where a caller sets the option, and `(core/feature-path name key)` gives
the same for a feature's option, which a message that names the option
prints.

### In a `swift` template

The generated `core/Schema.swift` holds the entries as `SdkSchema.option`,
and `utility/Option.swift` holds them as `OPTION`, keyed by id, beside the
accessors as functions of the SDK's module: `option(ctx, OPTION["base"])`,
`featureOption`, `featureOptions`, `optionAt`, `configOption` and
`secretsActive`, with the derived entries in `DERIVED`:
`option(ctx, DERIVED.testmode)` says whether the client is in test mode. An
id the target carries no record of gives `nil`, which the accessor reads as
no value. `optionPath(id)` gives the path a caller sets an option at, and
`featurePath(name, key)` the path of a feature's option, which a message
that names the option prints.

### In a `lua` template

The generated `schema.lua` holds the entries as `OPTION`, keyed by id, and
the module `utility/option.lua` returns them beside the accessors, in snake
case: `option(ctx, OPTION.base)` or `option(ctx, OPTION["auth.prefix"])`,
`feature_option`, `feature_options`, `option_at`, `config_option` and
`secrets_active`, with the derived entries in `DERIVED`:
`option(ctx, DERIVED.testmode)` says whether the client is in test mode. A
template takes them with `require("utility.option")`, which generation writes
as the SDK's own `require("<name>_sdk.utility.option")`. An entry's `path` is
where a caller sets the option, and `feature_path(name, key)` gives the same
for a feature's option, which a message that names the option prints.

### In an `ocaml` template

The generated `sdk_schema.ml` holds the entries in `Sdk_schema.option_table`,
an array of `option_entry` records, and `sdk_option.ml` holds the accessors
as functions of the `Sdk_option` module, in snake case:
`Sdk_option.option ctx (Sdk_option.entry "base")`, `feature_option`,
`feature_options`, `option_at`, `config_option` and `secrets_active`. The
derived entries are `derived_featureorder`, `derived_testmode`,
`derived_scheme`, `derived_allowmethod` and `derived_allowop`:
`Sdk_option.option ctx Sdk_option.derived_testmode` says whether the client
is in test mode. `entry id` gives an option's entry, and an id the target
carries no record of reads as unset. An entry's `oe_keys` holds its path
split at each dot, so a read splits no string. `Sdk_option.path id` gives
the path a caller sets an option at, and `feature_path name key` the path
of a feature's option, which a message that names the option prints.

### In an `elixir` template

Every module of an `elixir` SDK takes the SDK's name as a prefix, written
`<Name>` here. The generated `lib/schema.ex` returns the entries from
`<Name>.Schema.option()`, keyed by id, and the module `<Name>.Option` holds
the accessors as functions, in snake case:
`<Name>.Option.option(ctx, <Name>.Option.entry("base"))`, `feature_option`,
`feature_options`, `option_at`, `config_option` and `secrets_active?`.
`entry(id)` gives an option's entry, and `derived(name)` a derived one:
`<Name>.Option.option(ctx, <Name>.Option.derived("testmode"))` says whether
the client is in test mode. `path(id)` gives the path a caller sets an
option at, and `feature_path(name, key)` the path of a feature's option,
which a message that names the option prints.

### In a `zig` template

The generated `core/schema.zig` holds the entries as `OPTION`, an array in
slot order, and `utility/option.zig` holds the accessors as functions, in
snake case: `option.option(ctx, option.entry("base"))`, `feature_option`,
`feature_options`, `option_at`, `config_option` and `secrets_active`, with
the derived entries in `DERIVED`: `option.option(ctx,
&option.DERIVED.testmode)` says whether the client is in test mode.
`entry(id)` gives an option's entry, or `null` where the target carries no
record of that id. A read returns a copy of the value the table holds, since
generated code changes the maps it reads, and `held` returns the table's own
value, for a read that only inspects it. `path(id)` gives the path a caller
sets an option at, and `feature_path(name, key)` the path of a feature's
option, which a message that names the option prints. The SDK's root module
exports the accessors as `option`, so code that imports the SDK reads
`sdk.option.path("base")`.

### A call's `headers`

The control an entity operation takes after its match or data accepts
`headers`, beside `accept` and `signal`: headers for that call alone. A
header named there replaces the one of the same name in the client's
`headers` option, whatever its case, and a header argument of the
operation replaces both. A header given as `null` is removed from the
call. A value under a sensitive name is registered for cleaning, as one in
the client's `headers` option is. A value under the header or the cookie that
carries the credential of the client's scheme is sent in place of the client's
credential.

```ts
await client.Planet().load({ id: 'earth' }, { headers: { 'x-request-id': 'r1' } })
```

In `go` the control is the operation's last argument:

```go
planet, err := client.Planet(nil).Load(map[string]any{"id": "earth"},
	map[string]any{"headers": map[string]any{"x-request-id": "r1"}})
```

`direct()` and `prepare()` take the same control under `ctrl`, and
`graphql()` as its last argument. The `headers` that `direct()` and
`prepare()` take beside `path` are the call's own too, and one of them
replaces a header of the same name in `ctrl`, whatever its case. So is a
parameter in their `query` or their `path`: under the name of a scheme that
sends its credential in the query, it is sent in place of the client's.

## Test kit

`@voxgig/sdkgen/testkit` is the package's second entry point: what an
sdkgen package's own suite uses to install the package into a staged
project and generate from it. The
[package authoring guide](../how-to/author-an-sdkgen-package.md) walks
through it.

```js
const { stageConsumer, generateInto, textGuard } = require('@voxgig/sdkgen/testkit')
```

### `stageConsumer(opts?) → Consumer`

Builds a real project on disk, with `@voxgig/sdkgen` and its peers linked
into its `.sdk/node_modules`. On the consumer, `addPackage(ref)` runs
`package add`, `add(kind, ref)` runs an add through the same dispatch as
the command line,
`compile()` transpiles `.sdk/src/cmp/**`, and `cleanup()` removes the tree.

### `generateInto(consumer, opts) → Promise<GenerateResult>`

A real generation run from the staged project into memory. `opts.model` is
the compiled model. `top: true` also writes the root documents, `outside`
names the destinations of targets generated out of tree, and `external`
relocates targets for this call, as `SDKGEN_EXTERNAL` relocates them for a
run. The result is `{ files, outside, leaks }`: the files by path, the
out-of-tree files by destination, and each placeholder that survived.

### `textGuard(files, opts?) → TextFinding[]`

Reads the Markdown in a `files` map, such as the one `generateInto`
returns, and returns a finding for each line it objects to, without
throwing. A finding is `{ relation, doc, line, cause }`:

| `relation` | The line | `cause` |
| --- | --- | --- |
| `link` | links or changes directory to a path the run did not write, or to an anchor its page lacks | the path, with the anchor |
| `marker` | holds a `$$path$$` marker outside a code span | `unfired` |
| `fence` | opens a code block tagged with a language other than its target's | the tag |
| `fence` | calls `console` inside a code block of a target whose tag is neither `ts` nor `js`, whatever the block's tag | `content:ts` |
| `off` | names a word in `opts.absent` | the word |

`opts.fences` maps a target's directory to the tag its documents use,
beside the bundled targets' tags and the neutral tags for shell sessions
and data; the guard skips a directory it has no tag for. `opts.reference`
replaces the `console` rule with another: `{ fences, content, cause }`,
where `content` is the expression a copied line matches, `fences` the tags
of the targets that may hold it, and `cause` what the finding gives.
`opts.absent`
lists the words, or regular expressions, for what the run left out.
`opts.present` names paths that exist although the run did not write them.
Run it over a generation with `top: true`, so a link to a root document
has something to resolve against.

### `manifestParity(pkgRoot) → Record<string, string>`

The `parity` map of the package's `sdkgen-package.json`, or an empty map.

### `volumeKey(path) → string`, `PLACEHOLDERS` and `SDKGEN_ROOT`

`volumeKey` turns a path into the key the in-memory file system stores it
under: forward slashes, no drive letter. `PLACEHOLDERS` lists the tokens `leaks` reports
for every target; `leaks` also reports the tokens each generated target's
language module declares as `placeholders`. `SDKGEN_ROOT` is the root of the
installed `@voxgig/sdkgen`.

---

## Exported types

`SdkGenOptions`, `DepEntry`, `OptionDoc`, `OptionPairs`, and the model
interfaces `SdkModel`, `ModelKit`, `ModelTarget`, `ModelFeature`,
`ModelEntity`, `ModelDep`, `ModelHook`. The model interfaces document the fields sdkgen
relies on and carry permissive index signatures for the dynamic aontu
metadata.
See the [model schema](./model.md).

---

## Authoring a component

A minimal per-language component, and how it is wired:

```ts
// ts/project/.sdk/src/cmp/ts/Greeting_ts.ts
import { cmp, File, Content } from '@voxgig/sdkgen'

const Greeting = cmp(function Greeting(props: any) {
  const { model } = props.ctx$
  File({ name: 'GREETING.md' }, () => {
    Content(`# ${model.Name}\nGenerated SDK.\n`)
  })
})

export { Greeting }
```

It is invoked from a parent component (e.g. `Main_ts.ts`):

```ts
import { Greeting } from './Greeting_ts'
Greeting({ target })
```

See [Drive generation from code](../how-to/use-the-api.md) and
[Author a brand-new language target](../how-to/author-a-new-language.md).
