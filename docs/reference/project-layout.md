# Reference: project layout

Two layouts matter: **this repository** (the generator) and a
**scaffolded SDK project** (what the generator produces and operates on).

## This repository (`@voxgig/sdkgen`)

`ts/` is the self-contained npm package root; the top-level holds only the
documentation and the `Makefile`. The base model and license each live
once, under `ts/`, and are shipped directly. `ts/README.md` is a short
summary linking to the full top-level README.

```
sdkgen/
├── Makefile                   # build / test / check-model (wraps ts/ npm)
├── docs/                      # this documentation
└── ts/                        # the self-contained npm package root (@voxgig/sdkgen)
    ├── package.json           # npm manifest (main: dist/sdkgen.js)
    ├── README.md              # package summary linking to the top-level README
    ├── LICENSE                # authoritative license text
    ├── bin/
    │   └── voxgig-sdkgen      # CLI entry (target add / feature add)
    ├── build/
    │   └── version.js         # embeds package version into bin/ at publish time
    ├── model/
    │   └── sdkgen.aontu         # authoritative base model schema, shipped directly
    ├── src/                   # TypeScript source (CommonJS, ES2021)
    │   ├── sdkgen.ts          # entry: SdkGen, makeBuild, all public exports
    │   ├── types.ts           # ActionContext + model interfaces (SdkModel, …)
    │   ├── utility.ts         # requirePath, resolvePath, isAuthActive, SdkGenError
    │   ├── action/
    │   │   ├── action.ts      # UpdateIndex, appendIndexEntries, loadContent
    │   │   ├── target.ts      # target_add, action_target, resolveTarget, TargetRoot
    │   │   └── feature.ts     # feature_add, action_feature, FeatureRoot
    │   ├── cmp/               # language-neutral components (delegate per-language)
    │   │   ├── Main.ts  Entity.ts  Feature.ts  Test.ts  FeatureHook.ts
    │   │   └── Readme*.ts     # Readme, ReadmeTop, ReadmeExplanation, …
    │   └── helpers/
    │       ├── collectDeps.ts    buildIdNames.ts    getMatchEntries.ts
    ├── test/                  # Node test runner (*.test.ts, including model compilation)
    ├── dist/                  # compiled output (committed)
    ├── dist-test/             # compiled tests (gitignored, regenerated)
    └── project/
        └── .sdk/              # the scaffold copied into consumer projects
            ├── model/
            │   ├── target/<lang>.aontu       # target definitions
            │   └── feature/<name>.aontu      # feature definitions + index
            ├── src/cmp/<lang>/   # per-language generator COMPONENTS
            └── tm/<lang>/        # per-language TEMPLATES (copied verbatim)
```

### The `ts/project/.sdk/` scaffold

This is the most important directory to understand. For each language it
holds the **two layers** described in
[Components vs templates](../explanation/components-and-templates.md):

| Path | Layer | Becomes |
| --- | --- | --- |
| `model/target/<lang>.aontu` | model | the target definition (deps, ext, module) |
| `model/feature/<name>.aontu` | model | the feature definition (hooks, deps) |
| `src/cmp/<lang>/*.ts` | components | API-specific source (entities, README, tests) |
| `src/cmp/<lang>/Language_<lang>.ts` | components | the target's language, which the generator's helpers are given |
| `src/cmp/<lang>/Wording_<lang>.ts` | components | how the target's language words the sections every target's documents share |
| `src/cmp/<lang>/fragment/*` | components | reusable source fragments |
| `tm/<lang>/**` | templates | language-neutral runtime, copied with substitution |

Built-in SDK targets: `ts`, `js`, `go`, `py`, `php`, `rb`, `lua`,
`csharp`, `java`, `kotlin`, `scala`, `swift`, `rust`, `c`, `cpp`,
`zig`, `perl`, `clojure`, `elixir`, `ocaml`, plus the three consumer
targets `go-cli`, `go-mcp` and `py-data`, which wrap another target's SDK
(`go`, `go` and `py` respectively).

From packs: `dart`, `haskell` and `lean` in
`@voxgig/sdkgen-langpack`, and the consumer target `seneca-provider`
(wraps `ts`) in `@voxgig/sdkgen-infrapack`. Built-in features: `log`, `test`, plus the enterprise
features `retry`, `timeout`, `ratelimit`, `cache`, `cost`, `idempotency`,
`paging`, `streaming`, `proxy`, `telemetry`, `metrics`, `debug`, `audit`,
`clienttrack`, `rbac`, `secrets`, `hmac`, `validate`, and `netsim`, all
inactive by default.

### The language module

