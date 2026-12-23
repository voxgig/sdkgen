# Reference: the `voxgig-sdkgen` CLI

The package installs one binary, `voxgig-sdkgen`. It performs the
**scaffolding actions** that copy language targets and features into a
project's `.sdk/` directory.

> The CLI does **not** run code generation. Generation (turning the model
> into SDK source) is driven by `@voxgig/model` through the
> [programmatic API](./api.md). In a scaffolded project you invoke it via
> `npm run generate`.

## Synopsis

```
voxgig-sdkgen [options] <action> <command> <args...>
```

Run from the directory that contains the `.sdk/` folder (typically a
generated SDK project's `.sdk/` directory). The one exception is
[`package check`](#package-check-path), which validates a package rather
than acting on a project, and so runs where there is no project model.

aontu reads only `.aontu` files. A project created before that rename,
whose `model/sdk.aon` or `model/<kind>/<kind>-index.aon` has no `.aontu`
file beside it, is refused by every action that reads its model. The
message names the old files and the fix: run the current create-sdkgen
over the project with the arguments it was created with, which migrates
it. The command is `npm create @voxgig/sdkgen@latest -- <args>`, and the
`--` keeps npm from reading those arguments as its own options. Nothing
is written first, so no new `.aontu` index appears that the old entry
file never includes.

## Options

| Option | Short | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `--help` | `-h` | flag | — | Print usage and exit. |
| `--version` | `-v` | flag | — | Print the version and exit. |
| `--debug <level>` | `-g` | string | `info` | Log level / debug verbosity (`trace`, `debug`, `info`, `warn`, `error`, `fatal`). |
| `--dryrun` | `-y` | flag | off | Plan the work and log it, but write no files. |
| `--only <items>` | — | string | everything | `package add` only: install a subset, as `<kind>:<name>` entries. |
| `--alias <map>` | — | string | — | `package add` only: install under different names, as `<name>=<alias>` entries. |
| `--force` | — | flag | off | An add or `package update`: take the incoming copies over locally-changed files instead of merging, listing what it discarded. `<kind> remove`: delete forked, edited, stale and project-owned files too. |
| `--keep` | — | flag | off | An add or `package update`: keep each locally-changed file whose merge stops, and record the incoming copy as its base. A file the copy record does not hold gets no base and stays a finding. See [The copies in `.sdk` merge](../explanation/copies-merge.md). |
| `--no-fetch` | — | flag | off | `package update` only: skip the fetch and use the source already installed, which is how to refresh the copies after updating a package with `npm`. |
| `--delete-output` | — | flag | off | `target remove` only: also delete the generated output directory beside `.sdk/`. |
| `--json` | — | flag | off | `doctor`, `package list` and `package check` only: write the report as one JSON document on standard output and the log on standard error. See [JSON output](#json-output). |
| `--orphans` | — | flag | off | `doctor prune` only: work on orphan model files instead of superseded output. Without `--select` it lists them and deletes nothing. |
| `--select <files>` | — | string | — | `doctor prune --orphans` only: delete these orphan model files, as `<path>,...` relative to `.sdk/model`. |

`--only` and `--alias` are arguments to one *command*, not generator
configuration — unlike `--debug` and `--dryrun`, which describe the
generator itself. In the code API they are the second argument to
`sdkgen.action(args, flags)` rather than options on `SdkGen({…})`.

Exit code is `0` on success and `1` on error. Errors raised as
`SdkGenError` are printed as a clean message; other errors print with
detail.

### JSON output

With `--json`, `doctor`, `package list` and `package check` write one JSON
document to standard output, and nothing else; the log and the closing
summary go to standard error. The exit code is the one the command has without the flag, so
a failing `doctor` or `package check` exits `1` after writing its report.
Any other verb refuses the flag.

The document is the report the command builds:

| Command | Document |
| --- | --- |
| `doctor` | One array per category in [`doctor`](#doctor), keyed by its name (`forked`, `edited`, `orphanModel`, and so on), plus `byItem` with the counts per item and `ok`, which is `false` when the check fails. |
| `doctor prune` | `superseded` (what it found), `pruned` (what it deleted), `dryrun` and `ok`. |
| `doctor prune --orphans` | `orphanModel` (the candidates), `selected`, `removed` (what it deleted), `remaining` (the orphans left afterwards), `dryrun` and `ok`. |
| `package list` | `packages`, the package names in order; `groups`, the items each one supplied as `{ kind, name, origname, base }`; and `versions`, each package's version on disk, or `null` where its source is not installed. |
| `package check` | `ok`, `summary`, and `packages`: one report per path checked, with its `errors` and `warnings` counts and its `findings`. |

An error before any report exists is written the same way, whether it is
an unknown option or a model that does not compile:
`{ "ok": false, "error": { "name", "code", "message" } }`, where `code`
appears only when the error carries one. The command then exits `1`.

```bash
voxgig-sdkgen doctor --json | jq '.edited, .missing'
```

## Actions

The verbs are built from the kind registry (`target`, `feature`, `edition`)
plus `package` and `doctor`, so registering a new kind adds its `add` and
`remove` commands with no dispatch code. Names may be comma-separated to
add or remove several at once.

### `target add <ref>[,<ref>...]`

Scaffold one or more language targets into `.sdk/`. This copies, for each
target:

- the target model (`.sdk/model/target/<name>.aontu`) and registers it
  in `target-index.aontu`;
- the generator components (`.sdk/src/cmp/<name>/`);
- the templates (`.sdk/tm/<name>/`).

It also ensures the `test` feature is present (every target's generated
test suite depends on it).

A component an earlier add copied that its source no longer ships is
removed, when the copy record shows the project left it as the add wrote
it. A changed one stays, and `doctor` reports it as **stale**.

```bash
voxgig-sdkgen target add ts
voxgig-sdkgen target add ts,go,py        # several at once
voxgig-sdkgen -y target add go           # dry run
```

#### Target references

A `<ref>` selects *where* the target definition comes from and *what it
is named*:

| Form | Example | Resolves the template from | Target name |
| --- | --- | --- | --- |
| Bare name | `go` | the bundled `node_modules/@voxgig/sdkgen/project/.sdk` | `go` |
| Scoped/path | `acme/widgets/go` | `node_modules/acme/widgets/.sdk`, falling back to `acme/widgets/.sdk` | `go` |
| Absolute | `/abs/widgets/go` | `/abs/widgets/.sdk` | `go` |
| Alias (`~`) | `go~go2` | as for `go` | `go2` |

The **last path element** of a ref is the target/folder name; everything
before it locates the `.sdk` source. The alias suffix (`ref~alias`)
installs the `ref` target under a different name — useful for generating
two variants of the same language (for example a second Go module with
different options).

If the source `.sdk` folder cannot be found, the CLI fails and lists the
locations it searched.

A source's definition is `model/target/<name>.aontu`. A package that has
not yet renamed its files may still ship `<name>.aon`, and `add` reads
that instead: the project copy is always `<name>.aontu`, with each `.aon`
include inside it renamed to `.aontu`. Only include directives change;
a `.aon` in a string or a comment stays as it is. Features and editions
follow the same rule. The copy compiles once everything its renamed
includes name also ships as `.aontu`, which for a package's own base
model means a release of that package.

The built-in SDK targets are: `ts`, `js`, `go`, `py`, `php`, `rb`, `lua`,
`csharp`, `java`, `kotlin`, `scala`, `swift`, `rust`, `c`, `cpp`,
`zig`, `perl`, `clojure`, `elixir`, `ocaml`. Every one
of them vendors a `@voxgig/struct` port and ships all enterprise features
with a full offline test suite.

Three further built-in targets CONSUME another target's SDK rather than
being one, and need it present in the same project: `go-cli` and `go-mcp`
(wrap `go`) and `py-data` (wraps `py`). They switch the standard
generation phases off and emit their whole package from `Main`.

`seneca-provider` (wraps `ts`) is the same shape and comes from a package:
`voxgig-sdkgen package add @voxgig/sdkgen-infrapack`. It is the one
a project normally generates into a separate repo — see
[out-of-tree targets](../explanation/out-of-tree-targets.md).

### `doctor`

Reports whether this project's `.sdk/` still matches the scaffold. Exits
non-zero when it does not, so it can gate CI.

```bash
voxgig-sdkgen doctor
```

It compares the three things `target add` copies:
`.sdk/src/cmp/<t>/`, `.sdk/tm/<t>/` and `.sdk/model/target/<t>.aontu`.

Sixteen categories:

| Category | Meaning |
| --- | --- |
| **customized** | In merge mode (the default `main.kit.copies`), a copy the copy record shows the project changed after an add wrote it. An add merges its updates in, so it is the project's own work and never a failure. |
| **forked** | A file in `.sdk/src/cmp/**`, or a target's own `.sdk/model/target/<t>.aontu`, differs from the scaffold. `target add` will silently revert it. |
| **edited** | A template master in `.sdk/tm/**` differs — compared *after* applying the same substitutions `target add` applied, so placeholder replacement is not reported as an edit. |
| **stale** | Present in the project, but `target add` would no longer write it: orphaned output, or a component or fragment an earlier add copied that its source no longer ships, such as the `fragment/SdkError.fragment.*` files of the go, lua, perl, php, py and rb targets. Nothing loads such a file. `target add` removes a stale template, and a stale component the copy record shows unchanged since an add wrote it; delete any other stale file by hand. |
| **missing** | `target add` would write it and the project does not have it. |
| **outdated** | Differs from its source, although the copy record shows the project has not touched it since an add wrote it: the generator or the package moved on and the copy was not refreshed. `package update <pkg> --no-fetch` refreshes it without `--force`. |
| **ahead** | As **outdated**, but the copy record dates it from a newer release of the package than the one installed, so the package was moved back. `package update <pkg>` fetches the latest release and moves the package up to it; a re-add from the installed release would put older copies back. |
| **unfolded** | A **customized** TypeScript copy that lacks a name its source exports, typically a file kept with `--keep` before the incoming change was folded in. A copy that imports the name does not compile. |
| **below the floor** | The copy record dates an item's copies from before 4.23.0, the oldest release whose copies the generator builds. Commit, then run `target add <t> --force`. |
| **unreadable** | A copied model file that does not compile, so the model leaves its item out without an error. Model files copied before 1.3.18 use `//` comments, which the compiler does not read. Commit, then run `target add <t> --force`. |
| **unresolved** | A declared target, feature or edition whose source is not installed, so its copies cannot be compared. Install the package it names. Until then its files are not reported as stale, and `target add` keeps an active feature's files rather than pruning them. |
| **superseded** | Generated output that a target's model names as retired (`superseded`) and that is still on disk beside `.sdk/`. A path naming `{entity}` stands for one path per entity of the model. `doctor prune` deletes it. |
| **orphan model** | A file under `.sdk/model/` that no entry point includes, so nothing reads it. Either restore the include that went missing, or review it with `doctor prune --orphans`. |
| **untested** | An active SDK target in a model with no active `test` feature, which its generated tests and test mode need. `generate` refuses the model; `target add <t>` installs the feature. |
| **additive** | A project-owned component that the scaffold never shipped and no add copied. Reported, never a failure — this is the supported way to extend a target (see `registerComponent`). |
| **unwired** | A root-level component this sdkgen provides that the project's `src/*.ts` wiring never calls. Informational: opting out is legitimate. |

**forked** to **untested** fail the check, except the copies reported as
**customized** that are not also **unfolded**. The closing line counts each
kind of drift found and names the command or step that clears it. A plain
`diff -r` against the scaffold cannot do this job: `target add` writes
template masters with substitution partly applied and inconsistently, so
most of what a naive diff reports is not an edit at all.

An ALIASED target (`target add go~go2`) is exempt from the model-file
comparison: the scaffold ships no `go2.aontu` to compare against, and
editing that file is how an alias is differentiated in the first place.
Doctor still names each slot that the origin's model file declares and the
alias's own file lacks, such as a `provides` added after the alias was
made, as **aliased behind**. Like the difference itself, it does not fail
the check: copy the slot in by hand. Until then, an alias of a bundled
target with no `provides` of its own takes its origin's.

A model file installed from a source that still ships `<name>.aon` is
compared after the same include renaming `add` applied, so the renaming
alone is never reported as drift.

Line endings are not compared either. git may rewrite them on checkout
(`core.autocrlf`), so a copy checked out with CRLF is still the copy `add`
wrote.

#### `doctor prune`

```bash
voxgig-sdkgen doctor prune                                    # superseded output
voxgig-sdkgen doctor prune --orphans                          # list orphan model files
voxgig-sdkgen doctor prune --orphans --select orphan.aontu    # delete one of them
```

Without `--orphans`, `doctor prune` deletes the **superseded** output and
nothing else. With it, the command reads the orphan model files from the
same walk `doctor` uses to find what is included, in either quote, and lists
them; a path that resolves through a symbolic link to an included file is that
file and is never listed. It deletes only those named with `--select`, as
paths relative to `.sdk/model`. Being unreachable
does not make a file disposable: a lost include leaves real configuration
unread, and the repair then is to restore the include. A file that is an
item's own definition, such as `model/feature/<name>.aontu` missing from
its index, is listed with the `<kind> remove <name>` command that removes
the item itself.

The selection is refused, and nothing deleted, when any entry is not one
of the listed orphans or resolves outside `.sdk/model`, including through a
symbolic link to a directory elsewhere. Under `--dryrun` both forms report
what they would delete and delete nothing. The report names exactly what
was removed and the orphans that remain.

#### The copy record

Every add records a fingerprint of each file it copied, and the version of
the package each item came from, in `.sdk/log/copies.jsonl`. Commit it.
`doctor` reads it to tell an **outdated** copy from a **forked** or
**edited** one: refreshing an outdated copy loses nothing, while refreshing
a forked or edited one discards a change. A project from before the record
gets one at its next add. Until then a difference is reported as forked or
edited, as it always was.

The log is append-only. Each line is one JSON object holding only what an
add or a remove changed: `items` and `files`, where `null` forgets an
entry. An add that changes nothing appends nothing, so re-adding identical
copies leaves the working tree clean. Reading the record replays the log,
which takes a few milliseconds even for twenty targets.

sdkgen 4.34.0 kept the whole record in `.sdk/sdkgen-copies.json`. That
file is still read, and the next add moves it into the log and deletes
it. A project scaffolded by an earlier create-sdkgen may list `log/` in
`.sdk/.gitignore`. Delete that line so the log is committed: a clone
without it has no record. Until it goes, `doctor` and `npm run generate`
warn about it, as does the add that starts the log.

`npm run generate` runs the same comparison over the items it is about to
read, before it writes anything, and prints one warning per refresh
command. It never fails the build, since a difference may be a deliberate
edit.

### `feature add <name>[,<name>...]`

Scaffold one or more features into `.sdk/`. This copies the feature model
(`.sdk/model/feature/<name>.aontu`), registers it in
`feature-index.aontu`, and copies the per-target feature templates
(`.sdk/tm/<target>/src/feature/<name>/`) for every active target.

```bash
voxgig-sdkgen feature add test
voxgig-sdkgen feature add log,test
```

The built-in features are `log` and `test`.

A feature reference takes the same forms as a target reference, except
that **aliasing is refused**: a feature's name is part of the generated
`options.feature.<name>` config key and of the hook wiring in every
target, so it cannot be renamed at install time.

### `edition add <ref>[,<ref>...]`

Install a documentation edition from docgen into the existing SDK setup:

```bash
voxgig-sdkgen edition add summary github-pages
voxgig-sdkgen edition add presentation
voxgig-sdkgen edition add '@voxgig/docgen/project/summary~partner-summary'
```

The built-in names resolve to `@voxgig/docgen`. Package-relative paths and
aliases use the same provenance and resync rules as SDK targets. The
installer copies `model/edition/<name>.aontu`,
`src/cmp/edition/<name>/`, and the optional `tm/edition/<name>/` tree.
It includes the edition index in the project model automatically.

Configure editions under `main.kit.doc.edition.<name>`. Shared style lives
under `main.kit.doc.style`. `npm run generate` invokes docgen against the
existing apidef/sdkgen model; no change to the project's root component is
needed. Docgen owns edition output paths, content, styling, text QA, and
GitHub Pages workflows. SDK README generation stays separate.

The summary defaults to `SUMMARY.md`, the static website to `docs/`, and
the optional Slidev presentation to `presentation/`. See the
[docgen configuration guide](https://github.com/voxgig/docgen#configure-the-model)
for edition filters, local assets, authored pages, and CI.

### `target remove`, `feature remove`, `edition remove`

The opposite of `add`: delete what `add` wrote for an item, and nothing
else.

```bash
voxgig-sdkgen target remove go
voxgig-sdkgen feature remove log,audit
voxgig-sdkgen edition remove summary
voxgig-sdkgen -y target remove go           # list what would go, write nothing
voxgig-sdkgen target remove go --delete-output
```

What goes, per kind:

| Kind | Deleted |
| --- | --- |
| `target` | `src/cmp/<name>/`, `tm/<name>/`, `model/target/<name>.aontu`, its line in `target-index.aontu` |
| `feature` | the feature's source in every target's `tm/<t>/` tree (found the way `feature add` finds it), `model/feature/<name>.aontu`, its line in `feature-index.aontu` |
| `edition` | `src/cmp/edition/<name>/`, `tm/edition/<name>/`, `model/edition/<name>.aontu`, its line in `edition-index.aontu` |

Before anything is deleted the item is compared with its source the way
`doctor` compares it. A forked component, an edited template master, a
stale file or a project-owned addition in a tree the item owns stops the
whole removal and is listed; move any project decision into `.sdk/model/`
first, or pass `--force` to delete those files too. An item whose source
can no longer be found (a package that was uninstalled) cannot be
compared, so it also needs `--force`.

An **aliased** item is the one case where the advice does not apply. The
scaffold ships no model file to compare an alias against, so `doctor`
reports a difference there as project-owned rather than drift and stays
green; `remove` still stops, because the file carries a decision nobody
else holds a copy of, and says so in its own words. There is nowhere to
move it, so `--force` is the way to delete it with the alias.

Three things `remove` deliberately leaves alone, and says so:

- **Generated output.** `<name>/` beside `.sdk/` stays unless
  `--delete-output` is passed: a retired port often wants its last
  generated state kept in history rather than deleted in the same commit.
  A target that generates out of tree (`output.path`, or a path
  `SDKGEN_EXTERNAL` gives it for the run) or at the project root
  (`output.root`) is never touched, and a `<name>/` folder left beside
  `.sdk/` is reported and kept.
- **The project's own declarations.** A `main: kit: target: <name>:` block
  in `.sdk/model/sdk.aontu` is the project's, not the toolchain's; `remove`
  reports the file that still carries it.
- **Cross-feature test suites.** After `feature remove`, `target add <t>`
  re-applies each target's feature trim, which drops the suites that named
  the removed feature.

The `test` feature cannot be removed: every target's generated suite
depends on it, and `target add` installs it unconditionally. A model that
drops it by hand fails `generate`, which names `target add <t>` as the
repair.

### `package add <pkg>[,<pkg>...]`

Install everything an [sdkgen package](../how-to/use-an-sdkgen-package.md)
provides. A package is a folder holding a `sdkgen-package.json` manifest
beside a `.sdk/` directory shaped exactly like the bundled scaffold.

```bash
npm install --save-dev @acme/sdkgen-iot
voxgig-sdkgen package add @acme/sdkgen-iot
voxgig-sdkgen package add @acme/sdkgen-iot --only target:iot-go
voxgig-sdkgen package add @acme/sdkgen-iot --alias iot-go=acme-go
```

The package reference resolves the same way an item reference does, one
level up: `node_modules/<pkg>`, then `<pkg>` relative to the project,
then an absolute path.

This is not a separate copy pipeline. It validates the manifest, then
runs the *same* per-kind `add` once per provided item — so provenance,
index handling, the feature fan-out and `--dryrun` all behave
identically to typing the adds by hand.

Three things it does that the individual commands cannot:

- **The manifest is required and validated first, in full.** Items are
  installed in a loop, so a claim that turns out to be false partway
  through would leave a half-installed project with a partial index.
- **`engines.sdkgen` is checked** against the running generator. A range
  the checker cannot parse is reported and *allowed* — refusing on an
  unparsed range would block a package that works.
- **Targets are installed before features**, because `feature add`
  copies a feature's source into every target already present, and the
  in-memory model is updated between kinds so the feature finds the
  targets this same command just installed.

A typo in `--only` is an error listing what the package does provide,
never a silent no-op.

### `package check [path]`

Validate a package you are **authoring**, before anyone installs it.
Every other verb acts on a project; this one acts on a package, so it is
the one command that runs where there is no `model/sdk.aontu` — an
author's package root, which is the default `path`.

```bash
voxgig-sdkgen package check              # the package you are standing in
voxgig-sdkgen package check ../acme-sdkgen-iot
```

It exits non-zero on any **error** finding, so it works as a publish
gate. What it checks:

| Finding | Level | What it means |
| --- | --- | --- |
| `manifest-absent` | warn | No `sdkgen-package.json`, so `package add` cannot install this — the items can still be added directly by path. Everything below is still checked. |
| `manifest-unreadable` | error | The manifest is not JSON, or not an object. |
| `manifest-item-missing` | error | The manifest claims something the package does not ship — the definition, or (for a target) its `src/cmp/<t>` or `tm/<t>` tree. |
| `manifest-item-unclaimed` | warn | Something on disk the manifest does not list, so nothing can install it. Usually a forgotten manifest edit. |
| `model-anchor-missing` | error | A definition with no `base: 'BASE'` line. The copy would record no provenance, so `package update` and `doctor` could never find its source. |
| `model-slash-comment` | error | A `//` or `/* */` line, named by line number. Aontu takes `#` comments only, and a consumer's parser is configured strictly even though a bare `Aontu()` accepts them. |
| `model-parse` | error | The definition does not compile. Says so explicitly when it compiles under a bare `Aontu()` and not the strict one. |
| `model-legacy-aon` | warn | The definition is named `<name>.aon`, or includes a `.aon` file. `add` installs it as `<name>.aontu` with those includes renamed, and every check here compiles that renamed text, which is what a project receives. Rename the files in the package. |
| `model-legacy-unresolved` | warn | A definition from the previous row whose renamed include does not resolve, usually because the file it names still ships only as `.aon`. A project that installs it cannot compile it until that file ships as `.aontu`. The schema checks that need a compiled model are skipped. |
| `model-key-missing` | error | `model/<kind>/<name>.aontu` declares some *other* name — the mistake made when a bundled target is copied as a starting point and the key inside is not renamed. |
| `model-schema` | error | It does not unify with the base schema: a non-defaulted key is missing (`ext`, `comment.line`, `module.name`, a feature's `title`). This is what a consumer compiles. |
| `target-publish-pinned` | error | The target model sets a publication value the *project* owns, so the project can no longer set it (concrete-vs-concrete is a conflict) — and the failure would name the project's file. |
| `manifest-parity-surface` | error | A target's `parity` tier disagrees with its surface: `CONSUMER` on an SDK, or another tier on a target that is not one. A target is graded `CONSUMER` exactly when its surface is not `sdk`. |
| `target-surface-unknown` | warn | The target declares a `surface` word the generator does not word itself (`sdk`, `cli`, `mcp`), and no `term` with both a `word` and a `noun` words it. Generation reads it as unknown and names the target by its title. Give a surface of the target's own a `term`; any other word is a misspelling. |
| `target-surface-since` | info | The target declares `sdk`, `cli` or `mcp`, and `engines.sdkgen` admits releases older than the one that first reads it. Those releases ignore the slot. |
| `target-term-since` | info | The target words its own surface with `term`, and `engines.sdkgen` admits releases older than 4.80.0, the first that reads it. Those releases ignore `term`. |
| `target-term-ignored` | warn | The target gives a `term` to `sdk`, `cli` or `mcp`. The generator words those itself, so generation ignores the `term`. |
| `target-facts` | error | The fact rules fail on the target's model alone, so a project that installs it cannot generate. |
| `target-entity-off` | error | An SDK target switches its entity phase off. Its main module and documents still name the entity classes that phase writes, so the SDK does not build, and `generate` refuses it. |
| `target-option-contract` | error | The target does not declare `provides: { option: 5 }`: it declares the option table of sdkgen 4 (`option: true`), another release's, or none. Generation refuses such a target, since it reads keys the generated config does not hold. Port it to the table of sdkgen 5, declare `option: 5`, and raise the manifest's `engines.sdkgen` to `>=5.0.0`. |
| `target-title-missing` | warn | A target model with no `title`. The generated documents name the target by the label of its origin, else by its name. |
| `feature-option-required` | warn | A feature option declared with a type and no default, such as `product: string`. It is required: a project that installs the feature sets it under `main: kit: feature: <f>: config: options:`, or its model does not compile. The rest of the checks read the file with a sample value in its place. Give the option a default if it is optional. |
| `feature-deps-misplaced` | warn | Dependencies under `feature.<f>.target.<t>.deps`, which nothing reads. They go directly under the feature: `deps: <target>: {…}`. |
| `feature-source-undelivered` | warn | `targetsSupported` claims a target for which no feature source can be found. |
| `feature-source-unrecognised` | warn | A file named like feature source (`<name>_feature.<ext>`, `<Name>Feature.<ext>`, a directory) that no `model/feature/<name>.aontu` declares — so the trim cannot recognise it and every project receives it whatever its model selects. |

The blind spot is deliberate: a bare `<name>.<ext>` inside a `feature`
directory (rust's `retry.rs`) is written exactly like shared machinery
(`support.rs`), so shape alone cannot tell them apart and nothing is
reported where it would have to guess.

The bundled scaffold — `ts/project`, itself an sdkgen package — passes
this battery with no findings, which is what shows the checks do not fire falsely
across 27 targets and 17 features.

### `package list`

List what is installed and which package supplied each item, read
entirely from the provenance recorded in the project's own model files —
there is no lockfile. Items installed before provenance existed are
listed under `(unrecorded)`.

```bash
voxgig-sdkgen package list
```

The version shown is the one **on disk** in the source today, not one
recorded at add time.

### `package update <pkg>[,<pkg>...]`

Fetch a newer version of a package and refresh everything it supplied.

```bash
voxgig-sdkgen package update @acme/sdkgen-iot
voxgig-sdkgen package update @acme/sdkgen-iot --force
voxgig-sdkgen package update @acme/sdkgen-iot --no-fetch
```

**The order is the safety property**, and it is why this command owns the
fetch rather than telling you to run `npm update` first:

1. **check** the project's copies against the source *as currently
   installed*;
2. **fetch** the new version;
3. **re-add** each item.

Measured at step 1, a copy that differs from its source means the project
changed it. Run the other way round — fetch, then check — every item
legitimately differs from the new source, the gate fires on all of them,
and you learn to pass `--force` every time. That makes the gate worse
than not having one, because the same signal (copy differs from source)
carries both meanings and only sequence separates them.

What it refreshes is what the **project installed**, read from recorded
provenance — which may be a subset (`--only`) or carry aliases the
package never mentions.

The [copy record](#the-copy-record) settles most of what the check finds.
A copy the project has not touched since it was written is outdated, and
the update refreshes it without asking. A copy the record shows was changed
is a local edit. In merge mode, the default, the update merges into it and
stops only on a conflict, changing nothing; see
[The copies in `.sdk` merge](../explanation/copies-merge.md). In a project
set to `main: kit: copies: 'overwrite'` the update stops and names it.
`--force` overwrites locally-changed files, listing what it discarded.

Only a copy from before the record existed is ambiguous, and for those the
refusal states both readings:

```
@acme/sdkgen-iot: 1 file(s) differ from the installed source, so updating
would overwrite them:
  model/target/iot-go.aontu

  1 of them predate .sdk/log/copies.jsonl, so nothing tells these two apart:
    - they are LOCAL EDITS, and `--force` will discard them;
    - or @acme/sdkgen-iot was already updated out of band (an `npm update`
      in another shell), in which case they are merely STALE and nothing
      is at risk.
  If you updated it and changed nothing, --force is safe. To check first,
  reinstall the version you had and re-run this command.

  Copy anything you want to keep into .sdk/model/, then re-run with --force.
```

An **aliased item's model file is never rewritten** — that file is where
an alias is differentiated, so `update` refreshes its `src/cmp` and `tm`
trees from the new origin and reports the skip, so upstream model changes
can be ported by hand rather than silently never applied.

`--no-fetch` uses the source already installed. It is not the default,
because then the command would only re-apply the source it already has,
which is `package add`. It is the command `generate` suggests after a
package was updated with `npm`.

The fetch reads the latest release's version and peer dependencies with
`npm view`, then installs that version. Where no version meets both a peer
range of the release and the project's own range for that package, npm
refuses the install (`ERESOLVE`), so each peer the project declares and
holds below the release's range joins the same install as
`<peer>@<range>`. That is how `aontu` and `jostraca` rise with
the generator's peer floors. npm saves each one with a tilde range under
`devDependencies`. A dry run installs nothing, and names the install a real
run would perform.

A failed fetch leaves the project untouched: nothing is overwritten
before step 3.

## Typical sequence (in a scaffolded project)

```bash
cd my-sdk/.sdk
voxgig-sdkgen target add ts        # or: npm run add-target ts
npm run generate                   # emit the SDK into ../ts
```

`target add` adds the `test` feature as well, and `generate` compiles the
`.sdk` components before it emits.

See the [Tutorial](../tutorial.md) for the full walkthrough and
[Add a language target](../how-to/add-a-target.md) for variations.
