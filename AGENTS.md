# AGENTS.md — operating guide for AI coding agents

`CLAUDE.md` is a symlink to this file, so one document serves both names and
there is nothing to keep in step. Edit this one.

## The environment is not a property of this repository

This repository is worked on from MORE THAN ONE MACHINE, and from ephemeral
containers whose installed software differs from each other and from any
developer's workstation. A toolchain, a path or a version present in one is
routinely absent in the next. That matters more here than in most
repositories, because this one generates source for twenty-three targets and
a claim about any of them rests on a compiler somebody happened to have.

Two rules, and they pull in opposite directions on purpose:

- **Never record an inventory of what is installed as though the repository
  owned it.** A list of available compilers describes one machine at one
  moment, and it is wrong the moment it is read anywhere else. This very
  section replaced such a list, which had gone from useful to actively
  misleading in the ordinary course of things.
- **Never conclude that something cannot be built, run or verified without
  checking the CURRENT environment first.** The loop under
  [Verify on the real toolchain](#verify-on-the-real-toolchain--a-structural-guard-is-not-a-build)
  settles it in a second. The converse is the half that goes unsaid: a note
  anywhere in this repository — a design document, a commit message, a pull
  request, a comment — saying a tool "was not available" is a fact about the
  environment that note was written in, and never about yours. A target
  recorded as unverified because an earlier machine lacked its compiler can
  often just be verified.

So state what the CODE requires and cite what enforces it, rather than what
some past run found. `ts/package.json` declares `engines.node: >=24`; the
operating systems and Node versions the whole suite is run on live in
`.github/workflows/nightly.yml`, beside the toolchains whose lanes run only
there, while `.github/workflows/build.yml` runs every pull request's shards
(`ts/build/pr-shards.js`) on ubuntu; and the Vale release the prose gate
measures against is `VALE_VERSION` in `.github/workflows/docs.yml`, which the
`Makefile` reads out of that file rather than restating, so `make
vale-install` fetches exactly what CI ran. Read those rather than copying
them here, where a copy goes stale unnoticed — and note that `VALE` prefers a
`vale` already on `PATH`, so a system install is used as-is and may not be
that version. A resolved version and an absolute path are the same kind of
fact: `git status`, `node --version`, `npm ls <pkg>` and `command -v <tool>`
are the answers, and a path written in a note is that run's path.

Where a gate genuinely cannot run where you are, name it and say so, rather
than letting the checks that did run stand in for the whole.

## Temporary local tool development

Prefer local symlinks to sibling tool checkouts when developing or testing
unreleased Voxgig tools together. Link to the actual package root (for example,
`apidef/ts` or `sdkgen/ts`), build that checkout, and verify that the consumer
resolves the linked code. Use existing validator local-path options where
available.

A linked checkout resolves its own imports from its own `node_modules`, so a
symlinked `sdkgen/ts` brings that checkout's jostraca, aontu, apidef and
struct into play beside the project's copies. TypeScript cannot name a type
that comes from the second copy: in a dry run of a regeneration, `npm run
generate` failed with 638 × TS2883 (`The inferred type of 'Root' cannot be
named without a reference to 'Component' from
'@voxgig/sdkgen/node_modules/jostraca'`) until those packages in the
checkout's `node_modules` were themselves symlinks to the project's copies.
Link every package the checkout lists under `peerDependencies` that way,
inside its ignored `node_modules`, and run `npm ci` in the checkout to
restore it afterwards.

Do not create or copy `.zip`, `.tgz`, or `npm pack` snapshots into SDK projects
or ad hoc `vendor/` folders just to use local changes. Keep temporary links in
ignored dependency directories; keep machine-specific paths and temporary
`file:` dependencies out of committed manifests and lockfiles. Shared builds
and CI should use published versions or explicitly check out and build the
required source revisions.

Archives are appropriate when testing package contents or installation from a
packed release. Put those artifacts in a temporary test directory and clean
up artifacts created by the test afterward; do not scatter them across repos.

**`make deps` is the gate on all of that**, and it judges only what git
TRACKS, so local wiring stays legal right up to the moment it is staged. A
committed dependency must name a published npm package or a GitHub reference;
`file:`, `link:`, `portal:`, `workspace:`, `catalog:`, a bare filesystem path,
a packed `.tgz`/`.zip`, a git reference to a host other than github.com, an
off-registry `overrides`/`resolutions`, a lockfile entry resolving from a path
or a foreign registry, a Go `replace` reaching outside the repo, a committed
`go.work` at all, a Cargo `path` dependency leaving it, a committed symlink escaping it or pointing
into `node_modules`, a committed archive and a `.npmrc` naming another registry
are all findings. It runs in `make test`, in `npm test`, in `.githooks/pre-push`
and in CI. An exception goes in `tools/dep-gate.json` WITH a reason; the gate
reports an entry that has stopped matching anything, so the list cannot outlive
what it excused. `make deps-test` is its own suite.

This is the manual for automated agents working in or with
`@voxgig/sdkgen`. It is intentionally dense. Read it before making
changes; it will save you a broken build.

Human-oriented docs live in [`docs/`](./docs/README.md) (tutorial,
how-to, reference, explanation). This file is the agent-facing summary
plus the gotchas.

Fundamentals are recorded in [`ADR.md`](./ADR.md): decisions everything
else is built on, which must not be quietly reversed. **ADR-001 — the
model is the only input**, is the one most easily broken by accident,
because reading the spec here always looks like the shorter path.
**ADR-007 — the ts target is the archetype of every target's code
structure** — decides which way a difference between targets is resolved.
**ADR-008 — a target's language is known only to that target** — is why
the generator's own source names no target; see
[The generator names no target](#the-generator-names-no-target).

**Building an SDK, not modifying the generator?** If your goal is to
produce an SDK for your own API — i.e. *consume* this tool rather than
change it — start at
[`create-sdkgen/AGENTS.md`](https://github.com/voxgig/create-sdkgen/blob/main/AGENTS.md): the end-to-end
spec → scaffold → generate → test → publish guide. This file is for
working *on* the generator itself.

## Status output from long-running work

Every transient task reports its status at least every 30 seconds, even if
the report is one line, with a percentage-complete estimate wherever one can
be computed (items done of items total, phases done of phases). That covers a
build, a test or validation run, a script, a background agent, and a wait on
CI or a release. It covers an agent's own updates to the person it works for
too: relay progress at the same cadence rather than going quiet until the
work is done. Silence longer than that cannot be told apart from a hang.

---

## What this tool is

`@voxgig/sdkgen` generates idiomatic, multi-language client SDKs from an
OpenAPI-derived **model**. It is a **library + CLI**, consumed three ways:

1. **CLI** `voxgig-sdkgen` — `target add` / `feature add` scaffold a
   language or feature into a project's `.sdk/`.
2. **Engine** — `SdkGen.makeBuild(...)` runs generation (invoked by
   `@voxgig/model`, not by the CLI binary).
3. **Toolkit** — per-language generator components import this package's
   public API (`cmp`, `File`, `Content`, `Copy`, `each`, `FeatureHook`,
   `getModelPath`, …).

Pipeline: `OpenAPI → apidef → model (.aontu) → aontu (unify) → jostraca
(+ sdkgen components/templates) → SDK source`.

---

## Commands

The npm package root is **`ts/`** — run npm there. The top-level
`Makefile` wraps it (`make build`, `make test`, `make check-model`) and
runs from the repo root.

```bash
cd ts && npm install
cd ts && npm run build       # tsc --build src test  → ts/dist/ (committed) + ts/dist-test/ (gitignored)
cd ts && npm test            # the gates, then the pull-request suite, one test file at a time
cd ts && npm run lanes -- <target>              # one target's toolchain lanes
cd ts && npm run test-some --pattern="<name>"   # subset by test name
cd ts && npm run watch       # incremental compile
```

**Never run everything at once.** The suite, a target's toolchain lanes and
the full text guard each take most of the memory of a small machine (four
cores, 8 GB): a JVM or .NET lane starts compilers of a gigabyte or more, and
each text guard worker generates every target's documents. Two of them side
by side, or `npm run test-whole`, which runs every test file at once with the
lanes, have run such a machine out of memory. So:

- `npm test` (`node build/pr-shards.js all`) runs the gates, then the units
  of all four pull-request shards, one test file at a time.
  `SDKGEN_TEST_JOBS=<n>` runs n at once where the memory allows it.
- The lanes of `generatedcompile.test.ts` are not in it. Run the lanes of the
  target you changed, one target at a time: `npm run lanes -- <target>` runs
  `node build/lanes.js run <target>`, the target whole. It judges as CI does,
  so a skip a provisioned runner would not give, such as a missing
  toolchain, fails it. `node build/lanes.js rest` runs the tests of that file
  that no target owns.
- Off CI a lane starts no build daemon (Gradle, the Kotlin compiler, MSBuild
  node reuse, the C# compiler server), builds on two cores, runs each command
  in a process group of its own that is stopped at its timeout and swept of
  what is left when it exits, and removes the tree each test generates when
  the test ends. Every workflow sets `SDKGEN_LANE_LEAN=0`, which keeps each
  toolchain's own defaults on a runner.
- `npm run test-whole` is every test file at the runner's default
  concurrency, the lanes and the text guard subset included. The nightly
  Windows job runs it. Do not run it on a small machine, nor `make all` beside
  anything else, nor `npm run textguard` (the full matrix) at all there.

`ts/` is the self-contained npm package root: `package.json`,
`node_modules/`, `bin/`, `build/`, and the shipped `project/` scaffold all
live under it, alongside the tool's own TypeScript (`ts/src/`, `ts/test/`,
compiled to `ts/dist/` and `ts/dist-test/`) — mirroring a generated SDK's
layout. The authoritative base model and license live in `ts/model/` and
`ts/LICENSE`. The top-level holds documentation and the `Makefile`.
Keep one authoritative version of each content file; do not add mirrors
or sync commands. `ts/README.md` is a short summary linking to the full
top-level README. **Always build before testing** —
tests run against compiled `ts/dist-test/`.

Environment note on the Node floor, which is DECLARED in many places and
ENFORCED in none. `ts/package.json` declares `engines.node: >=24`, and so do
seventeen of the installed dependencies — the whole `@tabnas` set, `aontu`
included, and among them the direct peers `@tabnas/parser` and `aontu`
themselves. What does NOT ask for it is `shape`, which an earlier version of
this note named as the reason: `shape@11.4.1` declares `>=20`. Count them
where you are (`node -e` over `node_modules/*/package.json` `engines.node`)
rather than trusting either list. Builds and tests nonetheless pass on Node 22,
with an `EBADENGINE` warning per declaring package, so nothing enforces the
floor locally; `node --version` is how you find out which Node you have.

The CLI a consumer runs, from its own `.sdk/` directory:

```bash
voxgig-sdkgen target add <ref>       # add or resync a language target
voxgig-sdkgen target remove <name>   # the exact inverse; refuses drift
voxgig-sdkgen feature add <ref>      # add a feature
voxgig-sdkgen feature remove <name>  # and its source from every target
voxgig-sdkgen edition add <ref>      # add a docs item (from a package)
voxgig-sdkgen edition remove <name>
voxgig-sdkgen package add <pkg>      # everything an sdkgen package provides
voxgig-sdkgen package list           # what is installed, and who supplied it
voxgig-sdkgen package update <pkg>   # fetch a newer version and refresh
voxgig-sdkgen doctor                 # report .sdk/ drift; non-zero on drift
```

And one an AUTHOR runs, from a package root rather than a project — the
only verb that runs where there is no `model/sdk.aontu`:

```bash
voxgig-sdkgen package check [path]   # validate a package; non-zero on error
```

A `<ref>` is a bare name (`go`), a package-relative path
(`@acme/sdkgen-iot/iot-go`), or an absolute path — optionally suffixed
`~<alias>` to install it under a different name. See
[reference/cli](./docs/reference/cli.md).

---

## Content can come from OUTSIDE this package

Targets and features are no longer only the ones bundled here. An
**sdkgen package** is any folder holding a `sdkgen-package.json` manifest
beside a `.sdk/` directory shaped exactly like `ts/project/.sdk` —
installed from npm, a checkout, or a local path. `ts/project/` is itself
one, manifest and all, which is what keeps the bundled path and the
external path the same code.

Four consequences you must hold when changing anything in `ts/src/action/`:

1. **Never assume the bundled scaffold.** Where an item came from is
   recorded in its own copied model file as `base` / `origname` /
   `package`, and resolution reads that. Code that falls back to
   `node_modules/@voxgig/sdkgen/project/.sdk` for a bare name is right
   only for items that came from there.
2. **`add` is overwrite, and that is the contract** — it is how a resync
   works. The safety net is `doctor`, which compares every tree and every
   copied model file against the source it records. If you write
   something new during an add, doctor must learn to compare it, or the
   next add silently reverts a project's edit.
3. **One rule, one place.** Path conventions, name grammars and provenance
   reconstruction each live in exactly one function
   (`helpers/definition`, `helpers/manifest`, `action/kind`,
   `action/resolve`). This subsystem has produced the same-rule-written-
   twice defect five separate times; if you find yourself spelling out
   `model/<kind>/<name>.aontu` or "what a valid name looks like", there is
   already a function for it.
4. **A package may still ship `.aon`; a project may not.** aontu reads only
   `.aontu` (every release the peer range admits), and packages rename on their own
   schedule. So a SOURCE item resolves as `<name>.aontu`, else
   `<name>.aon` (`definitionPathAny`), and installs as `<name>.aontu` with
   its `.aon` includes renamed, including package includes
   (`migrateIncludes`, reached through `installedModelText`). Doctor compares
   through `installedModelText` as well, or every such item reads as forked
   and `remove` refuses it. `package check` compiles the renamed text and
   reports the old extension as a warning. A PROJECT whose `sdk.aon` or
   `<kind>-index.aon` has no `.aontu` beside it is refused by every verb
   that reads its model (`assertMigrated`), with the fix: re-scaffold it
   with the current create-sdkgen.

Design and rationale: [docs/design/sdkgen-packages.md](./docs/design/sdkgen-packages.md).

---

## The one mental model you must hold

Each language target is generated from **two layers**:

| Layer | Path | Nature | Edit it when… |
| --- | --- | --- | --- |
| **Templates** | `ts/project/.sdk/tm/<lang>/` | Plain target-language source, copied verbatim with placeholder substitution | the broken/changed file looks the **same for every API** (transport, base classes, utilities, runtime) |
| **Components** | `ts/project/.sdk/src/cmp/<lang>/` | TypeScript that **generates** source by walking the model | the file's shape **depends on the entities/operations** (entity classes, the constructor, README, tests) |

Plus the language-neutral components in `ts/src/cmp/` (this package's own
source) which delegate to the per-language ones via `requirePath`.

> Decision rule: *same for every API → template; depends on the API →
> component.*

Full explanation: [components-and-templates](./docs/explanation/components-and-templates.md).

---

## The generator names no target

**What a target's language is, only that target says** (ADR-008). The
generator's own source — `ts/src`, `ts/model` and `ts/bin` — holds no table,
switch or branch keyed by a target's name or a language's. A language is
added, fixed or renamed in the target's own files and nowhere else, which is
what lets a package supply one with no change and no release here.

Where a language's knowledge goes:

| Knowledge | Lives in |
| --- | --- |
| Type names, the string literal, reserved words, taken globals, the phrasing of an example call, the package's name and install line, the build and test commands, the placeholders its templates take, its rank in a list | `src/cmp/<t>/Language_<t>.ts`, which exports `LANG: Language` and the language-named helpers the target's own components call (`goModule`, `rbSafeTypeName`, `luaKey`, …) |
| The words of a README section whose structure every target shares: errors, explanation, the station library, the root README's first example | `src/cmp/<t>/Wording_<t>.ts`, which exports `WORDING: Wording` |
| Text only this target writes | a component of the target |
| What the target IS: its title, registry, `provides`, `consumes`, module slots, the features it carries where it lacks some (`feature.carries`), and the `term` that words a `surface` other than `sdk`, `cli` and `mcp` | `model/target/<t>.aontu` |

How the generator reads it:

- **It defines the questions, never an answer.** The questions are the
  `Language` and `Wording` types (`ts/src/helpers/language.ts`,
  `ts/src/helpers/wording.ts`), and every field is optional.
- **A target's component passes its own `LANG`** to the helper it calls:
  `canonToType(t, LANG)`, `safeVarName(name, LANG)`, `stringLiteral(LANG, s)`.
- **A shared component asks for the target's.** `targetLanguage(ctx$, target)`
  and `targetWording(ctx$, target)` in a component of `ts/src/cmp/`;
  `languageFor(model, name)` and `wordingFor(model, name)` in a helper that
  holds only the model. `generate()` loads every target's modules once
  (`bindTargets`), before the fact pass.
- **A part a target does not supply is left out, or reads the neutral
  form.** It is never another language's.

Rules:

- **A new difference between languages is a new question.** Add an optional
  field to `Language` or `Wording`, answer it in each target's module that
  needs it, and read it in the shared code. Never `'go' === target.name`,
  and never a record keyed by target, anywhere under `ts/src`.
- **`ts/src/legacy/` is fenced and frozen.** It holds the tables as they
  were, for a target that supplies no module (a pack not yet moved, a
  project's older copy) and for a caller that still passes a name to a
  public helper. Only `helpers/targetLanguage.ts`, `sdkgen.ts` and
  `testkit.ts` import it. A fix to a language goes to that target's module
  and never there. Deleting it is a major release, on the maintainer's
  ruling.
- **A consumer carries the language of the target it wraps, in its own
  module.** `go-cli` and `go-mcp` each hold `goModule` beside `go`'s;
  `test/languagemodule.test.ts` fails when a function two modules share by
  name differs in text.
- **An alias reads as its origin.** `target add go~go2` copies the origin's
  modules with its other components, so `LANG.name` stays `go`: the
  language, not the install name.
- **`test/targetneutral.test.ts` enforces the rule.** It scans the three
  trees for a target's name; each mention left is pinned in
  `test/targetneutral-pins.json` with a reason (`pending:`, `legacy:` or
  `not a target:`). A new mention fails, and so does a pin that matches
  nothing. `npm run targetneutral-update` rewrites the counts and keeps the
  reasons; a new pin reads `TODO` and fails until it has one.
- **The scan reads names, so read for what it cannot see.** A rule with no
  name in it passes: `'New' + cls`, a manifest's file name in a recipe, an
  example fixed to one registry, a two-letter name inside prose. Ask of each
  line of a shared component whether it would stand for a language nobody
  has written yet.
- **Test a language's helper through its target's module.**
  `bundledModule(t)` and `bundledLanguage(t)` in `test/generateharness.ts`
  load it as staged, and `bindBundled(model)` binds a hand-built model as a
  generation does. The same helper imported from `dist/sdkgen.js` is the
  frozen copy.

---

## Facts are computed once, in the model; templates only read them

A fact that generated text or code depends on (whether a feature is on by
default, where a target is placed) is computed ONCE, by an aontu rule in
`ts/model/fact.aontu`, and written into the model beside what it describes
as `fact`: `feature.fact.on`, `target.fact.place`, `target.fact.phase`,
`main.kit.fact.top`. `generate()` runs the rules
(`applyFacts`, `ts/src/helpers/facts.ts`) after the name guards and before
Root, so every component, every pack and docgen read the same answer.

- **A component reads a fact with `fact(node, name)` and never computes
  one.** It may loop over facts and branch on them. A helper function that
  derives a fact for a template is the pattern this replaces: add a rule.
- **A missing fact fails loudly.** `fact` throws when the model did not pass
  through `applyFacts` or lacks what the rule reads; a rule wraps each input
  in `maybe()`, so a partial test model still evaluates.
- **The rules run over the GENERATED model, not inside the project's
  evaluation.** aontu's `filter` and `match` do not read a default inside a
  map (`*'sdk' | string` reads as unknown), and the base model declares
  nearly every setting that way. Several features a rule would want are
  missing in aontu 0.76.3; until they ship, the fact pass works around
  them, and `docs/design/` records which.
- **A test that builds a model by hand passes it through `applyFacts`**, as
  `test/generateharness.ts` and `test/agentguide.test.ts` do. A real
  `generate()` and the testkit apply it themselves.

---

## Entity operations return ENTITIES — a fundamental design

**Every entity operation resolves to the Entity INSTANCE**, never to plain
data: `load`, `list`, `create`, `update`, `patch` and `remove` alike. `remove` returns
the entity marked as deleted. `.data()` on an instance gives back the entity
data container instance.

This is a design decision, not a trade-off to be re-opened. Entities are
stateful objects (see the "Entity instances are stateful" section every
generated README carries); the operation RESULT is the entity, and the data
is reached through it.

It has been got wrong in both directions, so the rules are explicit:

- **`done()` returns the entity.** It must not return `ctx.result.resdata` —
  that is the data the entity has just absorbed, not the result.
- **`make_result` keeps `list` results as entity instances.** One per record.
- **Declared types name the CLASS, not the data interface.** `Promise<XEntity>`
  and `Promise<XEntity[]>`, never `Promise<X>` where `X` is the generated data
  interface. A signature that says `Promise<Planet>` while the call resolves to
  a `PlanetEntity` is a lie the compiler cannot catch, and it is what broke the
  first downstream integration.
- **The typed layer takes a `.data()` hop.** Go's `LoadTyped`/`ListTyped` feed
  `typedFrom` (a `json.Marshal`/`Unmarshal` into the struct), which needs the
  DATA — hand it an entity and it marshals through the serialisation marker.
- **The serialisation marker is namespaced and non-enumerable.** It is
  `voxgig$entity`, not `entity$`: Seneca uses `entity$` on its own entities to
  hold the canon, so an SDK record fed into `entize` silently produced entities
  claiming a canon that does not exist. Non-enumerable so it cannot merge into
  a host framework's metadata at all.

**Where it lives.** In the OP FRAGMENT (or the shared op runner a language
has), never in `done()`. `done()` is the pipeline's terminal step and is also
driven by `direct()`/`prepare()` and the streaming path, none of which have an
entity — and the ports whose pipeline carries a closed `Value` union (rust,
zig, c, cpp) cannot return an entity through it at all. The op runs `done()`
to complete the pipeline and raise on failure, then returns the entity.

**Coverage.** Honoured by every target that HAS entity instances: ts, js,
dart, go, py, rb, lua, perl, php, java, kotlin, scala, swift, csharp, rust,
cpp, c, zig, elixir, clojure, haskell and ocaml. In the statically typed ports
the contract lives in the SIGNATURES — their pipeline carries a closed `Value`
union with no slot for an entity, so the op methods return the entity handle
(`Rc<EntyClass>`, `SdkEntityPtr`, `Entity*`, `entity_obj`, ...) instead of a
`Value`.

**`lean` is the one exception, by construction.** It has no entity object at
all: `Entity_lean` emits nothing, and ops are namespaced free functions over
the client `Value` (`Planet.load c m co`), dispatched by the config-driven
`SdkRuntime`. There is no instance to return, no per-entity data/match state,
no `.data()`, `make()` or `stream()`. Honouring the contract there is not a
signature change but a new entity layer for the target — a design decision in
its own right, not a port of this one. Don't record it as a simple gap.

Whoever changes a language must update its `TestEntity_<lang>` in the same
change — the generated per-entity and flow tests read the record off the op
result, and a text-only assertion will not catch the miss.

**And the generated TESTS move with it.** `TestEntity_<lang>` emits flow tests
that assert on the RECORD, so every op call site takes the data hop
(`.data()`, `data_get()`, `Data()`). Missing this is what broke every
consumer's flow suite while sdkgen's own suite stayed green — see
`ts/test/generatedcompile.test.ts`, which now compiles the generated test tree
with a real compiler for exactly that reason.

A consumer report once proposed resolving the inconsistency toward plain
records, citing a generated README's "bare records" wording. That reading is
wrong: converging on plain records INVERTS the design. The plain-data
signals — `done()`, the declared types, the README wording, `typedFrom` — were
the parts that needed fixing.

---

## Language parity is CRITICAL

The whole value of sdkgen is that **every target language behaves identically**.
A component or template lives in a per-language directory
(`src/cmp/<lang>/`, `tm/<lang>/`), so the SAME logical concern is implemented
~22 times. **A fix, feature, or behavioural change to one language is almost
never done until it is mirrored across ALL languages that have that
component.** Treat "I fixed it in go" as "I have started fixing it everywhere."

Rules:

- **Fix the class, not the instance.** When you fix a bug in one language's
  component, immediately grep the sibling `src/cmp/*/` files for the same
  shape and fix every one. Enumerate the targets — don't fix the language in
  front of you and move on.
- **CHECK THE TOOLCHAIN, DON'T ASSUME IT.** Before you conclude a target
  cannot be built, run, benchmarked or verified where you are, run the
  check — the `command -v` loop under
  [Verify on the real toolchain](#verify-on-the-real-toolchain--a-structural-guard-is-not-a-build)
  takes a second. What this guide deliberately does NOT say is which
  compilers are installed: that varies per machine and per container, so see
  [The environment is not a property of this repository](#the-environment-is-not-a-property-of-this-repository).
  A "no X compiler was available" line in one of this repo's design notes is
  a fact about the environment THAT work happened in — never about yours.
  Reading it as a live constraint is how six targets ended up marked
  "plausible, not proven" and stayed that way; reading its opposite as a
  live guarantee is how a target gets claimed on a compiler nobody ran.
- **`ts`/`js` are the reference implementation.** Bring a change to `ts`/`js`
  first, then port to the rest; check the others against them.
- **`ts` is the archetype of STRUCTURE too (ADR-007).** Files and folders,
  function names and flow, and data structures follow the ts target as far
  as the language makes possible or natural. A departure needs a language
  reason, written down; one without is drift, corrected toward ts. Casing
  is the language's own.
- **Parity is testable.** `ts/test/parity.test.ts` states the coverage TIERS
  as data and enforces them: FULL (drives the shared `.aontu` corpus),
  MIRRORED (hand-written mirror, free to drift), UNCOVERED (no primary-utility
  suite). Adding or removing a target fails until its tier is declared.
  `ts/test/feature.test.ts` / `featuremodel.test.ts` cover feature behaviour
  and model/template consistency. Extend them when you add behaviour.
- **A corpus section with zero cases is a FAILURE, not a pass.** The runners
  (`tm/go/test/runner_test.go`, `tm/rust/tests/common/mod.rs`,
  `tm/ts/test/utility/PrimaryUtility.test.ts`) reject an empty or missing
  section unless it is on their PENDING list, which must match the PENDING
  headers on the fixtures in create-sdkgen. Nine fixtures once shipped empty
  and every language "passed" them.
- **The corpus is compiled.** Targets execute `.sdk/test/test.json`, not the
  `.aontu` fixtures. Edit a fixture and you MUST recompile (`npm run
  test-model` in a scaffolded project) and copy back only the changed
  sections — create-sdkgen's `test/corpus.test.ts` fails on drift between the
  two.
- **The corpus has three families.** `primary/` pins the utility functions;
  `feature/` pins FEATURE behaviour, and `option/` what a client does with its
  own options (one named by its id, a required one, one moved or retired, a
  credential), both driven through a real generated SDK by each target's
  `test/feature/Corpus.test.*`. An option case names the option a project
  moved, retired or requires by a token (`#WAS` and `#NOW`, `#RETIRED`,
  `#REQUIRED`) the runner reads from the generated option table. A case that
  needs what this SDK lacks (an operation, a feature, an option) skips, by
  name, and a section left with none to run is inert, by name; neither fails.
  Feature cases use the ARRAY form
  of `options.feature` (position is add-order, and add-order is nesting order),
  and the tokens `#OP1`/`#OP2` for two operations the runner discovers from
  the client — no case may name an entity. Each is one that every feature of
  the case acts on, by the lists in its generated config: `ops` names
  operations, as `paging` and `streaming` do, and `methods` request methods, as
  `cache` does, which keeps the answer to a GET alone. The runner reads the
  method off the request the call sends, since a `list` may be a POST. A
  section is inert, by name, on an SDK with no operation its feature acts on,
  and a case skips, by name, where there are fewer than it drives.
  `#READ`/`#WRITE` are a read sent as a GET and a write sent as anything else,
  of one entity; a case using them skips, by name,
  on an SDK with no such pair. A step may carry `headers` (added to the
  client's default request headers for that call alone) and `wait`
  (milliseconds slept before it); a scripted response may carry `delay`
  (milliseconds before it answers, cut short by the signal where the target
  cancels a request in flight). `#ACTION` is an operation of several endpoints
  with an action whose endpoints each need a field, and `#ACTNAME` that
  action's name; an operation's only endpoint is taken without a look at its
  fields. `#ALT` is an operation whose one endpoint declares a response type
  beside its first, and `#ACCEPT` that type. Both are read from the client's
  config, and the two names are values, not operations. A callback option is written `#SINK`, or
  `#FAILSINK` for one that fails on every call: the runner passes a function
  that keeps what it is called with, and the case's `sink` lists those values.
  A case with `refused` builds no client: construction must fail with an error
  naming that text, and no step runs. A case's `options` are client options
  set beside its features: a credential, a seam such as `system.now`, or
  `test` itself. A step with `direct` sends that raw request through
  `client.direct()` and fails unless it answers 2xx. An expected request may
  name `headers`, matched in any case and `null` where one must be absent,
  and its `body` as the text sent, or, written as a map, as the map that
  text encodes by its content type. `#HMAC` is the name of a declared scheme
  that signs, or, with the case's `format`, of one that signs with exactly
  that compiled format; a case using it skips, by name, on an SDK with none.
  `#APIKEY`, `#BEARER`, `#BASIC`, `#CLIENT` and `#REFRESH` are the names of
  the first declared scheme of that kind that a set sends alone, read from
  the config's `sets`, and skip the same way. A case's `credential` gives
  values by scheme token and slot (`key`, `token`, `user`, `pass`, `id`,
  `secret`, `scope`, `refresh`), each set at the option that slot of the
  scheme binds, and an expected request's `credential` names, by scheme
  token, the value it carries where that scheme places one (`true` any,
  `null` none), or is `null` for nothing at any declared place. A case with
  `required: true` runs only where a client made without its credential is
  refused (a set lists one and no feature the model switches on supplies
  it), and one with `required: false` only where a scheme is declared and
  none is required; elsewhere each skips, by name. `exchange: { res, sent }`
  scripts the token endpoint a feature reaches through `system.fetch`, and
  an `extend` entry in a case's options becomes a feature of that name whose
  stages do nothing, so the `station` exemption is an option case. All
  eight runners read these credential fields and tokens. A case of the
  `binary` section makes one call on a file slot's handle, `slot: { call,
  opts, source, ctrl }` with `call` as `bytes` or `put`. The slot is
  `#SLOT1`: the first, by entity and then by name, that its entity both reads
  and writes and whose endpoints need no argument outside their path, since no
  case gives one. `#MEDIA` is the type its read declares. A `res` may state
  its body as `{ repeat, times }`, and `out` names what was read (`bytes`),
  what the handle records (`info`), the code or `status:N` it failed with
  (`err`), and the last request or how many were sent (`sent`). The section
  skips, by name, on an SDK with no such slot.
  A section that runs but defers part
  of its subject says so with `partial:`, not `basic: pending:`. `ts`, `js`,
  `go`, `py`, `rb`, `php`, `perl` and `java` have runners; the other targets
  do not yet.
- **A corpus section the project does not have is a SKIP; one sdkgen supplies
  is a FAILURE.** Every project carries its own materialised
  `.sdk/test/test.json`, so one scaffolded before a section existed
  legitimately has no cases to run. The first cut asserted the `feature`
  section outright and took the fleet red on every ts and js SDK for a corpus
  those projects had simply not re-pulled yet — a deployment-ordering break,
  not a defect in any SDK. The generated runners therefore SKIP a missing
  section, and the strict check lives where the corpus is CONTROLLED:
  `generatedcompile.test.ts` writes its own fixture and requires the
  `feature.<name>: ran N of M case(s)` line, so a section that goes missing
  there still fails loudly. Both directions are pinned — strip the section
  from the lane's fixture and all eight lanes fail; strip it from a project's
  corpus and all eight runners skip green.
- **`options.utility` must be REAL, or the corpus cannot run.** The cases
  script the transport through `utility: { fetcher }` — the documented seam —
  and a target whose `makeOptions` shelves every passed slot in a `custom` map
  nothing reads honours nothing while `ts` honours it. That was true of every
  target but `ts`/`js`, invisibly, because each `custom_utility` test asserted
  the side map rather than the behaviour. The eight targets above now map the
  option key onto the real member and replace it, keeping unknown names in
  `custom`; lua, elixir, clojure, csharp, kotlin and scala now do too, swift
  honours `fetcher` alone, and dart always did (`Utility.setUtility` is a
  keyed switch falling through to `custom`).

  **Five targets CANNOT have this seam, and that is a boundary rather than a
  gap.** rust, c, zig, ocaml and cpp carry options in a CLOSED value union -
  `Value::Func` is the struct library's own `(Inj, Value, str, Value) ->
  Value` shape in rust, `Injector`/`Modify` in cpp, and c's header says
  outright that "adding a variant to a general-purpose struct library to hold
  SDK objects would be wrong". No caller can put a transport function into
  those options at all, so there is nothing to remap: the seam for them is
  `system.fetch` or a transport feature. The seam exists exactly where the
  options container is dynamically typed, and that is the rule to reason from
  rather than a per-target list. `ts/test/generatedcompile.test.ts` proves each lane end to end:
  generate an SDK WITH the feature, build it, run the shipped runner, and read
  the `feature.<name>: ran N of M case(s)` line every runner prints. Exit zero
  is not enough — every framework reports a fully-skipped suite as a pass. A
  toolchain this machine lacks SKIPS, visibly; it never silently passes.
- **A per-language divergence must be deliberate and commented.** If one
  language genuinely must differ (e.g. go additionally emits `LoadTyped`
  wrappers because go-cli/go-mcp dispatch entities through the untyped
  interface, which the other targets don't have), say so in a comment at the
  divergence — otherwise a reader can't tell a bug from a decision. (The
  typed-model emitters themselves are deliberately UNIFORM: every
  `EntityTypes_<lang>` emits for every entity — active or not — via
  `only_active: false`, and maps sentinels through the shared `canonToType`,
  each with the type names of its own `LANG`; see
  [docs/reference/typed-models](./docs/reference/typed-models.md).)

> **Cautionary example (real):** the typed-model emitter filtered structs on the
> lazily-derived `Name` (`filter(null != e.Name)`), silently dropping fieldless
> placeholder entities and producing `undefined: Gon2` in generated Go. The fix
> (derive `Name` via `names()` before emitting) had to land in **all eight**
> `EntityTypes_<lang>` components — go was merely where it surfaced first. Fixing
> only go would have left seven latent copies of the same defect.

---

## A declared scheme is not a required credential

**A generated SDK never refuses what the API would accept.** No default of
the generator (a construction check, a validation, an exit in the CLI or
the MCP server) may stop a client or a call that the API itself would
answer. A project can ask for a stricter client in its own model. The
generator does not decide it for every project.

This rule exists because 4.61.0 broke it. Issue #565 asked for one SDK,
whose every call but one needs a credential, to refuse a client made
without its key. The change that answered it (#579) refused a client of
ANY API whose model declares a static scheme (an API key, a bearer token,
HTTP Basic or HMAC). Measured afterwards over the 794 public APIs the SDK
fleet is built from, 184 declare such a scheme. Only 62 of them need the
key on every operation; in the other 122 the definition leaves some or all
operations open: 67 need it on no operation (a free tier, a higher rate
limit), 55 on some. Each of those 122 SDKs would have refused a call that
its API's own definition says needs no credential. The count reads
definitions, not servers, and that is the point: some definitions declare
a scheme and mark no operation as requiring it although the server does,
and a declaration cannot tell the generator the server's rule. The numbers
here are the snapshot of 2026-12-08; `make auth-shapes` prints the current
ones. 4.63.0 made the refusal opt-in: a project sets
`main: kit: config: auth: required: true`, and the fact
`main.kit.fact.auth.required` says it did. Unless it is true,
`main.kit.fact.auth.credential` and each scheme's `fact.credential` are
empty and the constructor requires no credential. An SDK that opts in
refuses exactly as #579 built it, with `auth_required`, and `auth.active:
false`, test mode and an active `secrets` or `station` feature are still
exempt. A text that promises the refusal reads `main.kit.fact.auth.refuses`,
which is false where the model switches `secrets` or `station` on by default.

**A client sends a SET of schemes.** `main.kit.fact.sets` lists the sets of
the API's requirement in declared order, each with its `name` (the schemes'
names joined by `+`), `scheme`, `option`, `credential` (empty unless the
requirement is on) and `feature` (the features that stand in for a credential:
`hmac` signs, `secrets` refreshes a token); the generated config carries them as
`sets`. Each scheme's `kind`, `slot`, `primary`, `needs` and `credential`
in `main.kit.fact.schemes`, `main.kit.fact.auth.needs` and `credential`, and
the generated config's `schemes` (the primary and each scheme a set sends
alone) keep their 5.1.0 values, because the packs read them: a minor moves
none of them. `fact.schemes` also lists each scheme sent only beside another.
`test/credentialids.test.ts` holds every record a 5.1.0 scheme read to what
5.1.0 bound (`credential-ids.json`, recorded with 5.1.0's own code); a shape
it lacks is recorded the same way before a change relies on it. A mutual TLS
scheme, and an HTTP scheme other than Basic and Bearer, keep the kind 5.1.0
gave them. A set the generator cannot send (two exchange schemes, two signing
schemes, or a scheme whose name holds `+` where another set has the same name
once each name is split at `+`) is dropped with `security-set-dropped`, and a
first set that needs a feature the model leaves off is named by
`security-set-feature`. A server whose scheme 5.1.0 took names no set (a join
of declared schemes, the primary where it opens a set of several, a scheme
only a dropped set holds):
it chooses none, keeps the scheme where a client can send it alone, and is
named by `server-scheme-unchosen`. In every
bundled SDK target `hmac_inactive` refuses only under the
requirement, and a refusal across sets names each one ("set `apiemail` and
`apikey`, or `token`"). Without the requirement a client whose set needs a
feature it has off is built, and its mark carries `feature`.

Three things follow. Each is checked BEFORE a change is proposed.

- **A declared scheme is not a required one.** `components.securitySchemes`
  says a credential exists. Whether an operation needs it is that
  operation's own `security`, and an empty requirement (`{}`) among the
  alternatives, or none at all, means it does not. `main.kit.info.auth` and
  `main.kit.info.security` record that a scheme is declared and nothing
  more. apidef 9 writes `main.kit.info.scheme` and
  `main.kit.info.requirement` instead, and `deriveSecurity`
  (`ts/src/helpers/security.ts`) writes `main.kit.info.security` from them
  in `generate()` and at the top of `applyFacts`, so every reader takes the
  one key; it is the only code that reads the new two. apidef records the
  requirement per operation: `cr` on each point,
  which sdkgen exposes as the point's `credential`, and the four counts in
  `main.kit.info.credential`. `unspecified` is not `none`: the definition
  did not say. A model built by an apidef older than 8.39.0 carries
  neither, which reads as `unspecified`.
- **A default that refuses, throws or exits carries its count.** Before
  building one, run `make auth-shapes` (`tools/auth-shapes.cjs`) and state,
  in the plan and in the pull request, how many APIs the default stops, and
  in how many of those the API's own definition leaves a call open. A rule
  the tool's table does not have is added to its `RULES` first. One SDK's
  report is never the measure: the SDK that asks for a behaviour is the one
  API certain to be content with it. Nor is this repository's suite: the
  generated README tests run in test mode, which the refusal exempts, so
  they passed on every SDK it would have stopped.
- **A ruling given on one SDK is scoped to that SDK.** When a plan turns a
  maintainer's ruling on one SDK's report into a rule for every SDK, it
  says so in those words, beside the count, and the maintainer rules on the
  wider version before it is built. The narrow form is nearly always
  available: a key in the project's model, off by default.

A caller who forgets the credential learns it from the server's answer,
made plain, not from a refusal. The auth step marks the call's own context
with whether it put a credential on the request: `ctx.out.credential`
(cpp's `out.extra`, c's `ctx_out_extra`), `{ sent: true }` or
`{ sent: false, off, needs, unset }`. A `401` or `403` to a call marked as
sent without one ends its `request_status` message with
`: the apikey option is not set` (`: the username and password options are
not set`), naming only the options in `unset`, those of `needs` the client has
not set as a non-empty string, or, where the client has auth switched off,
`: auth is switched off for this client`. With auth on and `unset` empty
there is no ending. The ending states a fact about the client's options,
not about what reached the server. The names are
`main.kit.fact.auth.needs` (each scheme's `fact.needs`), carried as `needs`
in the generated config. No mark reads as before. The auth step leaves none
for a signing scheme, since `hmac` writes the signature on each attempt,
after the auth step, so that step places nothing and decides nothing; it
marks a client with auth switched off before it reads the scheme. In
every bundled SDK target it marks a signing scheme whose `hmac` feature is off, and a
scheme that refreshes its token with neither the token nor `secrets`, as sent
without, with `feature` naming the feature, and the message ends
`: the hmac feature is not active`, after any unset options. The signing
corpus SDKs of the lanes set the requirement (`SIGNER_REQUIRED` in
`generatedcompile.test.ts`), since the corpus case that expects
`hmac_inactive` holds only there.
So the
README promises only the auth-off ending where the primary scheme signs, and
where the project requires its credential, since construction then refuses a
client with an option unset unless it is in test mode or its `secrets` or `station` feature is active. It leaves none for an API with no scheme, and for an older corpus. It leaves none where the client's
`secrets` or `station` feature is active, by the predicate the constructor's
`auth_required` exemption uses, one function per target, so "active" has one
meaning: each feature's `active` option where the option table puts it, the
same entry that decides whether a feature a caller's `extend` supplies runs
its `init`. Both place the credential after the auth step, `secrets` at the
transport in seventeen targets and `station` in its transport wrap; under a
scheme that signs station places nothing, and the README says only that
such a client gets no ending. No feature or transport wrapper writes the
mark: where the `timeout` feature runs an attempt on another thread, the
attempt works on its own copy of the call, so a mark written there reaches
the caller only where the attempt was taken in time.
`ts/test/credentialmark.test.ts` fails if one does. The mark records nothing
that changes the request after the auth step: a credential a project's own
hook adds, a caller-supplied transport, the paging follow under a query
scheme, and a cross-origin redirect. A
credential the caller sets under another name than the scheme's still gets
the ending; under the scheme's own name, where the scheme places it, the
message is bare, since the auth step leaves no mark where the request already
carries it (each target's mark helper).

**A request carries the client's own credential where it holds one, else what
the caller wrote**, in a header, a cookie or the query alike. Once a scheme of
the set gets a credential of the client's, or a signature, every header, cookie
and query parameter of the client's `headers` and `params` options named as a
scheme's of that set or of the API's first set goes, but what is named as a
scheme's that got none. A header's name has no case; a cookie's and a
parameter's has one. With nothing to place, or auth off, the step touches none
of them. What the call passes itself is never replaced or removed, and its
refusal refreshes no token: a header or cookie argument its operation declares,
its control's headers and cookies, and the headers, the `query` and the path's
own query of a direct call. A query argument its operation declares is not
among them, and does as the `params` option: up to 5.5.0 the types and the
README asked for it on every call where the definition requires it, so programs
pass a placeholder there, and the client's own credential takes its place where
the client holds one. The `secrets` feature keeps the same rules where it
places at the transport, through the helpers that sit beside each target's
`prepare_headers` (ts's `ownNames`, `dropCaller` and `registerCaller`), so the
two cannot part. Each names a credential by its place as well (`cookie:sid`),
so one rule covers all three.

Each bundled target's keyless construction test pins the words, each
secrets suite prints `secrets: 401 bare with a resolved credential: N, after
a refresh: N, with none: N`, and the lanes read both; the shared corpus
cases follow in voxgig/create-sdkgen#85.
Where the project's own config starts `secrets` or `station`, the client
those tests build has a credential, so they skip, printing `keyless: skipped,
the <feature> feature resolves the credential`; a test of that suite that
needs a refused client switches both features off for it.

A change that makes an existing example, README or test need an edit to
keep working is a breaking change, whatever it is called. It gets a section
in [docs/how-to/upgrade-the-generator.md](./docs/how-to/upgrade-the-generator.md)
headed with the version it SHIPS in (the refusal was filed under 4.58.0 and
shipped in 4.61.0), and the pull request says so in its first lines.

---

## Where do I make this change?

| Goal | Edit | Then |
| --- | --- | --- |
| Fix generated **runtime** source (HTTP, base feature, utility) | `ts/project/.sdk/tm/<lang>/…` | propagate (below) |
| Fix generated **API-specific** source (entity, main, readme, tests) | `ts/project/.sdk/src/cmp/<lang>/…` | propagate (below) |
| Change a target's deps / ext / module | `ts/project/.sdk/model/target/<lang>.aontu` | propagate |
| Change a feature's hooks / deps | `ts/project/.sdk/model/feature/<name>.aontu` | propagate |
| Change the **generator core** (CLI, actions, neutral components, helpers) | `ts/src/…` | `cd ts && npm run build && npm test` |
| Change what the generator knows of a **language** (a type name, a reserved word, an example's phrasing, a package's name or install line, a build command) | that target's `ts/project/.sdk/src/cmp/<lang>/Language_<lang>.ts`, or `Wording_<lang>.ts` for README text | propagate; never `ts/src`, and never `ts/src/legacy/` — see [The generator names no target](#the-generator-names-no-target) |
| Make shared code differ by language | an optional field on `Language` or `Wording` (`ts/src/helpers/`), answered in each target's module | `ts/test/targetneutral.test.ts` fails on a target's name in `ts/src`, `ts/model` or `ts/bin` |
| Change the base model schema | `ts/model/sdkgen.aontu` (authoritative) | `make check-model build test` |
| Add a **fact** generated text or code depends on | a rule in `ts/model/fact.aontu` | components read it with `fact(node, name)`; see [Facts are computed once](#facts-are-computed-once-in-the-model-templates-only-read-them) |
| Add or retype an **SDK client option** | its record under `main: kit: option` in `ts/model/sdkgen.aontu`: `type` and/or `default`, `desc`, `group`, and `path` where a caller sets it somewhere other than its id | one place, not twenty: the fact pass assembles the spec from the records (the `optspec` fact, read by `optionSpec`) and the generated `Schema` module carries it into every SDK target. No `make_options` template holds a spec of its own any more — if you find one, it is a regression. The record's `desc` is its one line of meaning, and `when.required.desc` the line a project that requires its credential prints instead: every REFERENCE's Client options table derives its rows from the records, so a new option gets a row with no other change. `main: kit: optspec` and `main: kit: optdoc` are refused from 5.0.0, the error naming the record to write for each entry; see [reference/model](./docs/reference/model.md#mainkitoptionid) for the fields and what the fact pass refuses |
| Add or retype a **feature option** | that feature's `config.options` (with a default) or `config.optspec` (a type, for a callback or an option whose default understates it), plus its canonical `name` and `desc` in the feature's `option` block | the fact pass derives the option's record, `feature.<name>.<canonical>`, from all three (`ts/src/helpers/option.ts`); the option spec, the README table and the REFERENCE table read the records — see `ts/src/helpers/optspec.ts` and `ts/src/cmp/FeatureDocs.ts` — so a table names an option as a caller sets it, never as the feature's source reads it |
| Add/remove a bundled target or feature | the trees above **and** `ts/project/sdkgen-package.json` | a guard test fails if the manifest and the directories disagree |
| Change what an `add` writes | `ts/src/action/…` **and** `ts/src/action/doctor.ts` | a file add writes that doctor does not compare is a file the next add silently reverts; `remove` (`action/remove.ts`) plans from the same trees and refuses on doctor's findings, so it follows for free; the add must also pass its jostraca result to `recordCopies` (`action/copies.ts`), or doctor cannot tell its files outdated from edited |
| Emit something new from a feature or a pipeline step (a log line, a sink record, a buffer entry, an error field) | pass it through `ctx.utility.clean(ctx, value)` first, in every language | the generated `test/clean.test.<ext>` canary sweep fails on the first raw credential, and `ts/test/cleancoverage.test.ts` scans each target's error, done, log and debug files for the call — see [explanation/secret-redaction](./docs/explanation/secret-redaction.md) and ADR-003 |
| Change a CLI flag | `ts/bin/voxgig-sdkgen` — parse entry, the closed `Shape`, **and** the help text | plus a row in [reference/cli](./docs/reference/cli.md); the shape is closed, so missing one of the three is a runtime rejection, and an optional flag is `Skip(String)` (see Sharp edges) |
| Add a rule about a package's `.aontu` files | `ts/src/helpers/modelcheck.ts` | `package check` and `ts/test/model-compile.test.ts` are both callers — the bundled scaffold is checked by the same battery an author runs |
| Add a default that **refuses, throws or exits** (a construction check, a validation, an exit in the CLI or the MCP server) | an opt-in key in the project's model, off by default, read through a fact; a default for every SDK only on the maintainer's ruling of that wider version | `make auth-shapes` first, with the count of what it stops and of those whose own definition leaves a call open, in the plan and the pull request; see [A declared scheme is not a required credential](#a-declared-scheme-is-not-a-required-credential) |
| Ignore another build/editor dropping (`__pycache__`, `.DS_Store`, …) | `ts/src/helpers/junk.ts` | every walk already consults it — copy, prune, doctor, feature scan; `ts/test/junk.test.ts` guards the list against the shipped scaffold |

### Never edit generated output

Files in a generated SDK (`ts/`, `go/`, …) are overwritten by
`generate`/`reset` — generation is **overwrite, not merge**, so any hand-edit is
lost. Fix the **template or component**, then regenerate. Why overwrite (and not
jostraca's 3-way merge, which silently kept stale files and injected `<<<<<<<`
markers on toolchain bumps): [regeneration-overwrite](./docs/explanation/regeneration-overwrite.md).

---

## Propagating a `ts/project/.sdk/` change into a generated SDK

```
edit sdkgen template/component
  └─▶ (consumer .sdk/) npm run add-target <lang>   # copy updated files in
       └─▶ npm run generate                         # substitute + overwrite target dir
```

**Generate overwrites; an add merges.** `generate` rewrites every file it
generates, substituting the placeholders (`ProjectName`, `GOMODULE`, …) on
every run, and deletes the files it generated before and no longer emits
from the targets and phases that ran (`pruneGenerated`). `target add` and
`feature add` merge toolchain updates into the project's edited copies under
`.sdk/`, or overwrite them when the project sets `main: kit: copies:
'overwrite'` (`copyMode`). The generated guides say both, from
`regenerationStatement` and `copiesStatement` in `AgentGuideContent`.

A PROJECT customises in its own `.sdk`, in this order: edit the template or
component copy; else define a feature of its own (`.sdk/model/feature/`,
`.sdk/tm/<lang>/`); else a target of its own (`.sdk/model/target/`,
`.sdk/src/cmp/`, `.sdk/tm/`). `feature add` / `target add` register a name
that only the project defines and copy nothing. Never a package folder
inside the project (an `ext/`): `resolveSource` refuses it.

Details: [customize-and-propagate-templates](./docs/how-to/customize-and-propagate-templates.md).
Debugging a failing target: [debug-generation](./docs/how-to/debug-generation.md).

---

## Conventions

- **CommonJS**, strict TypeScript, ES2021 target. Source maps on.
- `ts/dist/` is **committed**; `ts/dist-test/` is gitignored. A clean
  rebuild must leave `ts/dist/` unchanged (deterministic) — if
  `git status` shows `ts/dist/` changes after `npm run build`, commit them
  with your source.
- Index the `kit` namespace with the **`KIT`** constant
  (`getModelPath(model, \`main.${KIT}.entity\`)`), not a hardcoded
  `'kit'`.
- The model is dynamic (aontu metadata: `key$`, `val$`, `Name`, …).
  Typed model interfaces live in `ts/src/types.ts` (`SdkModel`,
  `ModelTarget`, `ModelFeature`, …) with permissive index signatures —
  prefer them over bare `any` at function boundaries.
- `each(...)` iterates objects in **sorted-key order** for deterministic,
  byte-stable output. Do not rely on insertion order.
- **A request for an access token is a *refresh***, the first one and the
  client credentials grant included: in code, tests, printed lines and pages.
  `ts/test/refreshword.test.ts` fails on a word for buying.
- **The `ts`/`js` targets are the reference implementation.** When fixing
  one language, check — and fix — the others against `ts`/`js`. Language
  parity is a hard requirement, not a nicety: see
  [Language parity is CRITICAL](#language-parity-is-critical).

---

## Testing

- Node's built-in runner; files are `ts/test/*.test.ts` → `ts/dist-test/*.test.js`.
- Pure helpers (`collectDeps`, `buildIdNames`, `getMatchEntries`,
  `resolveTarget`, `isAuthActive`, `requirePath`) have direct unit tests.
- Components are tested by **rendering them through jostraca into memfs**
  and asserting on the output. Pattern:

  ```ts
  import { Jostraca, Project, Folder, File } from 'jostraca'
  import { memfs } from 'memfs'
  import { ReadmeExplanation } from '../'

  const { fs, vol } = memfs({})
  const jostraca = Jostraca()
  await jostraca.generate({ fs: () => fs, folder: '/x', model }, () => {
    Project({ folder: 'p' }, () => Folder({ name: 'd' }, () => File({ name: 'out.md' }, () => {
      ReadmeExplanation({ target: { name: 'ts' } })
    })))
  })
  // assert on vol.toJSON()
  ```

- `ctx$.model` comes from the `model` option to `generate`. `build: false`
  runs define-only (no file I/O) — handy for counting hook firings.
- **If you change generated *output*, characterize it first.** Capture
  the rendered output before your change and diff after to prove
  intentional vs accidental changes. (This is how `ReadmeExplanation` was
  refactored to a data table with zero output change.)

### Verify on the real toolchain — a structural guard is not a build

A guard that greps for a marker cannot see a type error, a scoping mistake
or a mis-ordered statement. When you change a target, BUILD it and RUN its
suite; when you cannot, say so explicitly in the PR rather than letting a
structural check stand in silently.

```bash
# settle it in one second, before claiming a target is unverifiable
for c in zig lean lake ocamlc ghc cabal clojure elixir dart swift go rustc \
         dotnet kotlinc javac php perl ruby lua5.4 python3 node g++ sbt \
         busted composer bundle mvn; do
  command -v $c >/dev/null && echo "$c $( $c --version 2>&1 | head -1 )" \
                           || echo "$c MISSING"
done
```

`docs/design/vendoring-upgrade-migration.md` records six targets — clojure,
elixir, lean, ocaml, scala, zig — as "read by eye: nothing, never compiled,
never run", because no compiler for them existed where that change was made.
That is a fact about that machine and is neither a live constraint nor a live
guarantee. Run the loop: where a compiler turns out to be present, the target
can be promoted off that tier by building it, and should be; where it is
absent, say so in the pull request instead of letting a structural check pass
for a build.

Validation sequence for a template/component change:

```bash
cd sdkgen && make build test                    # generator healthy: the pull-request suite (npm runs in ts/)
cd sdkgen/ts && npm run lanes -- <lang>         # that target's toolchain lanes, then the next target's
cd <project>/.sdk && npm run add-target <lang> && npm run generate
cd ../<lang> && <lang-test-command>             # target builds + tests
# re-run ts/js target tests too (reference parity)
```

### Whole-suite lanes — each generated SDK's own `make test`

The targeted lanes in `generatedcompile.test.ts` read one line each; the
rest of a generated suite was seen first by consumers. Three groups close
that: the feature suites of ts, js, py, rb, php and perl (every run); the
`feature.fullset` suites in an SDK with every feature on; and each SDK
target's whole `make test` in a FULL project — root files, the per-entity
test data under `.sdk/test/entity/` and the compiled corpus, without which
the flow and corpus tests fail for the scratch project rather than the SDK.
The last two need `SDKGEN_WHOLE_SUITES=1` (the nightly sets it), and the
whole suites a corpus (`SDKGEN_CORPUS`, else a `create-sdkgen` sibling);
without one they skip, by name. A whole suite runs on six APIs: the
fixture's, the same with its options moved, a GraphQL one, one whose records
are keyed by another name than `id`, one with shapes that real definitions
declare, and one where a load answers a file and a create sends one, which a
generated test that drives any `load` or `create` it finds must pass by. A
new SDK target needs a row in `WHOLE_SUITE_LANES`, and a new `fullset`
declaration one in `FULLSET_LANES`: guard tests fail until it has.

### Pull-request CI runs the suite in shards

`build.yml` runs `ts/build/pr-shards.js` on four ubuntu runners, each taking
every fourth unit of the suite: a test file, or a part of one listed in
`PARTS`, whose tests `test/testpart.ts` divides between that many processes.
Two files are left out: `generatedcompile.test.ts`, whose toolchain lanes run
in `lanes.yml` and the nightly, and `textguard.test.ts`, which the textguard
job runs over its whole matrix. `npm test` runs the units of every shard, one
test file at a time (`node build/pr-shards.js all`). On Windows a pull request runs only the recipes job, its lanes
in two halves, and the whole suite runs there in the nightly. A file that
grows past a few minutes is divided by taking `test` from `./testpart` and
listing it in `PARTS`; `test/prshards.test.ts` fails until both are done, and
until each lane in `RECIPE_LANES` is in one Windows half.

### Toolchain lanes are remembered by fingerprint

`lanes.yml` runs the target lanes of `generatedcompile.test.ts` on every push
to `main`, one job per shard (`ts/build/lanes.js run <target> <k>/<n>`), and
`publish.yml` calls it too. A target's fingerprint digests what its lanes
read: its own `tm/<t>/`, `src/cmp/<t>/` and `model/target/<t>.aontu`, with
those of the target a consumer wraps (`SIBLINGS`); every package file no
target owns; the harness (`.github/actions/toolchains`, `lanes.yml`); and
its entry in `ts/build/lanes.json`. Versions are blanked, so the commit
`make publish` adds moves nothing, and `test/` and `build/` are not read at
all, so a lane changed only in its test first runs in the nightly. A passing
shard uploads `lane-<target>-<fingerprint>-<k>of<n>`, kept 30 days. Only a
run on `main` of this repository counts, and a target with any shard missing
runs whole.

A unit is a test or suite named `<target>: ...` whose ancestors carry no
target prefix, taken whole: `test/lanepart.ts` wraps `test` and `describe` in
the lane file so a shard registers only its own units, and a suite there
must register its tests synchronously. The units `lanes.json` weighs (ten
seconds or more) go heaviest first into the lightest shard, any other by a
hash of its name, so adding a test moves no other. A shard fails when the run
does, when a unit it registered never reported, or on a skip outside
`EXPECTED_SKIPS` (those a fully provisioned runner gives too), so a lane that
lost its toolchain is never remembered as passed. Reweigh with
`node build/lanes.js weights <report.json>...` over the reports the shards
upload, and raise a target's `shards` when its heaviest shard nears the
release budget (see [Releasing](#releasing)). A lane that needs a new
toolchain gets it in `.github/actions/toolchains`, which the nightly uses
too. `test/lanes.test.ts` guards all of this and the workflows' wiring.

### `test/textguard.test.ts` — the documents under every single switch

The text guard regenerates the documentation, with a docs-only Root that
follows the plan facts, under every single-switch variation of the model:
each target, feature, entity and operation removed, the empty and lone state
of each kind, the features on by default, each auth and server shape, each
document phase off, a target at the root and one out of tree. The variations come from the compiled
fixture; none is listed by hand, and the fixture's entity names are opaque
tokens so a mention scan cannot mistake `console` or `record` for prose. It
reports:

- `link`: a relative link, anchor or `cd` that does not resolve in what the
  full Root writes for that variation (`.sdk/` counts too).
- `off`: a line, in the run without X, that names X.
- `parity`: an SDK target's section that does not read a fact (auth, servers)
  its siblings read, from the model reads attributed to each component.
- `reaction`: a prose line that left one target's document under a variation
  and survives verbatim in a sibling's.
- `marker`: a `$$path$$` that never fired, outside a code span.
- `starts-off`: a sentence saying features start off ("inactive until",
  "off by default", "opt-in"), or telling the reader to switch one on ("to
  enable"), that covers a feature whose `fact.on` is true.
  A sentence covers the features it names; with "other" or "rest", every
  feature but those its paragraph names as on; else those its heading names;
  else every feature the document's target carries.
- `fence`: a code block in a target's documents tagged with another
  language; data and shell blocks are neutral, and a consumer writes the
  language of the target it wraps.
- `table`: a table header with no row under it, outside a code block.
- `numbering`: numbered headings under one parent that skip a number.

Each finding is keyed on (relation, the chain of labelled components that
wrote the line, cause) and must match a pin in `test/textguard-pins.json`,
which carries a reason. A pin that matches nothing fails, so fixing a writer
means deleting its pin. `node --test dist-test/textguard.test.js` runs `link`,
`fence` and `numbering` on a fixed subset, as `npm run test-whole` does (the
pull-request suite leaves the file to the textguard job); `npm run textguard`
runs the full matrix, which is a CI lane.
`npm run textguard-update` rewrites the pins from what it finds, keeping each
reason; a new pin reads `TODO` and fails until it has one. Both spread the
matrix over worker processes, one per core and at most one per 3 GiB of the
memory the process may use (`SDKGEN_TEXTGUARD_JOBS` sets the count, and 1
runs it in-process; the CI job sets one per core). Each worker generates its own baseline, and
the findings merge back in matrix order, so a pin's first line and its
variations do not depend on the count.

A finding keys on the writing component, so split a component that writes
many sections into labelled ones (`ReadmeTop`, `AgentGuideTop`) rather than
pinning its whole output.

### `test/generate.test.ts` — the component layer, generated for real

`make test` now generates a small SDK for EVERY target into memfs and asserts
on the generated text. This is the only suite that runs
`ts/project/.sdk/src/cmp/<lang>/**`; before it, a component that crashed or
emitted broken source reached the fleet unchallenged.

- **Fixture:** aontu source unified against the real `apidef`/`sdkgen` base
  models and the real `project/.sdk/model/target|feature/` models, so target
  defaults are inherited, not restated. Three deliberately awkward entities —
  full-CRUD, singleton-load (no path params), list-only — plus the basic flow
  each one would get from apidef.
- **Covers:** components crashing, ops called on an entity that does not
  declare them, leaked `ProjectName` placeholders, syntactically broken
  emissions.
- **Does NOT cover:** whether the generated source COMPILES. That still needs
  a real toolchain, i.e. the fleet regeneration lane.
- Entity NAMES and ordering in the fixture are load-bearing: each
  `ReadmeQuick_<lang>` renders the entity the `quick.readme.entity` fact
  names, the first by key with an operation, so the singleton is named to
  sort first. Guards in the suite fail loudly if that stops holding. A
  `ReadmeTopQuick_<lang>` renders the entity the `quick.top.entity` fact
  names, the first with a list where one has one.
- Known-benign placeholder mentions are PINNED in `PLACEHOLDER_PINNED`, not
  ignored — a new leak still fails.
- The CONSUMER targets are out of the two broad loops (standalone they throw,
  by design) and so were out of the leak scan as well — the suite's only
  content guard. They get their own case, generated against the sibling each
  one wraps (`NON_SDK_SIBLING`), scanned for `ProjectName` / `PROJECTENV` /
  `PROJECTVERSION` and a surviving `$$model.path$$`. Note `$$` in a Makefile
  is a literal `$`, so the ref pattern matches a model path, not any `$$` pair.

---

## Sharp edges (already handled — don't reintroduce)

- **`requirePath(ctx$, path, { ignore: true })`** swallows only genuine
  *module-not-found*. A component that resolves but throws while loading
  must propagate — do not wrap it in a blanket try/catch that hides load
  errors.
- **`FeatureHook`** must tolerate an active feature that omits a stage:
  use `feature.hook?.[name]?.active`. Never assume every feature
  implements every hook.
- **Dry run** must be honoured everywhere. Reuse the caller's Jostraca
  instance (`actx.jostraca`); a fresh `Jostraca()` defaults `dryrun:false`
  and will write during a `-y` run.
- **Index updates** (`feature-index` / `target-index`) must be idempotent
  — adding a name already present must not duplicate it.
- **Junk is filtered in ONE place: `helpers/junk`.** Everything that walks
  a tree consults it — the tree `Copy` (through `cmp.Copy.ignore`, passed
  *per call* for the same reason `control.dryrun` is), `aliasCmpTree`,
  `pruneStaleTemplates`, doctor's drift walk, `findFeatureEntries`,
  `definitionNames` — and a new walk must too. Half a filter is worse than
  none: the writer and the reader then disagree about what a tree
  contains, which is precisely what doctor reports as drift. A stray
  `tm/py/utility/__pycache__/*.pyc` was copied into the add output for
  months. Membership is a promise that no template is ever named that, so
  `build`/`dist`/`bin` are NOT junk and `target` emphatically is not;
  `test/junk.test.ts` checks the list against every shipped name.
- **An ALIAS is a name, never a path.** It becomes the directory an item
  is installed into (`src/cmp/<alias>`, `tm/<alias>`) and `add`
  overwrites what it writes, so `go~..` would redirect the copy out of
  the target's own tree. Validated against `ITEM_NAME_RE` in both
  `parseAliases` and `resolveSource`, because those catch different
  inputs — the second sees only what survives ref parsing.
- **Provenance is matched by EXACT LINE, never by pattern.** `base`,
  `origname` and `package` are not reserved words: `module: package` (the
  Go root package identifier) and `publish: registry: package` are
  declared model slots a target may write in block form. A regex for "a
  line that looks like provenance" got both directions wrong — it read a
  target's own `module: package:` as a stamp (false fork on an untouched
  file) *and* stripped it from the comparison (a real deletion passing
  the check). Compare against what `provenanceReplace` emits.
- **An OPTIONAL CLI flag is `Skip(...)`, not `Nof(1, ..., undefined)`.** The
  shape is closed AND every listed key is required: spelling the optional
  flags as an alternative with `undefined` made them mandatory, so every
  invocation that did not pass both `--only` and `--alias` — i.e. every
  ordinary `target add` — was rejected before dispatch. `Optional(String)`
  is the other trap: it substitutes `''` for a missing value, and an empty
  `--only` means "install nothing", which is deliberately not the same as
  passing no flag. Nothing caught this because nothing RAN the binary;
  `cli.test.ts` now spawns it.
- **A scaffold dotfile npm refuses to publish must be EMITTED, not
  templated.** `.gitignore` (and `.npmignore`) sit on npm's own
  always-excluded list, which naming the parent directory in
  `package.json` `files` does not override. So
  `tm/seneca-provider/.gitignore` was present for every checkout — this
  repo's whole test suite, every local `add-target` — and absent for
  everyone who installed sdkgen from the registry, whose generated
  provider had no ignore file at all. The 23 language targets escaped it
  only because they emit theirs from `Gitignore_<lang>.ts`, which is now
  the rule for all 24. `ts/test/packaging.test.ts` asks `npm pack`
  directly rather than restating npm's exclusion list.
- **The copy record is the only thing that tells OUTDATED from EDITED.**
  Every add hands the files its own jostraca run wrote to `recordCopies`,
  which appends their fingerprints and the package version to
  `.sdk/log/copies.jsonl`. Doctor then files a differing copy whose
  fingerprint still matches as `outdated` (the source moved on), which
  `package update` refreshes without `--force`, `remove` deletes without
  refusing, and `generate` warns about before it writes. Record from what
  jostraca reports, never by re-deriving the trees afterwards: the model an
  action holds was compiled before the add ran. An add path that skips the
  record leaves its files unrecorded, so after the next upgrade they read
  as possible edits and the `--force` trap of issue #257 is back.
- **A tool's own records go in `.sdk/log/`, never loose at the top of
  `.sdk`.** `.sdk` is the project's control folder. A record is an
  append-only JSONL log: one line per change, holding only the change, and
  no line at all when nothing changed, so a run that changes nothing leaves
  the tree clean. An index JSON beside it is for a log too slow to replay;
  the copy log replays in milliseconds at twenty targets, so it has none.
  A record that must travel with the repository also has to survive the
  scaffold's `.sdk/.gitignore`, which once ignored `log/` wholesale;
  `ignoredLog` (`action/copies.ts`) is what warns about that line.
- **`package update` must check BEFORE it fetches.** Measured before the
  source moves, a differing copy means the project changed it; measured
  after, every item legitimately differs, the gate fires on all of them,
  and the operator learns to pass `--force`. Reordering those two steps
  makes the gate worse than not having one.
- **A gate must cover what the re-add WRITES**, which is more than it is
  asked to: `target_add` re-runs `feature_add` for every active feature,
  whoever supplied it. Scope `doctor` to the blast radius, not to the
  package's own items.
- **Dry run reaches outside the project too.** `package update`'s fetch
  runs `npm install`; skipping the file writes and still fetching mutates
  `package.json`, the lockfile and `node_modules` in the one mode that
  promises nothing changes.
- **Registration by import side effect is not a capability.** The
  per-kind adders `package add` loops over are registered by
  `action/dispatch`; anything importing `action/package` without it got
  an empty table and *silently installed nothing while reporting
  success*. `adderFor` loads them lazily — do not replace it with a
  top-level import (that is a require cycle) or with a bare lookup.
- **`ts/project/.sdk/src/cmp/**` is NOT compiled by `tsc --build src test`.**
  It compiles only inside a consumer project, so a missing import is invisible
  here and breaks every generated SDK of that language. `npm run build` runs
  `check-scaffold` (`tsconfig.scaffold.json`) to type-check it — do not remove
  that step. It then runs `stage-scaffold`, which EMITS the same tree into
  `ts/dist-test-scaffold/` (a miniature consumer: compiled components under
  `.sdk/dist/cmp/`, plus copies of `.sdk/src` and `.sdk/model`) so
  `test/generate.test.ts` can run the components for real — see below.
- **Two entity views, two different questions. Pick by the question.**
  - *"Which entities do I EMIT for?"* — `getModelPath(model,
    \`main.${KIT}.entity\`)`, which is ACTIVE-filtered by default. Every
    `Main_<lang>` and every `Test_<lang>` iterates this. Reading the raw
    `model.main[KIT].entity` map instead is a defect: sixteen `Test_<lang>`
    components did, and generated a full test suite for entities the SDK
    deliberately excluded (`active: false`, which is how a consumer scopes a
    70-entity spec down to one).
  - *"What is the whole name-space of entities?"* — `entityCollection(model)`,
    which is deliberately UNFILTERED and memoised. Class-name assignment and
    type-collision work need it: `EntityTypes_<lang>` emits data types with
    `only_active: false`, so a name assigned against a filtered view cannot
    see the inactive entities it must avoid colliding with. Calling
    getModelPath for THIS is also quadratic — it rebuilds its container on
    every call when filtering, defeating the memo (~15s at 500 entities x 22
    targets).

  The two are not interchangeable and neither is "the right one". Using the
  unfiltered collection to decide what to emit ships excluded entities; using
  the filtered one to assign class names produces collisions.
- **An entity type can collide with the SDK'S OWN scaffolding, not just with a
  language keyword.** Where a target has one flat namespace, a generated type
  meets every unprefixed name the templates and components declare — the test
  tree included, because the suite loads both into one process. Each exposed
  target's `Language_<lang>.ts` carries its set (`RB_SDK_CONSTANTS`,
  `SWIFT_SDK_TYPES`, `PHP_SDK_CLASSES`), each with a test that RE-DERIVES the
  list from `tm/<lang>/**` and `src/cmp/<lang>/*.ts` and fails on drift. These
  are the second half of "already taken"; the reserved sets beside them cover
  what the LANGUAGE owns, which is the half a scaffolding list cannot see. Add a
  top-level declaration to one of those trees and the guard test tells you to
  register it. Do not hand-maintain the list: the swift one missed three names
  on its first cut, one declared by a component rather than a template. Ruby
  only warns on a collision and carries on (issue #64, gitlab-sdk's `Runner`);
  PHP fatals on redeclaration, so the same hazard is worse there. ts scopes
  names per file, so its set (`TS_SDK_TYPES`) is only what the entity file
  imports beside the entity's own types — `Operation`, `Context`, `Control` —
  re-derived from `Entity.fragment.ts` by `test/ts-sdk-types.test.ts`. Neon's
  `operation` entity and Novu's `context` failed the ts build with TS2300
  before it existed. elixir has only the LANGUAGE half: its types module
  declares nothing but entity and op types, while Erlang and Elixir own
  `mfa`, `node`, `port`, `module`... (`ELIXIR_BUILTIN_TYPES`, plus the
  reserved words), so the bare entity type becomes `<name>_type`, or
  `<name>_type2` and up when another entity — inactive ones included, since
  the types module declares them all — already has that name
  (`elixirTypeNames`, which the op fragments' comments read too).
  `test/elixir-types.test.ts` re-derives the Erlang table from
  `erl_internal` and compiles every name where a toolchain exists.
- **A program may hold two generated SDKs, so what a program holds once
  carries the SDK's name (#911).** A lua module, a php class, a ruby constant
  and a cpp symbol are each one per program, and two SDKs that shared one sent
  a key to the other API's server (lua, cpp) or stopped the program (php).
  Generation puts the name in as it copies a template, so a template keeps the
  short one: `ownModules` (lua), `phpNamespace` with `ownLibraries` (php),
  `ownLibraries` (rb) and `ownNames` (cpp, an inline namespace), each in its
  target's `utility_<t>.ts`. A COMPONENT writes the name itself, with
  `luaPackage`, `phpNamespace` or `ownNamespace`, or, in cpp, by giving its
  `Content` `{ replace: ownNames(model) }`, but never where the text holds JSON
  data. A cpp file closes a shared namespace with its `// namespace` comment,
  which the rule reads. The tests `<t>: two SDKs declare no name both`
  (`generate.test.ts`) compare what two SDKs with every feature declare, and
  the lanes `<t>: two generated SDKs in one program each send their own key`
  run a pair. ocaml, elixir, swift and clojure still share names, and perl the
  packages of its struct library: another library, station's port among them,
  looks some of those up in the SDK, so a rename there is a change it must
  follow.
- **`ts/test/fixture/**` has its OWN compile lane.** `check-scaffold` covers
  `ts/project/.sdk/src/cmp/**` and nothing else, so the fixture PACKAGE's
  components — which are what an external author's components look like — had
  no type-check at all. `npm run build` now also runs `check-fixture`
  (`tsconfig.fixture.json`); keep it, or a broken fixture component fails deep
  inside a generation run as a require error naming a path instead of a type
  error naming a line.
- **`Name` is derived lazily.** Do not assume a component ran before you.
  `entityClassName` / `entityTypeCollisions` derive it themselves; if you add
  a helper that reads `e.Name`, call `deriveEntityNames()` first — and never
  memoise a result computed from an underived collection.
- **An entity name is guarded before generation, once.** `generate()` runs
  `guardModelNames()` before Root, and it renames in two passes, each along
  with the model's own references to the name — the collection key, the
  flow that names it, ancestor entries:
  - A name that starts with a digit is not an identifier in any target
    (`3ds_session` -> `n3ds_session`). Same rule, same result, as apidef's
    `prefixLeadingDigit`, so it is a no-op on any model apidef produced.
  - Names whose identifiers or files MEET once case is ignored keep one
    name and suffix the rest (`contacts_field` + `contactsfield` ->
    `contactsfield2`): APFS/NTFS hold one file for the pair, and on every
    OS tsc refuses it (TS1149) and PHP declares it twice. "Meet" is
    `foldKeys`, the lowercased PascalCase form and the lowercased snake
    form the C-family targets build; a group is a connected component of
    either. Inactive entities count, because every
    `EntityTypes_<lang>` emits them. apidef's `casecollide` only WARNS
    about a pair that both carry operations, so this pass does fire on
    apidef models.
  The rename is on the MODEL, deliberately: guarding `Name` where it is
  derived does not survive, because the consumer's own `Root.ts` re-derives
  it from `entity.name` per target. Do not add a second guard on a derived
  form. The wire is untouched — a path comes from the point's `orig`, never
  the name. Right after it, `warnUngeneratedOps()` names, once per run, every
  op of an active entity outside the six the bundled targets generate
  (`CANON_OP_ORDER`, `patch` among them since #211). It speaks for those
  targets alone: `targetOrigins()` (`action/resolve`) splits the active
  targets by the provenance `resolveSource` would follow, and one installed
  from another package is named as not judged, never as unable to reach it.
- **An entity need not declare `op`.** Read it as `entity.op || {}` /
  `entity.op?.load`; an unguarded `Object.keys(entity.op)` aborts generation
  for every target. `ts/test/entityname.test.ts` fails if one is reintroduced.
- **`relations.ancestors` is read through `helpers/ancestors`, never
  directly.** A link in a chain is a string or a record `{ kind, via?,
  entity }`, and to every reader here but the two below an ancestor is a
  link by PATH PARAMETER alone: a string, or a record of kind `param`.
  `paramAncestors` and `hasParamAncestors` give that reading to the test ids
  (`buildIdNames`), the `quick` fact and each quick-start component. A
  reader that tests the list's length counts a `field` link as a parent, and
  one that takes a link for a string throws on a record. Two readers take
  every kind: the name guards (`mapAncestorEntities`), because a rename
  moves every reference, and the README's entity diagram (`ancestorLinks`,
  through `entityDiagram`), because it labels each arrow with its kind.
  `ts/test/helpers.test.ts` fails on a direct read in `ts/src` or a bundled
  component; a pack's component reads the same way, inline while its floor
  predates the two exports.
- **A point's `q.exist` is read through `pointSelect`, never directly.** An
  argument the client sends by itself chooses no route: its credential, by any
  scheme the model declares, or a header of `main.kit.config.headers`. A caller
  may leave both out, and such a call would take another route than it asks for
  if `exist` still held them. `sentArgFacts` (`helpers/sentArg.ts`) marks the
  arguments (`fact.sent`) and writes what is left of `exist` as the point's
  `fact.exist`. The SDK takes the first of the points a call satisfies equally,
  so a point keeps its names where it would else take the calls of another of
  its `$action`: one that then asks for the same names, or a later one that asks
  for those and more. The generated config, the definition plan, the live
  suite, the types and the examples all follow the fact, so one that read
  `q.exist` would test, or show, another route than the SDK takes.
  `isCallerArg(point, arg)` says whether an argument is the caller's to give.
  `ts/test/sentarg.test.ts` fails on a direct read in `ts/src` or a bundled
  component.
- **`list` resolves to one ENTITY per record, never to bare records.**
  `make_result` wraps each record (see "Entity operations return ENTITIES"
  above), and an op must not unwrap them again: clojure's, rb's and perl's
  `list` did, so the same record came back as an entity from `load` and as a
  plain map from `list`. The marker on `toJSON()` is namespaced
  `voxgig$entity`, because Seneca's own `entity$` silently produced wrong
  entities. Pinned by `ts/test/resultcontract.test.ts`, which transpiles and
  RUNS the shipped template, and for clojure, rb and perl by their generated
  entity tests.
- **Everything that leaves the pipeline is CLEANED; inside it, data is raw.**
  `clean` (one per target, in the utility registry) masks every registered
  secret value with its encoded forms and every value under a sensitive key
  name, and returns a plain-data COPY — `err.result` and `err.spec` are
  masked copies, never the live `Result`/`Spec`, so masking cannot touch the
  pipeline's own request. The registry is filled by `make_options` (raw
  input, BEFORE validate, so the constructor's own rejection is clean),
  `prepareAuth` (the Basic composite, and each value of the caller's that goes
  out under a declared scheme's name in a header, a cookie or the query), the
  `secrets` feature (resolved values, refreshed tokens, and what of the caller's
  query it leaves where it places at the transport) and `proxy` (URL
  userinfo). A query argument that gives way is not registered: it may be a
  placeholder such as `example`, which a mask would then hide everywhere. The
  registry holds every credential in
  plain form, so it lives on the client's root context beside the options
  (`cleancfg`, inherited by every child context), never inside them:
  `options()` returns what the caller set, and the sweep pins that by
  serialising it. `err.ctx` stays for a debugger
  and is out of every serialiser. A hook sees the raw spec on purpose: it must
  read the real header to add its own. Configuration is the `clean.*` option
  records, once; `active: false` is the only opt-out. The sweep
  every SDK ships proves its own sensitivity by switching clean off and
  finding the canary — keep that negative control when porting. A secret of one
  call alone goes through `cleanAddCall` instead, into `ctx.out.clean`, and ends
  with the call: the URL that a redirect names, the secret values in its query,
  and the credential that a link states for itself. A client that registered
  those kept each one for good, and searched for them all whenever it cleaned
  anything. A string that holds JSON is masked by field name as well, by
  `fieldSpans`: the text of an answer is kept beside the body parsed from it,
  and a field that is masked in the one must not show in the other. It follows
  JSON inside JSON strings through eight of them (`MAXNEST`) and masks a
  string with an escape inside the eighth whole: each string written back
  doubles the backslashes inside it, so an answer of 4 KB once became 400 MB.
  A link to a file that an answer hands out (`bn.link`; `links` in the
  generated config) is a secret whose name need not say so. An SDK looks the
  links up in the call's own records whenever it cleans (`callLinks`) and
  registers none, since a list holds many. In a target that moves files by a
  link, such a link is registered for its call from that request on, with the
  headers and form fields it states (`registerStated`). An upload session's
  URL is registered with the client, since the slot's token outlives the call.
  What a text holds to mask is found in the text as it came, and masked at
  once (`maskSpans`): masked one kind after another, the first mask hides what
  the next looks for.
- **A body of bytes is DESCRIBED in a cleaned copy, never copied (ADR-006).**
  `clean` used to copy one like any other value, so a failed upload carried
  its file into the error, the explain record, the context a hook serialises
  and the log. The copy now holds `{binary$, size, type}`, by two rules: a
  value of a byte or stream type, wherever it sits; and the request body of
  a point the model marks binary (`point.body` is `kind: raw` with
  `binary: true`), WHATEVER carries it. The second is the only rule that can
  see a string holding the bytes, which is the one carrier in lua, c, cpp,
  zig, ocaml and elixir, so a port with the first rule alone protects
  nothing there. A raw body the model does not mark binary is text and stays
  data. A third rule covers the RESPONSE: where it is bytes, by the model's
  `point.response.binary` or by a declared media type that is not text, the
  body on the context's response is described whatever carries it, with its
  type and no size. That predicate is the one the unreadable-body error
  uses (`isBinaryResponse` in ts), and it must stay ONE predicate. Most
  transports read a body into text, so no other rule sees it there.
  `clean.active: false` switches all of this off with the rest; there is no
  switch of its own. The sweep's content canary needs an operation that
  sends a binary body: an SDK without one skips it, and the clean lanes add
  one (`CLEAN_BINARY`) and require the
  `clean: content swept N surface(s), 0 leak(s)` line. The response canary
  needs none: the sweep answers an ordinary operation with bytes, and the
  lanes require `clean: response swept N surface(s), 0 leak(s)`.
- **A request a feature makes itself is outside the transport's redirect
  rule.** The `secrets` token exchange cannot go through `utility.fetcher`:
  the feature wraps it, and the test mock would answer. So it sends its own
  request, and where its client followed a redirect, a 307 carried the
  refresh token to another origin in five targets and a 302 let another
  origin choose the access token in ten. It now follows none: the fetch
  definition says `redirect: manual`, a client of the feature's own is told
  to follow nothing, and a 3xx is a failed exchange. One option relaxes it,
  `exchange.redirect: 'same-origin'`: a 307 or 308 is asked again while it
  stays on the exchange's own origin, by a loop of the feature's own, five
  hops at most, each still asking for a manual redirect. A 301, 302 or 303
  is never followed, since it would drop the token. In ocaml, cpp and zig
  the bundled exchange client is sekreto's vendored one, which reports no
  response headers: no Location reaches the feature, so the option takes
  effect there only through a supplied `system.fetch`, and lifting that is an
  upstream change and a resync. `ts/test/redirect.test.ts`
  lists every target's exchange; each shipped secrets suite answers it with
  redirects against two listeners and prints `secrets: exchange refused N
  redirect(s), M followed` and, with the option on, `secrets: exchange
  opt-in followed N redirect(s) on its own origin, refused M, E elsewhere`.
  The secrets lanes require both lines. A new request of a feature's own
  needs the same answer. The file that the `indirect` plugin moves is no such
  request: it goes through the transport, where `retry` and `timeout` hold it,
  as a bare request (`bareRequest`) at another origin and as `direct()` asks at
  one of the API's. `retry` leaves an append to an upload session at a link
  alone: the session's own loop sends again, from the offset that it reads
  first. What such a session puts on the wire is in the `link` part of its
  dialect's plugin and nowhere else.
- **The client's own TLS trust follows its credentials.** `tls.fingerprint`
  and `tls.ca` judge the certificate at the API's origins, and where a request
  that is not bare was first sent (`trustHolds` in each target's origin
  utility). The platform's trust store judges any other origin: a redirect hop
  to storage, or a link. So a transport asks per hop, never once per call, and
  a supplied `system.fetch` decides for itself. The "tls option" lanes in
  `generatedcompile.test.ts` redirect to a server that only the platform
  trusts, and to one with the API's own certificate.
- **A file is not the cache's to read, and `stream()` sends no body.** The
  `cache` feature decides from the declared media type before it touches a
  body: one that declares a type other than JSON is passed on as the
  transport returned it, the same value, unread and unstored. It asks each time
  where the answer hands out a link to a file, too. Each target's `stream()`
  once attached a caller's `body` to the request under `body$` with a marker,
  and documented an upload that nothing sent; `ts/test/streamclaim.test.ts`
  fails on any line that names either again.
- **An operation that declares no body sends none, and a write without a body
  states its length.** `withPointParts` gives a point with `nb` the body kind
  `none`, and each target's body step then drops a body that holds nothing
  beyond the operation's arguments. A name beyond them still goes out as JSON: a
  definition can have left its body out, and an SDK does not drop in silence
  what a call passed. Only `nb` says that a body is undeclared; a point without
  it says nothing. Where no body goes out, the fetch definition leaves out the
  client's `content-type` (`dropUnusedType`), but not that of a `GET` or a
  `HEAD`, nor one that the call passes itself. A transport sends a `POST`, `PUT`
  or `PATCH` without a body under `Content-Length: 0`, since some servers answer
  `411` to one that states no length, and adds no type, where Ruby's `Net::HTTP`
  would declare a form. The media probe's server (`ts/test/mediaprobes.ts`)
  refuses a write without a length, and a write or a `DELETE` whose empty body
  is declared as JSON, as Fastify does.
- **The HTTP status is on the error, not just in `err.result`.** `err.status`
  (-1 when there was no response) plus a `notFound` predicate, so a consumer
  never couples itself to the internal shape of `result`.
- **A generated doc example must RUN.** A `list()` on a nested entity needs
  its parent path params (`matchArg`), the offline-test example must SEED the
  mock (`SDK.test()` seeds nothing), and the entity table shows the entity's
  own route — never a custom action folded into `create`. Custom actions are
  reachable only through `$action`, so `ReadmeRef` documents them; an
  undocumented action is an endpoint no reader can call. A file example reads
  what its README test seeds under the values the example passes (`fileSeed`),
  so one that ends in a `404` fails that test.
- **A documented example in c, cpp, rust, zig, ocaml, csharp, scala, swift,
  clojure, java, kotlin or go must COMPILE.** Their ops return entity
  handles, so an example that treats the result as a record is a type error;
  a page that never shows an import its blocks need (swift's `Foundation` for
  `ProcessInfo`, clojure's `require` of an entity namespace) is one too; and
  their own README suites only check structure, but for go's, which builds
  the blocks as well. `generatedcompile.test.ts` compiles
  every block in those languages from the README, REFERENCE and root README
  against a generated SDK, under models that each lead with a different
  entity, since a tutorial shows the one the `quick.readme.entity` fact names
  and the root README's quick start that of `quick.top.entity`. A section's numbered steps
  compile as one program, and a block that calls a method the SDK lacks must
  fail each lane naming the method, so a lane that compiled nothing cannot
  pass. The lanes run where the toolchain is: csharp's on the push runners,
  swift's and the rest in the nightly, whose macOS runner has swift.
- **A project decision belongs in the MODEL, never in a forked component.**
  `target add` merges updates into `.sdk/src/cmp/**`, `.sdk/tm/**` AND
  `.sdk/model/target/<t>.aontu`, and overwrites them in a project set to
  `main: kit: copies: 'overwrite'` (docs/explanation/copies-merge.md), so a
  fork either carries a merge on every update or is reverted. When a
  project needs to say something about itself, add a model key and read it; do
  not make the project fork. The surfaces that exist for this:
  `main.kit.repo.{path,host}` (repo identity — the repo is NOT always
  `<origin>/<slug>-sdk`), `main.kit.author` / `main.kit.contributor.<key>`
  (manifest attribution — hand-edited credit is DELETED by the next
  regeneration), `main.kit.text` (the README wording, in `text.aontu`),
  `main.kit.publisher` (every LICENSE's copyright holder, the default author
  and the security contact; Voxgig when unset),
  `main.kit.test.live.strict`, `main.kit.feature` (which feature
  source ships), and per target `module.{path,package,goversion}`,
  `publish.{version,registry.package}`, `output.{path,repo,create,adopt,sdkrel}`
  (generate into another repo). `output.path` is COMMITTED and describes one
  checkout layout; a second layout is a different INVOCATION of the same
  model, so it goes in the generate-time override (`external` on the build
  config, or `SDKGEN_EXTERNAL` as JSON) rather than a second committed value
  the two layouts then fight over — see
  [explanation/out-of-tree-targets](./docs/explanation/out-of-tree-targets.md#one-model-two-layouts).
  What the project's Root writes is decided the same way, by the standard
  Root create-sdkgen scaffolds: `main.kit.phase.{top,build}.active` (the SDK
  repository's own root files; the per-entity test data), per target
  `active: false` (kept in the model, not generated) and `output.root: true`
  (generated at the project root — a repository that is one package, with
  its own `.sdk/`, rather than an SDK). All of them are catalogued in
  [reference/model](./docs/reference/model.md#what-a-project-declares-about-itself).
  A project extends a target with `registerComponent('X')` ->
  `cmp/<t>/X_<t>.ts`, which `doctor` reports as ADDITIVE rather than drift.
- **`voxgig-sdkgen doctor` is the check that keeps all of this true.** It
  compares all THREE things `target add` owns — `src/cmp/<t>/`, `tm/<t>/` and
  `model/target/<t>.aontu` — against the scaffold *after* re-applying the
  substitutions `target add` applied (jostraca's Copy always interpolates
  `$$ref$$` against the model, and passes a DIFFERENT replace map per tree:
  `templateReplacements` for `tm`, `'BASE'` for the model file, none for
  `src/cmp`). A naive `diff -r` reports mostly placeholder replacement; so did
  doctor itself, for the three `Config.fragment.<ext>` files carrying
  `$$const.Name$$`, until it templated with an empty replace map too. Non-zero
  exit on forked / edited / stale / missing. An ALIASED target
  (`target add go~go2`) is exempt from the model-file comparison — the
  scaffold ships nothing to compare it against, and editing it is how an alias
  is differentiated. The exemption is doctor's ALONE: the difference lands in
  `aliasedDiff`, which is reported and does not count towards `report.ok`, but
  `remove` still refuses on it, because that file carries a decision no
  scaffold holds a copy of. It says so in its own words rather than repeating
  the standard "move it into `.sdk/model/`", which names the place the file
  already is; `--force` is the only way past it. Do not "fix" one half to
  match the other — they answer different questions. Because the add keeps
  that file, a slot its origin gains later never reaches it: doctor names
  each one in `aliasedBehind` (also outside `report.ok`), and
  `featureApplies` reads the origin's `provides` for an alias of a bundled
  target that declares none.
- **Derive an env-var name with `envToken`/`envName`, never from the camel
  form.** `nom(model, 'Name').toUpperCase()` swallows a hyphen, so a slug like
  `voxgig-solardemo` produced BOTH `VOXGIG_SOLARDEMO_TEST_LIVE` and
  `VOXGIGSOLARDEMO_TEST_LIVE` in the same SDK — the template half read one and
  the component half the other, so setting either sent part of the live suite
  live and left the rest mocked, green either way. In templates the placeholder
  is `PROJECTENV` (added by `ensureStdrep`), NOT `PROJECTNAME` — that one is
  the class-name form.
- **The go module path has ONE implementation per Go target:
  `goModule(model, target)` in its `Language_<t>.ts`.** Twelve components
  used to re-derive it inline, so fixing it in one place fixed nothing. `go`,
  `go-cli` and `go-mcp` each carry the function, since a target shares no
  code with another (ADR-008), and `test/languagemodule.test.ts` fails when
  the three differ. A shared component such as `ReadmeTop` never calls it:
  it asks `packageName(model, target)`, which reads the target's `LANG`.
- **Feature source lives somewhere different in every language.** Only `ts`
  and `js` use `src/feature/<name>/`; go uses `feature/<name>_feature.go`,
  py `pkg/feature/`, dart `lib/feature/<name>/`, swift
  `Sources/ProjectNameSDK/feature/`, and so on. Never hardcode one of those
  paths — `helpers/featureSource.ts` DISCOVERS them (any directory named
  `feature`, each entry mapped back to a feature name), and both `target add`
  and `feature add` go through it. Hardcoding `src/feature` is what shipped
  272 unrequested feature source files into every project. Pinned by
  `ts/test/featuresource.test.ts`.
- **Trimming the feature set can break a target's build.** `target add`
  copies source only for features the model declares AND activates, so any
  template that statically references every shipped feature stops compiling.
  Dedicated cross-feature test suites are declared per target as
  `feature: { fullset: [...] }` and dropped alongside the features they
  exercise. A template can also depend on a feature WITHOUT naming its
  symbol — `tm/c/tests/sdk_pipeline_test.c` drives retry entirely through the
  options map (`"feature", cmap(1, "retry", ...)`), so it linked fine and
  failed at runtime. No scan finds that reliably: the same quoted names
  appear all over the corpus as ordering-test data and as ordinary concepts
  (`"paging"` in a context type, `"proxy"` in a fetcher), so widening the
  `featuresource.test.ts` guard to quoted names produces ~25 hits of which
  one is real. Declare it in `fullset` instead; a target that cannot be trimmed at all says
  `feature: { trim: false }` (currently `clojure`, `scala` and `zig`
  bundled, plus `haskell` and `lean` in the language pack — see their
  model files for what has to change first). Aggregate indexes must be GENERATED, not templated: that is why
  `rust/feature/mod.rs` comes from `Main_rust`. And the shared test harness
  must not live in the file that gets dropped — go and csharp keep it in
  `feature_harness_test.go` / `FeatureHarness.cs` for exactly that reason.
- **A table keyed by a string the CALLER supplies is not a plain object in
  ts or js.** The cost feature's `actors` and `ops` are keyed by whatever the
  caller names, and a key of `__proto__` reads the object's prototype, so
  the increment that followed landed on `Object.prototype` (#510). A table
  callers read back by key, as the features reference shows, is
  `Object.create(null)`; one nothing reads from outside the feature is a
  `Set` or a `Map`. The ts and js corpus runners check after every case that
  neither shared prototype gained a property, and they DEFINE each case's
  keys rather than assigning them, or a `__proto__` key in the fixture
  vanishes before the assertion. The dynamic targets have no such hazard (a
  py dict, an rb hash, a lua table and the rest keep the key as a key), so
  this is a ts/js rule, not a parity gap.
- **Per-call feature state lives on the CALL'S CONTEXT, never in a table on
  the feature.** A feature lives as long as the client, so a table keyed by
  context holds every finished call forever (#431: rb's audit Hash, perl's
  `refaddr` map, cpp's id map). The once-per-call mark goes in `ctx.out`
  (cpp's `out.extra`, c's `ctx_out_extra`), as go, java and py always did.
  Removing the entry at `PreDone` is not enough: a non-2xx reaches `PreDone`
  and then `PreUnexpected`, and the second would record the call again. An
  address is not a key for it either, because a finished call's address is
  reused. The "per-call feature state ends with the call" lane in
  `generatedcompile.test.ts` runs each target's own pin.
- **An attempt that `timeout` runs on another thread gets its own copy of the
  call.** go, java, kotlin, scala, csharp, swift, cpp and clojure copy the
  context, its `out`, the control with its `explain`, and the fetch definition
  with its headers on the caller's thread, and hand them back only where the
  attempt's answer is taken in time, so an attempt past its deadline writes
  nothing the caller can read (#655). The copy is another object, so state a
  transport wrapper finds by the context itself is not there: it goes on
  `ctx.out`. It is one level deep: an object a feature keeps on `ctx.out` and
  changes in the transport, as `cost` does its pending record, is still shared
  with the attempt, so it changes under the feature's lock. `cost` charges an
  attempt that is still open when its operation ends there, to that operation.
  elixir runs the attempt in a process, which the deadline ends; rb and perl
  interrupt it; ts and js run it on the call's own thread, and the remaining
  targets wait for it. Swift lists a copy's fields by hand, and
  `test/attemptcopy.test.ts` fails on one left out. Each concurrency suite
  prints `timeout: N abandoned attempt(s), 0 write(s) seen by the caller` and
  `cost: N timed out request(s) charged N attempt(s) to their operation, 0 to
  _.direct`, which its lane requires.
- **An SDK hands no work that a call waits for to a pool its program shares.**
  On the JVM, in .NET and in Swift a program has one pool of about as many
  threads as the machine has cores, and its calls can hold every one while they
  wait for an SDK. An attempt handed to that pool started past its own deadline
  (#1103, #1105), and with `secrets` such calls hung for good (#1104): a worker
  of a fork-join pool that waits for a `CompletableFuture` runs other tasks of
  its queue on top of the wait, and one can be a call that needs what lies
  beneath. `sendAsync` is no way out, since its answer completes in that pool.
  So work runs on a thread of the SDK's own, by way of `Threads` in java, kotlin,
  scala and csharp, `on-own-thread` in clojure, and a `Thread` and the sessions'
  own callback queue in swift. Each is a daemon: one of clojure's agents' pool,
  where `future` runs, kept a program that had ended alive for a minute (#1108).
  On a worker of such a pool, a wait goes through `managedBlock`
  (`Threads.await`, clojure's `wait-for`), so that the pool adds another for it,
  or the work leaves the worker with all its waits (`Threads.offPool`, clojure's
  `off-pool`), as a lookup and a refresh do. On any other thread these two stay
  where they are, since that thread may hold a lock that a provider or a
  `system.fetch` needs. The thread of `offPool` takes the caller's class loader
  and inheritable locals, and passes its interrupt on; the cached threads of
  `Threads.start` serve other calls next, so they take nothing.
  `test/sharedpool.test.ts` fails on a call that uses a shared pool, and each
  concurrency suite makes more calls at once than one has threads: the lanes
  require what it prints (`POOL_LINES`). The vendored store clients of swift, and
  csharp's for a store that runs a command, still wait for that pool (#1107).
- **A package installs every module its SDK holds, and only a lane that installs
  it can tell.** LuaRocks takes the modules a rockspec lists and MakeMaker the
  files `Makefile.PL` names, so a module neither names is missing from an
  installed SDK alone, where no suite of a checkout looks: both packages once
  installed a tenth of their files (#909). The rockspec lists what
  `copiedFiles` (`helpers/copied.ts`) says the template `Copy` writes, and what
  `generatedModules` in `Package_lua.ts` says the components do; a new generated
  lua file goes there, and `test/generate.test.ts` compares the list with the
  files. `Makefile.PL` looks for its files when it runs. The lanes under "an
  installed package holds every module of its SDK" install each package and load
  the SDK from there. The other targets' packages name whole folders.
- **No template follows the machine's language.** Letter case, the text of a
  number, a number read from text and the order of strings follow the locale:
  in clojure, java, scala, kotlin and csharp from the start, in c, cpp and lua
  once a program takes the system's. In Turkish the small letter of `I` is
  `ı`, so a value under `AUTHORIZATION` went unmasked; in German 2.5 is `2,5`,
  so a header number went out so and a price of 0.25 was read as 0 (#907). c,
  cpp and lua have one helper each (`core/ascii.h`, `core/ascii.hpp`,
  `utility/ascii.lua`); the JVM targets pass `Locale.ROOT`, and csharp the
  invariant culture or an ordinal comparison. `test/localefree.test.ts` fails
  on a call that follows the locale, in a template or in generated text, and
  the `passes with every feature` lanes of c, cpp and lua run their suite again
  in German, those of java, scala and csharp in Turkish. The vendored struct
  folds a type's name by the locale until the next shared tag, so no client of
  c, lua or clojure is built in Turkish before it.
- **An elixir call runs in a struct scope, and what the scope made is freed
  when it ends.** The elixir struct port keeps a node as a row in an ETS
  table that nothing collects, so each entity operation, `direct`,
  `graphql`, `prepare` and `stream` runs inside `Pipeline.scoped/1`
  (`Voxgig.Struct.scope/1`, voxgig/struct#209). The scope frees every row
  the call made that its result does not reach and that it did not write
  into an older node. Three rules follow for a change to the target. A node
  the SDK caches outside the heap goes through `keep/1` where it is stored,
  as the config, the schema, the option spec and the secrets feature do, or
  the next call reads a freed row. Work moved to another process joins the
  call's scope with `scope_token/0` and `scope_join/2`, as `timeout.ex` and
  `transfer.ex` do, or the rows that process makes belong to no scope and
  stay. And what the SDK hands a callback is freed with the call, so a
  generated test whose callback stores a node keeps it (`S.keep/1`), and the
  README tells an application the same. `test/heap_test.exs` measures the
  rows calls leave against an unscoped control, and the lane `elixir:
  operations leave only what their results and the client hold` requires
  its lines.

---

## Project map (this repo)

```
Makefile               build/test/check-model/scan-prose (wraps ts/ npm)
docs/                  human-oriented documentation (docs/design/ is working notes)
STYLE-GUIDE.md         the documentation style guide; normative for the pages
tools/check_prose.py   the second prose gate, and the page set both gates read
tools/dep-gate.cjs     the dependency-source gate (allowlist: tools/dep-gate.json)
tools/auth-shapes.cjs  the count of what a refusing default would stop, over the
                       public-API corpus (make auth-shapes; its rules are the
                       RULES table; snapshot: tools/auth-shapes.json)
tools/transfer-shapes.cjs  the count of what apidef can recognise of a file
                       that moves outside one request: links, upload
                       sessions, parts (make transfer-shapes; its signals
                       are the SIGNALS table; snapshot:
                       tools/transfer-shapes.json)
.vale.ini .vale/       the Vale half of the gate: rule levels, vocabulary, banned list
ts/                    the self-contained npm package root (@voxgig/sdkgen)
  package.json         the npm manifest (main: dist/sdkgen.js)
  bin/voxgig-sdkgen    CLI entry
  build/version.js     stamps the version into bin/ and the scaffold
                       manifest — run it BY HAND on a release, see Releasing
  model/sdkgen.aontu     authoritative base model schema, shipped directly
  LICENSE              authoritative license text
  README.md            short summary linking to the top-level README
  src/                 generator core
    sdkgen.ts          SdkGen, makeBuild, public exports
    types.ts           ActionContext + model interfaces
    utility.ts         requirePath, resolvePath, isAuthActive
    action/            the verbs
      dispatch.ts      ACTION_MAP, built from the kind registry
      kind.ts          KINDS — what an `add` can install, and the shared spine
      resolve.ts       ref -> source; provenance recording; name collisions
      target.ts        target add (+ trees, trim, stale prune)
      feature.ts       feature add (+ the per-target fan-out)
      edition.ts       edition add — the third kind (items live in packages)
      package.ts       package add / list / update
      check.ts         package check — the author-side battery
      doctor.ts        the drift check every other action is guarded by
      remove.ts        target/feature/edition remove — the inverse of add
      action.ts        index maintenance
    cmp/               language-neutral components (delegate per-language)
    helpers/           collectDeps, buildIdNames, getMatchEntries
      ancestors.ts     `relations.ancestors` as its readers mean it: the
                       links by path parameter or every link, from either
                       form of a link
      copied.ts        the files a `Copy` of a template tree writes, for a
                       package that lists them
      definition.ts    where a kind's `model/<kind>/<name>.aontu` lives, and
                       the `.aon` fallback and include rename
      manifest.ts      sdkgen-package.json: read + validate
      semver.ts        the engines.sdkgen subset (true/false/UNDEFINED)
      stdrep.ts        the replace maps add writes with and doctor re-applies
      featureSource.ts per-feature source discovery in a target's tm tree
      modelcheck.ts    the .aontu rules: strict parse, schema unify, probes
      shipped.ts       where THIS generator's own model/ and project/ are
      language.ts      the `Language` type: what the generator asks a target
                       of its language
      wording.ts       the `Wording` type: the README text a target words
      targetLanguage.ts loads each target's `LANG` and `WORDING`
    legacy/            the per-language tables as they were; fenced, frozen,
                       read only for a target that supplies no module
  test/                Node test runner suites (including model compilation)
  dist/ (committed)    dist-test/ (gitignored)
  project/             an sdkgen package, like any other
    sdkgen-package.json   its manifest (pinned to the listings by a guard)
    .sdk/              the scaffold copied into consumer projects
      model/{target,feature}/   target & feature definitions
      src/cmp/<lang>/  per-language COMPONENTS, with `Language_<lang>.ts`
                       and `Wording_<lang>.ts`: all the generator knows of
                       the language
      tm/<lang>/       per-language TEMPLATES
```

SDK targets, BUNDLED (20): `ts js go py php rb lua csharp java kotlin scala
swift rust c cpp zig perl clojure elixir ocaml`.

PACKAGED targets live in their own REPOSITORIES, not under `packages/`
here — this repo ships no packages at all:

- **[voxgig/sdkgen-langpack](https://github.com/voxgig/sdkgen-langpack)**
  (`@voxgig/sdkgen-langpack`) — the language pack: `dart`, `haskell`,
  `lean`. One npm package providing three targets.
- **[voxgig/sdkgen-infrapack](https://github.com/voxgig/sdkgen-infrapack)**
  (`@voxgig/sdkgen-infrapack`) — the infrastructure-provider pack:
  `seneca-provider`, with `terraform-provider` designed and not yet built.

None of them is in any of this repo's closed guard sets, and each pack has
its own suite running against the PUBLISHED generator — which is what makes
a pack's CI the thing that catches an sdkgen release breaking a packaged
target. See
[docs/how-to/migrate-a-bundled-target](./docs/how-to/migrate-a-bundled-target.md).

**`dart` and `lean` are FULL tier and are now packaged**, which is a
deliberate cost rather than an oversight: the shared corpus is materialised
into each project as `.sdk/test/test.json`, so a real generated SDK still
executes it, but the pack repo cannot verify that until the corpus ships as
a package. A green build there is not a green corpus.

CONSUMER targets, BUNDLED (3): `go-cli go-mcp` (wrap `go`), `py-data`
(wraps `py`). Each switches every standard generation phase off
(`phase.<name>.active: false`) and emits its whole package from `Main`, and
each FAILS without the target it wraps — deliberately. `seneca-provider`,
now packaged, is the same shape and the one target a project normally
generates into ANOTHER REPO, via `main: kit: target: <t>: output: path`
(`cmp/ExternalTarget.ts` + `externalTargets()`) — a mode every target has:
see [out-of-tree-targets](./docs/explanation/out-of-tree-targets.md).

Both lists are enforced, not decorative: `ts/test/parity.test.ts` fails until
a new target declares its parity tier, and `ts/test/featuremodel.test.ts`
fails until it is classified as SDK or consumer. Adding a target means
updating both, plus the lists in this file, `README.md`,
`docs/reference/cli.md`, `docs/reference/project-layout.md`,
`docs/how-to/add-a-target.md` and `docs/explanation/architecture.md` — and
placing it in one part of the nightly workflow, in `ts/build/nightly-parts.js`,
which `ts/test/nightlyparts.test.ts` fails until you do.

Features (all inactive by default, as each model's `config.options.active`
says — switch one on per SDK with `options.feature.<name>.active`, or in a
project's own model, whose `config.options` the constructor starts from):

- **Core:** `log` (structured logging), `test` (in-memory mock transport;
  accepts an optional `net` block to simulate latency / failures / offline
  — see [how-to/simulate-network](./docs/how-to/simulate-network.md)).
- **Enterprise:** `retry`, `timeout`, `ratelimit`, `cache`,
  `idempotency`, `paging`, `streaming`, `proxy`, `telemetry`, `metrics`,
  `debug`, `audit`, `clienttrack`, `rbac`, `cost`, `secrets` (resolves the
  credential through a provider chain and exchanges tokens), `validate`
  (checks a payload against the model's field types) and `hmac` (signs each
  request with the scheme the API declares).
- **Test support:** `netsim` (wraps any transport to inject network
  conditions; composes with `retry`/`timeout` etc.).

Enterprise features are implemented across **all SDK targets** (each with a
vendored `@voxgig/struct` port and a full offline feature-behaviour test
suite at parity). Two mechanisms: *transport
wrappers* replace `ctx.utility.fetcher` in `init()` (retry, timeout,
ratelimit, cache, proxy, netsim); *pipeline hooks* implement the stages in
[hooks.md](./docs/reference/hooks.md) (idempotency, rbac, metrics,
telemetry, debug, audit, clienttrack, paging, streaming). `cost` does BOTH
— it wraps the transport to price each HTTP attempt and hooks
PrePoint/PreDone to enforce a budget and attribute spend to one operation —
so never infer a feature's transport role from an empty `hook` block; the
role is DECLARED in the feature model. `hmac` wraps the transport in the
`sign` role, which always sits innermost, next to the base transport, so it
signs each attempt as every other feature has shaped it. Behaviour is
covered by `ts/test/feature.test.ts`, which drives the **real template
source** through a simulated pipeline+network offline (see
`ts/test/featureharness.ts`); `ts/test/featuremodel.test.ts` guards
model↔template consistency.

Both of those simulate. The check that does not is the shared **feature
corpus** — language-neutral cases in create-sdkgen's
`.sdk/test/feature/<name>.aontu`, run by a generated SDK's own
`test/feature/Corpus.test.*` against the compiled feature, the generated
config and a real entity operation. Prefer it for anything expressible as
data; it is what caught `error is not a function` on every ts/js pipeline
short-circuit, which both simulations had passed for as long as they
existed. Reach for the harness only when the subject is a function (a
`sink` callback) or a language idiom.

Eight targets run it today — `ts`, `js`, `go`, `py`, `rb`, `php`, `perl`,
`java` — and `ts/test/generatedcompile.test.ts` drives one lane per target:
generate an SDK carrying the feature, build it, run the shipped runner, and
require the `feature.<name>: ran N of M case(s)` line it prints. Adding a
target is a row in `CORPUS_LANES`, not a new test. Two things the lane
exists to catch: a runner that SKIPS (every framework reports that as a
pass), and a `makeOptions` that ignores `options.utility` (see "Language
parity is CRITICAL") — without that seam the cases cannot script the
transport at all.

How a file goes by a link, or in an upload session at one, has shared
cases of its own in `ts/test/linkcases.ts`, and how an entity's `send()`
uploads one in numbered parts has them in `ts/test/partscases.ts`. In each
target that has the `indirect` or the `session-parts` plugin,
`test/feature/binary/LinkCorpus.test.*` and `PartsCorpus.test.*` run them,
with one row per target in `FILE_CORPUS_LANES`. A case is a conversation at
`system.fetch`: the calls, the request that each must send, and its answer.
Put a new rule there first, and in `Link.test.*`, `LinkSession.test.*` or
`PartsSession.test.*` only what data cannot say: a stream, a real socket,
a disk, a signal. `ts/test/linkcases.test.ts` and `partscases.test.ts` hold
the form of the cases, and each runner to it.

Per-feature options, defaults, recorded state and ordering semantics are
documented in [reference/features](./docs/reference/features.md) — keep it
in step when a feature's model or template changes.

### Generated-SDK test surfaces (ts templates)

Every generated ts SDK ships its own coverage-oriented tests:

- `test/feature.test.ts` + `test/feature/harness.ts` — drive each present
  feature (discovered via `config.makeFeature`) through a mock pipeline;
  `test/netsim.test.ts` covers the `test` feature's `net` simulation.
- `test/feature/Corpus.test.ts` — runs the shared feature corpus against
  THIS client: features built by the generated config, installed by the
  generated constructor, driven by a real entity operation. No mock
  pipeline. `test/utility/Corpus.test.ts` guards the corpus file itself.
- `test/pipeline.test.ts` — direct unit tests of the operation-pipeline
  utilities' error/edge branches (missing spec/response, 4xx, transport
  failure, feature ordering, auth shaping) reached via `stdutil`.
- `test/definition.test.ts` + `test/definition-runner.ts` — every HTTP
  operation checked against the API DEFINITION, not the model: route,
  declared query parameters, the credential its security scheme names, and
  the records its own response example holds. The plan comes from
  `definitionPlan` (resolved facts apidef publishes); ts and js only, like
  the live suite. It is the suite that sees a wrong unwrap, a dropped Basic
  credential and an echoed path parameter, which model-derived tests pass.
- `npm run test-coverage` (or `make coverage`) enforces a coverage floor on
  the SDK source (test files excluded); thresholds live in the generated
  `package.json`. Note: `--enable-source-maps` (used by `npm test`) maps
  coverage back to `.ts` and reads several points **lower** than true `.js`
  coverage — the gate omits it deliberately.

---

## Vendored libraries: one tag, one tool

struct, omni, plugin and sekreto are vendored into the scaffold templates
at a single shared git tag so "what is this SDK vendoring" has one answer.
The tool is `make vendor` (`ts/build/vendor.js` + `ts/vendor/routes.json`);
it reads file content with `git show <tag>:<path>` — never a working tree —
applies the declared per-file `adapt` rewrites (a missing `from` fails the
run), stamps a three-line provenance header in each language's comment
syntax, and regenerates `ts/test/vendored.json`. `make vendor-check` is the
no-write verification CI can run.

The procedure for moving to newer upstream code — cutting the checkpoint in
`voxgig/admin`, then resyncing here — is
[docs/how-to/cut-a-checkpoint-and-revendor](./docs/how-to/cut-a-checkpoint-and-revendor.md).

Rules that keep it honest:
- **Never edit a vendored file.** An intentional change is an upstream PR +
  a resync at a new tag; an emergency local fix is a marked
  `PATCH (…, pending upstream fix)` block declared in vendored.test.ts.
- **Full-set plugin barrels are never vendored** (`plugins/index.ts`,
  go `plugins.go`, py `plugins/__init__.py`): the plugin trim would leave
  them importing deleted modules. vendored.test.ts pins their absence.
- **A resync moves stamps, hashes and behaviour pins together** —
  structnull.test.ts characterizes each port's null semantics and fails
  when a resync silently moves a port between auth-null failure classes.
- **dart, haskell and lean are outside the tool's write root** (they live in
  `@voxgig/sdkgen-langpack`) and need their own route root there — recorded
  in the routes.json note, not silently absent. Removing a route now PRUNES
  its manifest section: a section left behind claiming files the tree no
  longer has failed as "vendored file is missing", which reads as a deleted
  template rather than a stale manifest.
- **The generator vendors one file for itself.** A route with `root:
  generator` writes struct's TypeScript port to `ts/src/vendor/`, which
  `helpers/option.ts` validates a feature option's default with. The struct
  package a project installs is a peer at `>=0.2`, and its verdicts differ
  from the tag's (`test/option.test.ts` pins two). The build compiles the
  file into the committed `ts/dist/`, and the target-name scan skips what
  the manifest holds there.

## Releasing

**NOTHING IS EVER PUBLISHED FROM A WORKSTATION. The release is performed by
GitHub Actions over OIDC trusted publishing, and the way you start it is a
WORKFLOW DISPATCH.**

```bash
make publish V=4.15.0
```

That is the whole release. It guards (semver, `gh` present, on `main`, clean
tree, not behind `origin/main`, `vX.Y.Z` not already taken locally OR on
origin), bumps `ts/package.json`, runs `embed-version`, commits, pushes
`main`, waits for the remote to actually show the pushed SHA, and then
dispatches `publish.yml` pinned to it. The workflow builds and tests, then
publishes to npm and writes the `v<V>` tag.

**The release runs no suite on the workstation, and takes minutes on CI.**
Its budget is about twice a pull request's CI, so that a fix for a critical
defect is never hours from the registry. `publish.yml` runs `guard`, then
three jobs at once: `suite` (`build.yml`, called whole), `rest`
(`make check-model` and the `generatedcompile.test.ts` tests no lane owns)
and `lanes` (`lanes.yml`, which runs only the lanes `main` has not passed at
the same fingerprint; see
[Toolchain lanes are remembered by fingerprint](#toolchain-lanes-are-remembered-by-fingerprint)).
`publish` needs all four. A change to one target's code reruns that target's
lanes at release; a change to shared code reruns them all, so release once
the `lanes` run on that merge has finished, or the release runs what is
missing itself and overruns its budget. Rehearse a change to the workflow
with `gh workflow run publish.yml --ref <branch> -f dry_run=true`: every
guard that does not need `main`, every test and lane, and no publish or tag.

The FULL run, every target's toolchain installed, is
`.github/workflows/nightly.yml`: once a day, and on demand with
`gh workflow run nightly.yml --ref main`, which runs macOS only with
`-f macos=true`. Its toolchains job runs as one job per part on ubuntu and
macOS, since a single job outruns the hosted runner's job time limit:
`ts/build/nightly-parts.js` lists the targets whose lanes each part runs, and
its `rest` part runs every other test and the comment and dependency gates of
`npm test`. Its windows job runs the whole suite in one job
(`npm run test-whole`), with only the toolchains the runner image carries. It is the only run on macOS and
Windows, and the first of a lane changed only in its test: read it before a
release that follows such a change. The local `make all` runs the
pull-request suite, not the lanes, and a release does not wait for it.

To drive the dispatch by hand — same mechanism, without the bump:

```bash
gh workflow run publish.yml --ref main -f expect_sha=$(git rev-parse HEAD)
```

### Never do these

| Don't | Why |
| --- | --- |
| `npm publish` / `npm run repo-publish` from a checkout | Publishes over a stored token, bypassing OIDC entirely: no provenance, and a long-lived credential where a 15-minute one would do. |
| Hand the release back as "run this locally yourself" | The release is a dispatch. If a local command is unavailable to you, prepare the commit and dispatch the workflow — do not convert a CI release into a manual one. |
| Push a `v*` tag as the normal route | `publish.yml` does accept `push: tags: v*`, but that path is the FALLBACK for a tag pushed by hand. It skips every guard `make publish` runs, and a tag can name any commit — see docs/how-to/release-and-tag.md, "What the workflow refuses to do". |

### Why a dispatch rather than a tag push

A dispatch resolves `main` and checks the caller still means the commit it
resolved (`expect_sha`). A tag push resolves whatever the pusher chose, so
the workflow has to prove containment in `origin/main` after the fact. The
dispatch is the path with the guards in front of it; the tag path exists so a
release is still possible when `gh` is not.

`--ref main` is a moving target, and `git push` returns BEFORE the ref is
visible to every GitHub read path. Dispatching immediately after a push can
resolve the commit *before* the release commit, and `expect_sha` then refuses
by naming the very SHA you just pushed. `make publish` polls `git ls-remote`
until the remote agrees. If you dispatch by hand, do the same.

### The version must be stamped before the dispatch

**The publish workflow does not run `embed-version`.** Its jobs run
`npm ci`, `npm run build`, the suite and `npm publish` — nothing else. So the version must
already be stamped into the tree *before* the dispatch, or the release ships a
CLI that reports the previous version and a scaffold manifest that disagrees
with `package.json` (which is exactly what `package update @voxgig/sdkgen`
acts on). `make publish` runs it for you; a hand-driven release must not skip
it:

```bash
cd ts
npm version minor --no-git-tag-version   # or patch; see below
npm run embed-version                    # REQUIRED — nothing else runs this
cd .. && git add -A && git commit -m "vX.Y.Z" && git push
gh workflow run publish.yml --ref main -f expect_sha=$(git rev-parse HEAD)
```

`embed-version` (`ts/build/version.js`) writes **two** places, both of which
must be committed with the bump: `const VERSION` in `ts/bin/voxgig-sdkgen`,
and `version` in `ts/project/sdkgen-package.json` (the bundled scaffold ships
as one artifact with the npm package, so the two versions must agree).

Choosing the bump: patch for fixes, **minor when the release carries a
`feat:`** — the log between the last `v*` tag and `main` is the input to that
decision, not the size of the diff.

## Prose follows STYLE-GUIDE.md

[`STYLE-GUIDE.md`](STYLE-GUIDE.md) is normative for the reader-facing pages:
the root `README.md`, every page under `docs/` except `docs/design/`, and
the documentation tree. Two gates enforce it and both run in
CI (`.github/workflows/docs.yml`) and under `make test`:

| Gate | Checks |
|---|---|
| `vale --minAlertLevel=error $(python3 tools/check_prose.py --files)` | Google's rules plus the banned list, at the levels in `.vale.ini` |
| `python3 tools/check_prose.py` | the banned list across line wraps, em-dash spacing and ration, first person, no emoji, no citations of a working document, resolving relative links, a complete page set |

`make scan-prose` runs both, and FAILS if vale is missing rather than
running half of itself (`make vale-install` fetches CI's pinned release;
`PROSE_VALE=skip` is the explicit opt-out). The banned list is
`.vale/styles/config/vocabularies/Sdkgen/reject.txt`, read by both gates.
The page set is the configuration block at the top of
`tools/check_prose.py`; a new documentation page must be reachable from it
or neither gate reads it. Nothing under `ts/` is a page: `ts/project/`
holds the scaffold templates copied into generated SDKs, and they document
those SDKs, not this repository.

Three things trip agents most often: a page must not name or link
`AGENTS.md`, `CLAUDE.md`, `ADR.md`, `NOTES.md` or anything under
`docs/design/` (state the fact instead); the em dash is spaced (` — `) and
rationed to one aside per line; and a word Vale's dictionary does not know
goes into `accept.txt` one entry at a time, never as a suffix pattern.

## Git / workflow

- Develop on the branch you were given; do not push to others.
- Commit `ts/dist/` changes alongside the `ts/src/` change that produced them.
- Do not create pull requests unless explicitly asked.

---

## Pointers

- Concepts: [architecture](./docs/explanation/architecture.md) ·
  [pipeline](./docs/explanation/operation-pipeline.md) ·
  [out-of-tree targets](./docs/explanation/out-of-tree-targets.md)
- Reference: [features](./docs/reference/features.md) ·
  [CLI](./docs/reference/cli.md) ·
  [API](./docs/reference/api.md) · [model](./docs/reference/model.md) ·
  [layout](./docs/reference/project-layout.md) ·
  [hooks](./docs/reference/hooks.md)
- Tasks: [docs/how-to/](./docs/how-to/)

### The sibling checkouts, and what each one is for

Several things here are only testable against a repository beside this one,
so a working machine usually has all of them checked out as siblings:

| repo | what it is |
| --- | --- |
| `apidef` | parses an OpenAPI definition into the model sdkgen consumes |
| `create-sdkgen` | scaffolds a new SDK project, and OWNS the test `.aontu` data in `project/standard/.sdk/test/` |
| `voxgig-solardemo-sdk` | the reference generated SDK: `ts/` is the SDK, `.sdk/` the build tooling |
| `voxgig-elementdemo-sdk` | the reference for CUSTOMIZATION: its `.sdk` defines an entirely custom `bash` target and an `elementcard` feature across five languages, with project-owned corpus cases driving all of them |
| `struct`, `omni`, `plugin`, `sekreto` | the four vendored libraries, taken at a shared tag rather than as packages |

## Documentation editions

The `docs/apidocs` kind has been replaced by `edition`. Edition models live
under `main.kit.doc.edition`, accessed through `helpers/kindCollection` by
package add/update/list, resolution, and doctor. Physical paths remain
`model/edition`, `src/cmp/edition`, and `tm/edition`. Docgen owns the schema,
rendering, output path checks, styling, Vale rules, and Pages workflow.
Sdkgen invokes docgen with the existing compiled model. Keep SDK README
components separate from these editions.

## Source code comments

Follow [COMMENT-POLICY.md](COMMENT-POLICY.md): comments are sparse and terse,
only for intricate or surprising code. Names carry intent; documents carry
requirements. Run `make comments comments-test` after editing source.

Durable implementation rationale is in [COMMENT-NOTES.md](COMMENT-NOTES.md).

## Client work

Never mention or identify a private work-tracking repository, even indirectly,
in this repository or in anything the client can see. This includes code,
comments, documentation, configuration, branch names, commits, issues, pull
requests, chat messages, and visible tool calls or output.

Only plain delivery and task identifiers may be shared from internal tracking.
For example, “Delivery `rounds`, task `restart`.” Keep repository names,
URLs, paths, skill names, project and session identifiers, and transcript
references private. Describe the product work and test results normally.

## Set up the client checkout

Create a relative symlink named `CLAUDE.MD` at the repository root pointing to
`AGENTS.md` and commit the symlink. On first setup, run `ln -s AGENTS.md CLAUDE.MD`
from the root. On repeat setup, verify `readlink CLAUDE.MD` prints `AGENTS.md`.
If `CLAUDE.md` already links to `AGENTS.md`, keep it and add nothing: the two
names are the same file on a case-insensitive file system.
If a regular file already exists there, preserve its instructions in `AGENTS.md`
before replacing it. The target belongs to this client checkout.

## Track the current session

When you start a delivery, rename the active chat to its plain delivery ID if
the chat host supports renaming. Update the title when you switch deliveries.
Keep the private session key stable. If renaming is unavailable, continue
recording the worked tasks in the same session. Record the nickname of the
account that holds the chat privately when you know it, and leave it out rather
than guess.

In the deliverable description README, link to the session that worked on it.
Use the host's existing client-accessible conversation URL for a client README.
Keep private tracking links inside the private delivery report. Record the
real chat URL privately when available and link every worked task so the
report can link the session record even when the host supplies no URL.
Keep links to earlier sessions when another session takes over.

Record a timestamped session history entry of `working` when work starts or
resumes. Once the final response has been delivered and work is waiting on the
user, record `awaiting_input`. Keep `working` through progress updates. If
the host exposes delivery only after the turn ends, use its completion hook
or record the observed event on resume. Use `unknown` if activity cannot be
confirmed. Refresh the reports after a transition.

Capture each turn once in the session's private `turns.csv`. Use the capture
helper to maintain `requests.idx`, which lists only the physical CSV line
numbers of user requests. Preserve the exact message, role and turn number.

## Describe the goal

For every private node you create or update, keep both fields short and to the
point: `desc` in at most about 40 words, and `statusDetail` in a short
paragraph of at most about 80 words.

- **`desc`** states the intended outcome. For a project or delivery, name the
  capability it will provide. For a task, name the result that would finish it.
- **`statusDetail`** states where that goal stands. Say what is possible now
  and, if it affects the plan, name the remaining gap, blocker or decision.
- **`summary`**, on a delivery, is one sentence of at most 30 words on what
  the delivery makes possible and where it stands. Reports show it in place of
  longer prose, so a run-on sentence defeats it.

Create a delivery only with the user's explicit approval. Add new work,
follow-ups, rulings and redos as tasks of the delivery whose outcome they
serve, rather than opening a numbered successor for the next round.

Apply the same rule to the overall collection, sessions and messages. A
session summarizes its goal and where the work stood at handoff. A message
annotation captures the request or decision and its disposition. Preserve
the original message verbatim.

For example, a rounds delivery could have `desc` “Let players play a series
of rounds” and `statusDetail` “Players can start another round. The score still
resets between rounds.”

Keep PR and issue details, links, branch names, commit IDs, implementation
steps and test logs out of both fields. Put supporting references and
verification evidence in private history notes. When updating an older
summary that reads like a work log, condense it to the current goal and outcome.
At handoff, keep the task state and its history in sync. Update a parent
summary when the goal it describes has moved forward or its outlook has changed.

## Before and after a product pull request

1. **Before opening the product PR**, set each task whose implementation is
   ready to submit to `awaiting_merge` in its private record. In its history,
   record what was tested, the readiness time, and the branch or commit. Refresh
   the affected delivery and project summaries and reports. Open a private
   tracking PR, merge it, and confirm the update is on the tracking default
   branch. Only then submit the product PR.
2. **During review**, keep those tasks in `awaiting_merge` while the change
   is ready and waiting. If changes are requested that require more work,
   return the affected tasks to `in_progress` and record the reason. If the
   PR closes unmerged, record whether the work has resumed or returned to
   the queue.
3. **After the product PR merges**, verify the merge on the intended target
   branch. Set each task fully delivered by that merge to `done`. Append the
   actual merge time, product PR reference and merge commit to its private
   history. Refresh the summaries and reports, then open and merge a second
   private tracking PR. Confirm the completed tasks are on the tracking
   default branch.

Keep all tracking operations and references private under the sharing rules
above. The product PR describes the product change and its tests.