The generator holds nothing about a language. A target states what the
generator needs to know in `src/cmp/<lang>/Language_<lang>.ts`, which exports
it as `LANG`. The target's components pass `LANG` to the helpers that write
source, and a shared component loads it with `targetLanguage`. Every part
but the name is optional, and the last column says how a part reads when the
module leaves it out.

| Part | Holds | When left out |
| --- | --- | --- |
| `name` | the language's short name, as a message prints it | required |
| `type.canon` | the type name for each canonical type: `STRING`, `INTEGER`, `NUMBER`, `BOOLEAN`, `NULL`, `ARRAY`, `OBJECT`, `ANY`, and `BINARY` for the content of a file | every type reads as `type.any`, and `BINARY` alone as `STRING` |
| `type.any` | the type of a value of unknown type | `any` |
| `type.union` | the text that joins the members of a union type | a union reads as `type.any` |
| `type.fold` | `true` where type names compare without regard to case | names compare as written |
| `string.dollar` | a `$` as the inside of a double-quoted string literal writes it | `sourceString` and `templateSafe` throw |
| `string.literal` | a function from a text to its whole string literal, quotes included | `stringLiteral` throws |
| `value` | how an option's value is written on one line where a document sets it | each kind of value reads as its neutral form |
| `reserved` | the set of words the language reserves | no name is reserved |
| `globals` | the names an example's variable must not take, beside `client` | none |
| `words` | how a variable name of two words is joined: `camel`, `snake` or `kebab` | `camel` |
| `example` | how the shared example helpers spell a call | the neutral spelling of each part |
| `call` | the variable, the factory call and the literals of the sections that show one call for each entity | `exampleParts` throws |
| `fence` | the tag of a code block in the language | the block has no tag |
| `rank` | the language's place among the targets a document lists first, lowest first, in a project that sets no `docs_order` | listed after the ranked languages |
| `placeholders` | the tokens the target's own templates take on copy, beside those every target takes, each with what it stands for | the guide for agents lists none for the target, and the test kit scans its output for none |
| `package` | how the language names, installs and releases a package | the neutral form of each part |
| `sdk` | what the generated client offers | each part reads as below |
| `commands` | the commands a guide for agents gives for the target's directory | `make build` and `make test` |

The parts of `example`. `litFor`, `matchArg`, `dataArg` and `primaryOpCall`
read them, and docgen reads `bind` for the examples on an entity's page:

| Part | Holds | When left out |
| --- | --- | --- |
| `nul` | the null literal | `null` |
| `truth` | the true literal | `true` |
| `array` | the empty array literal | `[]` |
| `object` | the empty map literal | `{}` |
| `pair` | a function from a member's name and value to the member as a map holds it | `"name": value` |
| `match` | the text that opens and closes a match map | `{ ` and ` }` |
| `noMatch` | the argument of a call that needs no match | no argument |
| `data` | the text that opens and closes a data map | `{ ` and ` }` |
| `method` | a function from an operation's name to the method that runs it | the operation's name |
| `factory` | a function from an entity's class name to the call that makes one | `client.<Name>()` |
| `sep` | the text between an entity and its method | `.` |
| `noArg` | the argument of an operation that takes none | no argument |
| `args` | a function from the argument to the whole argument list | the argument alone |
| `bind` | a function from a call, as `primaryOpCall` returns it, to the statement that makes the call and keeps its result in the call's `resultVar` | docgen shows no example in the language |

The parts of `value`, which `clientPairs` reads for an option the project
requires:

| Part | Holds | When left out |
| --- | --- | --- |
| `str` | a function from a text to the value that holds it | `string.literal` |
| `num` | a function from a number to its literal | the number |
| `truth` | a function from a boolean to its literal | `true` and `false` |
| `nul` | the null value | `null` |
| `list` | a function from the items' code to a list | `[a, b]` |
| `map` | a function from pairs of a key and its value's code to a map | `{ "key": value }` |

The parts of `package`, which `packageName`, `installCommand` and the
release files read. A function among them takes the name and a
`PackageInput`: the model, the target's name, the project's `slug`, its
`origin`, the `base` name of the SDK and the `tagsUrl` of its repository.

| Part | Holds | When left out |
| --- | --- | --- |
| `name` | a function from the `PackageInput` to the package's name | `<origin>-<base>` |
| `declared` | a function that completes a name the model declares | the declared name as written |
| `install` | a function from the name to the command that installs a published package | no command |
| `vendor` | a function from the name to the command that installs from the release tag | a pointer to the repository's tags, for a target that declares a registry |
| `registries` | each registry's name as prose writes it, keyed by the name the model gives | the model's name |
| `tagged` | `true` where a release is its git tag and no registry carries it | the target's declared registry decides |
| `home` | where a package is published when no registry carries it | the registry, else the git tags |
| `named` | `true` where a target that is not an SDK still has a package name | only a declared name counts |
| `requiresTag` | the manifest that requires the wrapped SDK at its release tag, for a target that wraps one | its tag is pushed without that check |
| `main` | `true` for the language whose target declares the project's main package | the project's scoped name is used |

The parts of `sdk`:

| Part | Holds | When left out |
| --- | --- | --- |
| `testClient` | a function from the SDK's name to the call that makes a test-mode client | a guide points at the README's test section |
| `direct` | `false` where the client has no `direct` call | the client has one |
| `entity` | `false` where an operation returns no entity instance | it returns one |
| `ordered` | `false` where features do not run in the order they were added | they run in that order |
| `recipes` | `true` where the target runs declarative live recipes | it does not |

`commands` holds `install`, `build` and `test` as the commands themselves,
`viaMake: true` to give `make build` and `make test` in their place,
`buildFirst: false` where the package needs no build before its tests, so
that a guide names `make test` alone and a publish workflow runs no build
step, and a `note` for a guide to print.

A consumer target writes the language of the target it wraps and carries its
own module for it. A target that has no module at all, such as one a project
installed before modules existed, reads as the bundled language of its
origin did then.

### The wording module

The sections every target's documents share are written by shared
components, and a target states how its own language words them in
`src/cmp/<lang>/Wording_<lang>.ts`, which exports `WORDING`. A shared
component loads it with `targetWording`. Every part is optional, and a
section whose part is left out is written in neutral prose with no code.

| Part | Holds | When left out |
| --- | --- | --- |
| `errors.entity` | a function from an entity's example call to the error handling section's example | the section shows no entity example |
| `errors.direct` | the `direct` paragraph and its example, as text or as a function of the direct route | the section says in plain words how `direct` gives a failure, without an example |
| `errors.error` | a function from the SDK's name to how a program reads the SDK's error: its `code`, its `status`, whether the record is `missing`, and its `message`, each as an expression, with `reach` for the sentence on how to get to the error where the caught value is not of its type | the section has no table of them |
| `graphql` | the raw request of a GraphQL API: the names of `method` and `direct`, the `signature`, the `types` of its three arguments, the `row` of the table of methods, an `example` made from a document, and `err` where a failure's `err` is not the SDK's error | the documents of a GraphQL API leave it out |
| `explanation.featureKind` | the paragraph on what a feature is in the language | required where `explanation` is given |
| `explanation.entityState` | a function from an entity's example, with the match that the entity then holds, to the paragraph on entity state | the paragraph is left out |
| `explanation.direct` | the paragraph on `direct` and `prepare` | the neutral paragraph |
| `station` | flags for what the language's station port does, functions for its install, loader and bootstrap lines, and the names of the client's `options` and `prepare` methods; `port: false` leaves the section out | the section is written with each flag at its default, naming `options()` and `prepare()` |
| `intro.rank` | the target's place among those that can write the root README's first example, lowest first | the target never writes it |
| `intro.example` | a function from the entity the root README's examples call, and its operation, to that example | the target never writes it |

## An sdkgen package

Targets and features are not only the built-in ones. An **sdkgen
package** is any folder with this shape, installed from npm, a git
checkout, or a plain local directory:

```
<package-root>/
├── package.json            # npm packages only; files: [".sdk", "sdkgen-package.json"]
├── sdkgen-package.json     # THE manifest — see below
└── .sdk/                   # shaped byte-for-byte like ts/project/.sdk
    ├── model/
    │   ├── target/<t>.aontu     # one per provided target
    │   └── feature/<f>.aontu    # one per provided feature
    ├── src/cmp/<t>/             # per-target components
    └── tm/
        ├── <t>/                 # per-target templates
        └── <other-target>/      # a feature's source for a target this
                                 # package does NOT provide (an overlay)
```

The `.sdk` subfolder is the convention everything else rests on: it is what
resolution probes for, and it means the whole copy pipeline works on a
package tree unchanged, because it cannot tell one apart from the bundled
scaffold.

```json
{
  "sdkgen": { "package": 1 },
  "name": "@acme/sdkgen-iot",
  "version": "1.4.0",
  "engines": { "sdkgen": ">=3.5" },
  "provides": {
    "target": ["iot-go"],
    "feature": ["circuitbreaker"]
  }
}
```

`provides` is keyed **by kind**, and is validated against the trees on
disk in both directions at `package add`: a claim with nothing behind it
is an error, something on disk that nobody claims is a warning. A target's
claim needs `model/target/<t>.aontu`, `src/cmp/<t>/` **and** `tm/<t>/`; a
feature's definition is the whole of it.

The manifest is **required** for `package add` and **optional** for a
direct ref (`target add <path>/<name>`) — a bare `.sdk`-shaped folder
stays a valid source, and simply records no `package` provenance.

**`ts/project/` is itself one of these**, manifest and all, which is what
keeps the bundled path and the external path on the same code. Its
`provides` is pinned to the actual directory listings by a guard test, so
it cannot drift from the scaffold.

See [Use an sdkgen package](../how-to/use-an-sdkgen-package.md) and the
[CLI reference](./cli.md).

## A scaffolded SDK project

After `npm create @voxgig/sdkgen` and `target add` / `feature add`, a
project looks like:

```
my-sdk/
├── .sdk/                      # build tooling + copied templates/components
│   ├── admin/                 # repository administration scripts
│   │   ├── status.sh          # local status; optional GitHub status
│   │   ├── setup-github-pages.sh  # generated by docgen when Pages is enabled
│   │   └── setup-npm-trust.sh     # generated by sdkgen when a target publishes to npm
│   ├── model/
│   │   ├── api.aontu         # apidef output (entities, operations, info)
│   │   ├── text.aontu        # the project's own README wording (main.kit.text)
│   │   ├── target/            # target defs + target-index.aontu
│   │   └── feature/           # feature defs + feature-index.aontu
│   ├── src/cmp/<lang>/        # components copied from sdkgen by `target add`
│   ├── tm/<lang>/             # templates copied from sdkgen by `target add`
│   ├── log/
│   │   ├── copies.jsonl       # append-only record of what every add copied (commit it)
│   │   ├── base/              # the base of each copy the project changed (commit it)
│   │   ├── conflict/          # incoming copies of a merge that stopped (ignored by git)
│   │   └── generated.jsonl    # append-only record of what every generate wrote (commit it)
│   └── dist/                  # compiled components (the `generate` step requires these)
├── README.md  SKILL.md        # generated root docs and the API's agent skill
├── ts/                        # ← generated TypeScript SDK
├── go/                        # ← generated Go SDK
└── …                          # one directory per active target
```

The `generate` step compiles `.sdk/src/cmp/<lang>` to `.sdk/dist`, runs
the component tree, and writes/merges the result into the per-target
directories (`ts/`, `go/`, …).

It also removes what the model no longer produces. For each output folder,
`.sdk/log/generated.jsonl` records the files each run wrote and the component
that produced each. A file an earlier run wrote is deleted, with any directory
it leaves empty, when that component ran again and did not produce it. A target
or a phase switched off keeps its files, because its component did not run. A
file jostraca declined to write, protected by `JOSTRACA_PROTECT` or by the
`existing` policy, is kept. A file a component writes only when it is absent,
such as `sdk-test-control.json`, is the project's from its first write and is
never recorded. A file whose name differs only in case from one the run wrote,
as an entity renamed from `i_frame_instance` to `iframe_instance` leaves, is
another file on a case-sensitive file system and is deleted. On a
case-insensitive file system both names reach one file, so it is kept, with a
warning naming the case to rename it to. A dry run lists what it would remove.

Wording for the generated README files belongs under `main.kit.text`, in
`.sdk/model/text.aontu`. Generation rewrites `README.md`, and a re-scaffold
rewrites `config.aontu`, so text written in either is lost; see
[`main.kit.text`](./model.md#mainkittext). A project scaffolded before
`text.aontu` existed gets the file on its next re-scaffold, and can set
`main.kit.text` in `project.aontu`, which a re-scaffold also keeps, until
then.

### Repository administration

New projects include `.sdk/admin/status.sh`. Run it from any directory, or use
`npm run status` from `.sdk`. The script reads Git state, the compiled model,
SDK output directories, tool versions, model publication settings, and
documentation outputs. It does not run builds or tests, fetch refs, or contact
package registries. Ahead/behind counts use local tracking refs.

```sh
.sdk/admin/status.sh
.sdk/admin/status.sh --json
.sdk/admin/status.sh --github
```

`--github` also reads recent workflow runs and Pages status through `gh`.
Publication settings describe the model; they do not verify registry releases.

Each target's folder is where a `generate` run would write it: in its own
folder, at the project root, or out of tree, with `SDKGEN_EXTERNAL` applied
as generation applies it. A target written out of tree whose `<name>/` folder
still sits in the project is reported as a stale in-tree folder.

Create-sdkgen supplies the launcher, and sdkgen supplies its reporting code.
Docgen generates `.sdk/admin/setup-github-pages.sh` when a Pages edition and its
CI workflow are enabled. Its `--dry-run` option previews setup, and `--check`
reports whether Pages uses GitHub Actions. Running it without either option
creates or updates the Pages configuration. It does not commit, push, merge,
or deploy.

Sdkgen generates `.sdk/admin/setup-npm-trust.sh` when a target publishes to
npm and its registry state is not `inactive`. For a repository on `github.com`, it registers each
`publish-<target>.yml` workflow as the trusted publisher of its package, using
the package name and repository that the workflow was generated from, so the
two cannot disagree. npm cannot trust GitHub Actions for a repository hosted
anywhere else, so there the script says so and exits non-zero. `--check` compares the configuration npm holds with those
workflows and exits non-zero on any difference. `--dry-run` prints the
`npm trust` commands without contacting npm. Running it without either option
creates a missing configuration and leaves a matching one alone, and
`--replace` also revokes trusted publishers that no workflow names. It needs
an npm login with publish rights. npm offers trusted publishing only once a
package has a version, so a new package's first version is published by hand,
as `.sdk/PUBLISHING.md` describes, and the script runs straight after. These
scripts require the project's `.sdk` dependencies.

Keep project administration scripts in this directory with different names.

### Inside a generated target (e.g. `ts/`)

A generated SDK has a stable internal shape (from `tm/<lang>/` plus the
generated entity/main/readme/test files):

```
ts/
├── src/
│   ├── <Sdk>.ts              # the SDK client (generated)
│   ├── <Entity>.ts           # one per entity (generated)
│   ├── feature/              # base + per-feature runtime (templates)
│   └── utility/              # transport, request/response pipeline (templates)
├── test/                     # generated + template tests
├── README.md  REFERENCE.md   # generated docs
├── SKILL.md                  # generated agent skill for this language
└── package.json              # generated (Package component)
```

Each `SKILL.md` follows the [Agent Skills](https://agentskills.io/specification)
format: `name` and `description` front matter, then how to install the SDK
and build its test client, and every entity with its operations, the route
that a plain call of each one takes, its actions, and the slots that hold its
files.
The root one covers every SDK target, and each target's own covers its
language, and ships in its package where the manifest lists the files that
ship. A coding agent that uses the API reads it; the agent guides beside
it are for maintainers of the SDK. Its rules follow the targets it covers:
where a target's operations return a plain value rather than an entity
instance, as the language pack's `lean` does, the skill and the README's
agent prompt say so. Where the SDK has actions, a rule says how a call asks
for one, and where no entity can be called, one sends the reader to the
client's direct method. The agent guide
phase writes both, so `main.kit.target.<t>.phase.agentguide.active: false`
turns the target's skill off with its guide.

### Building a target on Windows

Windows is supported. A generated target builds and tests on Windows with the
same commands as on Linux and macOS:

- The ts and js `package.json` scripts remove build output through `node`,
  so `npm run build`, `npm test` and `npm run clean` run under cmd.exe and
  PowerShell as well as a Unix shell.
- The `build`, `test` and `clean` recipes of the go, csharp, rust, java,
  kotlin and swift `Makefile` each call that toolchain's own command, such as
  `cargo test` or `dotnet test`, so each one runs from any shell, and the
  command a recipe names can be typed directly where `make` is absent.
- A recipe that still needs a Unix shell is named in the target's README,
  under "On Windows", from the target's `make.unix` list. In most targets
  that includes `publish`. On Windows, run those from Git Bash or WSL.
- The cpp `Makefile` links its tests with `-static`, since Git Bash puts an
  older `libstdc++` of its own first on `PATH`. Link a program of your own the
  same way, or put the folder of your compiler first there. Otherwise it can end
  with exit code 127, and prints nothing.
- A c or cpp SDK holds the four
  [built-in provider kinds](./features.md#provider-kinds-the-built-ins-and-the-plugin-groups)
  of `secrets` there and no other, whichever plugin groups the model switches
  on. The HTTP client that asks the secret stores needs headers of a Unix
  system, such as `netdb.h`.

The `recipes` job in the build workflow generates ts, js, go, csharp, rust
and java projects on Windows and Linux, and runs each one's `build`, `test`
and `clean` recipes as plain commands, with no shell.

## Build outputs

| Directory | Committed? | Produced by |
| --- | --- | --- |
| `ts/dist/` | yes | `cd ts && npm run build` (`tsc --build src`) |
| `ts/dist-test/` | no (gitignored) | `cd ts && npm run build` (`tsc --build test`) |

## See also

- [Model schema](./model.md)
- [Customize templates and propagate the change](../how-to/customize-and-propagate-templates.md)
