# How to upgrade the generator in a project

A project pins `@voxgig/sdkgen` in `.sdk/package.json`, and `.sdk/` holds
copies of the templates and components that release installed. Upgrading
moves both: the package, then the copies. This page is the safe path, and
what to do where a project cannot take it.

## Prerequisites

- A scaffolded SDK project, run from its `.sdk/` directory.
- Everything committed, so `git diff` shows what the upgrade changed.

## The safe path

```bash
npx voxgig-sdkgen package update @voxgig/sdkgen
npx voxgig-sdkgen doctor
npm run generate
```

`package update` checks the copies before it fetches anything, then
installs the latest release with a tilde range and brings the copies up to
it. A library the project declares and holds below the release's floor,
such as `aontu`, rises in the same install. A copy the project changed
takes the update by a three-way merge; one it cannot merge stops the update
with nothing changed, as
[The copies in `.sdk` merge](../explanation/copies-merge.md) explains.
`doctor` then reports anything left over, and exits non-zero while it does.

Run each target's own tests after `generate`, as after any regeneration.

## Leftover output and model files

A release can retire a generated file, and an earlier project can leave a
model file that nothing includes, such as a `.aon` file from before the
rename. `doctor` reports the first as **superseded** and the second as an
**orphan model**. Delete superseded output with:

```bash
npx voxgig-sdkgen doctor prune
```

For orphan model files, list them first:

```bash
npx voxgig-sdkgen doctor prune --orphans
```

Check each one. A file that holds configuration the project still means
has lost its include: add the include back rather than deleting the file.
Delete the rest by name, with paths relative to `.sdk/model`:

```bash
npx voxgig-sdkgen doctor prune --orphans --select sdk.aon,target/old-index.aon
```

Where the orphan is the definition of a target, a feature, or an edition,
and the item itself should go, run `<kind> remove <name>` instead. Add
`--dryrun` to see what either command would delete.

## When `package update` stops

The error lists each file and the reason. For a file the copy record holds,
fold the incoming change into it and re-run with `--keep`, or re-run with
`--force` to take the incoming copy. For a file the record does not hold,
nothing shows whether it holds a local change or an older copy, so commit
and re-run with `--force`, then restore any local change from `git diff`.

## Copies older than the floor

Components copied from a release before 4.23.0 do not compile against the
current generator, and model files copied before 1.3.18 use `//` comments,
which the model compiler does not read. A merge cannot repair either.
`doctor` names such a target where the copy record or the model file shows
it, and `npm run generate` failing in `tsc` on files under `src/cmp/<t>/` is
the same problem. Replace the copies:

```bash
git commit -am "Before replacing the <t> copies"
npx voxgig-sdkgen target add <t> --force
```

Then compare with `git diff` and restore any local change by hand.

## Releases up to 4.41.0 do not run on a fresh install

A project whose pin resolves to 4.41.0 or earlier, such as `~4.40.1`,
installs with no lockfile a release whose command line fails on every verb
with `One is not a function`, because it resolves a newer `shape` than it
was written for. `package update` is one of those verbs, so it cannot move
the pin. Move it by hand, with the tilde range `package update` writes and
the ranges the release sets for `aontu` and `jostraca`:

```bash
npm install --save-dev --save-prefix=~ @voxgig/sdkgen@latest 'aontu@>=0.76.3 <0.77.0' 'jostraca@>=0.43.0'
```

Those are the ranges of 4.81.0, and `npm view @voxgig/sdkgen
peerDependencies` lists the current ones. Where the project's own range for
either library stops below its floor, npm refuses an install that leaves it
out, with `ERESOLVE`. Then take the safe path.

## Upgrade to 4.58.0

4.58.0 lets a client choose a server by name and set path and query
parameters once, and drops `pino` from the TS and JS SDKs. Move the packages
the generator works with, regenerate, then change what calls the SDK. The
refusal of a client made without its credential came later, in
[4.61.0](#pass-the-credential-or-build-without-one), and
[4.63.0](#upgrade-to-4630) leaves it to the project.

### Move apidef, the language pack and docgen with the generator

`.sdk/package.json` pins `@voxgig/apidef` and `@voxgig/docgen` beside the
generator, and `@voxgig/sdkgen-langpack` where the project has a `dart`,
`haskell` or `lean` target. Each declares the others, or the libraries they
share, as peers, so npm checks every move against what the project holds.
Move them in this order:

```bash
npx voxgig-sdkgen package update @voxgig/sdkgen
npx voxgig-sdkgen package update @voxgig/sdkgen-langpack   # only with a language pack target
npm install --save-dev --save-prefix=~ @voxgig/apidef@latest @voxgig/docgen@latest
npx voxgig-sdkgen doctor
npm run generate
```

4.58.0 needs `aontu` 0.76.3 and `jostraca` 0.43.0 or later, and its
`package update` installs the generator alone, so npm stops with
`ERESOLVE` where the project holds either below that floor. Add the
package the report names to the same install, at the range the report
gives. [4.61.0](#upgrade-to-4610) raises them itself. The language pack's
targets keep the copies of the pack release they came from until the pack
moves. From 8.37.0, apidef also reads servers the guide declares, which
[Choose a server by name](#choose-a-server-by-name) uses.

### Clear leftover files

An entity renamed in the guide, from `i_frame_instance` to
`iframe_instance` for example, leaves files under its old name in two
places.

`generate` keeps a file it generated under a name that differs from the new
one only in case, such as `IFrameInstanceEntity.ts` beside
`IframeInstanceEntity.ts`, and the TS build refuses the pair. Delete the
old file by hand. On a case-insensitive file system, the default on macOS
and Windows, the two names reach one file: rename it with `git mv`, so the
repository records the new spelling. [4.61.0](#upgrade-to-4610) deletes
the old file where the file system holds the two names as two files.

The flow files apidef wrote under the old name stay in `.sdk/model/flow/`,
included by nothing, with apidef releases before 8.37.1. From 8.37.1,
apidef removes the flow files a run no longer writes, so moving it with
the generator clears them. With an earlier release, `doctor` reports them
as orphan model files, and
[Leftover output and model files](#leftover-output-and-model-files) shows
how to list and delete them.

### Refresh each TS and JS lockfile

The TS and JS SDKs no longer declare `pino` or `pino-pretty` as peer
dependencies. The `log` feature writes through the `logger` option, else
through a built-in logger that writes one JSON line per record to standard
output, so an application that read pino-pretty's lines reads JSON instead.
One that wants pino passes it, as `logger: pino()`.

Generation rewrites each SDK's `package.json`, but its lockfile still lists
both packages. `npm ci` installs neither, and `npm install` writes the
lockfile without them. Run it in each generated `ts/` and `js/` directory
that keeps a lockfile, then commit the lockfile with the regenerated
source:

```bash
(cd ../ts && npm install)
(cd ../js && npm install)
```

### Choose a server by name

The `server` option also takes the name of a server the API declares, and
the client then sends to that server's URL, with its own variables at
their defaults. The map of server variables earlier releases took still
works. A name the API does not declare is refused with `server_unknown`,
listing the names, in test mode too, and a `base` option given beside a
name wins. Each target's `REFERENCE.md` lists the names where the API
declares more than one server.

A server's name is the one the project gives it, else one made from its
description, as the
[model reference](../reference/model.md#mainkitinfo-from-apidef) describes.
With apidef 8.37.0 or later, a server the definition leaves out can be
declared by name in the guide, `.sdk/model/guide/guide.aontu`:

```jsonic
guide: server: cert: { url: 'https://api-cert.example.com' }
```

### Set path and query parameters once

The `params` client option holds defaults for the path and query parameters
an operation declares, keyed by the model's name for a parameter or the
API's: `params: { account_id: '...' }`. A value the call gives, or one the
entity holds, wins, and a default never enters a request body. An
application that passes the same parameter on every call can set it once.
[The client options](../reference/model.md#mainkitoptspec) give the full
rule, and `ts/test/paramdefault.test.ts` pins it.

## Upgrade to 4.61.0

4.61.0 builds the C++ SDK into a static library, clears more of what a
rename or an old add leaves behind, raises the generator's peers in the
same install, keeps the request body out of the explain record, fills a
`direct()` placeholder from the `params` option, refuses a feature the SDK
does not generate, refuses a client made without the credential its API
needs, and keeps a field the language reserves in the typed models. It also narrows the `param` utility to a parameter record in every
target, and gives every target's pipeline utilities a typed signature in the
language's own form. [The safe path](#the-safe-path) is the whole upgrade.
What follows is what a project then changes.

### Link the C++ library

The C++ SDK was header-only. It now builds into `libsdk.a`, one object per
pipeline utility, with `make lib` in the SDK's directory, and a program
that includes `core/sdk.hpp` links that library and the libraries
`make -s ldlibs` prints. Add the build step and the link line where the
program is built; the SDK's README gives both, as:

```bash
make -C third_party/<sdk>/cpp lib
g++ -std=c++17 -pthread -iquote third_party/<sdk>/cpp your_app.cpp \
  third_party/<sdk>/cpp/libsdk.a $(make -s -C third_party/<sdk>/cpp ldlibs) -o your_app
```

The C SDK already linked `libsdk.a`. Its Makefile gains the same `lib`
target, which builds the library without running the tests, and its README's
compile line puts the SDK root on the quote path, so a program written from
the README's examples compiles as shown.
The SDK's own `make test` builds the library before its test binaries, so
it takes longer than the header-only build did; allow for that in a CI
budget.


### Let the upgrade clear leftover files

`generate` now deletes a file it generated under a name that differs from
a new one only in case, such as `IFrameInstanceEntity.ts` beside
`IframeInstanceEntity.ts`, where the file system holds the two names as two
files. Where it holds them as one, the two names reach one file: `generate` keeps it and
warns, naming the spelling to give it, and `git mv` records that spelling.
`ts/test/generated.test.ts` pins both cases.

A project that added a Go, Lua, Perl, PHP, Python, or Ruby target before
4.34.1 can also hold its `SdkError` fragment,
`src/cmp/<t>/fragment/SdkError.fragment.<ext>`, which no release since has
read. `doctor` now reports it as stale, where earlier releases called it
project-owned. `target add` removes one that the copy record shows
unchanged since an add wrote it; delete any other by hand.

### Read doctor's closing line

`doctor` closes with a count of each kind of drift it found, orphan model
files included, and names the step that clears each kind: `target add` for
forked, edited and missing copies, `doctor prune` for superseded output,
`doctor prune --orphans` with `--select` for orphan model files, and
deleting by hand for a stale file no add removes. Earlier releases counted
forked, edited, stale and missing files alone, so a project whose only
drift was orphan model files read as clean in that line, and was told to
run `target add`.

### Move the peers with the generator

`package update` reads the release's peer ranges before it installs, and
installs each peer the project declares and holds below its range in the
same `npm install`, so the `ERESOLVE` stop under
[Upgrade to 4.58.0](#upgrade-to-4580) does not recur. The held version is
the installed copy, else the lockfile's, else an exact declared version. A
dry run installs nothing and names the install a real run would perform.

### Read the request body from the explain record's spec

The explain record's fetch definition, `explain.fetchdef`, carried the
request body as the transport was handed it, serialised, where `clean`
could not mask a field by its name, so a password in a sent body reached
the cleaned record. The cleaned copy now keeps `url`, `method` and
`headers`, and `bodySize` in place of the body. The body stays readable in
`explain.spec.body`, masked field by field, and with `clean` off the
record is the live one, as before. An application that read the body from
the fetch definition reads it from the spec.

### Let `direct()` take a placeholder from `params`

A `direct()` call names its path placeholders as the API writes them,
`{accountId}`, while the `params` client option is keyed by the model's
names, `account_id`, so a client configured with `params: { account_id }`
had every `direct()` call of such a path refused for a missing value. The
client now fills a placeholder the call leaves out from the option under
the first model name, in sorted order, that stands for it and that the
option holds, else under the placeholder's own name. The call's own
`params` still win. The
[model reference](../reference/model.md#mainkitoptspec) says how
`direct()` resolves a placeholder.

### Read an inert corpus section as a skip

A generated feature corpus runner that skipped every case of a section,
because each composes a feature the SDK does not generate, failed the
section. It now prints `feature.<name>: inert (every case needs a feature
this SDK does not generate: <features>)` and skips it, so an SDK generated
with `timeout` and without `netsim` passes its own suite. Until 5.1.0,
running no case for any other reason still failed.
A section for a feature the SDK does not generate at all prints
`feature.<name>: inert (this SDK does not generate the feature)` instead,
and skips the same way.


### Name only a feature the SDK generates

An `options.feature` entry naming a feature the SDK does not generate was
accepted and did nothing, so `feature: { retry: { active: true } }` on an
SDK generated without `retry` ran with no retries and no warning. The
constructor now refuses it with `feature_unknown`, naming the feature and
the features the SDK does generate; a feature an `extend` instance carries
counts as generated. An application that names a feature its SDK was
generated without either adds the feature to the project's model and
regenerates, or removes the entry.
The language pack's dart, haskell and lean SDKs, at 0.3.0, do not refuse
such an entry yet.


### Read every operation's counters from the metrics sink

The metrics sink record passed through `clean` as one value, and `clean`
masks a field by its name, so an operation whose name holds a sensitive
word, `api_key_scope.list`, reached the sink with its counters masked. An
operation name is a name, not a field: each bucket is now cleaned on its
own, and the record carries every operation's counters in full.

### Keep a field the language reserves

A field named by a keyword of the target language, `type` in Scala or
`class` in Java, Kotlin or C++, was dropped from the Scala, Java, and Kotlin
typed models, and in C++ was emitted as the keyword, which does not
compile. The typed models now keep it: backquoted in Scala and Kotlin, and
with a trailing underscore in Java and C++, which have no escaped form. An
application reads such a field from the typed model under that spelling;
the wire name is unchanged.

### Pass `param` a parameter record

The `param` utility took either a parameter record from a point's
`args.params` or a bare parameter name. It now takes the record alone,
`param(ctx, paramdef)`, and the string form is gone. A feature, hook, or
custom utility that looks a value up by name calls the lookup by name
instead, which reads the call's match, then its data, then the client's
`params` option, as `param` does. In TS:

```ts
import { paramValue } from '../../utility/ParamUtility'

const id = paramValue(ctx, ctx.point, 'id')
```

The same call in each other target:

| Target | The lookup by name |
| --- | --- |
| JS | `paramValue(ctx, ctx.point, 'id')` |
| Go | `utility.ParamValue(ctx, ctx.Point, "id")` |
| Python | `param_value(ctx, ctx.point, "id")` |
| PHP | `ProjectNameParam::value($ctx, $ctx->point, 'id')` |
| Ruby | `ProjectNameUtilities.param_value(ctx, ctx.point, "id")` |
| Lua | `helpers.param_value(ctx, ctx.point, "id")`, with `helpers = require("core.helpers")` |
| C# | `SdkUtility.ParamValue(ctx, ctx.Point, "id")` |
| Java | `Param.paramValue(ctx, ctx.point, "id")` |
| Kotlin | `paramValue(ctx, ctx.point, "id")` |
| Scala | `Param.paramValue(ctx, ctx.point, "id")` |
| Swift | `paramValue(ctx, ctx.point, "id")` |
| Rust | `param_value(ctx, &ctx.point.borrow().clone(), "id")` |
| C | `param_value(ctx, ctx->point, "id")` |
| C++ | `util::paramValue(ctx, ctx->point, "id")` |
| Zig | `utilmod.param_value(ctx, ctx.point, "id")` |
| Perl | `ProjectNameUtilities::param_value($ctx, $ctx->{point}, 'id')` |
| Clojure | `(core/param-value ctx (core/oget ctx :point) "id")` |
| Elixir | `Utility.param_value(ctx, S.getprop(ctx, "point"), "id")` |
| OCaml | `param_value ctx ctx.c_point "id"` |

A project that supplies its own `param` through `options.utility` now
receives the record, never a name. `param` still records a parameter the
point aliases in `spec.alias`. `ts/test/paramcall.test.ts` fails on a
template that calls `param` with a name, in any target.

### Read the utility types

Every target names the parameter record. It is `ParamDef` in TS, JS, Go,
Java, Kotlin, Scala, C#, Swift, Rust, C, C++, and Zig, and `param_def` in
OCaml and Elixir. Python declares it as a `ParamDef` typed dictionary, PHP
as a `ParamDef` array shape, and Lua as a `ParamDef` table class. Ruby and
Perl document the hash, and Clojure the map. Its fields are `name`, `orig`,
`type`, `kind`, `reqd`, and `example`. In Zig and Swift the record is a new
public type of the SDK.

The TS utilities declare their parameters and results with the SDK's own
types, `Context`, `Point`, `Spec`, `Result`, and `Response`, in place of
`any`. Code that calls a utility directly and relied on its `any` result
now reads the declared type, and may need a narrowing check, such as for
the `Error` that `makeFetchDef` can return. The JS utilities carry the same
types as JSDoc, and `tsc --allowJs --checkJs` reads them without errors.
The Python utilities carry type hints that `mypy --strict` accepts; the
Elixir utilities carry `@spec` declarations the compiler checks. The Ruby,
PHP, Perl, Lua, and Clojure utilities document their types in YARD tags,
PHP comment blocks, signature comments, annotations, and documentation
strings, which no checker reads. In the compiled targets the `param` slot's type is the
record, so a custom `param` that took a string no longer compiles.

### Pass the credential, or build without one

In 4.61.0 and 4.62.0, a client of an API whose scheme takes a credential at
construction (HTTP Basic, a bearer token or an API key) is refused when it
is made without that credential, with the error code `auth_required`, where
earlier releases made the client. [4.63.0](#upgrade-to-4630) refuses it only
where the project asks, so a project going straight to 4.63.0 or later skips
this step. The message names each missing option: `apikey`, and `secret` as
well under HTTP Basic. Three clients still construct without it:

- One built with `auth: null`, for an application that calls only
  endpoints needing no credential. The message spells this in the SDK's
  own language, and the Lua SDK takes `auth = false`.
- One in test mode.
- One with the `secrets` feature active, which supplies the credential
  later.

Look for each place the application makes a client, and each component or
template the project keeps in `.sdk` that makes one, and pass the
credential or say there is none. `ts/test/construction.test.ts` pins the
refusal and the three exemptions.
A README's quick start constructs the client in its first step, so run it
with the variables set. In C++ the refusal is an exception the steps do not
catch, and the program ends on it.

## Upgrade to 4.62.0

4.62.0 puts files in the entity model: a stream or a path as the source of a
file, beside bytes, progress and resumption for a transfer, and the `binary`
feature that carries them, as
[How to move files with a generated SDK](move-files.md) describes. A project
that does not add the feature is refused a stream or a path source, with
`binary_feature_inactive`. Four things that 4.61.0 generated for it change
all the same, and each is below. The call the reference documents,
`client.binary.bytes(...)`, is not among them.

### Name the client's `binary` builder by its new type

The builder of file sources is made for each client, so that a stream or a
path source reaches the `binary` feature of the client that asked for it.
Its type changed with that in these targets:

| Target | 4.61.0 | 4.62.0 |
| --- | --- | --- |
| `ts` | `binary = binary`, one builder for every client | `binary: BinarySources = makeBinary(this)` |
| `js` | `binary = binary` | `binary = makeBinary(this)` |
| `java` | `public final Binary binary` | `public final BinarySources binary`, and the `Binary` class is gone |
| `kotlin` | `val binary: Binary` | `val binary: BinarySources`, and the `Binary` class is gone |
| `php` | `binary(): <Name>Binary` | `binary(): <Name>BinaryMaker` |
| `rb` | `binary` returns the `<Name>Binary` module | `binary` returns a `<Name>BinaryMaker` |
| `py` | `binary` is an attribute of the class, from `<package>.core.binary` | `binary` is an attribute of each client, from `<package>.core.binary_source` |

Change code that names the builder's type, that reads `binary` from the
Python class, or that imports `<package>.core.binary`. The `bytes` method
takes what it took in each of them. The Scala client gains a builder,
`lazy val binary: BinarySources`. Every other target keeps the builder and
the functions it had.

### Send a file with the operation, not through `data()`

An entity's `data()` refuses a record that holds a binary source anywhere in
it, with `binary_source_refused`, and keeps the record it had. 4.61.0
refused such a source later, when the request was made. Go's `Data()` panics
with the error. The refusal is in `ts`, `js`, `go`, `py`, `rb`, `php`,
`perl`, `lua`, `java`, `kotlin`, `scala`, `csharp`, `swift`, `clojure` and
`elixir`. Pass the source in the data of the operation that declares the
field, or through the entity's `binary` slot, as the message says.

### Let the upgrade remove four templates

4.62.0 no longer provides `tm/go/core/binary.go`, `tm/java/core/Binary.java`,
`tm/kotlin/core/Binary.kt` or `tm/py/pkg/core/binary.py`. `package update`
removes the project's copies, and the next `generate` removes the files they
wrote. Where `doctor` still reports one as superseded,
[Leftover output and model files](#leftover-output-and-model-files) clears
it. A project that changed one of those copies moves its change to the file
that replaces it, in the same folder: `binary_source.go`,
`BinarySources.java`, `BinarySources.kt` or `binary_source.py`.

### Rebuild the Rust SDK's lockfile

The Rust SDK's `Cargo.toml` takes `ureq` without its default features,
`ureq = { version = "2", default-features = false, features = ["tls"] }`,
and adds `ring = "0.17"`. Without the `gzip` feature of `ureq`, a request no
longer carries `Accept-Encoding: gzip`. An application that pins the SDK's
dependencies rebuilds its `Cargo.lock`.

## Upgrade to 4.63.0

4.63.0 creates a client with or without its credential. 4.61.0 and 4.62.0
refused a client made without the credential its API's scheme takes, with
`auth_required`; 4.63.0 refuses one only where the project asks. A client
made without a credential sends none: no header, query parameter, or cookie
carries an empty one. Most projects need do nothing beyond
[the safe path](#the-safe-path).

### Keep the refusal where the API needs the credential

A project whose API needs the credential on every operation can keep the
refusal, so a client made without it fails at construction rather than at
its first call. Add one line to the project's own model,
`.sdk/model/project.aontu`, and regenerate:

```aontu
# .sdk/model/project.aontu
main: kit: config: auth: required: true
```

The refusal then reads as it did in 4.62.0: the error code
`auth_required`, a message naming each missing option, and the same three
exemptions, as [Pass the credential, or build without
one](#pass-the-credential-or-build-without-one) lists them. The
[model reference](../reference/model.md#mainkitconfig-from-apidef)
describes the key.

### Keep `auth: null` where it is

`auth: null`, and `auth = false` in Lua, still sends no credential, even
where one is set. An application that passes it for a client calling only
endpoints needing none keeps working, and needs no change.

## Upgrade to 4.63.1

4.63.1 corrects the Python SDK's own feature suite. In an SDK that 4.62.0
or 4.63.0 generated for a project without the `netsim` feature, ten tests in
`test/test_feature.py` fail with `ModuleNotFoundError`, because the suite
imported that feature without asking whether the SDK has it. The client is
not affected. [The safe path](#the-safe-path) is the whole upgrade.

## Upgrade to 4.64.0

4.64.0 changes what the generated documents show of the credential, what
the `py-data` package does without one, and what the README example tests
check. A README's quick start shows
the API key only where the calls it demonstrates need one, as the API's
definition says of each operation; that changes documents, and nothing an
SDK client does. The `py-data` quickstart notebook writes its placeholder
key on the same terms, so a notebook run as written no longer sends
`your-api-key` where its call needs no key. And `data()` builds its client
when it finds no credential, as the Python SDK it wraps does, leaving to the
SDK whether to refuse: up to 4.63.1 it raised `ValueError` wherever the API
declares a scheme, so a notebook or script that relied on that error to stop
before its first call now gets a client, which sends no credential, and the
API answers or refuses each call itself. Where the project requires the
credential, `data()` raises only where the SDK refuses, and no longer with
`auth=None`, in test mode, or with an active `secrets` feature.
In a project that requires its credential, the how-to guides pass it to
each client they build outside test mode, as the quick starts do.
The README example tests of seven targets build each client a block
constructs as written, outside test mode, so an example that the project's
own credential refusal stops now fails its README test. apidef 8.39.0
is the first release to record what an operation needs, so move it with the
generator, as [Move apidef, the language pack and docgen with the
generator](#move-apidef-the-language-pack-and-docgen-with-the-generator)
describes. Under an older apidef the quick starts and the notebook read as
they did, and `data()`, the how-to guides and the README tests change all the same.

### Read what a regeneration changes in a README

Each quick start reads what the definition says of the calls it makes:

| The calls | The quick start |
| --- | --- |
| At least one needs the credential | Sets the key, as before. |
| None needs it, and the definition says nothing of at least one | Sets the key, as before, and adds a sentence saying the definition does not say which calls need it. |
| None needs it, and at least one takes it as optional | Makes the client without the key, and adds a sentence naming the option the API also accepts. |
| None takes it | Makes the client without the key, and says nothing of it. |

The root README judges the calls of its own quick starts, a target's README
those of its tutorial, and the README of `go-cli` or `go-mcp` every
operation, since a consumer sets its credential once. The `py-data`
notebook and README judge the call that loads their first table, as
[A notebook sets a placeholder key only where its call needs
one](#a-notebook-sets-a-placeholder-key-only-where-its-call-needs-one)
describes. A project that sets
`main: kit: config: auth: required: true` keeps the key in every quick
start, with no sentence. So does an API that authenticates by a cookie or
by an `oauth2` scheme. The
[model reference](../reference/model.md#what-a-quick-start-shows-of-the-credential)
has the whole rule.

### Know which generated files change

A regeneration with 4.64.0 changes these files, and no other:

| Target | File | What changes |
| --- | --- | --- |
| Each SDK target | its config file, in the table below | Each operation point gains a `credential` entry, what apidef records of the operation: `required`, `optional`, `none` or `unspecified`, and `unspecified` under an apidef older than 8.39.0. No runtime reads it. |
| Each SDK target | `README.md` | The tutorial's client and the sentence introducing it, where the definition says its calls need no key or does not say. |
| The project | the root `README.md` | The quick starts' clients, and the sentence under the first, on the same terms. |
| `go-cli`, `go-mcp` | `README.md` | The `export` line in Examples and in the tutorial, and the sentence after Examples, on the same terms over every operation. |
| `py-data` | `<name>_data/__init__.py` | `data()` leaves a credential it did not find out of the client's options and lets the SDK decide whether to refuse the client; where the SDK refuses, `data()` raises `ValueError` with the message that says where to set the key. Its documentation comment says which applies. |
| `py-data` | `README.md` | The Credentials section says whether `data()` needs the key: where the project requires it, that `data()` raises without it unless the SDK exempts the client; elsewhere, that it builds a client that sends none. It shows the assignment of a placeholder key only where the first table's call needs the key, or, with no table, where any operation does, and names the variable where that call takes the key as optional. |
| `py-data` | The package's guide for coding agents | The same, in one sentence. |
| `py-data` | `notebooks/quickstart.ipynb` | The same, in the credentials step, whose code cell writing a placeholder key is left out where the first table's call needs no key, or, with no table, where no operation does. |
| `py-data` | `test/test_keyless.py` | New. It builds `data()` with no credential outside test mode, and checks that one request carries none, or that the SDK refuses and `data()` says where to set the key where the project requires the credential. It also builds `data()` with `auth=None`, in test mode, and with an active `secrets` feature, each of which the SDK exempts. |
| `c`, `clojure`, `csharp`, `elixir`, `go`, `java`, `kotlin`, `lua`, `ocaml`, `perl`, `php`, `py`, `rb`, `rust`, `scala`, `swift`, `zig` | `README.md` | In a project that requires its credential, the clients of the how-to guides, as [Read the how-to guides of a project that requires its credential](#read-the-how-to-guides-of-a-project-that-requires-its-credential) lists. |
| `go`, `lua`, `perl`, `php`, `py`, `rb`, `ts` | the README test | It builds each client a block constructs as written too, as [Build each README client as a reader would](#build-each-readme-client-as-a-reader-would) describes. |

Under an apidef older than 8.39.0 no quick start changes, so only the config
files, the `py-data` package's files, the how-to guides of a project that
requires its credential and the README tests change. The config file of each
SDK target:

| Target | Config file |
| --- | --- |
| `c` | `core/config.c` |
| `clojure` | `src/sdk/config.clj` |
| `cpp` | `core/config.hpp` |
| `csharp` | `core/Config.cs` |
| `elixir` | `lib/config.ex` |
| `go` | `core/config.go` |
| `java` | `core/Config.java` |
| `js` | `src/Config.js` |
| `kotlin` | `core/Config.kt` |
| `lua` | `config.lua` |
| `ocaml` | `sdk_config.ml` |
| `perl` | `config.pm` |
| `php` | `config.php` |
| `py` | `<name>_sdk/config.py` |
| `rb` | `config.rb` |
| `rust` | `core/config.rs` |
| `scala` | `core/Config.scala` |
| `swift` | `Sources/<Name>Sdk/core/Config.swift` |
| `ts` | `src/Config.ts` |
| `zig` | `core/config.zig` |

In a project that carries a language pack target, that target's config
file gains the same entry on each point: `lib/Config.dart` for `dart`,
`src/SdkConfig.hs` for `haskell` and `src/SdkConfig.lean` for `lean`.

### A notebook sets a placeholder key only where its call needs one

The `py-data` quickstart notebook writes a placeholder key, `your-api-key`,
into the environment where it finds none, and the package's README shows
the same assignment. From 4.64.0 both do so only where the call that loads
the notebook's first table needs the key, by the rule every other quick
start follows: where the definition says the call needs it, where nothing
records whether it does, and where the project requires the credential.
Where the package has no table, the notebook makes no call, and its
credentials step sets the key for whatever the reader calls next, so it is
judged on every operation: the placeholder stays where any operation needs
the key or nothing records whether it does, or where the API has no
operation. Elsewhere a notebook run as written no longer sends
`your-api-key`, a key the API never issued and may refuse even on a call
that needs none. Where the first table's call takes the key as optional,
the step names the variable that sets it. A notebook that relied on the
placeholder to reach `data()` needs no change: `data()` builds its client
without a key.

### Settle an API whose definition does not say

The sentence "The API takes a credential, but its definition does not record
which calls need it" follows a quick start where a scheme is declared and
nothing records whether its calls need it. The scheme may be one the
definition declares, or one the project's guide declares under `security`
over a definition that declares no security, in which case every operation
reads that way. Where you know better, say so in the project's own model.
Where the API needs the key on every operation, the opt-in below keeps the
key in every quick start and also makes a client created without the key
fail with `auth_required`, as [Keep the refusal where the API needs the
credential](#keep-the-refusal-where-the-api-needs-the-credential) describes:

```aontu
# .sdk/model/project.aontu
main: kit: config: auth: required: true
```

No setting shows the key without that refusal. For that, and where the
definition is wrong or silent about an operation, correct the operation's
`security` in the guide, keyed as the generated `base-guide.aontu` keys the
operation. An empty list says the operation needs no credential:

```aontu
# .sdk/model/guide/guide.aontu
guide: entity: age: path: '/': op: load: contract: security: []
```

A requirement naming a scheme, `[{ <scheme>: [] }]`, says it needs one. The
guide has no default requirement for every operation: apidef 8.39.0 reads
one only from each operation's own `contract: security`. So a project whose
definition declares no security writes one entry per operation, 25 entries
for an API with 25 operations, or sets the preceding `required` line and
accepts its refusal. Regenerate after either change.

### Keep the error where the API needs the credential

The opt-in that keeps the SDK's refusal keeps this one too. Where the
project's own model sets `main: kit: config: auth: required: true`,
`data()` raises the same `ValueError` as before when it finds no key, and
the message still says where to set it.
[Keep the refusal where the API needs the
credential](#keep-the-refusal-where-the-api-needs-the-credential) describes
the line.

### `data()` refuses only where the SDK does

Up to 4.63.1, and in a project that requires the credential, `data()`
decided the refusal itself, before it built the SDK, and so raised where
the SDK builds its client: with `auth=None`, in test mode, and with an
active `secrets` feature that holds the credential. From 4.64.0 the SDK
decides: `data()` passes what it found, and turns the SDK's refusal into
the same `ValueError`, whose message says where to set the key. In those
three cases `data()` no longer raises, and returns the client the SDK
builds. A caller that passes `auth=None` reaches the operations that need
no credential, as it does with the SDK alone.

### Read the how-to guides of a project that requires its credential

In a project that sets `main: kit: config: auth: required: true`, a how-to
guide that builds a client outside test mode now passes each option the
credential fact (`main.kit.fact.auth.credential`) names, read from the
environment as the target's quick start reads it. Until 4.64.0 those
clients had no credential, and a reader running one got `auth_required`.
These files change, and only in a project that requires its credential:

| Target | File | What changes |
| --- | --- | --- |
| `c` | `README.md` | The clients of "Use a custom fetch function" and "Point at a different server", and the count each options map is built with. |
| `rust`, `zig` | `README.md` | The client of "Point at a different server". |
| `clojure`, `csharp`, `elixir`, `go`, `java`, `kotlin`, `lua`, `ocaml`, `perl`, `php`, `rb`, `scala`, `swift` | `README.md` | The client of "Use a custom fetch function". |
| `py` | `README.md` | The client of "Use a custom fetch function", and the `import os` before it. |

In a project that does not require its credential these files are the
same, byte for byte. The how-to guides of `ts` and `js` already pass the
key, and that of `cpp` builds only a test client.

### Build each README client as a reader would

The README example tests of the TypeScript, Python, Ruby, PHP, Lua, Perl
and Go SDKs now build each client a block constructs twice. The first
build uses the options the block wrote, outside test mode. The second is
the seeded test client, which runs the block's calls with no network, as
before. Until 4.64.0 the test built only the seeded client, which the
credential refusal exempts, so a quick start that a reader could not run
passed. Each target's README test is regenerated:

| Target | README test |
| --- | --- |
| `go` | `test/readme_examples_test.go` |
| `lua` | `test/readme_examples_test.lua` |
| `perl` | `t/readme_examples.t` |
| `php` | `test/ReadmeExamplesTest.php` |
| `py` | `test/test_readme_examples.py` |
| `rb` | `test/readme_examples_test.rb` |
| `ts` | `test/readme_examples.test.ts` |

A project that requires its credential and keeps an example building its
client without it now has a failing README test. So does a project whose
example passes an option the SDK refuses for any other reason, an unknown
server name for instance. The failure quotes the block and the error, and
says how to fix it:

```text
snippet 3 builds a client the SDK refuses outside test mode, as a reader running it would see:
    auth_required: Acme: the API requires a credential: set the apikey option, or, for a client that calls only endpoints needing no credential, pass auth: null
  Pass the credential it names, or auth: null for a client that calls only operations needing none.
```

Two rules keep the check to what a block shows on its own:

- A construction whose whole argument list is one name the block never
  assigns is a signature, such as `client = AcmeSDK(options)` under a
  Reference heading. The test does not build it as written, and runs it
  seeded, as before. The rule also covers a README that sets `options` in
  one block and builds the client in the next.
- Only a refusal by the client itself fails the test: the SDK's own error,
  with its code, such as `auth_required`. Any other error raised while the
  arguments are evaluated or passed, a name another block defines or a
  missing file for instance, means the test cannot evaluate that
  construction. It counts the construction and passes.

Each test prints one line with three counts, in the same words in every
language:

```text
readme: built 7 as written, 2 signatures, 0 not evaluable
```

A construction the line counts as `not evaluable` is an example that a
reader cannot run as it stands, so read the line after a change to a
README. `make test` shows it for every target but Python, where `pytest`
keeps what a passing test prints. There, run
`python -m pytest test/test_readme_examples.py -s`.

Change the block, not the test. Pass the credential, from an environment
variable if you like: a variable the block reads and the test machine
lacks holds a placeholder for that build, as does a credential option the
block passes empty. Or pass `auth: null`, and `auth = false` in Lua, for a
client that calls only operations needing none. A block that means to
show test mode writes `<Name>SDK.test(...)`, which the test leaves alone.
In Go the check covers the complete programs and the file examples, the
blocks the test runs, and not the fragments it only compiles.

## Upgrade to 4.65.0

4.65.0 changes the message of the `request_status` error that a `401` or
`403` fails with, where the auth step put no credential on the request: the
message can end by naming the options the scheme takes that are not set on
the client, or by saying that auth is switched off. The request, the
error's code and its status stay as they were. A client whose `secrets`
feature is active keeps the message it had. It also brings `swift` to the
`resumable` tier of the file transfer feature.

### Read the message of a 401 or 403 sent without a credential

When the auth step put no credential on an operation's request and the
server answers `401` or `403`, the message of the `request_status` error it
fails with gains an ending. It names the options the scheme takes that are
not set on the client as a non-empty string:

```text
request: 401: Unauthorized: the apikey option is not set
```

For HTTP Basic with neither option set, the ending reads
`the apikey and secret options are not set`, and with only `secret` set,
`the apikey option is not set`. Where every option the scheme takes is set,
there is no ending. A client with auth switched off, `auth: null` or
`auth = false` in Lua, gets `auth is switched off for this client` instead.

The ending states a fact about the client's options. It does not say what
reached the server: a credential the caller puts on the request another
way, as another header, a cookie or through a transport of its own, does
not change it, and neither does a credential a hook adds after the auth
step.

The auth step decides the ending: at its exit it marks the call's own
context with whether it put a credential on the request. The message text
differs only for that error: a `401` or `403` to an operation of an SDK
whose scheme takes the credential from the client's options, when the auth
step put none on the request. These keep the message they had:

- a request the auth step put a credential on, from the `apikey` option or
  a header the call passed;
- a request that goes out with a header the caller set in the client's
  `headers` option under the scheme's own header name;
- every request of a client whose `secrets` feature is active, whatever
  its provider chain resolves and whether or not it refreshes a token;
- any other status;
- a scheme that signs with the `hmac` feature, a cookie the API sets, an
  `oauth2` scheme, and an API that declares no scheme;
- `direct()`, which returns a `401` as a status and no error, and a binary
  handle's transfer.

A scheme that signs gets no ending: the `hmac` feature writes the signature
on each attempt, after the auth step, so that step places nothing and
decides nothing. Until 5.1.0 the README left its paragraph on the message
out where the API's primary scheme signs. Where a scheme the caller may
choose signs, it says that a request under it gets neither ending.

The `secrets` feature places its credential after the auth step, at the
transport in most targets, so where the feature is active the auth step
leaves no mark. A mark written where the feature places the credential
could be wrong: in the nine targets whose `timeout` feature runs each
attempt on another thread, an attempt it abandons can keep running with the
caller's context.

The mark records what the auth step did, and nothing that happens to the
request after that step:

- a credential that a hook of the project's own adds after the auth step:
  a `401` still names the options that are not set;
- a credential that a transport the caller supplies adds, which reads the
  same way;
- the request the `paging` feature sends to follow a `next` link, under a
  scheme that places the credential in the query: it carries the mark of
  the call's first request, whatever query the link brings;
- a redirect the transport follows to another origin, which may not carry
  the credential header: a `401` from there reads as before.

A credential the caller sets in the client's `headers` option under another
header name, or as a cookie, still gets the ending. Under the scheme's own
header name, the message is bare where that header goes out, since the auth
step leaves no mark where the request already carries it. One spelling does
not go out. The step writes the header's name in lower case, and where it
places no credential it clears that key, as it did before 4.65.0. So a
header the caller set under exactly that name, such as `authorization` all
in lower case, is cleared with it: the request goes without it, and the
message has the ending. In any other case, such as `Authorization`, the
caller's header goes out and the message is bare. A scheme that places the
credential in the query has no header to look for, so a credential the
caller puts in the query some other way still gets the ending.

The error code `request_status`, the status on the error, `notFound` and
the leading `request: <status>: <statusText>` do not change, and no request
is added, retried, refused or altered: the server still decides. Code that
reads the code or the status needs no change. Code that compares the whole
message with `request: 401: Unauthorized` compares its start instead. The
`go-cli` and `go-mcp` commands print the SDK's error as it is. After a
`401` or `403` they add a line of their own, which the status and their
environment decide, never the SDK's text. For an API whose scheme takes a
credential option, while the variable that sets it is unset, the CLI
prints `<NAME>_APIKEY is not set` after the error, and the MCP server ends
the tool's error text with `<NAME>_APIKEY is not set.` on a line of its
own. Where a scheme takes two, the line names each that is unset. With the
variables set, on any other status, and for an API whose scheme takes no
option from the caller, neither adds anything. For an API whose primary
scheme signs each request, neither adds anything after a `401` or `403`.
Where the project requires its credential, a client with a variable unset
is refused before any request, and the line follows that refusal: the CLI
prints it after the SDK's error, and the MCP server logs it after the
error and exits. Until 5.1.0 neither did where the primary scheme signs. A
script that reads the error output of the CLI gets the line after the
error. The `py-data` package's `data()` passes an operation's error on as
the SDK made it, so it shows the ending with no change of its own. The
language pack's Dart, Haskell and Lean targets do not add the ending yet.
A language pack target that writes the config sdkgen builds, as Haskell's
`src/SdkConfig.hs` does, gains `needs` in that file, and nothing there
reads it.

### `swift` reaches the `resumable` tier

4.65.0 also brings the `swift` target to the `resumable` tier of the file
transfer feature, where every other bundled SDK target already was: with
the `binary` feature's `resume` plugin a download that broke continues,
and with a session dialect plugin an upload session continues from the
offset the server holds, as
[How to move files with a generated SDK](move-files.md) describes. A
regeneration of a `swift` SDK therefore changes many more files than the
message does, among them `REFERENCE.md`, its transport, its transfer and
result utilities, each entity's file, and, where the project has the
`binary` feature, that feature's files and suites. Its error type gains
`resume`, a failed download's resume token. Its `stream()` now records its
transfer as handed over, as
[the features reference](../reference/features.md#the-handle) describes for every
target: an `audit` entry for it has `streamed: true` in place of `bytes`,
and `metrics` adds nothing to its byte totals for it.

A call of a `swift` handle's `info()` now needs `try`. The method is
declared `throws`, since it refuses a slot the entity does not have, as
the handle's other calls do, so a call written without `try` no longer
compiles against the regenerated SDK. Only an SDK whose API has a binary
slot has a handle.

On macOS the new tier is not sound yet. A nightly run on macOS failed the
`swift` SDK's own `binary` suite in cases this release adds, which the
same suite passes on Linux:

- `saveInto()` under a long name the server supplied fails with
  `ENAMETOOLONG`, where the name should save whole or be cut to fit.
- With the `resume` plugin, a download whose length the server did not
  declare goes wrong once it is resumed. A resume that stops short of the
  file is accepted, where the SDK should fail with `binary_truncated`, and
  that case declares no digest, so nothing else catches the short file.
  Two more cases end with a file that is not the one served, or with a
  digest failure where the download should have succeeded.

Resumes of a body whose length the server declared passed in that run,
but for two cases that failed in one lane each. Treat `resume` in a
`swift` SDK on macOS as unproven until a release note says these cases
pass there.

4.65.0 also changes generated test files in seventeen targets: their
codec, `binary`, transfer and clean suites take the reference's cases and
words, with its timing margins. No SDK source changes with them.

### The `secrets` feature keeps the HTTP Basic pair when it sends again

4.65.0 changes one request the `secrets` feature sends. Where a client
chose an HTTP Basic scheme that the API declares beside a primary scheme
that is not Basic, and set `auth.basic`, the request the feature sends
again after a `401`, with the token it refreshed, now carries the Basic pair,
as the client's first request did. Earlier releases sent the refreshed token
bare on that request. A client of any other scheme sends what it sent
before.

The feature's file changes in each bundled SDK target that carries it, and
so does its suite. Each target's primary corpus test changes too, with the
test support it reads, so that these suites run where the API's primary
scheme signs: they use the first declared scheme that places a key, and
skip by name where the API declares none. In `ocaml`, the `Makefile`
builds that support into the corpus test, and a comment changes in
`sdk_runtime.ml`. In a `c` SDK that carries the `hmac` feature,
`feature/hmac.c` sizes one buffer for what it prints, which ends a
compiler warning.

### Vendored library files name a new checkpoint

4.65.0 takes its copies of the `struct`, `omni`, `plugin` and `sekreto`
libraries from a newer checkpoint. Each file an SDK carries from them
names its checkpoint in its header, so that header changes in every one of
those files. In a regenerated project they are most of the changed files,
several hundred of them, and in all but two the header is the whole
change:

- In a `lua` SDK that carries the `secrets` feature,
  `feature/secrets/native/sekretonet.c` no longer half-closes a plain-HTTP
  connection once it has written its request. A server can read that
  half-close as the client leaving: the `sekreto` library's run against
  real stores had a Vault AppRole login answer `500` `context canceled`,
  and two other stores close without answering. A connection over TLS was
  never half-closed, and is as it was.
- In a `zig` SDK that carries the feature,
  `feature/secrets/plugins/minivault.zig` loses one blank line.

### Know which generated files change in 4.65.0

For the bundled targets, the message, and the line the commands add,
change these files, and no other:

| Target | File | What changes |
| --- | --- | --- |
| Each SDK target | its config file | The config gains `needs`, the names of the options that set the credential: at its top where the scheme takes any, and in each scheme it lists. The auth step copies it into its mark, beside those of them the client has not set. |
| Each SDK target | its options step | The check that lets a client whose `secrets` feature is active go without its credential becomes a function of its own, which the auth step calls too. |
| Each SDK target | its auth step | At each exit that places a credential or leaves the request without one, the step marks the call's own context with what it did, unless the client's `secrets` feature is active, or, where it placed none, unless the request still carries a header the caller set under the scheme's own name. It places, removes and signs nothing it did not before. |
| Each SDK target | its result step | A `401` or `403` whose mark says nothing was sent adds the ending that [Read the message of a 401 or 403 sent without a credential](#read-the-message-of-a-401-or-403-sent-without-a-credential) describes to the `request_status` message. |
| Each SDK target | its construction test | A test beside the one for a client made without its credential answers such a client `401` from its own stub, and prints what the message says: with every option the scheme takes unset, and where it takes two, with all but the first set. Where the scheme places a header, it then sets that header in the client's `headers` option, its first letter upper case, with auth on and then off, and prints how often the header went out and the message read bare. |
| Each SDK target | its corpus runner | It sets the `out` a case gives on the context it builds, so a `resultBasic` case can carry the auth step's mark. |
| Each SDK target | its `secrets` feature test | A test answers a client with the feature active `401`, once with a credential its chain resolved, once with a token it refreshed on the refusal, and once with a chain that resolves nothing, and prints that each message reads as the server sent it. Only an SDK that carries the feature has the file. |
| Each SDK target | `README.md` | Where the scheme takes the credential from the client's options and does not sign, the "Error handling" section gains a paragraph on the message of a `401` or `403` sent without one, which in an SDK that carries the `secrets` feature says that a client with the feature active gets no ending. Where the project requires its credential, the paragraph promises only the ending for auth switched off, since a client with an option unset is refused. |
| `go-cli` | `main.go`, `words.go`, and `files.go` where it is generated | After an operation fails with a `401` or `403`, the CLI prints a line naming each credential variable that is unset. For an API whose scheme takes no option, `main.go` lists no variable. Where the project requires its credential, the line follows the client's refusal instead. |
| `go-cli` | `README.md` | Under "Environment variables", a paragraph on that line. |
| `go-mcp` | `main.go`, `tools.go`, and `files.go` where it is generated | After an operation fails with a `401` or `403`, the tool's error text ends with a sentence naming each credential variable that is unset. Where the project requires its credential, the server logs that line after the client's refusal and exits. |
| `go-mcp` | `README.md` | Under "Environment variables", a paragraph on that sentence. |

For an API that declares no scheme, the auth step and the README's "Error
handling" section do not change. The files of each SDK target, where
`<name>` and `<Name>` are the project's:

| Target | Config | Options step | Auth step | Result step | Construction test | Corpus runner | Secrets feature test |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `c` | `core/config.c` | `utility/make_options.c`, `core/sdk.h` | `utility/prepare_auth.c` | `utility/result_basic.c` | `tests/construction_test.c` | `tests/primary_corpus_test.c` | `tests/feature/secrets/secrets_test.c` |
| `clojure` | `src/sdk/config.clj` | `src/sdk/core.clj` | `src/sdk/prepare_auth.clj` | `src/sdk/core.clj` | `test/sdk/test/construction.clj` | `test/sdk/test/primary.clj` | `test/sdk/test/feature/secrets.clj` |
| `cpp` | `core/config.hpp` | `utility/make_options.cpp`, `utility/make_options.hpp` | `utility/prepare_auth.cpp` | `utility/result_basic.cpp` | `test/construction_test.cpp` | `test/runner_support.hpp` | `test/feature/secrets/secrets_test.cpp` |
| `csharp` | `core/Config.cs` | `utility/MakeOptions.cs` | `utility/PrepareAuth.cs` | `utility/ResultBasic.cs` | `test/ConstructionTest.cs` | `test/OmniResolver.cs` | `test/feature/secrets/SecretsFeatureTest.cs` |
| `elixir` | `lib/config.ex` | `lib/<name>/make_options.ex` | `lib/<name>/prepare_auth.ex` | `lib/<name>/result_basic.ex` | `test/construction_test.exs` | `test/primary_utility_test.exs` | `test/feature/secrets/secrets_test.exs` |
| `go` | `core/config.go` | `utility/make_options.go` | `utility/prepare_auth.go` | `utility/result_basic.go` | `test/construction_test.go` | `test/omniresolver_test.go` | `test/feature/secrets/secrets_feature_test.go` |
| `java` | `core/Config.java` | `utility/MakeOptions.java` | `utility/PrepareAuth.java` | `utility/ResultBasic.java` | `test/ConstructionTest.java` | `test/OmniResolver.java` | `test/feature/secrets/SecretsFeatureTest.java` |
| `js` | `src/Config.js` | `src/utility/MakeOptionsUtility.js` | `src/utility/PrepareAuthUtility.js` | `src/utility/ResultBasicUtility.js` | `test/construction.test.js` | `test/omni.js` | `test/feature/secrets/Secrets.test.js` |
| `kotlin` | `core/Config.kt` | `utility/MakeOptions.kt` | `utility/PrepareAuth.kt` | `utility/ResultBasic.kt` | `test/ConstructionTest.kt` | `test/OmniResolver.kt` | `test/feature/secrets/SecretsTest.kt` |
| `lua` | `config.lua` | `core/helpers.lua`, `utility/make_options.lua` | `utility/prepare_auth.lua` | `utility/result_basic.lua` | `test/construction_test.lua` | `test/primary_utility_test.lua` | `test/feature/secrets/secrets_feature_test.lua` |
| `ocaml` | `sdk_config.ml` | `sdk_helpers.ml`, `sdk_make_options.ml` | `sdk_prepare_auth.ml` | `sdk_result_basic.ml` | `test/t_construction.ml` | `test/primary_utility_test.ml` | `test/feature/secrets/t_secrets.ml` |
| `perl` | `config.pm` | `utility/make_options.pm` | `utility/prepare_auth.pm` | `utility/result_basic.pm` | `t/construction.t` | `t/omni.pm` | `t/feature/secrets/secrets.t` |
| `php` | `config.php` | `utility/MakeOptions.php` | `utility/PrepareAuth.php` | `utility/ResultBasic.php` | `test/ConstructionTest.php` | `test/Omni.php` | `test/feature/secrets/SecretsTest.php` |
| `py` | `<name>_sdk/config.py` | `<name>_sdk/utility/make_options.py` | `<name>_sdk/utility/prepare_auth.py` | `<name>_sdk/utility/result_basic.py` | `test/test_construction.py` | `test/omni.py` | `test/feature/secrets/test_secrets.py` |
| `rb` | `config.rb` | `utility/make_options.rb` | `utility/prepare_auth.rb` | `utility/result_basic.rb` | `test/construction_test.rb` | `test/omni.rb` | `test/feature/secrets/secrets_feature_test.rb` |
| `rust` | `core/config.rs` | `utility/make_options.rs` | `utility/prepare_auth.rs` | `utility/result_basic.rs` | `tests/construction_test.rs` | `tests/common/mod.rs` | `tests/feature/secrets/main.rs` |
| `scala` | `core/Config.scala` | `utility/Make.scala` | `utility/PrepareAuth.scala` | `utility/Results.scala` | `sdktest/ConstructionTest.scala` | `sdktest/PrimaryCorpus.scala` | `sdktest/feature/secrets/SecretsTestMain.scala` |
| `swift` | `Sources/<Name>Sdk/core/Config.swift` | `Sources/<Name>Sdk/utility/MakeOptions.swift` | `Sources/<Name>Sdk/utility/PrepareAuth.swift` | `Sources/<Name>Sdk/utility/ResultUtil.swift` | `Tests/<Name>SdkTests/ConstructionTest.swift` | `Tests/<Name>SdkTests/Runner.swift` | `Tests/<Name>SdkTests/feature/secrets/SecretsFeatureTest.swift` |
| `ts` | `src/Config.ts` | `src/utility/MakeOptionsUtility.ts` | `src/utility/PrepareAuthUtility.ts` | `src/utility/ResultBasicUtility.ts` | `test/construction.test.ts` | `test/omni.ts` | `test/feature/secrets/Secrets.test.ts` |
| `zig` | `core/config.zig` | `core/helpers.zig`, `core/utility.zig` | `core/prepare_auth.zig` | `core/utility.zig` | `test/pipeline_test.zig` | `test/primary_utility_test.zig` | `test/feature/secrets/secrets_test.zig` |

A project that changed its copy of one of these templates takes the change
by the three-way merge `package update` makes.

## Upgrade to 4.66.0

4.66.0 changes nothing a generated client does. It changes where the
generator keeps the client's options, the generated test suites of an SDK
whose API signs its requests, and one build file in the `zig` and `ocaml`
targets. [The safe path](#the-safe-path) is the whole upgrade.

The client options are records under `main: kit: option` in the base model,
and each bundled feature's model names and describes its options. The
generator assembles the options' validation spec and each Client options
table from those records, and the records change no generated file. A
project that declares client options of its own under `main: kit: optspec`
or `main: kit: optdoc` still generates as before. The generator reads each
such declaration as a record and warns, naming the record to write in its
place, since the next major release refuses those keys. A declaration that
breaks a rule of option records still generates as before, with a warning
that names the rule. [`main.kit.option.<id>`](../reference/model.md#mainkitoptionid)
lists the fields a record takes.

Where the API's primary scheme signs requests, the generated suites now
build the client of a case whose subject is not signing as a caller of such
an SDK would:

- with the `hmac` signer on, where the case needs a client on the API's own
  scheme;
- on the first declared scheme that does not sign, where the case sends a
  stream body, which the signer refuses, or tests where the auth step places
  a credential. Where the API declares no such scheme, the case skips and
  says why.

Before 4.66.0 those cases failed in such an SDK, or passed without testing
what they name. In any other SDK the suites run as they did. Two build files
change with them. A generated `build.zig` passes `-Dtest-filter` to its
feature and codec test steps, as its other test steps already did, and the
`ocaml` `Makefile` builds the codec suite with the shared test helpers.

## Upgrade to 4.66.1

4.66.1 fixes seven defects that generated SDKs showed on real API
definitions, one in how a client that signs its requests follows a
redirect, one in how a download that resumes releases its answers, and one
that kept every entity of a `swift`, `perl` or `rust` program in memory.
Two of the fixes change what a client sends:

- Which endpoint a call reaches where an operation has several. Read
  [Check which endpoint an operation with several endpoints reaches](#check-which-endpoint-an-operation-with-several-endpoints-reaches)
  before regenerating an SDK that has such operations.
- Which hops of a redirect chain carry a signature, where the API signs its
  requests. Read
  [A redirect chain that leaves its first origin is not signed again](#a-redirect-chain-that-leaves-its-first-origin-is-not-signed-again).

The other fixes change no request an SDK sends outside test mode. One
changes when a download that resumes releases an answer, as
[A resumed download releases each answer once](#a-resumed-download-releases-each-answer-once)
says. One changes the type of a public field in `rust`: read
[Read a context's entity through its accessor in `rust`](#read-a-contexts-entity-through-its-accessor-in-rust)
before regenerating a `rust` SDK whose project has code of its own that
reads the entity from a context. The rest change the test mock, the
generated tests, and the generated examples.

### Check which endpoint an operation with several endpoints reaches

Where an operation of an entity has more than one endpoint, 4.66.1 changes
how the client chooses between them. An operation with one endpoint is as
it was, and so is the choice a call makes by naming an `$action`.

An endpoint requires fields (`select.exist` in the model). Before 4.66.1 a
required field counted as given only in the call's argument or in what the
entity holds for that operation: its data for `create`, `update` and
`patch`, and its match for the other operations. The client then took the
first endpoint, in model order, whose required fields were all given.

Two rules replace that:

- A required field that is one of the endpoint's path parameters counts as
  given wherever the path takes its value from: the call's argument, the
  entity's match and data, and the client's `params` option, under each
  name the path reads the parameter by. Any other required field is read
  as before.
- Of the endpoints a call satisfies, the client takes the one with the
  most path parameters that the call's own argument names. Among equals
  it takes the endpoint the model declares first, as before. What the
  entity holds and the `params` option count towards satisfying an
  endpoint, and never towards that count.

Two kinds of call reach a different endpoint:

- A call whose path parameter comes from the entity or from the `params`
  option, where the model declares the endpoint that takes it before the
  one the call reached. For an API that declares `POST /pet/{petId}` and
  then `POST /pet`, each of these calls sends `POST /pet/101`, where it
  sent `POST /pet`:

  ```ts
  await client.Pet({ id: 101 }).create({ name: 'Rex' })
  await new PetstoreSDK({ params: { id: 101 } }).Pet().create({ name: 'Rex' })
  ```

  `client.Pet().create({ id: 101, name: 'Rex' })` sent `POST /pet/101`
  before, and still does. The same holds for a `load`, `list` or `remove`
  on an instance whose data holds the parameter: the data an earlier
  operation left on the instance counts now, as its match did before.
- A call that names a path parameter of an endpoint the model declares
  after one the call also satisfies. Where `GET /users` requires a header
  that every call sends and `GET /seats/{id}/users` requires `seat_id`,
  `list({ seat_id: 'p1' })` sends `GET /seats/p1/users`, where it sent
  `GET /users` and dropped the parameter.

To reach the endpoint with fewer path parameters, call it on an instance
that holds none of the others, from `client.Pet()` or `make()`, on a
client whose `params` option sets none of them.

The `point_no_match` error is as it was. For a call that names an
`$action`, the fields its message lists as missing follow the first rule.

### A redirect chain that leaves its first origin is not signed again

This concerns a client that signs its requests with the `hmac` feature,
wherever the SDK follows a redirect itself. Such a client signs each hop of
a redirect again and gives it a new nonce and timestamp.

Before 4.66.1 every target but `go` signed a hop whenever the hop stayed on
the origin of the request it came from. Take an API that answers with a
redirect to another origin, where that origin then redirects to another of
its own paths. The second hop went out with a valid signature of its own
and the key's id, to an origin that the API chose and the caller did not.

From 4.66.1 every target follows the rule `go` already kept. A hop is
signed again only while every request of the chain is on the first
request's origin. Once a hop has left that origin, no later hop is signed,
not even one on the first origin after the chain has come back to it.
Before 4.66.1 a chain that came back signed each further hop it made there.
Nothing else about a hop changes: the headers it drops, the GET-only guard,
the rule for a file transfer and the hop limit are as they were.

A call whose redirects stay on one origin is signed as before, and a
project has nothing to change.
[The `hmac` reference](../reference/features.md#hmac) states the rule under
Redirects.

### A resumed download releases each answer once

With the `resume` plugin of the `binary` feature, a download whose body
breaks, stalls past its idle limit or ends short asks for the rest with a
new request. From 4.66.1 the plugin's loop releases each answer it leaves
once, in every SDK target, and it releases a broken answer before it asks
for the rest. Before 4.66.1 only `ts`, `js` and `swift` did. In the other
targets an answer could stay open until the client or the process ended,
or be released two or three times.

A download's requests do not change, and neither do its offsets, its
errors or its resume tokens. For a transport you supply through
`system.fetch`, the change is in the calls that release an answer: none is
released twice, and a broken one is released before the request for the
rest. In `c`, `cpp`, `zig`, `ocaml` and `csharp` that transport now gets
one release after a body that reached its end as well.

One case is as it was. In `go`, `elixir` and `clojure`, an answer that a
supplied transport returns together with an error is dropped without a
release. The transports an SDK ships never return both.
[Resuming a download](../reference/features.md#resuming-a-download)
describes the plugin.

### Read a context's entity through its accessor in `rust`

Before 4.66.1, an entity's own context held the entity in `swift`, `perl`
and `rust`. Each held the other, so reference counting freed neither:
every entity a program made, and every entity a list returned, stayed in
memory until the process ended. From 4.66.1 the context holds its entity
weakly, and an entity is freed when the caller lets it go. The caller
holds the entity while one of its operations runs, so an operation's
context still reaches it.

In `rust` the field changes type, so code of your own that reads or sets
it changes:

| | Before | From 4.66.1 |
| --- | --- | --- |
| The field | `entity: RefCell<Option<Rc<dyn Entity>>>` | `entity: RefCell<Option<Weak<dyn Entity>>>` |
| Reading it | `ctx.entity.borrow().clone()` | `ctx.entity()`, which returns `Option<Rc<dyn Entity>>` |
| Setting it | `*ctx.entity.borrow_mut() = Some(ent)` | `*ctx.entity.borrow_mut() = Some(Rc::downgrade(&ent))`, while your code keeps `ent` |

In `swift`, `Context.entity` is declared `weak`, and in `perl` the entity's
own context holds a weakened reference. Code reads both as before. In all
three targets, a context that outlives its entity reads no entity.

### The test mock answers a file slot whose route has no path parameter

In test mode, a file slot at a route with no path parameter, such as
`GET /octocat`, named no record the mock held: a read answered `404`
even where the test had seeded the bytes, and a write was lost. Such a slot
now belongs to the entity's one record, which is the record with the first
key in sorted order where several are seeded. Where none is seeded, a read
or a write answers `404`. A slot whose route has a path parameter is as it
was.

The generated file-flow tests seed the record the mock chooses. The README
examples tests of `ts`, `go`, `py`, `rb`, `lua`, `perl` and `php` seed it
for the file examples they run.

### Generated tests and examples quote model text for their language

The generated direct tests, and the README examples that show a path or a
value from the model, wrote that text between quotes as it stood. A path
that holds a quote, a backslash or a `$` then gave a test that did not
compile, or one that sent another path. Each bundled target's components
now write such text through one function, `stringLiteral(lang, text)`,
which escapes it by that language's rules. `@voxgig/sdkgen` exports it, so
a component of a project or of a package can use it too.

For text that needs no escape the generated files do not change, except
that the `php` direct tests now quote a parameter's example with single
quotes. No action is needed beyond regenerating.

### The generated suites pass on more API shapes

Three generated tests failed on APIs the SDK itself handled:

- The definition suite of the `ts` and `js` targets called `load` on an
  endpoint that answers bytes, which `load` refuses. It now reads such an
  endpoint through its file slot, `entity.binary(slot).bytes()`, and checks
  the route, the query, the credential and the bytes. The slot's calls
  take no argument of the endpoint, so the test gives each query parameter
  as a default in the client's `params` option.
- The codec suite's case "a record created where nothing was seeded is
  kept", which the `py`, `go`, `csharp`, `swift`, `scala`, `clojure` and
  `elixir` targets carry, loaded the record by `id` alone, on every entity
  with a multipart `create`. It now runs only where the entity has a `load`
  that answers a record and names no action, and it passes the path
  parameters of that `load`.
- The `rb` target's `Gemfile` named `minitest` with no version, beside a
  `.gemspec` file that said `~> 5.0`, so `bundle install` took release 6
  of `minitest`, where `assert_equal nil` fails. Both files now say
  `">= 5.0", "< 7"`, and the pipeline test uses `assert_nil`.

### Every target runs the endpoint cases of the shared corpus

The primary corpus runners of `js`, `lua`, `php`, `swift`, `rust`, `c`,
`zig`, `clojure`, `elixir`, `ocaml` and `scala` did not run the corpus
section that pins how the client chooses an endpoint, `makePoint`. They do
now, as the other nine bundled targets did. A project's corpus already
holds that section, so these suites run its cases with no change to the
project.

The cases that pin the two rules of 4.66.1 arrive with the create-sdkgen
release that follows this one, in the corpus a re-scaffold refreshes. They
fail on templates older than 4.66.1, so update the targets in the same
change as the corpus.

### Know which generated files change in 4.66.1

For the bundled targets, regenerating an SDK whose API has none of the
preceding shapes changes these files, and no other:

| Target | File | What changes |
| --- | --- | --- |
| Each SDK target | its endpoint step | The two rules of [Check which endpoint an operation with several endpoints reaches](#check-which-endpoint-an-operation-with-several-endpoints-reaches). Where the parameter step is a file of its own and changes too, it gains the lookup the two steps share. |
| Each SDK target | its test mock | A file slot whose route has no path parameter belongs to the entity's one record. |
| Each SDK target but `go` | its fetcher | The rule of [A redirect chain that leaves its first origin is not signed again](#a-redirect-chain-that-leaves-its-first-origin-is-not-signed-again). |
| Each SDK target, in a project with the `hmac` feature | its `hmac` feature test | A case for a chain that leaves its first origin and comes back. |
| Each SDK target but `ts`, `js` and `swift`, in a project with the `binary` feature | its `resume` plugin; the feature's own file in `csharp`, `go`, `java`, `kotlin`, `py` and `scala`; its transfer utility in `c`, `cpp`, `csharp`, `java`, `kotlin`, `ocaml`, `perl` and `scala` | The rule of [A resumed download releases each answer once](#a-resumed-download-releases-each-answer-once). |
| Each SDK target but `swift`, in a project with the `binary` feature | its `binary` feature test | A case that counts the releases of each answer a resume leaves. |
| `c`, `cpp`, `rust`, `ocaml` | its README examples test | The check of each example's delimiters steps over an escaped character inside a string. |
| `swift`, `perl`, `rust` | `Sources/<Name>Sdk/core/Context.swift` in `swift`; each entity's module in `perl`; in `rust`, `core/context.rs`, `utility/make_result.rs`, `utility/op_key.rs`, and where the project has the feature, `feature/validate.rs` and `feature/binary/session.rs` | The context holds its entity weakly, as [Read a context's entity through its accessor in `rust`](#read-a-contexts-entity-through-its-accessor-in-rust) says. |
| `swift`, `perl`, `rust` | each entity's test; the pipeline test in `swift` and `rust`; the `binary` feature test in `swift` and `perl`, where the project has the feature | Cases that an entity the caller lets go is freed, and that each entity a list made is. The pipeline tests set the context's entity the new way. |
| `js`, `lua`, `php`, `swift`, `rust`, `c`, `zig`, `clojure`, `elixir`, `ocaml`, `scala` | its corpus runner | It runs the `makePoint` section. |
| `go`, `py`, `rb` | its pipeline test | Tests of the two rules. In `rb`, `assert_nil` where the test expects nil. |
| `rb` | `Gemfile`, `<Name>_sdk.gemspec` | The `minitest` range. |
| `ts`, `js` | `test/definition-runner.ts`, `test/definition-runner.js` | A point that answers bytes is read or written through its slot. |
| `php` | each `test/<Entity>DirectTest.php` | A parameter's example is quoted with single quotes. |

The files of each SDK target, where `<name>` and `<Name>` are the
project's:

| Target | Endpoint step | Test mock | Corpus runner |
| --- | --- | --- | --- |
| `c` | `utility/make_point.c`, `utility/param.c`, `core/sdk.h` | `feature/test.c` | `tests/primary_corpus_test.c` |
| `clojure` | `src/sdk/core.clj` | `src/sdk/features.clj` | `test/sdk/test/primary.clj` |
| `cpp` | `utility/make_point.cpp`, `utility/param.cpp`, `utility/param.hpp` | `feature/test.hpp` | |
| `csharp` | `utility/MakePoint.cs` | `feature/TestFeature.cs` | |
| `elixir` | `lib/<name>/make_point.ex`, `lib/<name>/param.ex` | `lib/<name>/feature/test.ex` | `test/primary_utility_test.exs` |
| `go` | `utility/make_point.go` | `feature/test_feature.go` | |
| `java` | `utility/MakePoint.java`, `utility/Param.java` | `feature/TestFeature.java` | |
| `js` | `src/utility/MakePointUtility.js` | `src/feature/test/TestFeature.js` | `test/utility/PrimaryUtility.test.js` |
| `kotlin` | `utility/MakePoint.kt`, `utility/Param.kt` | `feature/TestFeature.kt` | |
| `lua` | `utility/make_point.lua` | `feature/test_feature.lua` | `test/primary_utility_test.lua` |
| `ocaml` | `sdk_make_point.ml` | `sdk_features.ml` | `test/primary_utility_test.ml` |
| `perl` | `utility/make_point.pm` | `feature/test_feature.pm` | |
| `php` | `utility/MakePoint.php`, `utility/Param.php` | `feature/TestFeature.php` | `test/PrimaryUtilityTest.php` |
| `py` | `<name>_sdk/utility/make_point.py` | `<name>_sdk/feature/test_feature.py` | |
| `rb` | `utility/make_point.rb` | `feature/test_feature.rb` | |
| `rust` | `utility/make_point.rs`, `utility/param.rs` | `feature/test.rs` | `tests/primary_utility_test.rs` |
| `scala` | `utility/Make.scala`, `utility/Misc.scala` | `feature/TestFeature.scala` | `sdktest/PrimaryCorpus.scala` |
| `swift` | `Sources/<Name>Sdk/utility/Make.swift`, `Sources/<Name>Sdk/utility/Prepare.swift` | `Sources/<Name>Sdk/feature/TestFeature.swift` | `Tests/<Name>SdkTests/PrimaryUtilityTest.swift` |
| `ts` | `src/utility/MakePointUtility.ts` | `src/feature/test/TestFeature.ts` | |
| `zig` | `core/utility.zig` | `feature/test.zig` | `test/primary_utility_test.zig` |

The fetcher is `src/utility/FetcherUtility.ts` in `ts` and
`src/utility/FetcherUtility.js` in `js`, `sdk_fetcher.ml` in `ocaml`,
`lib/<name>/fetcher.ex` in `elixir`, and the file the endpoint step is in
for `clojure` and `zig`. In each other target it is the file named
`fetcher` or `Fetcher` in the `utility` folder, and `py` has
`requests_fetch.py` beside it.

An API with one of the preceding shapes changes these as well:

| Shape | Target | File | What changes |
| --- | --- | --- | --- |
| A `create` whose route has a path parameter | `c`, `cpp`, `java`, `kotlin`, `perl`, `php`, `py`, `rb`, `rust` | the entity's test | The create-route test reads the request's URL and requires each path parameter's value in it, as the `ts`, `js` and `go` tests did. |
| A file slot | each SDK target but `c`, `cpp`, `swift` and `zig` | the entity's test, which in `clojure` is `test/sdk/gentest.clj` | The file-flow tests seed the record the mock chooses. |
| A file slot whose route has no path parameter | `c`, `cpp` | the entity's test | The file-flow tests seed the entity's one record. |
| A file slot whose route has no path parameter | `ts`, `go`, `py`, `rb`, `lua`, `perl`, `php` | its README examples test | It seeds the entity's one record. |
| A form, multipart or raw body, or a file slot | `py`, `go`, `csharp`, `swift`, `scala`, `clojure`, `elixir`, `lua`, `perl` | its codec test | In `py`, `go`, `csharp`, `swift`, `scala`, `clojure` and `elixir`, the kept-record case, as the preceding section says. In `go`, `lua`, `perl` and `py`, the test asks for a record the mock does not hold, at a route with no path parameter, through a client that holds none. |
| An endpoint that answers bytes | `ts`, `js` | `test/definition.test.ts`, `test/definition.test.js` | The plan names the point's slot. |
| A path, a parameter name or an example that needs an escape | each SDK target | `README.md` and the root `README.md`; the entity's direct test, in each target but `clojure`, `elixir`, `ocaml`, `swift` and `zig`; the entity's test in `php` and `kotlin`; `test/generated_test.zig` in `zig` | The text is written as a literal of the language. |

A project that changed its copy of one of these templates takes the change
by the three-way merge `package update` makes.

## Upgrade to 4.67.0

4.67.0 changes how a `ts` or `js` client reads its options. Construction
builds a table of them, and the client reads each option once, from the
table, at the path the project's model gives it. A client of any other
target does what it did, and of its files only the README and REFERENCE
change. Most projects need do nothing beyond [the safe path](#the-safe-path);
a test of a `ts` or `js` SDK that matches the words below needs the new
ones.

### Read a refused option by its code

A `ts` or `js` client given an option at a path the model has moved it from
is refused with `option_moved`, naming the path the option is set at now. One
given a retired option is refused with `option_retired`, giving the reason
the model records. 4.66.0 refused both as keys the spec does not hold, with
`Unexpected keys at field <root>`.

### Set an option the project marks required

Where the project's model marks an option `required`, a `ts` or `js` client
made without it is refused with `option_required`, naming its path, unless
the client is in test mode. 4.66.0 read the mark nowhere. The mark is not
read on an option a declared security scheme authenticates with, such as
`apikey` or `secret`: a project requires its credential with
[`main.kit.config.auth.required`](../reference/model.md#mainkitconfig-from-apidef),
which keeps the exemptions for test mode, an active `secrets` feature and
`auth: null`. Generation warns of the mark there, as
`option-required-credential`.

### Read what the caller set from `options()`

`options()` on a `ts` or `js` client returns what the caller set. It no
longer carries `__derived__`, which held the values construction derives,
and a test client made without seed data no longer shows the `test`
feature's store under `feature.test.entity`. Read the records through the
entity's operations.

### Give one call its own headers

An entity operation of a `ts` or `js` client takes `headers` in its control,
for that call alone, as [the API reference](../reference/api.md#a-calls-headers)
describes. A header given as `null` is removed from that call.

### Print an options table from `optionDocs`

The options table of each target's README lists the options the project's
option records hold, as the `## Client options` section of its REFERENCE
does. Each row names the path a caller sets the option at and gives its
type in the words of the option schema, and the rows run by group, then by
name. 4.66.0 listed a fixed set of options there and in the constructor's
entry of the REFERENCE, with their types in the target's own words, and
that entry now points to the `## Client options` section. A component that prints such a table reads
its rows from
[`optionDocs`](../reference/api.md#optiondocsmodel-omit--optiondoc).
[`clientOptions`](../reference/api.md#clientoptionsmodel--clientoption)
still gives the rows 4.66.0 printed, so a component written against them,
such as a copy the project has not refreshed, keeps working; the next major
release drops them.

### Move an option only for `ts` and `js`

A project's model can move an option to another `path`, and a `ts` or `js`
client reads it there. Every other target still reads the option at the
generator's path, where construction no longer accepts it, as in 4.66.0.
Generation now warns of such a move, as `option-unread`, naming each active
target that does not read options through the table. Generate those targets
without the move: the next major release refuses it.

## Upgrade to 4.68.0

4.68.0 reads a model built by apidef 9 as well as one built by apidef 8.
It also corrects two generated types: the request type of an operation
that has several endpoints, and the type a `ts` entity's `match()` takes.
Most projects need do nothing beyond [the safe path](#the-safe-path). A
`go` or `rust` caller that sets a field the first correction makes optional
writes it in the new form, and a project that moves to apidef 9 reads the
next section first.

### Move apidef to 9 with this release, not before

The generator accepts `@voxgig/apidef` from 8.25.0 up to 11.0.0, which it
excludes, so apidef 11.0.0, published on npm, is outside the range. 4.68.0
and 4.69.0 accept versions below 10.0.0 alone. Each release from 4.66.0 to
4.67.0 accepts 8.x alone, so a project that installs one of them beside
apidef 9 fails at `npm install` with a peer conflict. Move the generator
first, or both in one change. A release from
4.63.0 to 4.65.0 declares no upper bound, so it installs beside apidef 9
and then cannot read the model: generation stops at a server that names a
scheme, and without one the SDK is generated with no credential.

apidef 9 no longer writes `main.kit.info.security`. It writes
`main.kit.info.scheme`, each scheme under the name the API declares, and
`main.kit.info.requirement`, the sets of scheme names a call can send. The
generator derives `info.security` from the two before it computes a fact,
in the shape apidef 8 gave it, so each component, each generated document
and each fact reads what it read before. A component of the project's own
that reads `main.kit.info.security` during generation needs no change.

Three shapes read differently from apidef 8, and
[the model reference](../reference/model.md#mainkitinfo-from-apidef) gives
each in full:

- A requirement whose first set holds two schemes. The scheme the client
  sends by default is the first of the two by name, where apidef 8 named
  the one it chose as primary.
- A primary scheme that no operation accepts. apidef 9 leaves it out, so
  the default is the first scheme an operation does accept.
- A guide scheme marked `primary` that displaces a scheme with a token
  exchange. The exchange stays with its own scheme, and the client no
  longer refreshes a token for the guide's primary.

A model without one of these shapes generates the same SDK under either
apidef. Regenerate and read the diff to tell.

A guide server can name a set of schemes under apidef 9, joined by `+`. A
client sends one scheme per server, so such a server has no scheme of its
own: it uses the scheme the client is given, else the API's. Generation
warns of each one, as `server-scheme-set`.

The compiled model the build writes, `.sdk/model/sdk.json`, holds what
apidef wrote, so under apidef 9 it carries `info.scheme` and
`info.requirement` and no `info.security`. A tool of the project's own that
reads that file calls
[`infoSecurity`](../reference/api.md#infosecurityinfo--object--undefined)
on its `main.kit.info` for the derived value.

### Set an optional request field in its new form

An operation that reaches several endpoints has one request type. 4.67.0
marked a body field as required in it where any one endpoint requires the
field, so the type refused a call to an endpoint that never sends it.
GitLab's `approval` is such an entity: one `create` endpoint takes
`approvals_required` and another takes `status`, and the type required
both of every call.

A body field is now required only where every endpoint of the operation
sends it and requires it. A field that only some endpoints send is
optional. In `c`, `cpp` and `elixir` the type's comment names the endpoints
that require it. The `validate` feature follows the type, so it no longer
refuses a call for lacking another endpoint's field. The server still
refuses a call that lacks what its own endpoint requires.

The change reaches only an operation with more than one endpoint, and only
a field that some of them leave out. A caller that sets such a field
changes in two targets:

| Target | 4.67.0 | 4.68.0 |
| --- | --- | --- |
| `go` | `Status: "approved"` | `Status: &status`, a pointer, sent only when set |
| `rust` | `status: "approved".into()` | `status: Some("approved".into())` |

In each other target that types a request, the member becomes optional in
the type or in its comment, and a call that sets it is written as before.
`java`, `kotlin` and `scala` write an optional member as they write a
required one, so their types do not change. The regenerated README sets the
fields that the endpoint it shows requires.

### Type a `ts` match with `<Name>Match`

Each entity of a `ts` SDK now has a type `<Name>Match`, and the entity's
`match()` takes and returns it. It holds each field of the record and each
path parameter of the entity's endpoints, all optional. 4.67.0 typed the
match as `Partial<Name>`, which refused a path parameter that is not a
field of the record, such as a parent's id, and one the route types
otherwise than the record does: GitLab's project record has a number `id`,
and its routes take a string.

Code that passes an object literal to `match()` compiles as before. Code
that declares the result as `Partial<Name>` fails to compile only where a
path parameter shares a field's name with another type. Declare it as
`<Name>Match`, which the SDK's types module exports beside the data type.
A name another generated type already holds takes a number, from 2, as
[the typed-models reference](../reference/typed-models.md) describes.

A class of the project's own that extends the entity base with one type
argument still compiles: the match type is a second argument that
defaults to `Partial<D>`.

### Know which generated files change in 4.68.0

For the bundled targets, regenerating an SDK from a model the same apidef
built changes these files, and no other:

| Target | File | What changes |
| --- | --- | --- |
| `ts` | `src/<Name>Types.ts` | Each entity gains its `<Name>Match` type. |
| `ts` | `src/<Name>EntityBase.ts`, each file in `src/entity/` | `match()` takes and returns the match type. |
| `ts`, `js` | `README.md` | The row for `match` in the table of an entity's methods. |
| `php`, `rb`, `perl` | each entity's file | The comment on `match` names the path parameters beside the fields. |
| `c`, `cpp`, `csharp`, `java`, `kotlin`, `ocaml`, `rust`, `scala`, `swift` | its README examples test | The check of each example's delimiters reads a string, a character literal and a comment as the language reads them. |

An API with an operation whose endpoints send different body fields changes
these as well:

| Target | File | What changes |
| --- | --- | --- |
| `ts`, `js`, `go`, `py`, `rb`, `php`, `lua`, `rust`, `csharp`, `swift`, `c`, `cpp`, `elixir` | its types file | The operation's request type leaves optional each field that only some endpoints send. |
| Each SDK target, in a project that has the `validate` feature | its generated `Schema` module | The operation's spec does the same. |
| Each SDK target | `README.md`, `REFERENCE.md`, the root `README.md`, and the entity's generated test | Where another endpoint requires a field that the endpoint a call reaches does not send, the call no longer sends it. |
| `py-data` | `README.md`, its agent guide, the package's `__init__.py`, `notebooks/quickstart.ipynb` | The same call, where one of them shows it. |

A model that apidef 9 built in place of apidef 8 changes no file beyond
these, unless it has one of the three shapes that
[Move apidef to 9 with this release, not before](#move-apidef-to-9-with-this-release-not-before)
lists.

## Upgrade to 4.69.0

4.69.0 brings the options table of 4.67.0 to the `go`, `py` and `java`
targets, and to the `go-cli`, `go-mcp` and `py-data` targets, which build
`go` and `py` clients. Construction builds a table of the options, and the
client reads each option once, from the table, at the path the project's
model gives it. In `ts` and `js` the release changes only what
[Keep a moved `clean.keys` list readable](#keep-a-moved-cleankeys-list-readable)
and
[Keep a moved `limit.buffer` default in the raw codec](#keep-a-moved-limitbuffer-default-in-the-raw-codec)
describe, and the files of every other target do not change. Most
projects need do nothing beyond [the safe path](#the-safe-path); a test of
a `go`, `py` or `java` SDK that matches the words below needs the new ones.
Generate `go-cli`, `go-mcp` and `py-data` with the SDK they wrap, since
they read its table. The `py-data` package now requires the `py` SDK at
the version the model declares for `py`, or later, where 4.68.0 accepted
any version.

### Catch a refused option as the SDK's error

A `go`, `py` or `java` client given an option at a path the model has moved
it from is refused with `option_moved`, naming the path the option is set at
now. One given a retired option is refused with `option_retired`, giving the
reason the model records. 4.68.0 refused both as keys the spec does not
hold, with `Unexpected keys at field <root>`: in `go` as an error coded
`options_invalid`, in `py` as a `ValueError` and in `java` as an
`IllegalArgumentException`. The new refusals are the SDK's own error in all
three, so a `py` or `java` test that expects the old type for them expects
the SDK's error class instead. Any other invalid option is refused as in
4.68.0.

### Expect a refusal where an option is required

Where the project's model marks an option `required`, a `go`, `py` or
`java` client made without it is refused with `option_required`, naming its
path, unless the client is in test mode. 4.68.0 read the mark in `ts` and
`js` alone. As there, the mark is not read on an option a declared security
scheme authenticates with.

### Read the caller's options without `__derived__`

`OptionsMap()` on a `go` client, `options_map()` on a `py` one and
`optionsMap()` on a `java` one no longer carry `__derived__`, which held the
values construction derives. Nor does `client.options` in `py`. A hook or
component reads those values through the accessor, by the entries of
`DERIVED`, as [the API reference](../reference/api.md#options-in-a-template)
describes. The generated `prepare_auth.py` no longer defines
`OPTION_APIKEY`, `OPTION_SECRET` and `NOT_FOUND`.

### Build another `py` client for other options

A `py` client reads each option once, when it is built. 4.68.0 read the map
that `client.options` holds again on every call, so a change written into
that map reached later requests. Such a change now reaches no request, and
nor does a new map assigned to `client.options`, an assignment that still
succeeds. A change written inside one of the maps it holds still reached a
request until 4.76.0, as
[Build another client for other options](#build-another-client-for-other-options)
describes. A feature's `init` receives a copy of its options, so a write
into that map leaves the client's options as they were. Build another
client for other options, or give one call its own headers, as the next
section describes.

### Give one `go`, `py` or `java` call its own headers

An entity operation of a `go`, `py` or `java` client takes `headers` in its
control, for that call alone, as
[the API reference](../reference/api.md#a-calls-headers) describes. A header
given as `nil` in `go`, `None` in `py` or `null` in `java` is removed from
that call. 4.68.0 ignored a `headers` key in such a control, so a call that
passed one now sends those headers.

### Move an option for `go`, `py` and `java` as well

A project's model can move an option to another `path`, and a `go`, `py` or
`java` client reads it there, as do the `go-cli`, `go-mcp` and `py-data`
targets. Generation warns of a move, as `option-unread`, only for the
targets that still read each option at the generator's path. A feature,
hook or component of the project's own reads a moved option at its new
path where it reads the option through the accessor
[the API reference](../reference/api.md#options-in-a-template) describes.

### Run a `go` corpus case by its new name

The feature corpus runner of a `go` SDK runs each feature case as
`TestFeatureCorpus/feature/<name>`, beside the option cases, which run as
`TestFeatureCorpus/option/<name>`. 4.68.0 ran a feature case as
`TestFeatureCorpus/<name>`, so a `-run` pattern that names one needs `feature/`
before the name.

### Keep a moved `clean.keys` list readable

In 4.67.0 and 4.68.0, a `ts` or `js` client whose model moves
`clean.keys` took the list a caller set there for a secret, because the
option's name holds the word `key`, and masked that list wherever it
appeared. 4.69.0 takes no `clean` setting for a secret, wherever the model
places it.

### Keep a moved `limit.buffer` default in the raw codec

In 4.67.0 and 4.68.0, the raw codec of a `ts` or `js` client looked for the
default of `limit.buffer` at `maxBuffer`, the option's path in the
generator's model. Where a project's model moved the option and gave it a
default, the codec found nothing there and allowed 16 MiB. 4.69.0 reads the
default at the option's path, so the codec allows what the model sets.

## Upgrade to 4.70.0

4.70.0 reads a model built by apidef 10 as well as one built by apidef 8
or 9, and adds a diagram of the API's entities to the root README. Most
projects need do nothing beyond [the safe path](#the-safe-path). A project
that moves to apidef 10 reads the next section first.

### Move apidef to 10 with this release, not before

The generator accepts `@voxgig/apidef` from 8.25.0 up to 11.0.0, which it
excludes. 4.68.0 and 4.69.0 accept versions below 10.0.0 alone, so a
project that installs one of them beside apidef 10 fails at `npm install`
with a peer conflict. Move the generator first, or both in one change. A
release before 4.68.0 cannot read a model from apidef 10, for the reasons
[the 4.68.0 section](#move-apidef-to-9-with-this-release-not-before) gives
for apidef 9.

apidef 10 writes each link of an entity's `relations.ancestors` as a
record of `kind`, `entity` and, for three of the kinds, `via`, where apidef
9 wrote the other entity's address alone. A link of kind `param` reads as
the address did, and the generated tests and quick starts read only those.
The other four kinds are new, and the root README's entity diagram is the
one document that draws them, as
[the model reference](../reference/model.md#what-an-entity-belongs-to-relations)
describes.

apidef 10 also reads a path only before the entity's own segment, so an
entity can lose an ancestor it had under apidef 9: for
`/orgs/{id}/members/{username}`, apidef 9 made `member` an ancestor of
`org`. Where an entity loses one, its generated tests declare fewer
ancestor ids, and a README quick start can stop showing it as nested.
Regenerate and read the diff to tell.

The configuration of every SDK target, and the per-entity tests of the
`ts` and `js` targets, carry `relations` as data, so under apidef 10 they
hold each link as a record. A component or tool of the project's own that
reads `relations.ancestors` takes each link for an address. It reads the
chains through
[`paramAncestors` and `hasParamAncestors`](../reference/api.md#paramancestorsentity--string),
which read both forms.

### Expect an entity diagram in the root README

Where one active entity links to another, the root README draws the linked
entities as a Mermaid flowchart after its introduction, with a line under
it that names or counts the rest. GitHub renders the block, and a viewer
that does not shows it as a code block. A check of the project's own that
compares the root README's opening lines needs the new ones. To leave the
diagram out, set `main: kit: diagram: active: false` in
`.sdk/model/project.aontu`, as
[the model reference](../reference/model.md#mainkitdiagram) describes.

## Upgrade to 4.71.0

### Expect an entity diagram in every root README

The root README's entity diagram now draws every active entity of a model
that has two or more, as
[the model reference](../reference/model.md#mainkitdiagram) describes. An
API with no link between its entities gets a diagram too, of boxes without
arrows, where 4.70.0 drew none. The entities that 4.70.0 named in an
`Also:` line under the diagram are boxes in it, and the entities a large
diagram leaves out are counted in one box, as `15 more entities`, where
4.70.0 wrote a line under the diagram. A sentence before the diagram says
what it shows and what each arrow's label means.

On GitHub, each box leads to its entity's row in the README's Entities
table, and each row of that table starts with an anchor,
`<a id="entity-<name>"></a>`. A check of the project's own that reads the
root README's opening lines, or the rows of its Entities table, needs the
new text. To leave the diagram and the anchors out, set
`main: kit: diagram: active: false` in `.sdk/model/project.aontu`.

## Upgrade to 4.72.0

### Expect one fixed line before the entity diagram

The line before the root README's entity diagram is now the same in every
README, and names no API:

> The semantic entities of the API are shown in this diagram:

It replaces the sentences that 4.71.0 wrote there, which named the API,
said what each arrow's label means, noted the area boxes, and said that a
box leads to the Entities table. The boxes still lead there. A check of the
project's own that reads the root README's opening lines needs the new
text.

## Upgrade to 4.73.0

### Expect a list or map query value to go out as its parameter declares

A query parameter's value that is a list or a map now goes out as the
parameter's `style` and `explode` say, in every target. A parameter that
declares neither takes OpenAPI's default, form and exploded, so
`include: ['a', 'b']` sends `include=a&include=b`, and a map sends its own
keys: `{ team: 'research' }` sends `team=research`. `explode: false` sends
one pair, comma-joined; `spaceDelimited`, `pipeDelimited` and Swagger's
`tsv` join with an escaped space, pipe or tab; `deepObject` sends
`name[key]` pairs. An empty list or map sends nothing.

Until now each target sent its own string conversion of the value, which a
server received as `include=a,b` from TypeScript and JavaScript (sent as
`include=a%2Cb`), `include=Array` from PHP, and from other targets as a
printed list or an address. A value that is already a string, such as a list
the application joined itself, goes out as before. A test of the project's
own that pins the URL a list or map value made needs the new URL.

### Read the server URL in the README as code

The root README's `Upstream API` line shows the API's server URL as code,
as it already showed a templated one, because an API need not answer at its
base URL. A contact URL or a home page is still linked.

## Upgrade to 4.74.0

4.74.0 changes generated types that application code can name, so read
this section before you regenerate. It corrects the request type of an
operation whose endpoints take different parameters, gives `go` and `py`
the match type that `ts` has had since 4.68.0, and makes each generated
flow test check its remove. Code that builds a corrected request type in
`go`, `rust`, `java`, `kotlin` or `scala` needs an edit to compile. So
does `swift` code that reads a member the correction makes optional, and
`go` code that calls `MatchTyped`. A project with none of that code need
do nothing beyond [the safe path](#the-safe-path).

### Build a request type with every endpoint's parameters

An operation that reaches several endpoints has one request type. Where
those endpoints differ in path and share no required parameter, 4.73.0
took the type's parameters from one endpoint alone. The type then had no
member for another endpoint's parameter, and it required the first
endpoint's parameter of every call. The `pet` entity of the OpenAPI pet
store example lists by status at one endpoint and by tag at another:
`PetListMatch` held `status` alone, required, and a `ts` call that listed
by tag did not compile.

The type now holds each parameter of each endpoint. A parameter is
required only where every endpoint declares it and requires it, and is
optional otherwise, so `PetListMatch` holds `status` and `tag`, both
optional. `PetCreateData` no longer requires `id`, which the endpoint
that adds a pet does not take. In `c`, `cpp` and `elixir` the member's
comment names the endpoints that require it. Where two endpoints give one
parameter different types, the member takes either: `string | number` in
`ts`, and the open type of a target that has no union, such as `any` in
`go`. The `validate` feature follows the type, so it no longer refuses a
call to one endpoint for lacking another endpoint's parameter. The server
still refuses a call that lacks what its own endpoint requires.

A member the type already held keeps its position, and the parameters
that other endpoints add follow the last of them. The examples in each
README and REFERENCE do not change: each still passes what one endpoint
takes. `ts/test/opshape.test.ts` pins the members and their order. The
lanes of `ts/test/generatedcompile.test.ts` under `an operation whose
routes each take a parameter of their own` compile a request that holds
the tag alone in `ts`, `go`, `rust`, `csharp`, `java`, `scala`, `swift`,
`c` and `cpp`.

Code that builds or reads a changed type needs an edit in seven targets.
Each row shows a type `ItemListMatch` that held one required string,
`status`, and gains a second member, `tag`:

| Target | 4.73.0 | 4.74.0 |
| --- | --- | --- |
| `go` | `ItemListMatch{Status: "open"}` | `ItemListMatch{Status: &status}`, a pointer, sent only when set |
| `rust` | `ItemListMatch { status: "open".into() }` | `ItemListMatch { status: Some("open".into()), tag: None }` |
| `java` | `new ItemListMatch("open")` | `new ItemListMatch("open", null)` |
| `kotlin` | `ItemListMatch("open")` | `ItemListMatch("open", null)` |
| `scala` | `ItemListMatch("open")` | `ItemListMatch("open", null)` |
| `swift` | `let status: String = match.status` | `let status: String? = match.status` |
| `csharp` | `string status = match.status` | `string? status = match.status`, or the compiler warns |

`java`, `kotlin` and `scala` write an optional member as they write a
required one, so in those three the change is the added constructor
arguments. In each other target that types a request, the member becomes
optional in the type or in its comment, and a call that sets it is written
as before. Code in `c` or `cpp` that sets a type's members by position
sets the ones it set before, because the added members follow them.

### Type a request in a target of your own with `opTypeShape`

`opRequestShape` and `opParams` return what they returned in 4.73.0: the
members a generated example passes, which reach one endpoint. A component
of your own that declares a request type calls
[`opTypeShape`](../reference/api.md#typing-helpers) in their place, and
`opTypeParams` for the parameters alone. A component that keeps calling
`opRequestShape` generates the type it generated before.

### Pass `go`'s `MatchTyped` a `<Name>Match`

Each entity of a `go` SDK now has a struct `<Name>Match` in
`entity/types.go`, and the entity's `MatchTyped` takes and returns it in
place of the data struct `<Name>`. It holds each field of the record and
each path parameter of the entity's endpoints. Every member is a pointer
that stays out of the match while unset, and a name that the record and an
endpoint type differently is `any`. The data struct had no member for a
path parameter that is not a field of the record, such as a parent's id.

| 4.73.0 | 4.74.0 |
| --- | --- |
| `ent.MatchTyped(Board{Id: "b1"})` | `ent.MatchTyped(BoardMatch{Id: &id})` |
| `match := ent.MatchTyped()`, a `Board` | `match := ent.MatchTyped()`, a `BoardMatch` whose members are `nil` while unset |

The untyped `Match` does not change. A name that another generated type
or a constructor already holds takes a number, from 2, as
[the typed-models reference](../reference/typed-models.md) describes. The
lane of `ts/test/generatedcompile.test.ts` named for `MatchTyped` builds a
match that holds a parent's parameter and loads through it.

### Read a `py` match as `<Name>Match`

Each entity of a `py` SDK now has a `TypedDict` named `<Name>Match` in its
types module, with every key optional, and the entity's `match_get` and
`match_set` are annotated with it. Until now `match_get` was annotated as
returning the data type `<Name>`, and `match_set` had no annotation.
Nothing changes at run time. Where a type checker reads code that declares
the result of `match_get` as `<Name>`, declare it as `<Name>Match`.

### Expect a generated flow test to check its remove

A generated entity test runs a basic flow that creates a record and, where
the entity has the operation, removes it. Run offline, a flow whose entity
can load the record by the match it removes with now loads it just before
the remove and again after it, and the second load must answer not found.
An SDK whose `remove` leaves the record now fails its own entity test,
also for an entity that has no `list` to show what was left. A live run
makes neither load, because an API can keep a removed record readable.
`scala` has no live mode, so its flow always makes both.
The lanes of `ts/test/generatedcompile.test.ts` named for a remove that
removes nothing run that case in `ts`, `js`, `go`, `py`, `rb`, `php`,
`lua` and `perl`.

Where an endpoint names the entity's own id otherwise than `id`, as
`DELETE /star/{star_id}` does, the flow fills that name from the record it
created, in a live run as well.

The mock of a `js` SDK's `test` feature now finds a record by the keys
that the `ts` one uses: `id`, the id field the model declares, and the
parameter that the entity's own endpoint ends in. A record gains each of
those keys when the mock seeds or creates it. A test of the project's own
that compares a whole mock record of a `js` SDK needs the added key, where
the entity has one.

### Know which generated files change in 4.74.0

For the bundled targets, regenerating an SDK changes these files, and no
other:

| Target | File | What changes |
| --- | --- | --- |
| `go` | `entity/types.go` | Each entity gains its `<Name>Match` struct. |
| `go` | each entity's file in `entity/` | `MatchTyped` takes and returns the match type. |
| `py` | its types module | Each entity gains its `<Name>Match` type. |
| `py` | each entity's file | `match_get` and `match_set` are annotated with the match type. |
| `js`, in a project that has the `test` feature | `src/feature/test/TestFeature.js` | The mock keys a record as the `ts` one does. |
| `ts`, `js`, `go`, `py`, `rb`, `lua`, `perl`, `php`, `java`, `kotlin`, `scala`, `csharp`, `rust`, `cpp` | the generated test of each entity whose flow removes a record | The flow loads the record before the remove and after it. |

An API with an operation whose endpoints take different parameters changes
these as well:

| Target | File | What changes |
| --- | --- | --- |
| `ts`, `js`, `go`, `py`, `rb`, `php`, `lua`, `rust`, `csharp`, `java`, `kotlin`, `scala`, `swift`, `c`, `cpp`, `elixir` | its types file | The operation's request type holds each endpoint's parameters. |
| Each SDK target, in a project that has the `validate` feature | its generated `Schema` module | The operation's spec does the same. |

## Upgrade to 4.75.0

4.75.0 makes a generated SDK's own builds and tests take less memory, and
most of them less time, and changes nothing an application calls. One run
takes longer: a `js` SDK's test files now run one at a time. Each part
below names its target and says who needs more than
[the safe path](#the-safe-path).

### Expect the C++ entity tests to run in group programs

A C++ SDK's `make test` now builds its generated entity and direct tests
into group programs, `test/entities_<k>_test.out`, each holding the tests of
up to 16 entities, where it built one program per test file. Every program
compiles the SDK's headers, every entity's among them, so one program per
test made the work grow with the square of the entity count. For a model of
20 entities, `make test` builds 18 programs where it built 56, and a cold
`make -j2 test` on four cores takes 421 seconds where it took 852. Each test
file still prints its own summary line, and one test still builds and runs
alone:

```bash
make test/<entity>_entity_test.out && ./test/<entity>_entity_test.out
```

A script of the project's own that runs one test program by name from the
`make test` output finds that test's lines under its group program now. A
test that crashes stops the rest of its group, where it stopped only its own
program.

The generated `test/entities.mk` lists the tests that build in groups, and
the Makefile reads it. A project that keeps an edited copy of the C++
`Makefile` in `.sdk/tm/cpp/` takes this release's change to it, or `make
test` builds each entity test twice: alone, and in its group. A project that
keeps an edited copy of `TestEntity_cpp.ts` or `TestDirect_cpp.ts` in
`.sdk/src/cmp/cpp/` takes this release's change to it as well: a group
program calls each test file's `suite()` in a `namespace` named after the
file, and a test file without them does not compile in its group.

### Expect the C++ config in `libsdk.a`

`core/config.hpp` now declares `config_json()`, and a generated
`core/config.cpp` defines it, so `make lib` compiles the config's JSON once,
into `libsdk.a`, and not into every program that includes the SDK. A
program that links `libsdk.a`, as the README says, needs no change. A build
of the project's own that compiles the SDK's sources without `make lib` adds
`core/config.cpp` to them.

### Name a `rust` entity's tests through the `entity` test target

A project with no script or workflow of its own that names one of a `rust`
SDK's test targets needs no change. The entity and direct tests of a `rust`
SDK now build as one test target, `entity`. Until now cargo built each of
their files as a target of its own, with a link of its own. The files keep
their names and move from `tests/` to `tests/entity/`, beside a generated
`tests/entity/main.rs` that declares each one as a module. A regeneration
can leave the old files in `tests/`, where cargo still builds them; from
5.0.0 `doctor` reports them, as
[Delete the `rust` entity tests left under `tests/`](#delete-the-rust-entity-tests-left-under-tests)
describes. A test's name now starts with its module, so `cargo
test` reports `planet_entity_test::planet_entity_basic` where 4.74.0 reported
`planet_entity_basic`.

`cargo test` runs every test as before, and a name filter such as
`cargo test planet` selects the same tests. A `--test` argument names a
target, so one that names an entity's own file needs the new form:

| 4.74.0 | 4.75.0 |
| --- | --- |
| `cargo test --test planet_entity_test` | `cargo test --test entity planet_entity_test::` |
| `cargo test --test planet_direct_test` | `cargo test --test entity planet_direct_test::` |

One target is one build: a compile error in one entity's test now stops
every entity's tests from building, as an error in one test of a file
always stopped that file's. A test that fails or panics still fails alone.

### Expect line tables in a `rust` SDK's own debug builds

The `Cargo.toml` of a `rust` SDK now sets `debug = "line-tables-only"` under
`[profile.dev]`, which `cargo build` and `cargo test` read in the SDK's own
directory. A panic or a stack trace there still names the file and the line,
and a debugger shows no local variables. A release build is unchanged. Cargo
reads profiles from the workspace root alone, so an application that depends
on the SDK builds it with the application's own profiles. A cargo workspace of
your own that holds the SDK as a member ignores the section, and cargo says so
on each build with `warning: profiles for the non root package will be
ignored`.

### Expect build settings in the Java, Kotlin, Scala, Clojure and C# targets

Regenerating writes build settings into these five targets. They bound how
many JVMs or build servers `make test` runs at once and how much heap each
JVM may take, and they leave no build server running long after the command
returns. An SDK's behaviour for its callers does not change. Each heap
ceiling is at least twice what the JVM used to test an SDK of 307 entities.

| Target | What changes | A larger heap |
| --- | --- | --- |
| `java` | A new `.mvn/jvm.config` gives Maven's own JVM, which runs `javac`, a 1 GB heap. `pom.xml` runs the tests in one JVM with a 1 GB heap, set as the `argLine` property. | `MAVEN_OPTS=-Xmx2g` for Maven, `mvn test -DargLine=-Xmx2g` for the tests |
| `kotlin` | A new `gradle.properties` compiles Kotlin inside the Gradle daemon, with no Kotlin daemon beside it. The daemon has a 3 GB heap, runs two workers at most and stops after ten idle minutes. `build.gradle.kts` runs the tests in one JVM with a 512 MB heap. | `org.gradle.jvmargs` in `~/.gradle/gradle.properties` for the daemon, `gradle test -PtestMaxHeap=1g` for the tests |
| `scala` | `make test`, `make smoke` and `make corpus` compile once and then run each main with `java`, one at a time, with a 1 GB heap. No recipe starts scala-cli's compile server. `project.scala` gives `scala-cli run` the same JVM options. | `make test SCALA_TEST_JVM=-Xmx2g` |
| `clojure` | The `:test` and `:test-compile` aliases give the JVM a 1 GB heap. | `clojure -J-Xmx2g -M:test` |
| `csharp` | `make test` and `make build` pass `--disable-build-servers`, and both project files set `UseSharedCompilation` to `false`, so no MSBuild node or compiler server outlives a build. | none needed |

Without its server, scala-cli compiles no Java source, so the Scala
Makefile compiles the SDK's two Java files with `javac` first. A Scala
`make test`, `make build` or `make lint` therefore needs `java` and `javac`
on the `PATH`, where it needed only `scala-cli`. `JAVA=<path>` and
`JAVAC=<path>` name others. A repeated Scala `make test` compiles the whole
SDK again, since no server keeps the last result. It compiles once per run,
where it compiled before each of its eleven to thirteen mains.

The tests that check the GET-only guard in a second JVM, in `java`,
`kotlin`, `scala` and `clojure`, give that JVM the heap ceiling of the test
JVM that starts it.

### Expect a `ts` SDK's `make test` to build once

A `ts` SDK's `make test` and `make coverage` no longer run `make build`
first. `npm test` and `npm run test-coverage`, which they run, build in
their `pre` scripts from an empty `dist-test/`, so the SDK and its tests
compiled twice. For a model of 38 entities, `make test` takes 60 seconds
where it took 75. `npm test` alone still builds before it tests, and a
compiled test whose source is gone still never runs.

A project that keeps an edited copy of the `ts` `Makefile` in `.sdk/tm/ts/`
takes this release's change to it, or `make test` still builds twice. A CI
workflow that runs `npm run build` before `npm test` builds twice as well.
`npm test` builds on its own, so the step can go.

### Expect a `js` SDK's test files to run one at a time

A `js` SDK's `npm test` and `npm run test-utility`, and a `ts` SDK's
`npm run test-utility`, now run one test file at a time, as a `ts` SDK's
`npm test` already did. Node ran as many files at once as the machine has
cores, less one, each in a process that loads the whole SDK. For a model of
38 entities on four cores, a `js` `npm test` now peaks at 116 MB where it
peaked at 175 MB, and takes 33 seconds where it took 17. A run that wants
the files in parallel calls Node itself, with the count it wants:

```bash
node --test-concurrency=3 --test "test/**/*.test.js"
```

### Expect an `rb` SDK's tests to share one frozen corpus

An `rb` SDK's test run now parses the compiled corpus, `.sdk/test/test.json`,
once, where it parsed it again before each corpus test method: 136 times in
one run. Every test reads that one parse, and it is frozen, so a test of the
project's own that changes a value it read from the corpus raises
`FrozenError`. Such a test changes a clone, as the generated
`struct_utility_test.rb` now does before it calls `walk`, in an SDK named
Acme:

```ruby
input = AcmeStruct.clone(tc["in"])
```

The parses took less than two seconds of a 44-second `make test`, for a
model of 38 entities, so the run takes about as long as before.

A project that keeps an edited copy of `test/omni.rb`,
`test/feature_corpus_test.rb` or `test/struct_utility_test.rb` in
`.sdk/tm/rb/` takes this release's change to it.

### Expect a `ts` or `js` entity test's live model as a JSON string

Each generated `ts` and `js` entity test now passes `runLiveEntity` the
entity's live model, its flow and the definition's facts as `JSON.parse` of
a JSON string, where it passed three object literals. A live run receives
the same values. `tsc` reads one string where it typed each literal key by
key: for a model of 38 entities, it builds the tests with 27% fewer types
and 46 MB less memory, in the same time. A script of the project's own that
reads one of those values from a test's text parses the string first.

A project that keeps an edited copy of `TestEntity_ts.ts` or
`TestEntity_js.ts` in `.sdk/src/cmp/` takes this release's change to it.

### Know which generated files change in 4.75.0

| Target | File | What changes |
| --- | --- | --- |
| `cpp` | `core/config.cpp` | New: defines `config_json()`, which `core/config.hpp` now only declares. |
| `cpp` | `test/entities_<k>_test.cpp`, `test/entities.mk` | New: the group programs, and the list of the tests they hold. |
| `cpp` | `test/<entity>_entity_test.cpp`, `test/<entity>_direct_test.cpp` | Each holds its tests in a `namespace` of its own with a `suite()` function. |
| `cpp` | `Makefile`, `test/testlib.hpp`, `README.md` | The Makefile builds the groups and compiles `core/config.cpp` into `libsdk.a`, and the README says `libsdk.a` holds the config. |
| `rust` | `tests/<entity>_entity_test.rs`, `tests/<entity>_direct_test.rs` | Each moves to `tests/entity/` and reads the shared test helpers through the crate root. |
| `rust` | `tests/entity/main.rs` | New: the crate root of the entity and direct tests. |
| `rust` | `Cargo.toml` | Gains the `[profile.dev]` section. |
| `java` | `.mvn/jvm.config`, new | Maven's heap ceiling. |
| `java` | `pom.xml` | The test JVM's options and fork count. |
| `java` | `test/PrimaryUtilityTest.java`, and `test/feature/secrets/SecretsFeatureTest.java` in a project that has the `secrets` feature | The probe JVM's heap ceiling. |
| `kotlin` | `gradle.properties`, new | The Gradle daemon's settings. |
| `kotlin` | `build.gradle.kts` | The test JVM's heap ceiling and fork count. |
| `kotlin` | `test/PrimaryUtilityTest.kt`, and `test/feature/secrets/SecretsTest.kt` in a project that has the `secrets` feature | The probe JVM's heap ceiling. |
| `scala` | `Makefile` and `project.scala` | How the recipes compile and run, and the JVM options. |
| `scala` | `sdktest/SdkTestMain.scala` and `sdktest/feature/secrets/SecretsTestMain.scala` | The probe JVM's heap ceiling. |
| `clojure` | `deps.edn`, `test/sdk/test/pipeline.clj` and `test/sdk/test/feature/secrets.clj` | The test JVM's and the probe JVM's heap ceilings. |
| `csharp` | `Makefile` and both `.csproj` files | No build server outlives a build. |
| `ts` | `Makefile` | `test` and `coverage` run the npm script alone, which builds first. |
| `ts` | `package.json` | `test-utility` runs one test file at a time. |
| `js` | `package.json` | `test` and `test-utility` run one test file at a time. |
| `rb` | `test/omni.rb` | Parses each corpus file once in a run, and freezes it. |
| `rb` | `test/feature_corpus_test.rb` | Reads the corpus through `test/omni.rb`. |
| `rb` | `test/struct_utility_test.rb` | The `walk` test walks a clone of its input. |
| `rb` | `test/primary_utility_test.rb` | The `prepareAuth` test puts its retargeted cases in its own copy of the section. |
| `ts`, `js` | each entity's test in `test/entity/` | Passes `runLiveEntity` its live model, flow and facts as JSON strings. |

## Upgrade to 4.76.0

4.76.0 lets a Java, Kotlin, Scala or Clojure SDK of a large model compile and
load, writes a `go` SDK's entity test setup once, has a `go-mcp` tool marshal
its answer once, has a `swift` SDK release a response's bytes before it parses
the text, has an `rb` or `ocaml` SDK build and run its own tests in less time,
has a `zig` SDK compile the SDK fewer times for its tests, has the `ocaml` or
Clojure clients of one process share one config, has the Java, Kotlin and C#
tests read the shared config, has a Java, Kotlin or Scala config hold each key
once, has the SDKs of seventeen targets send a JSON request body without
indentation, frees a `rust` or `swift` client once the caller lets it go, has
a `rust` SDK's README say what each thread's copy of the config costs, has a
`list` in a `ts`, `js`, `py`, `rb`, `php`, `lua` or `perl` SDK make less for
each record, has a `py-data` frame hold one page of entities at a time, has
the `log` feature of a `ts`, `js` or `go` SDK build no record for a line its
level leaves out, and has a `list` in a `go`, `csharp`, `swift`, `java`,
`kotlin`, `scala` or `clojure` SDK make less for each record. It changes
nothing an application calls, but for a `rust` context's `client` field, a
`swift` error's `ctx`, and what `py-data`'s `drain` returns. A `ts` or `js`
logger that reports a level as off is no longer handed that level's records.
Each part below names its target and says who needs more than
[the safe path](#the-safe-path).

The options table of 4.67.0 reaches the `rb`, `php` and `perl` targets in
4.76.0, as it reached `go`, `py` and `java` in 4.69.0. Construction builds
a table of the options, and the client reads each option once, from the
table, at the path the project's model gives it. A change written inside a
`py` client's options no longer reaches a request, as 4.69.0 said. The parts
from
[Catch a refused option as the SDK's error in `rb`, `php` and `perl`](#catch-a-refused-option-as-the-sdks-error-in-rb-php-and-perl)
to [Move an option for `rb`, `php` and `perl` as well](#move-an-option-for-rb-php-and-perl-as-well)
say which words a test of an `rb`, `php` or `perl` SDK must change.

4.76.0 also moves what the generator knew about each language into the
target that owns it. The generator's own source, base model, and command
line now name no target. A project on the safe path needs no edit for this
either. The parts from
[Let the upgrade add each target's language module](#let-the-upgrade-add-each-targets-language-module)
to [Read placeholders from the target in a package's suite](#read-placeholders-from-the-target-in-a-packages-suite)
are for a project with a target of its own, an alias of a bundled target,
components that call the generator's helpers, or a package that supplies a
target.

4.76.0 also times the `ocaml` SDK by the wall clock, which changes how a
program that uses that SDK links. Read
[Link the `ocaml` SDK with the `unix` library](#link-the-ocaml-sdk-with-the-unix-library)
before regenerating an `ocaml` SDK.

### Expect a large Java, Kotlin, Scala or Clojure config to compile

A Java, Kotlin or Scala SDK now builds its config, and each schema of its
`Schema` module, from pieces of JSON of up to 20,000 bytes, one append per
piece, where it made one append per line of formatted JSON. One method holds
8,000 to 9,000 such appends, so the SDK of a model of 35 entities of ten
fields did not compile: `javac` reported `code too large`, and the Kotlin
and Scala compilers `Method too large`. With the `validate` feature on, the
entity schema passed that limit first, at 16 entities. For a model of 52
entities of ten fields, the config now takes 6 appends where it took 12,915,
and the entity schema 8 where it took 29,694.

A Clojure SDK writes its config as a literal up to 256 KB of JSON, unless
`main.kit.config.repr` says otherwise. A literal too large for one method
now goes into private functions, `config-part-1` and on, that `make-config`
calls. From 41 entities of ten fields, and for the model of 52, `sdk.config`
failed to load with `Method code too large!`, and with it every part of the
SDK that requires it.

The config and the schemas hold the same values as before. A project that
keeps an edited copy of `utility_java.ts`, `utility_kotlin.ts`,
`utility_scala.ts`, `utility_clojure.ts` or `Config_clojure.ts` in its
`.sdk/src/cmp/` takes this release's change to it, or its SDK keeps the old
limit.

### Expect one shared setup in a `go` SDK's entity tests

A `go` SDK's entity and direct tests now call one setup, in a new generated
file, `test/setup_test.go`, where each test file carried a copy of its own.
Go compiles every test file of a package as one unit, so the copies added
about 150 lines per entity to that unit. Each `<entity>_entity_test.go`
keeps its `<entity>BasicSetup` function and each `<entity>_direct_test.go`
its `<entity>DirectSetup` function, as a few lines that pass the entity's
own values to the shared setup. The tests, their names, and what they check
do not change, and `go test -run <Entity>` selects the tests it selected
before. For a model of 280 entities the test package holds 4.0 MB of
source where it held 5.2 MB, and building its test binaries takes 29
seconds, with no process over 0.95 GB, where it took 34 seconds and 1.1 GB.

Each `<entity>_direct_test.go` still declares `<entity>DirectSetupResult`,
now as another name for the shared setup's `directTestSetup` type, so the
old name still names the same fields. The shared setup defines `setupEntity`,
`setupDirect`, `entitySetupSpec`, `directTestSetup`, `liveEnvDefaults` and
`liveEnvOptions` in the `test` package. A test of the project's own in that
package that defines one of those names renames it, or the package does not
compile.

A project that keeps an edited copy of `TestEntity_go.ts`, `TestDirect_go.ts`
or `Test_go.ts` in `.sdk/src/cmp/go/` takes this release's change to all
three together, with the new `TestSetup_go.ts`: the new entity and direct
tests do not compile without the shared setup that `Test_go.ts` writes.

### Expect a `go-mcp` tool to marshal its answer once

A `go-mcp` server's tools now marshal each answer once, and copy no record
the SDK has already copied. A tool copied every record again after `Data()`,
which returns a copy of its own, marshalled the answer as indented text, and
returned it for the MCP library to marshal a second time as the structured
content. A tool now marshals the answer itself, puts those bytes in the
result's `StructuredContent`, and indents them for the text. A client reads
the same text and the same structured content as before. For a list of 300
records, the tool's own work beyond the SDK's operation allocates 0.9 MB where
it allocated 1.4 MB, in 7,000 allocations where it made 13,000. The
operation, at 18 MB, is unchanged, so a call as a whole allocates 2% less.

`runOp` and `describeFile` now return no value for the library to marshal:
their answer is the result's `StructuredContent`, a `json.RawMessage`. Code
of the project's own in the server's package that reads their second return
value reads that field.

### Expect a `swift` response to release its bytes before the parse

A `swift` SDK's transport now releases a response's `Data` once it has
decoded the text, before the parse makes its own copy of that text. A JSON
response was held as its `Data`, its text and the copy the parse reads at
once; it is now held as its text and that copy. The text a result keeps does
not change. Over a fetch of a 48 MB JSON body on Linux, the process's peak
resident size rises by 140 to 150 MB where it rose by 200 MB.

### Expect the `rb` README syntax check to start no process per block

An `rb` SDK's `test/readme_examples_test.rb` now checks the syntax of each
Ruby block in its documents inside the test process, with
`RubyVM::InstructionSequence.compile`, where it started `ruby -c` once for
each block. For a model of 40 entities, whose documents hold 377 Ruby
blocks, `test_ruby_snippets_have_valid_syntax` takes 0.02 seconds where it
took 9.3. A Ruby without `RubyVM` still starts `ruby -c` for each block. A
block that does not parse still fails the test, which names its document
and its number.

The compile also refuses a `break`, `next`, `redo`, `retry` or `yield` at
the top level of a block, which `ruby -c` passes on Ruby 3.2. No block the
generator writes holds one. Where a project adds a block of its own to a
README with one of them, the test now fails on it, and the statement moves
into the loop or method it belongs to.

A project that keeps an edited copy of `ReadmeExamplesTest_rb.ts` in
`.sdk/src/cmp/rb/` takes this release's change to it.

### Expect `ocaml` `make test` to compile each module once

An `ocaml` SDK's `Makefile` now compiles each module once, to its own
`.cmo` file, and links every test executable from those files, where each
executable compiled the whole SDK from its sources. For a model of 40
entities, `make test` from a clean tree compiles 185 modules where it
compiled 369, and builds its five test executables in 8 seconds where it
took 14. The test executables, their names and the goals that run them do
not change, and `make lint` and `make build` still leave each module's
`.cmi` and `.cmo` files beside its source.

When a module changes, it compiles again along with every module after it
in the `Makefile`'s source lists. Under `make -j` the modules compile in
that order, where the executables could compile the same files at the same
time before. `make clean` also removes the compiled files of a feature under
`feature/<name>/`.

A project that keeps an edited copy of the `Makefile` in `.sdk/tm/ocaml/`
takes this release's change to it. A rule of the project's own that compiles
from the source lists, such as `$(SDK)`, still works, since the lists keep
their names.

### Expect `ocaml` clients of one process to share their config

An `ocaml` client's constructors, `Sdk_client.make`, `test` and `test_with`,
now take the config from `Sdk_config.shared_config ()`, which builds it on
the first call and hands every later call the same value, where each
client built a config of its own with `Sdk_config.make_config ()`. For a
model of 40 entities, building the config takes 10 milliseconds, and making
a client takes 52 milliseconds where it took 63. The SDK's own suite, which
makes many clients, runs in 29 seconds where it took 34.

The SDK only reads the shared config. The `test` feature's mock, which
marked the arguments of each point it read inside the config, now reads a
copy. `Sdk_config.make_config ()` still returns a private copy.

A program that changes the config a client holds, through its root
context's `c_config`, now changes it for every client of the process. Such
a program makes its client with a private copy instead:
`Sdk_features.make_client_base ~config:(Sdk_config.make_config ())
~make_feature:Sdk_config.make_feature options`.

### Link the `ocaml` SDK with the `unix` library

Until 4.76.0 the `ocaml` SDK's default clock was `Sys.time`, which counts
the processor time of the process. A call blocked on the network spends
almost none, so a stall never reached the `timeout` feature's limit or a
file transfer's connect and idle limits, and the durations that `metrics`,
`telemetry`, `debug` and `audit` record read close to zero. The default
clock is now `Unix.gettimeofday`, from the `unix` library that ships with
OCaml. A caller who passes a feature's `now` option keeps that clock.

The SDK's runtime refers to that library, so a program that links the SDK
links it too. Add it to the `ocamlc` line, before the SDK's modules:

```bash
ocamlc -I +unix unix.cma <the SDK's include paths and modules> your_app.ml -o your_app
```

A link line without it stops with `No implementation provided for the
following modules: Unix referenced from Sdk_helpers`. The SDK's own
`Makefile` links the library in every recipe and puts it first in
`FEATURE_LIB`, so a program linked with the Makefile's `$(INC)` and
`$(FEATURE_LIB)` needs no edit. Neither does a program whose SDK carries
the `hmac` or `secrets` feature, or the `binary` feature's `fs` plugin,
since each of those linked the library already.

Two more readings follow the clock. The `binary` feature paces its
`progress` calls by elapsed time, at most one in each 100 milliseconds
before the final call, where it counted processor time. The `retry`
feature's delay follows a `Retry-After` header that gives an HTTP date, up
to `maxDelay`, as in every other target. Before 4.76.0 the `ocaml` target
ignored a date and applied its backoff.

Two cases pin the clock, and `ts/test/generatedcompile.test.ts` runs both:
the binary suite's `H47`, a transfer that stalls past the idle limit
without spending processor time, and the feature suite's
`timeout.blocked_call_times_out_without_now`.

### Expect a wide Java, Kotlin or Scala type to compile and load

A type of the typed model whose fields take more parameters than a JVM
method can is now a plain class. A JVM method takes at most 255 parameter
slots. A Java record and a Scala case class pass that limit at 255 fields,
in their constructors, so the SDK did not compile: `javac` reported `too
many parameters`, and the Scala compiler `a parameter list's length cannot
exceed 254`. A Kotlin data class passes it at 246 fields, in the `copy`
method it generates. `kotlinc` compiled that SDK, and the JVM then refused
to load the type, with `ClassFormatError: Too many arguments in method
signature`. A type's fields are an entity's fields, or a request type's
fields and path parameters.

Past those limits, a type has a constructor that takes no arguments and one
mutable member per field, null until it is set: a `public static final
class` of public fields in Java, a `class` of `var` properties in Kotlin,
and a `final class` of `var` fields in Scala. It has none of what a record,
data class or case class adds: no constructor that takes the fields, no
`copy`, no accessor per component and no equality by value. A type within
the limits keeps its shape. No operation takes or returns a type of the
typed model, so nothing changes for an application that names no such type. A
project that keeps an edited copy of `EntityTypes_java.ts`,
`EntityTypes_kotlin.ts` or `EntityTypes_scala.ts` in its `.sdk/src/cmp/`
takes this release's change to it, or its SDK keeps the old shape.

### Expect the generated Clojure tests of a large model to load

A Clojure SDK's generated tests, `test/sdk/gentest.clj`, held every check of
every entity in one function, `run`, and a function is one JVM method. With
more than 250 entities of five operations each, the file failed to load with
`Method code too large!`, and the SDK's whole test run failed with it. Each
entity's checks are now in a private function of their own, `run-<entity>`,
which `run` calls, so the file loads at any number of entities. Each
entity's direct checks now run right after its other checks, where they ran
after those of every entity. The checks are the same. A project that keeps
an edited copy of `Test_clojure.ts` in its `.sdk/src/cmp/` takes this
release's change to it, or its tests keep the old limit.

### Expect Clojure clients to share one config

A Clojure client built its own copy of the SDK's config each time one was
made, from `sdk.config/make-config`. A client of a model of 100 entities of
ten fields held about 1.5 MB of it: 200 such clients held 291 MB, and each
took 25 ms to make. Every client now reads one config, built on first use
and returned by `sdk.config/shared-config`. The same 200 clients hold 9 MB,
and each takes 19 ms. That SDK's own test run, which makes many clients,
takes 48 seconds where it took 76.

No client changes the config, and each keeps its own options. A load,
update or remove in test mode marked each required parameter of its point
in the config with a `$KEY`, and now marks a copy. `make-config` still
builds a fresh config. An application that changes the config it reaches
through a client's root context now changes it for every client, and one
that needs a copy of its own takes it from `make-config`.

A project that keeps an edited copy of `Config_clojure.ts` in its
`.sdk/src/cmp/` takes this release's change to it: the new `client.clj` and
generated tests call `shared-config`, which an older copy does not write, so
the SDK does not load. One that keeps an edited copy of `client.clj` in its
`.sdk/tm/clojure/` takes the change to it, or its clients keep a config
each.

### Expect the Java, Kotlin and C# tests to read the shared config

A Java, Kotlin or C# SDK's generated tests asked whether the SDK carries a
feature by building a fresh copy of its whole config each time they asked:
`hasFeature` in each Java entity test and in the clean test,
`FeatureHarness.fhHasFeature` in Java and Kotlin, and `Fh.HasFeature` in C#.
Java's feature corpus test built one to find a binary slot. Each now reads
the config every client shares, from `Config.sharedConfig()` or
`SdkConfig.SharedConfig()`, and only the construction tests, which change
what they read, build their own. The tests check what they checked. For a
Java SDK of 40 entities with every feature on, its entity tests with the
clean and feature tests take 26 seconds where they took 28, at a peak of
397 MB where it was 404 MB. A project that keeps an edited copy of `TestEntity_java.ts` or
`TestClean_java.ts` in its `.sdk/src/cmp/`, or of a feature harness or
`FeatureCorpusTest.java` in its `.sdk/tm/`, takes this release's change to
it, or those tests keep building the config.

### Expect a Java, Kotlin or Scala config to hold each key once

A Java, Kotlin or Scala SDK builds its config by parsing the JSON it
carries, and the parse made a new string of each key it read, wherever the
key repeated. The config of a model of 150 entities of ten fields holds
22,379 keys, of 202 distinct texts. `makeConfig` now parses with
`Json.parseModel`, which holds each distinct key once, so in Java that
config takes 2.9 MB where it took 4.0 MB. The config holds the same keys
and values as before. A response is still parsed by `Json.parse`, which
holds its keys as it reads them, so no server chooses what a parse keeps.

A project that keeps an edited copy of `utility/Json.java` or
`utility/Json.kt` in its `.sdk/tm/` takes this release's change to it: the
new config calls `Json.parseModel`, which an older copy lacks, so the SDK
does not compile. One that keeps an edited copy of `Config_java.ts`,
`Config_kotlin.ts` or `Config_scala.ts` in its `.sdk/src/cmp/` takes the
change to it, or its config keeps a string per key.

### Expect `zig build test` to compile the SDK fewer times

A `zig` SDK's `zig build test` now builds one test artifact for the suites
that drive the SDK and need little memory, where it built one for each suite
and each compiled the whole SDK. The new `test/sdk_test.zig`, which the
generator writes, imports them: `pipeline_test.zig`,
`primary_utility_test.zig`, `gotcha_test.zig` and `server_variable_test.zig`.
A test process holds what its tests allocated until it exits, so a suite
whose memory grows with the model stays an artifact of its own:
`generated_test.zig`, `clean_test.zig`, `feature_test.zig`, each feature's
suite and the codec suite. So do the corpus engine's own suites,
`test/struct_corpus.zig` and `test/omnismoke_test.zig`.

For a model of 40 entities, compiling the tests from an empty `.zig-cache`
takes 27 seconds of processor time where it took 33, in 13 build steps where
it took 19, and `.zig-cache` holds 122 MB where it held 162 MB. No test
process holds more than before: the largest is still the generated suite's,
at 322 MB. The summary gives the same totals: 583 of 637 tests pass, and 54
are skipped. `make test` reads it as before. Test names do not change, so
`-Dtest-filter` selects the same tests.

`zig build test-clean`, `test-feature`, `test-codec` and each feature's
`test-<name>` still build their suite alone, and only when asked for.

A project that keeps an edited copy of `Main_zig.ts` or
`fragment/Build.fragment.zig` in `.sdk/src/cmp/zig/` takes this release's
change to them. Where its copy of the fragment adds a suite to the
`test_files` list, a suite that imports the SDK moves to `SDK_SUITES` in its
copy of `Main_zig.ts`, or to `model_files` in the fragment if its memory
grows with the model, and a suite that does not import the SDK moves to
`engine_files`.

### Expect a JSON request body without indentation

An SDK in `ts`, `js`, `py`, `rb`, `php`, `lua`, `perl`, `go`, `java`,
`kotlin`, `scala`, `csharp`, `clojure`, `rust`, `c`, `elixir` or `ocaml` now
writes a JSON request body on one line, with no indentation, as the `cpp`,
`swift` and `zig` SDKs already did. It wrote the body indented by two
spaces, one value to a line. The value the server parses is the same. A
string or bytes the caller passes as the body still goes as given, and so
do form, multipart, and raw bodies. A body of 100 records of ten fields
takes 17,606 bytes where it took 26,614, and one record 161 where it took
202.

The change is seen only where the body's text is read as text: a server or a
recorded fixture that compares the bytes of the body, a signature computed
outside the SDK over the indented body, the `body` of the fetch definition
that a hook or the explain record holds, and the `bodySize` that the `debug`
feature and the explain record report. The `hmac` feature signs the body the
transport sends, so its signature follows the change. In `perl` and `ocaml`,
the `secrets` feature's token exchange sends its JSON body on one line too, as
the other targets did.

A project that keeps an edited copy of a file this part changes, which the
table below lists, takes this release's change to it, or its SDK keeps
indenting.

### Expect a `rust` or `swift` client to be freed once the caller lets it go

Before 4.76.0, a `rust` or `swift` client and its root context each held
the other, so reference counting freed neither: every client a program made
stayed in memory until the process ended, with its utility, its features
and what they keep, such as the `cache` feature's entries. A client of a
model of seven entities, with every feature on and one request made, kept
73 KB in `rust` and 42 KB in `swift`, so a program that made 200 of them
grew by 15 MB and 8 MB. From 4.76.0, 500 of them leave its resident size
within 0.1 MB of where it started. In `swift` each
feature held its client as well, a failed call kept its own context through
its error, and a list result under the `streaming` feature kept itself, and
each entity it made, through its stream.

From 4.76.0 the root context and each feature hold the client weakly. A
context made from the root, such as a call's, holds the client while the
context lives, and an entity holds its client, so a client is freed once
the caller has let go of it and of every entity made from it. In `swift`,
an attempt the `timeout` feature abandons keeps its client until the
attempt ends.

A context kept past its client sends nothing. A request through it fails
with the code `client_freed` and the message `Client freed: the <Name>SDK
client of this context has been dropped (URL was: "<url>")`. Its header and
auth steps read the context's own options, and a hook it fires reaches no
feature.

In `swift`, an error's `ctx` is now weak, as in `perl`: it reads `nil`
once the call that made the error has ended.

In `rust` the context's `client` field changes type, so code of your own
that reads or sets it changes:

| | Before | From 4.76.0 |
| --- | --- | --- |
| The field | `client: RefCell<Option<Rc<<Name>SDK>>>` | `client: RefCell<ClientRef>`, with `ClientRef` in `core::context` |
| Reading it | `ctx.client.borrow().clone()` | `ctx.client()`, which returns `Option<Rc<<Name>SDK>>` |
| Setting it | `*ctx.client.borrow_mut() = Some(client)` | `client: Some(client)` in the `CtxSpec` the context is made from |

`CtxSpec` gains `owner`, the client a root context belongs to, held weakly.
A `CtxSpec` your code writes out field by field, without
`..Default::default()`, names it.

A feature of the project's own that keeps its client holds it weakly, as
`Weak<<Name>SDK>` in `rust` and a `weak var` in `swift`, or the client is
never freed. A project that keeps an edited copy of a file the table below
lists for `rust` or `swift` takes this release's change to it.

### Read what each `rust` thread's config costs

A `rust` SDK's README, under "Clients and threads", and its REFERENCE, under
"Threads", now say that each thread that makes a client holds one copy of
the model's config, how large that copy was for a model of 20 entities, and
that a program with many threads makes its clients on a few of them. The
SDK's code does not change.

### Expect a listed record to hold the client's own utility

A `list` operation makes one entity for each record. In a `py`, `rb`, `php`,
`lua` or `perl` SDK each entity now holds the client's own utility. It held a
copy, an object of more than 30 members that `get_utility()` made for each
record. A `ts` or `js` entity already held the client's utility, since
`utility()` returns it there. A `ts` or `js` `list` now copies each record
once, where `data()` made a second copy that `makeResult` dropped.

In a `ts`, `js`, `py`, `rb` or `lua` SDK, a context now makes its `out`,
`data`, `reqdata`, `match` and `reqmatch` maps when one is first read, as
`ts` and `js` do for `current` too. An entity's context, made for each listed
record, does not need them. A map read before anything is written to it reads
as empty, as before. A `php` or `perl` context still makes them with the
context: an empty PHP array allocates nothing, and Perl code reads and writes
them as hash members, which a map made when first read would not keep. The
hooks fire as before: `PostConstructEntity` and `SetData` once for each record,
and in `ts` and `js` `GetData` once for each record too.

For a `list` of 10,000 records of about 150 bytes each, from a transport that
holds the body in memory, a program that keeps the entities peaks at this
resident size:

| Target | Before | After |
| --- | --- | --- |
| `ts` | 96 MB | 85 MB |
| `js` | 96 MB | 85 MB |
| `py` | 67 MB | 49 MB |
| `rb` | 65 MB | 57 MB |
| `php` | 73 MB | 68 MB |
| `lua` | 55 MB | 30 MB |
| `perl` | 121 MB | 97 MB |

An entity in a `py`, `rb`, `php`, `lua` or `perl` SDK now uses a utility
member that is set on the client after the entity was made, such as a
`feature_hook` or `fetcher` that a test sets on the client's own utility. It
used the member its copy held when it was made. A request already went
through the client's `fetcher`. `get_utility()` still returns a copy, and a
member set on that copy reaches no entity.

A project that keeps an edited copy of a file this part changes, which the
table below lists, takes this release's change to it, or its SDK keeps the
old cost. In `ts` and `js`, `makeResult` now calls the entity's `_absorb()`
where it called `data()`: a project that keeps an edited copy of
`EntityBase.fragment.ts` or `EntityBase.fragment.js` in its `.sdk/src/cmp/`
takes this release's change to it, or every `list` fails with
`ent._absorb is not a function`.

### Expect a `py-data` frame to hold one page of entities at a time

A `py-data` frame accessor fetches every page of a `list` before it builds
the frame. `drain`, in `<name>_data/fetch.py`, kept the entities of every page
until the last page came, and the frame read their records at the end. It now
reads each page's records as the page comes, and lets that page's entities go
before it asks for the next. With `limit`, it reads only the records the
frame keeps. `drain` now returns plain records where it returned entities,
and the frame holds the same rows as before. Each record's `GetData` hook
fires as its page comes, not after the last page, and still fires once for
each record the frame keeps.

For a frame of 10 pages of 1,000 records of about 150 bytes each, the
process's peak resident size is 97 MB where it was 117 MB, and for 10 pages
of 10,000 records it is 203 MB where it was 514 MB. With this release's
change to the `py` SDK as well, those figures are 88 MB and 170 MB.

A project that keeps an edited copy of `fetch.py` in its `.sdk/tm/py-data/pkg/`
takes this release's change to it, or its frames keep every page's entities.
Code of the project's own that calls `drain` and reads an entity from what it
returns reads a plain record, the one the entity's `data_get()` returned.

### Expect the `log` feature to build no record for a line its level leaves out

With the `log` feature on, a `ts`, `js` or `go` SDK built the record of each
hook, a cleaned copy of the call's operation, spec and context, before the
logger applied its level. A line the level left out still cost the copy, at
every pipeline hook and three times for each record a `list` returns. The
feature now asks the logger first, and builds nothing for a level that is
off. Over a `list` of 50 records at `warn`, the feature called `clean` 312
times in `ts` and `js` and 156 times in `go`, and now makes no call to it. A
line the logger writes is the line it wrote before.

The built-in logger answers from the `level` option, by the same comparison
that picks the lines it writes. In `ts` and `js` a logger passed as the
`logger` option is asked through its `isLevelEnabled` method, which a pino
logger has. Without one, the feature reads the `level` the logger exposes,
where that is `trace`, `debug`, `info`, `warn`, `error`, `fatal`, or
`silent`. A logger with neither, or with another `level`, is called for every
record, as before, and so is one whose `isLevelEnabled` or `level` throws, or
whose `isLevelEnabled` answers anything but `false`. In `go` the feature asks
the `*slog.Logger`'s handler through `Enabled`, which `slog` already asked
before it wrote, so a handler now answers twice for each line written.

Nothing changes for a caller unless the caller's own logger reports a level as
off and still relied on being handed the records of that level. A `ts` or
`js` logger whose `isLevelEnabled` answers `false`, or whose `level` leaves
the level out, is no longer handed them: one that counted or kept them at
that level counts or keeps none. A `go` handler that answers `false` was never
handed them.

A project that keeps an edited copy of `LogFeature.ts`, `LogFeature.js` or
`log_feature.go` in its `.sdk/tm/` takes this release's change to it, or its
SDK keeps building every record.

### Expect a listed record in a `go`, `csharp` or `swift` SDK to hold the client's own utility

A `list` operation makes one entity for each record. In a `go`, `csharp` or
`swift` SDK each entity now holds the client's own `Utility`, the one its
context already held. It held a copy, an object of more than 30 members that
the client's `GetUtility()` (`getUtility()` in `swift`) made for each record.
A context now makes a `Control` and a `Meta` map only where it does not take
its base's, and in `csharp` its `Opmap` too. An entity's context takes them
all, so it makes none of them, where it made each and then dropped it for its
base's. A `csharp` or `swift` context also no longer makes a `Data`,
`Reqdata`, `Match` or `Reqmatch` map that its constructor then replaces.
These names are in lower case in `swift`.

A context still makes its `Out`, `Data`, `Reqdata`, `Match` and `Reqmatch`
maps when it is made. A hook on an entity's context, such as
`PostConstructEntity`, may write to any of these fields, and in Go a write to
a map that was never made panics. The hooks fire as before:
`PostConstructEntity`, `SetData` and `GetData` once for each record.

For a `list` of 10,000 records of about 160 bytes each, from a transport that
holds the body in memory, a program that keeps the entities measures as
follows. The live heap is the heap in use while the program holds the
entities, the resident peak is the highest resident size of the process, and
the last column is what the `list` allocates for each record.

| Target | Live heap | Resident peak | Allocated per record |
| --- | --- | --- | --- |
| `go` | 18.5 MB, was 22.2 MB | about 44 MB, was 48 MB | 5.8 KB, was 6.3 KB |
| `csharp` | 32.7 MB, was 36.5 MB | about 105 MB, was 109 MB | 8.4 KB, was 10.2 KB |
| `swift` | 25.1 MB, was 31.0 MB | about 67 MB, was 73 MB | 8.7 KB, was 9.7 KB |

An entity now uses a member that is set on the client's own utility after the
entity was made, such as the `FeatureHook` that a test sets on the utility of
the client's root context. It used the member its copy held when it was made.
A request already went through the client's `Fetcher`, which the request step
reads from the call's context. `GetUtility()` still returns a copy, and a
member set on that copy reaches no entity. A `csharp` entity's `utility` field
is protected: a member that a project's own entity subclass sets on it now
reaches every entity of the client, as one set on its context's `Utility`
already did.

A project that keeps an edited copy of the entity fragment
(`Entity.fragment.go`, `EntityBase.fragment.cs` or
`EntityBase.fragment.swift`) in its `.sdk/src/cmp/<target>/fragment/`, or of
the context template (`core/context.go`, `core/Context.cs` or
`Sources/ProjectNameSDK/core/Context.swift`) in its `.sdk/tm/<target>/`,
takes this release's change to it, or its SDK keeps the old cost.

### Expect a listed record in a `java`, `kotlin`, `scala` or `clojure` SDK to hold the client's own utility

A `list` operation makes one entity for each record. In a `java`, `kotlin` or
`scala` SDK each entity now holds the client's own `Utility`, the one its
context already held. It held a copy, an object of 36 or 37 members, among
them one or two maps, that the client's `getUtility()` made for each record.
A context now makes a `Control` and a `meta` map only where it does not take
its base's. An entity's context takes both, so it makes neither, where it
made each and then dropped it for its base's. A `kotlin` context also no
longer makes a `data`, `reqdata`, `match` or `reqmatch` map that its
constructor then replaces.

A `clojure` entity now holds the client's own utility atom as its
`:_utility`. It held a copy that `get-utility` made for each record: a new
atom over the utility map, with its own clone of the map's `custom` map. A
`clojure` context already made no control or `meta` that it took from its
base, and is unchanged.

A context still makes its `out`, `data`, `reqdata`, `match` and `reqmatch`
maps when it is made. A hook on an entity's context, such as
`PostConstructEntity`, may write to any of these fields. In `java` and
`scala` a write to a field that holds no map throws a
`NullPointerException`, and in `kotlin` each of these fields is typed to hold
one. The hooks fire as before: `PostConstructEntity`, `SetData` and
`GetData` once for each record. A `clojure` `list` reads no record's data
back, so it fires `PostConstructEntity` and `SetData` once for each record,
and no `GetData`.

For a `list` of 10,000 records of about 160 bytes each, from a transport that
holds the body in memory, a program that keeps the entities measures as
follows on a JVM run with `-Xmx1g -XX:+UseSerialGC`. The live heap is the
heap in use after a full collection while the program holds the entities, and
the last column is what the `list` allocates for each record.

| Target | Live heap | Allocated per record |
| --- | --- | --- |
| `java` | 21.4 MB, was 24.3 MB | 5.8 KB, was 6.3 KB |
| `kotlin` | 21.5 MB, was 24.4 MB | 5.7 KB, was 6.6 KB |
| `scala` | 22.6 MB, was 24.8 MB | 5.9 KB, was 6.3 KB |
| `clojure` | 54.6 MB, was 58.3 MB | 23.2 KB, was 23.7 KB |

The resident peak of the process moves less than the JIT compiler moves it
from one run to the next, which is between 115 and 191 MB before and after,
and between 226 and 251 MB in `clojure`. With the C1 compiler alone, which
moves it little, a `java` program peaks at 96.2 to 97.3 MB, where it peaked
at 97.6 to 98.4 MB, a `scala` one at 106.1 to 106.4 MB, where it peaked at
107.3 to 107.4 MB, and a `clojure` one at 175.9 to 176.5 MB, where it peaked
at 180.8 to 181.9 MB. A `kotlin` program's peak does not move: it is 101.9 to
103.3 MB, where it was 102.8 to 103.0 MB.

An entity now uses a member that is set on the client's own utility after the
entity was made, such as the `featureHook` that a test sets on the utility of
the client's root context. It used the member its copy held when it was made.
A request already went through the client's `fetcher`, which the request step
reads from the call's context. `getUtility()` still returns a copy, and a
member set on that copy reaches no entity. An entity's `utility` field is
protected: a member that a project's own entity subclass sets on it now
reaches every entity of the client, as one set on its context's `utility`
already did.

Nothing in a `clojure` SDK reads an entity's `:_utility`: its hooks and
operations already went through its context's `:utility`, the client's own
atom. A `swap!` that a project makes on an entity's `:_utility` now reaches
every entity of the client, as one on its context's `:utility` already did,
and `get-utility` still returns a copy.

A project that keeps an edited copy of the entity fragment
(`EntityBase.fragment.java`, `EntityBase.fragment.kt`,
`EntityBase.fragment.scala` or `Entity.fragment.clj`) in its
`.sdk/src/cmp/<target>/fragment/`, or of the context template
(`core/Context.java`, `core/Context.kt` or `core/Context.scala`) in its
`.sdk/tm/<target>/`, takes this release's change to it, or its SDK keeps the
old cost.

### Catch a refused option as the SDK's error in `rb`, `php` and `perl`

An `rb`, `php` or `perl` client given an option at a path the model has
moved it from is refused with `option_moved`, naming the path the option is
set at now. One given a retired option is refused with `option_retired`,
giving the reason the model records. 4.75.0 refused both as keys the spec
does not hold, with `Unexpected keys at field <root>`: in `rb` as a
`RuntimeError`, in `php` as an `Exception` and in `perl` as a message. The
new refusals are the SDK's own error in all three, so an `rb` test that
expects `RuntimeError` for them expects the SDK's error class instead. In
`php` that class extends `Exception`, and in `perl` the error reads as its
message, so a test there that catches the old type still catches the new
one. Any other invalid option is refused as in 4.75.0.

### Expect a refusal where an `rb`, `php` or `perl` option is required

Where the project's model marks an option `required`, an `rb`, `php` or
`perl` client made without it is refused with `option_required`, naming its
path, unless the client is in test mode. 4.75.0 did not read the mark in
these three. As in `ts`, `js`, `go`, `py` and `java`, the mark is not read
on an option a declared security scheme authenticates with.

### Read `rb`, `php` and `perl` options without `__derived__`

`options_map` on an `rb` client and `options_map()` on a `php` or `perl`
one no longer carry `__derived__`, which held the values construction
derives. Nor do the options each client holds: `client.options` in `rb`,
`$client->options` in `php` and `$client->{options}` in `perl`. A hook or
component reads those values through the accessor, by the entries of
`DERIVED`, as [the API reference](../reference/api.md#options-in-a-template)
describes. Where the API declares a scheme and auth is on, the options hold
the name of the scheme the client uses at `auth.scheme`, as in `ts`; 4.75.0
recorded it only where the options already held an `auth` map. The
generated `prepare_auth.rb` no longer defines `OPTION_APIKEY`,
`OPTION_SECRET` and `NOT_FOUND`, and its `own_spelled?`, `credential_mark`
and `signing_format` take the call's context in place of an options map.

### Build another client for other options

A `py` client reads each option once, when it is built, and 4.69.0 said
that a change written into the map `client.options` holds reaches no
request. A change written inside one of the maps it holds, such as a header
added to its `headers`, still reached every later request, since the client
read that same map. `client.options` now holds a copy made when the client
is built, and `options_map()` copies the map the client reads, so it no
longer shows a change written into `client.options`.

An `rb`, `php` or `perl` client now reads each option once as well. The
options it holds are a copy made when it is built, so a change written into
them at any depth, or a new map assigned in their place, reaches no
request, and `options_map` copies the map the client reads. In 4.75.0, an
`rb` client read the map `client.options` holds on every call, so a change
written into it reached later requests. A header added to a `php` client's
options reached every later request, a new `base` reached `direct()`
alone, and a new map assigned in their place could stop `direct()` with an
error. A header added to a `perl` client's options, or a new `base`,
reached every later request, and a new map assigned in their place sent its
headers and made `direct()` refuse each call. A feature's `init` now
receives a copy of its options in `rb` and `perl`, as in `php`, so a write
into that map leaves the client's options as they were. Build another
client for other options, or give one call its own headers, as the next
section describes.

### Give one `rb`, `php` or `perl` call its own headers

An entity operation of an `rb`, `php` or `perl` client takes `headers` in
its control, for that call alone, as
[the API reference](../reference/api.md#a-calls-headers) describes. A header
given as `nil` in `rb`, `null` in `php` or `undef` in `perl` is removed from
that call. 4.75.0 ignored a `headers` key in such a control, so a call that
passed one now sends those headers.

### Switch auth off in `php` and `perl` without the `hmac` feature

Where the scheme a client uses signs each request and the `hmac` feature is
not active, a `php` or `perl` client with auth switched off was refused
with `hmac_inactive` in 4.75.0, although with auth off it signs nothing. It
is now built, as a `ts`, `js`, `go`, `py`, `java` or `rb` client already
was. A test that expects that refusal expects a client instead.

### Move an option for `rb`, `php` and `perl` as well

A project's model can move an option to another `path`, and an `rb`, `php`
or `perl` client reads it there. Generation warns of a move, as
`option-unread`, only for the targets that still read each option at the
generator's path. A feature, hook or component of the project's own reads a
moved option at its new path where it reads the option through the accessor
[the API reference](../reference/api.md#options-in-a-template) describes.

### Let the upgrade add each target's language module

Each bundled target gains `src/cmp/<lang>/Language_<lang>.ts`, and each SDK
target `src/cmp/<lang>/Wording_<lang>.ts` beside it. The first states the
language as the generator needs it: its type names, string literals,
reserved words, the spelling of an example call,
the name and install line of its package, and its build and test commands.
The second holds the per-language text of the README sections that every
target shares. `target add` installs both, and the safe path runs it. The
[project layout reference](../reference/project-layout.md#the-language-module)
lists each part and how it reads when a module leaves it out.

A target whose copies predate 4.76.0 has neither file and generates as
before: the generator reads such a target as it read its origin in 4.75.0.
The same holds for a packaged target that has not moved yet.

### Pass the language where a helper took its name

A helper that took a language's name takes the target's `LANG`, which the
language module exports:

```ts
import { LANG } from './Language_go'

canonToType(field.type, LANG)
```

The helpers are `canonToType`, `sourceString`, `stringLiteral`,
`templateSafe`, `isReservedName`, `safeVarName`, `exampleVarName`,
`fileExampleVarName`, `entityListVar`, `litFor`, `litPair`, `litString`,
`matchArg`, `listMatchArg`, `dataArg`, `primaryOpCall`, `seededList`,
`exampleParts`, `packageName` and `warnEntityTypeCollisions`. A bundled
language's name is still accepted, so a component copied from an earlier
release compiles and generates as it did. A shared component loads a
target's module with `targetLanguage(ctx$, target)` and its wording with
`targetWording(ctx$, target)`.

The helpers named for one language (`goModule`, `tsTypeName`, `luaKey`,
`javaMap` and the rest) are still exported for a component copied from an
earlier release. The bundled targets no longer import them: each defines
its own in its language module, built on `typeNames`, `safeNames`,
`entityNames`, `matchTypeNames` and `constructorNames`.

### Give a target of your own a language module

A target of the project's own, or of a package, states its language the
same way. Without a module it reads the neutral form of every part, as it
did before: no reserved words, no type names, JSON literals in an example.
Write `src/cmp/<name>/Language_<name>.ts` with the parts the target needs,
then pass its `LANG` to the helpers:

```ts
import type { Language } from '@voxgig/sdkgen'

const LANG: Language = {
  name: 'wtest',
  fence: 'wt',
  type: { canon: { STRING: 'text', INTEGER: 'int' }, any: 'value' },
}

export { LANG }
```

An alias takes its origin's modules with the rest of its components, under
its own name. An alias of `ts` now avoids the name `console` in an example,
as `ts` does: it writes `const console_ = client.Console()`.

### Set `docs_order` only to change the order

`main.kit.config.docs_order` is empty by default, where it listed six
languages before. With an empty list each target's own rank decides, and
the six bundled languages that were listed carry ranks that give the same
order, so the generated documents do not change. A project that sets the
list keeps its order. A project that set it to an empty list to list its
languages in no order now gets the rank order.

### Declare the Go module slots in the Go targets' own models

The base model no longer declares `module.path`, `module.package` and
`module.goversion`. The model files of `go`, `go-cli` and `go-mcp` declare
them. A project sets them as before, and a copy of one of those model files
from an earlier release reads an unset slot as empty, which is what its
default was.

### Expect four changed lines in the root documents

- The root `Makefile` gives an example of overriding a vault alias. It
  named `deploy-ts` and `NPM_ALIAS` in every project, and so named a recipe
  that a project with no `ts` target does not have. It now names the first
  target of the project and an alias that target's recipe reads.
- The root guide for agents lists the placeholder `GOMODULE` only in a
  project with a `go`, `go-cli` or `go-mcp` target.
- The `add-target` line of that guide gives the project's own targets as
  the example, where it gave seven fixed names.
- The model-language table in the same guide shows a reference with a
  neutral example.

A target's install section names its registry by the spelling its language
module gives. A registry the module does not list is printed as the model
names it.

### Read placeholders from the target in a package's suite

`PLACEHOLDERS`, which the test kit exports, no longer lists `GOMODULE`.
`generateInto` still reports it in `leaks` for a target whose language
module declares it under `placeholders`, as the three Go targets do. A
target with a token of its own declares it the same way, and `leaks` then
covers it. `textGuard` takes its rule about a copied `console` call as the
`reference` option, and applies that rule when the caller gives none.

### Know which generated files change in 4.76.0

Every project's root `Makefile` and root guide for agents change as
[Expect four changed lines in the root documents](#expect-four-changed-lines-in-the-root-documents)
says. The files of each target change as follows.

| Target | File | What changes |
| --- | --- | --- |
| `java` | `core/Config.java` and `core/Schema.java` | The config and the schemas are appended in pieces of up to 20,000 bytes of JSON, not a line at a time. |
| `kotlin` | `core/Config.kt` and `core/Schema.kt` | The same. |
| `scala` | `core/Config.scala` and `core/Schema.scala` | The same. |
| `clojure` | `src/sdk/config.clj` | A literal config too large for one method is built by private functions that `make-config` calls. |
| `go` | `test/setup_test.go` | New: the setup every entity and direct test calls. |
| `go` | `test/<entity>_entity_test.go`, `test/<entity>_direct_test.go` | Each setup function passes the entity's own values to the shared setup, and each file imports only what its tests use. |
| `go-mcp` | `tools.go`, `files.go` | A tool marshals its answer once, and copies no record after `Data()`. |
| `swift` | `Sources/<Name>Sdk/utility/Fetcher.swift` | A response's bytes are released before its text is parsed. |
| `rb` | `test/readme_examples_test.rb` | Checks each Ruby block's syntax inside the test process, and starts `ruby -c` only on a Ruby without `RubyVM`. |
| `ocaml` | `Makefile` | Compiles each module once, and links the test executables from the compiled modules. |
| `ocaml` | `sdk_config.ml` | Adds `shared_config ()`, the config every client of the process shares. |
| `ocaml` | `sdk_client.ml` | The constructors pass `Sdk_config.shared_config ()`. |
| `ocaml` | `sdk_features.ml` | The `test` feature's mock reads a copy of a point's arguments. |
| `ocaml` | `test/t_construction.ml` and `test/t_main.ml` | Test that clients share one config, and that the suite leaves it as built. |
| `java` | `core/<Name>Types.java` | A type of more than 254 fields is a class of public fields, not a record. |
| `kotlin` | `core/<Name>Types.kt` | A type of more than 245 fields is a class of `var` properties, not a data class. |
| `scala` | `core/<Name>Types.scala` | A type of more than 254 fields is a class of `var` fields, not a case class. |
| `clojure` | `test/sdk/gentest.clj` | Each entity's checks are in a private function, `run-<entity>`, that `run` calls. |
| `clojure` | `src/sdk/config.clj` and `src/sdk/client.clj` | `shared-config` returns the one config that `make-sdk` gives every client. |
| `clojure` | `src/sdk/features.clj` | The `test` feature reads a point's required parameters from a copy. |
| `clojure` | `test/sdk/test/construction.clj` and `test/sdk/test_runner.clj` | The tests check that clients share the config, and that no test changes it. |
| `java` | `test/<Entity>EntityTest.java`, `test/CleanTest.java`, `test/FeatureHarness.java` and `test/FeatureCorpusTest.java` | The tests read the shared config, where they built a fresh one. |
| `kotlin` | `test/FeatureHarness.kt` | The same. |
| `csharp` | `test/FeatureHarness.cs` | The same. |
| `java` | `utility/Json.java` and `core/Config.java` | `Json.parseModel` holds each distinct key once, and `makeConfig` parses with it. |
| `kotlin` | `utility/Json.kt` and `core/Config.kt` | The same. |
| `scala` | `utility/Json.java` and `core/Config.scala` | The same. |
| `zig` | `build.zig` | The `test` step builds one artifact for the suites that need little memory, and one for each other suite. |
| `zig` | `test/sdk_test.zig` | New: imports the suites that share that artifact. |
| `ts` | `src/utility/MakeFetchDefUtility.ts`, `test/utility/PrimaryUtility.test.ts`, `test/feature/harness.ts` | A JSON request body is written without indentation, and the tests expect it so. |
| `js` | `src/utility/MakeFetchDefUtility.js`, `test/utility/PrimaryUtility.test.js`, `test/feature/harness.js` | The same. |
| `py` | `<name>_sdk/utility/media.py`, `test/test_primary_utility.py`, `test/feature_harness.py` | The same. |
| `rb` | `utility/media.rb`, `test/primary_utility_test.rb` | The same. |
| `php` | `utility/Media.php`, `test/PrimaryUtilityTest.php` | The same. |
| `lua` | `utility/media.lua`, `test/primary_utility_test.lua`, `test/feature_test.lua` | The same. |
| `perl` | `utility/media.pm`, `t/primary_utility.t`, `t/feature.t` | The same. |
| `go` | `utility/media.go`, `test/primary_utility_test.go` | The same. |
| `java` | `utility/Media.java`, `test/PrimaryUtilityTest.java`, `test/FeatureHarness.java` | The same. |
| `kotlin` | `utility/Media.kt`, `test/PrimaryUtilityTest.kt`, `test/FeatureHarness.kt` | The same. |
| `scala` | `utility/Media.scala`, `sdktest/SdkTestMain.scala` | The same. |
| `csharp` | `utility/Media.cs`, `test/PrimaryUtilityTest.cs`, `test/FeatureHarness.cs` | The same. |
| `clojure` | `src/sdk/core.clj`, `test/sdk/test/primary.clj`, `test/sdk/test/feature.clj` | The same. |
| `rust` | `utility/make_fetch_def.rs`, `tests/primary_utility_test.rs`, `tests/common/mod.rs` | The same. |
| `c` | `utility/make_fetch_def.c`, `tests/primary_utility_test.c`, `tests/feature_harness.h` | The same. |
| `elixir` | `lib/<name>/make_fetch_def.ex`, `test/pipeline_test.exs`, `test/support/feature_harness.ex` | The same. |
| `ocaml` | `sdk_make_fetch_def.ml`, `test/t_pipeline.ml`, `test/harness.ml` | The same. |
| `cpp` | `test/primary_utility_test.cpp` | Tests that a JSON request body is written without indentation, as it already was. |
| `rust` | `feature/hmac.rs` | The `hmac` feature signs a body that is not yet text as JSON without indentation. |
| `ocaml` | `feature/hmac_feature.ml` | The same. |
| `c` | `feature/hmac.c`, `utility/http.c` | The `hmac` feature and the transport write a body that is not yet text as JSON without indentation. |
| `perl` | `feature/secrets_feature.pm`, `t/feature/secrets/secrets.t` | The `secrets` feature's token exchange writes its JSON body without indentation. |
| `ocaml` | `feature/secrets_feature.ml`, `test/feature/secrets/t_secrets.ml` | The same. |
| `rust` | `core/context.rs` | The context holds its client as a `ClientRef`, read through `ctx.client()`, and a request through a context past its client fails with `client_freed`. |
| `rust` | `core/sdk.rs` | The root context holds the client weakly. |
| `rust` | `utility/fetcher.rs`, `utility/transfer.rs`, `utility/prepare_headers.rs`, `utility/prepare_auth.rs`, `utility/feature_add.rs`, `utility/feature_hook.rs`, and `feature/test.rs`, `feature/hmac.rs`, `feature/binary.rs` and `feature/secrets.rs` where the project has the feature | Each reads the client through `ctx.client()`. |
| `rust` | `tests/client_lifetime_test.rs` | New: a client is freed with its features, and a context past its client sends nothing. |
| `rust` | `tests/entity/<entity>_entity_test.rs` | The freed case runs under the `streaming` feature where the project has it, and checks that an entity keeps its client and that the client goes with the last entity. |
| `rust` | `tests/common/mod.rs`, `tests/construction_test.rs`, `tests/primary_utility_test.rs` | They give a context its client in its `CtxSpec`. |
| `swift` | `Sources/<Name>Sdk/core/Context.swift`, `Sources/<Name>Sdk/core/<Name>SDK.swift` | The root context holds the client weakly. |
| `swift` | `Sources/<Name>Sdk/core/<Name>Error.swift` | An error holds its context weakly. |
| `swift` | `Sources/<Name>Sdk/utility/Fetcher.swift` | A request through a context past its client fails with `client_freed`. |
| `swift` | `Sources/<Name>Sdk/utility/Prepare.swift`, `Sources/<Name>Sdk/utility/PrepareAuth.swift`, `Sources/<Name>Sdk/utility/Feature.swift` | A context past its client reads its own options and reaches no feature. |
| `swift` | each feature's file in `Sources/<Name>Sdk/feature/` but `BinaryFeature.swift` | The feature holds its client weakly; `SecretsFeature.swift` also its root context, and `StreamingFeature.swift` its result. |
| `swift` | `Tests/<Name>SdkTests/ClientLifetimeTest.swift` | New: a client is freed with its features, a context past its client sends nothing, and an abandoned attempt keeps its client until it ends. |
| `swift` | `Tests/<Name>SdkTests/<Entity>EntityTest.swift` | The freed case as in `rust`. |
| `rust` | `README.md` | A section, Clients and threads, says what each thread that makes a client holds. |
| `rust` | `REFERENCE.md` | The same, under Threads. |
| `ts` | `src/Context.ts` | `out`, `data`, `reqdata`, `match`, `reqmatch` and `current` are made when first read. |
| `ts` | `src/<Name>EntityBase.ts` | An entity holds the client's utility, and `_absorb()` takes a listed record without the copy that `data()` returns. |
| `ts` | `src/utility/MakeResultUtility.ts` | A listed record goes to its entity through `_absorb()`. |
| `ts` | `test/pipeline.test.ts` | Tests that each listed record is one entity on the client's utility, with each hook once and one copy of the record, that an entity's context makes its maps when first read, and that an entity uses a utility member set after it was made. |
| `js` | `src/Context.js`, `src/<Name>EntityBase.js`, `src/utility/MakeResultUtility.js` and `test/pipeline.test.js` | The same. |
| `py` | `<name>_sdk/core/context.py` | `out`, `data`, `reqdata`, `match` and `reqmatch` are made when first read. |
| `py` | `<name>_sdk/entity/<entity>_entity.py` | An entity holds the client's utility, not a copy. |
| `py` | `test/test_pipeline.py` | The tests of `ts`, without the count of copies. |
| `rb` | `core/context.rb`, `entity/<entity>_entity.rb` and `test/pipeline_test.rb` | The same as in `py`. |
| `lua` | `core/context.lua`, `entity/<entity>_entity.lua` and `test/pipeline_test.lua` | The same as in `py`. |
| `php` | `entity/<entity>_entity.php` | An entity holds the client's utility, not a copy. |
| `php` | `test/PipelineTest.php` | Tests that each listed record is one entity on the client's utility, with each hook once, and that an entity uses a utility member set after it was made. |
| `perl` | `entity/<entity>_entity.pm` and `t/pipeline.t` | The same as in `php`. |
| `py-data` | `<name>_data/fetch.py` | `drain` reads each page into plain records before it fetches the next, and reads only the records a `limit` keeps. |
| `py-data` | `test/test_fetch.py` | Tests that a page's items are let go before the next page is fetched, and that a `limit` reads only the records it keeps. |
| `ts` | `src/feature/log/LogFeature.ts` | The feature asks the logger whether a level is on before it builds a record, and the built-in logger answers through `isLevelEnabled`. |
| `js` | `src/feature/log/LogFeature.js` | The same. |
| `go` | `feature/log_feature.go` | The feature asks the logger's handler whether a level is on before it builds a record. |
| `go` | `entity/<entity>_entity.go` | An entity holds the client's utility, not a copy. |
| `go` | `core/context.go` | A context makes a `Control` and a `Meta` map only where it does not take its base's. |
| `go` | `test/pipeline_test.go` | Tests that each listed record is one entity on the client's utility, with each hook once, that an entity uses a utility member set after it was made, and that a context makes no control or meta that it takes from its base. |
| `csharp` | `core/<Name>EntityBase.cs` | An entity holds the client's utility, not a copy. |
| `csharp` | `core/Context.cs` | A context makes a `Control`, a `Meta` map and an `Opmap` only where it does not take its base's, and its `Data`, `Reqdata`, `Match` and `Reqmatch` maps once. |
| `csharp` | `core/Utility.cs` | A comment only. |
| `csharp` | `test/PipelineTest.cs` | The tests of `go`, with the op map among what a context takes from its base. |
| `swift` | `Sources/<Name>Sdk/core/<Name>EntityBase.swift` | An entity holds the client's utility, not a copy. |
| `swift` | `Sources/<Name>Sdk/core/Context.swift` | A context makes a `Control` and a `Meta` map only where it does not take its base's, and its `Data`, `Reqdata`, `Match` and `Reqmatch` maps once. |
| `swift` | `Sources/<Name>Sdk/core/Utility.swift` | A comment only. |
| `swift` | `Tests/<Name>SdkTests/PipelineTest.swift` | Tests that each listed record is one entity on the client's utility, with each hook once, and that an entity uses a utility member set after it was made. |
| `java` | `entity/EntityBase.java` | An entity holds the client's utility, not a copy. |
| `java` | `core/Context.java` | A context makes a `Control` and a `meta` map only where it does not take its base's. |
| `java` | `test/PipelineTest.java` | Tests that each listed record is one entity on the client's utility, with each hook once, that an entity uses a utility member set after it was made, and that a context makes no control or meta that it takes from its base. |
| `kotlin` | `entity/EntityBase.kt` | An entity holds the client's utility, not a copy. |
| `kotlin` | `core/Context.kt` | A context makes a `Control` and a `meta` map only where it does not take its base's, and its `data`, `reqdata`, `match` and `reqmatch` maps once. |
| `kotlin` | `test/PipelineTest.kt` | The tests of `java`, where a context makes its own control from a `ctrl` map, and its own meta for want of a base. |
| `scala` | `entity/EntityBase.scala` | An entity holds the client's utility, not a copy. |
| `scala` | `core/Context.scala` | A context makes a `Control` and a `meta` map only where it does not take its base's. |
| `scala` | `sdktest/SdkTestMain.scala` | The tests of `java`, as the `listedRecord`, `utilityMemberSetLater` and `contextTakesBase` suites. |
| `clojure` | `src/sdk/entity/<entity>.clj` | An entity holds the client's utility, not a copy. |
| `clojure` | `src/sdk/core.clj` | A comment only. |
| `clojure` | `test/sdk/test/pipeline.clj` | Tests that each listed record is one entity on the client's utility, with `PostConstructEntity` and `SetData` once each. |
| `rb` | `utility/option.rb` | New: the accessor every read of an option goes through, over the table construction builds. |
| `rb` | `<Name>_sdk.rb`, `schema.rb`, `utility/make_options.rb` and `utility/feature_init.rb` | Construction builds the table from the option records `schema.rb` now carries, refuses a moved, retired or missing required option, and keeps the map it reads; `client.options` is a copy, and a feature's `init` receives a copy of its options. |
| `rb` | `core/context.rb`, `core/control.rb` and `utility/prepare_headers.rb` | An operation's control takes `headers` for that call alone. |
| `rb` | `config.rb` | Written as data, not a literal, where the project's model moves a default the config holds or switches one off. |
| `rb` | `utility/prepare_auth.rb` and the other files under `utility/` and `feature/` that read an option | Each reads it through the accessor, at the option's path. |
| `rb` | The tests under `test/` | Test the refusals, a call's headers, and that a write into the options reaches no request, and set each option at its path. |
| `php` | `utility/Option.php` | New: the accessor, as in `rb`. |
| `php` | `<name>_sdk.php`, `schema.php`, `utility/MakeOptions.php` and `utility/FeatureInit.php` | The same as in `rb`, with `$client->options` the copy, and `hmac_inactive` refused only while auth is on. |
| `php` | `core/Context.php`, `core/Control.php` and `utility/PrepareHeaders.php` | The same as in `rb`. |
| `php` | `config.php` | The same as in `rb`. |
| `php` | `utility/PrepareAuth.php` and the other files under `utility/` and `feature/` that read an option | The same as in `rb`. |
| `php` | The tests under `test/` | The same as in `rb`. |
| `perl` | `utility/option.pm` | New: the accessor, as in `rb`. |
| `perl` | `lib/<Name>SDK.pm`, `schema.pm`, `utility/make_options.pm` and `utility/feature_init.pm` | The same as in `php`, with `$client->{options}` the copy. |
| `perl` | `core/context.pm`, `core/control.pm` and `utility/prepare_headers.pm` | The same as in `rb`. |
| `perl` | `utility/prepare_auth.pm` and the other files under `utility/` and `feature/` that read an option | The same as in `rb`. |
| `perl` | The tests under `t/` | The same as in `rb`. |
| `py` | `<name>_sdk/__init__.py` | `client.options` is a copy made at construction, and `options_map()` copies the map the client reads. |
| `py` | `test/test_construction.py` | Tests that a write into the options after construction reaches no request. |
| `py` | `<name>_sdk/utility/make_url.py` | The query helpers pass `mypy --strict`; what they send is unchanged. |
| `ocaml` | `sdk_helpers.ml` | The default clock is `Unix.gettimeofday`, where it was `Sys.time`. |
| `ocaml` | `sdk_features.ml` | The `retry` feature reads a `Retry-After` date against the clock. |
| `ocaml` | `sdk_transfer.ml` | A comment names the clock. |
| `ocaml` | `Makefile` | Links `unix.cma` into every program, and puts `-I +unix` in `INC`. |
| `ocaml` | `README.md` | The install section names the `unix` library. |
| `ocaml` | `test/t_feature.ml` | A `timeout` case with no `now` option, and a `retry` case with a `Retry-After` date. |
| `ocaml` | `feature/binary/BinaryFeature.ml` and `feature/binary/BinarySession.ml`, where the project has the `binary` feature | The progress interval reads the clock. |
| `ocaml` | `test/feature/binary/binary_test.ml`, where the project has the `binary` feature | Case `H47`. |

## Upgrade to 4.77.0

4.77.0 makes an `ocaml` SDK wait when its `retry`, `ratelimit` or `netsim`
feature asks it to and no `sleep` option is given, as every other target
waits, lets a `go` client stream from several goroutines at once, and keeps a
test-mode client from writing into the config that the clients of a process
share, in each target named for it below. None of the three changes anything
an application calls, but a test that counted on no wait now takes as long as
each delay: read
[Expect the `ocaml` SDK to wait without a `sleep` option](#expect-the-ocaml-sdk-to-wait-without-a-sleep-option).
A `go` hook finds a stream's options only on that stream's own context: read
[Expect a `go` client to stream from several goroutines at once](#expect-a-go-client-to-stream-from-several-goroutines-at-once).
A `go` project with a `TestMain` of its own in `test/` moves its setup into
the new one: read
[Expect a test-mode client to leave the shared config as built](#expect-a-test-mode-client-to-leave-the-shared-config-as-built).

The options table of 4.67.0 reaches the `rust`, `c` and `cpp` targets in
4.77.0, as it reached `rb`, `php` and `perl` in 4.76.0. Construction builds
a table of the options, and the client reads each option once, from the
table, at the path the project's model gives it. The parts from
[Catch a refused `rust`, `c` or `cpp` option by its new code](#catch-a-refused-rust-c-or-cpp-option-by-its-new-code)
to [Move an option for `rust`, `c` and `cpp` as well](#move-an-option-for-rust-c-and-cpp-as-well)
say which words a test of a `rust`, `c` or `cpp` SDK must change. Code of a
project's own changes where it builds a `rust` `Control` that names each of
its fields, or calls a `cpp` helper whose arguments changed.

### Expect the `ocaml` SDK to wait without a `sleep` option

Until 4.77.0 an `ocaml` SDK waited only through a feature's `sleep` option.
Without one, `retry` sent each retry at once, `ratelimit` let every call
through with no wait for a token, and the latency that `netsim` and the
`test` feature's `net` block simulate took no time, nor did a body's `stall`
or the `streaming` feature's `chunkDelay`. Each of those waits now sleeps,
with `Unix.sleepf`, as the other targets sleep by default. A `sleep` option
still replaces the default wherever the SDK read it before.

A cancelled signal ends the default wait of `retry`, `ratelimit` or a
simulated latency within about 10 milliseconds, and the call fails with
`request_aborted`. The SDK sleeps in slices of at most that length and
reads the signal between them, as the `rust`, `c`, `cpp` and `zig` SDKs
do. A wait through a caller's `sleep` reads the signal before and after
it, as before. A body's `stall` and the delay between streamed items read
no signal, as in `ts`.

A test that counted on those waits taking no time now takes as long as each
delay. By default `retry` waits 50 to 100 milliseconds before its first
retry and 100 to 150 before its second, and `ratelimit` spaces calls 200
milliseconds apart once its burst of five is spent. Such a test passes its
own `sleep` option to the feature, or to the `test` feature's `net` block:
a function of the delay in milliseconds that records it or returns at once,
such as `Sdk_helpers.vfunc1 (fun _ -> Noval)`.

Nine cases of the feature suite pin the default, each named for its wait
and ending in `_without_sleep`, among them
`cancel.retry_backoff_without_sleep`, and `ts/test/generatedcompile.test.ts`
runs them in an SDK generated with every feature.

### Expect a `go` client to stream from several goroutines at once

An entity's `Stream` in a `go` SDK wrote the call's options into its
context's `Meta` map, under `stream`. A context takes the meta map of the
context it is made from, so a stream's context held the map of the client's
root context, which every context of the client holds. Each `Stream` call,
on any entity of the client, wrote into that one map. Two goroutines that
streamed on one client at once could stop the program with
`fatal error: concurrent map writes`, which `recover` cannot catch, and
`go test -race` reported a data race inside the SDK. The options of the last
stream also stayed in the client's meta for as long as the client lived.

A stream's context now holds a meta map of its own: a copy of the one it
takes, with the call's options under `stream`. Nothing writes into the map
the client's contexts share. In the generated suite, twenty rounds of eight
goroutines that each stream a `list` once on one client ended with
`fatal error: concurrent map writes`, with and without the race detector,
and now pass under it. The new `TestConcurrentStreams`, in
`test/concurrency_test.go`, checks that, and that each stream's context
carries its own call's options.

A hook that reads `ctx.Meta["stream"]` on a stream's context finds the
call's options there, as before. A hook that read them on another context of
the client, such as that of an operation made after a stream, finds nothing
there now. A value a hook writes into `ctx.Meta` on a stream's context stays
on that context, where it went into the map every context of the client
holds, and a value written into that map after the stream began does not
reach the stream's context. A `meta` map passed in `Stream`'s `args` is
copied, and gains no `stream` entry.

The test defines `streamOptionsHook`, `listStream` and `listStreamer` in the
`test` package. A test of the project's own in that package that defines
one of those names renames it, or the package does not compile. A project
that keeps an edited copy of `Entity.fragment.go` in its
`.sdk/src/cmp/go/fragment/` takes this release's change to it, or its
streams keep writing into the shared map.

### Expect a test-mode client to leave the shared config as built

The `test` feature's mock found the required parameters of an operation
with the struct library's `select`, which marks each child it reads with a
`$KEY` property. Those children were the arguments of a point in the config
that every client of the process shares. So a load, list, create, update,
patch or remove in test mode left `$KEY` entries under the point's
`args.params` and `args.query`, and where test-mode clients ran on parallel
threads, as a project's own tests can, each wrote into maps that the others
were reading. In `go` one client then read a map while another wrote it,
which the runtime ends with a fatal error.

The mock now selects over a copy of the point's arguments, a short list of
small maps. After a test-mode operation the config no longer holds `$KEY`
entries under `point.args`, and nothing else a program reads or calls
changes. Each SDK the change reaches also compares the shared config with a
newly built one after its tests have run test-mode operations, so a write
into it fails the suite. The table below names the files, and where a check
adds a name to the test tree, a test of the project's own that defines the
same name renames it. In `go` a test package can hold one `TestMain`, so a
project with its own in `test/` moves its setup into the new one, in an edited
copy of `test/shared_config_test.go` in its `.sdk/tm/go/`, or its tests do not
compile.

### Catch a refused `rust`, `c` or `cpp` option by its new code

A `rust`, `c` or `cpp` client given an option at a path the model has moved
it from is refused with `option_moved`, naming the path the option is set at
now. One given a retired option is refused with `option_retired`, giving the
reason the model records. 4.76.0 refused both with `options_invalid`, as
keys the spec does not hold. The refusal takes the form it took before: an
`Err` from the `rust` constructor, a `NULL` client with the error set in
`c`, and an `sdk::SdkErrorPtr` thrown in `cpp`. So a test that expects
`options_invalid` for them expects the new code instead. Any other invalid
option is refused with `options_invalid`, as in 4.76.0.

### Expect a refusal where a `rust`, `c` or `cpp` option is required

Where the project's model marks an option `required`, a `rust`, `c` or `cpp`
client made without it is refused with `option_required`, naming its path,
unless the client is in test mode. 4.76.0 did not read the mark in these
three. As in the targets that read the table before them, the mark is not
read on an option a declared security scheme authenticates with.

### Read `rust`, `c` and `cpp` options without `__derived__`

`options_map()` on a `rust` client, `sdk_options_map(client)` in `c` and
`optionsMap()` on a `cpp` client no longer carry `__derived__`, which held
the values construction derives. Nor do the options each client holds: the
root context's `options` in `rust`, and `client->options` in `c` and `cpp`.
A hook or component reads those values through the accessor, by the entries
of `DERIVED`, as [the API reference](../reference/api.md#options-in-a-template)
describes. Where the API declares a scheme and auth is on, the options hold
the name of the scheme the client uses at `auth.scheme`, as in `ts`; 4.76.0
recorded it only where the options already held an `auth` map.

### Build another `rust`, `c` or `cpp` client for other options

A `rust`, `c` or `cpp` client now reads each option once. The options it
holds are a copy made when it is built, so a change written into them at
any depth, or a new map assigned in their place, reaches no request.
`options_map()`, `sdk_options_map(client)` and `optionsMap()` each return a
copy of the map the client reads. In 4.76.0 a `rust` root context shared the
client's map, so a header written inside its `headers` was sent and a
`base` written there was called; a new map assigned in their place reached
no request then either. A `c` client's options, written into or replaced,
reached every later request. A `cpp` client's did too: a header added to
their `headers`, and a new `base`, went out on the next request, the
`secrets` feature read its credential's header, prefix, and secret from them
on each call, and a new map assigned without `allow` made `direct()` refuse
each call. A feature's `init` now receives a map of its own options in all
three, so a key it writes there leaves the client's options as they were.
Build another client for other options, or give one call its own headers,
as the next section describes.

### Give one `rust`, `c` or `cpp` call its own headers

An entity operation of a `rust`, `c` or `cpp` client takes `headers` in its
control, for that call alone, as
[the API reference](../reference/api.md#a-calls-headers) describes. A header
given as `Value::Null` in `rust`, `v_null()` in `c` or `Value(nullptr)` in
`cpp` is removed from that call. 4.76.0 ignored a `headers` key in a `c` or
`cpp` control, so a call that passed one now sends those headers.

The `rust` control is a struct, and `Control` gains a public field,
`headers`, beside `accept` and `signal`. A `Control` built with
`..Default::default()` or `..Control::new()`, as the generated code builds
one, takes the field's empty default. One that names every field stops
compiling until it names `headers: Value::Noval` too.

### Call the `cpp` helpers by their new arguments

A `cpp` SDK still declares `sdk::util::allowed`, which matches a name
against a comma-separated `allow` option, but marks it deprecated, so the
compiler warns of each call. `util::allowSet(list)`, declared in
`utility/option.hpp`, builds the set of names such an option lists, and
`util::allows(set, name)`, declared in `core/types.hpp`, asks it. A hook of
the project's own that calls `util::allowed(list, name)` calls
`util::allows(util::allowSet(list), name)` instead, with the same result.
The `hmac` feature's `HmacFeature::signingFormat` takes the call's context
in place of an options map. It is private to the feature, so only a
project's own copy of `feature/hmac.hpp` calls it, and the compiler names
each such call written for the old argument.

### Move an option for `rust`, `c` and `cpp` as well

A project's model can move an option to another `path`, and a `rust`, `c` or
`cpp` client reads it there. Generation warns of a move, as `option-unread`,
only for the targets that still read each option at the generator's path. A
feature, hook or component of the project's own reads a moved option at its
new path where it reads the option through the accessor
[the API reference](../reference/api.md#options-in-a-template) describes.

### Know which generated files change in 4.77.0

The files of each target change as follows.

| Target | File | What changes |
| --- | --- | --- |
| `ocaml` | `sdk_features.ml` | A wait without a `sleep` option sleeps with `Unix.sleepf`, in slices of at most 10 milliseconds where the call has a signal. |
| `ocaml` | `test/t_feature.ml` | Nine cases of waits without a `sleep` option. |
| `go` | `entity/<entity>_entity.go` | `Stream` gives its context a meta map of its own, with the call's options under `stream`. |
| `go` | `test/concurrency_test.go` | A new test, `TestConcurrentStreams`, streams on one client from several goroutines at once. |
| `go` | `feature/test_feature.go` | The `test` feature's mock selects a point's required parameters from a copy. |
| `go` | `test/shared_config_test.go` | New: a `TestMain` that fails the run where the package's tests changed the shared config, and its helper `configDiff`. |
| `go` | `test/concurrency_testmode_test.go` | New, where an entity's load takes a path parameter: `TestConcurrentTestModeClients` loads it from eight test-mode clients at once. |
| `java` | `feature/TestFeature.java` | The `test` feature's mock selects a point's required parameters from a copy. |
| `java` | `pom.xml` | Surefire runs the test classes in the order their `@Order` annotations give. |
| `java` | `test/SharedConfigTest.java` | New: runs after every other test class, and fails where they changed the shared config. |
| `kotlin` | `feature/TestFeature.kt` | As in `java`. |
| `kotlin` | `build.gradle.kts` | The test task runs the test classes in the order their `@Order` annotations give. |
| `kotlin` | `test/SharedConfigTest.kt` | New: as in `java`. |
| `scala` | `feature/TestFeature.scala` | As in `java`. |
| `scala` | `sdktest/SdkTestSupport.scala` and `sdktest/SdkTestMain.scala` | Each test program fails where its tests changed the shared config. |
| `csharp` | `feature/TestFeature.cs` | As in `java`. |
| `csharp` | `test/SharedConfigTest.cs` | New: `SharedConfigTest`, which fails where the suite changed the shared config, and the assembly's test collection orderer, `SharedConfigLast`, which runs it after every other test collection. An assembly takes one orderer, so a project that sets its own keeps one of the two. |
| `swift` | `Sources/<Name>Sdk/feature/TestFeature.swift` | As in `java`. |
| `swift` | `Tests/<Name>SdkTests/SharedConfigTest.swift` | New: calls each operation in test mode at each of its endpoints, then compares the shared config with a newly built one. |
| `c` | `feature/test.c` | As in `java`; the copy, and what `select` chose from it, are released in `reqd_names`. |
| `c` | `tests/shared_config_test.c` | New: as in `swift`. |
| `cpp` | `feature/test.hpp` | As in `java`. |
| `cpp` | `test/shared_config_test.cpp` | New: as in `swift`. |
| `zig` | `feature/test.zig` | As in `java`. |
| `zig` | `test/generated_test.zig` | A last test loads through a route with a path parameter in test mode, then compares the shared config with a newly built one. |
| `rb` | `feature/test_feature.rb` | As in `java`. |
| `rb` | `test/shared_config_test.rb` | New: fails the run, once every test has finished, where they changed the shared config. |
| `perl` | `feature/test_feature.pm` | As in `java`. |
| `perl` | `t/shared_config.t` | New: as in `swift`. |
| `lua` | `feature/test_feature.lua` | As in `java`. |
| `lua` | `test/shared_config_test.lua` | New: as in `swift`. |
| `elixir` | `lib/<name>/feature/test.ex` | As in `java`. |
| `elixir` | `test/shared_config_test.exs` | New: as in `swift`. |
| `py` | `<name>_sdk/feature/test_feature.py` | As in `java`. |
| `py` | `test/test_shared_config.py` | New: as in `swift`. |
| `ts` | `src/feature/test/TestFeature.ts` | As in `java`. |
| `ts` | `test/sharedconfig.test.ts` | New: as in `swift`. |
| `js` | `src/feature/test/TestFeature.js` | As in `java`. |
| `js` | `test/sharedconfig.test.js` | New: as in `swift`. |
| `rust` | `feature/test.rs` | As in `java`. |
| `rust` | `tests/shared_config_test.rs` | New: as in `swift`. |
| `rust` | `utility/option.rs` | New: the accessor every read of an option goes through, over the table construction builds. |
| `rust` | `core/sdk.rs`, `core/schema.rs`, `utility/make_options.rs` and `utility/feature_init.rs` | Construction builds the table from the option records `core/schema.rs` now carries as `OPTION`, refuses a moved, retired or missing required option, and keeps the map it reads; the root context's `options` are a copy, and a feature's `init` receives a map of its own. |
| `rust` | `core/context.rs`, `core/control.rs` and `utility/prepare_headers.rs` | A context holds the client's table, and an operation's `Control` takes `headers` for that call alone. |
| `rust` | `utility/prepare_auth.rs` and the other files under `utility/` and `feature/` that read an option | Each reads it through the accessor, at the option's path. |
| `rust` | The tests under `tests/` | Test the refusals, a call's headers, and that a write into the options reaches no request, and set each option at its path. |
| `c` | `utility/option.c` | New: the accessor, as in `rust`. |
| `c` | `core/client.c`, `core/schema.c`, `core/sdk.h`, `utility/make_options.c` and `utility/feature_init.c` | The same as in `rust`, with `client->options` the copy. |
| `c` | `core/context.c`, `core/control.c` and `utility/prepare_headers.c` | The same as in `rust`, with the control's `headers` read from the control map. |
| `c` | `core/config.c` | Written as data, not a literal, where the project's model moves a default the config holds or switches one off. |
| `c` | `utility/prepare_auth.c` and the other files under `utility/` and `feature/` that read an option | The same as in `rust`. |
| `c` | The tests under `tests/` | The same as in `rust`. |
| `cpp` | `utility/option.cpp` and `utility/option.hpp` | New: the accessor, as in `rust`. |
| `cpp` | `core/schema.hpp`, `core/types.hpp`, `utility/make_options.cpp` and `utility/feature_init.cpp` | The same as in `rust`, with `client->options` the copy and the control's `headers` read from the control map. |
| `cpp` | `utility/prepare_headers.cpp` | A call's own headers replace the client's of the same name. |
| `cpp` | `utility/prepare_auth.cpp`, `utility/prepare_method.hpp` and the other files under `utility/` and `feature/` that read an option | The same as in `rust`. |
| `cpp` | The tests under `test/` | The same as in `rust`. |
| `cpp` | `README.md`, and the root `README.md` | The quick start reads the key into a variable named `key`. |

## Upgrade to 4.78.0

4.78.0 takes its copies of the `struct`, `omni`, `plugin` and `sekreto`
libraries from a newer checkpoint, and three of the changes reach what an
application sends, reads, or stores. In `ts`, `js`, `py`, `rb` and `php` a
request body's keys now go out in the order the caller gave them, and in
`py`, `rb` and `php` an entity's data keeps the order of the response, as
[Expect a map's keys in the order they arrived](#expect-a-maps-keys-in-the-order-they-arrived)
describes. In `c`, `cpp`, `java`, `kotlin`, `scala`, `lua` and `perl` a JSON
request body now carries every digit of each number, where it rounded some,
as
[Expect every digit of a number in a JSON body](#expect-every-digit-of-a-number-in-a-json-body)
describes. An `elixir` SDK now frees the struct rows each call made, which
breaks a callback that stores what the SDK hands it, as
[Keep what an `elixir` callback stores](#keep-what-an-elixir-callback-stores)
describes. A project with a `haskell` or `lean` target also reads
[Move a `haskell` or `lean` target to the language pack 0.11.0](#move-a-haskell-or-lean-target-to-the-language-pack-0110).

4.78.0 also lets each feature of a `go` client count every request the client
makes at once, from several goroutines. It corrects two things as well. A
feature option that a project's model moves out of its feature takes, at its
new path, the values its feature declares, and a `c` request that outlives
the `timeout` feature's deadline fails with that feature's error, whichever
clock reaches the deadline first. None of the three changes what an
application calls, but a `go` program reads a feature's record once the
requests it describes have returned: read
[Expect a `go` client's features to count requests made at once](#expect-a-go-clients-features-to-count-requests-made-at-once).
A test that caught the `c` transport's own failure for such a request
catches the timeout instead: read
[Catch a lapsed `c` deadline as the feature's timeout](#catch-a-lapsed-c-deadline-as-the-features-timeout).

### Expect a map's keys in the order they arrived

Most vendored files change by their header alone, which names the new
checkpoint. Two changes in content reach what an application sends or
reads: the digits of a number, as
[Expect every digit of a number in a JSON body](#expect-every-digit-of-a-number-in-a-json-body)
describes, and this one: `transform` copies a map whole in the order of its keys, at every depth, where it
sorted them by name. The SDK builds a request body from the caller's data
with `transform`, and in `py`, `rb` and `php` it builds an entity's data
from the response the same way. So the keys now come out in the order the
caller or the server gave them:

| Where | Targets | Keys in 4.77.0 | Keys in 4.78.0 |
| --- | --- | --- | --- |
| The request body of a create called with `{"zeta":1,"alpha":2}` | `ts`, `js`, `py`, `rb`, `php` | `alpha`, then `zeta` | `zeta`, then `alpha` |
| An entity's data from the response `{"z":1,"a":2}` | `py`, `rb`, `php` | `a`, then `z` | `z`, then `a` |

The values are the same. In `ts` and `js` an entity's data already kept
the response's order, and a `perl` SDK still sends its keys sorted. A test
of the project's own that compares a request body, or an entity's data, as
serialized text with its keys in sorted order needs its expected text
reordered, or a comparison that ignores key order.

The table holds the targets checked through a generated SDK for this
release. The same library change is in the `go`, `rust`, `csharp`,
`elixir`, `ocaml`, `clojure` and `scala` copies, so an SDK in one of those
targets shows it wherever its maps keep the order their keys were added in.

The rest of the library change is additions and corrections:

- `struct`'s `validate` gains the `$KEYS`, `$MATCH`, `$CONTAINS`, `$UNIQUE`,
  `$IF` and `$DEFS` commands in every target.
- `struct`'s `select` reads the `$KEY` tag as the record's alone: a map
  inside a record keeps a `$KEY` key of its own, and `$LEN` no longer
  counts the tag.
- The mini vault plugin carried with the `secrets` feature gains `rekey`,
  in every target that carries the plugin. It puts one of the vault's keys
  under a new passphrase and keeps the key's id, role, grants and secrets.
- The `plugin` host keeps an option value that is not a plain map or list
  as given, in `ts`, `js`, `elixir` and `clojure`. It used to copy a class
  instance or a `Date` as a plain map, and to merge a struct or a record
  into a map at the same key.
- The `omni` runner carried with the generated tests reads a cyclic or
  live value in `match`, `jsonstr` and `errify` in the ports that failed on
  one, and its `ts` and `js` copies move to 0.3.0.

### Expect every digit of a number in a JSON body

An SDK in `c`, `cpp`, `java`, `kotlin`, `scala`, `lua` or `perl` now writes
each number of a JSON request body with the digits `JSON.stringify` writes:
the fewest that read back as the same number. Until 4.78.0 those SDKs
rounded some numbers, so the server received a value other than the one the
caller passed:

| Target | What 4.77.0 sent |
| --- | --- |
| `c`, `cpp`, `java`, `kotlin`, `scala` | Six significant digits for a number with a fraction, or for a whole number of 10^15 or more: 53.3498053 went as `53.3498`, and 1765432109876.5 as `1.76543e+12`. In `java`, `kotlin` and `scala` a `long` went the same way. |
| `perl` | Fifteen significant digits: 0.1234567890123456 went as `0.123456789012346`. |
| `lua` | Fourteen significant digits: 0.1234567890123456 went as `0.12345678901235`. A body that held a whole number of 2^63 or more went as the text `__JSONIFY_FAILED__`. |
| `clojure` | A body that held a whole number of 2^63 or more went as the text `null`. |

From 4.78.0 each of them sends 53.3498053 as `53.3498053` and
1765432109876.5 as `1765432109876.5`. `clojure` and `zig` keep their own
form of a number, such as `1.0E21` in `clojure`, which a JSON parser reads
as the same value.

In `c` and `cpp` the JSON reader and writer no longer follow the program's
locale. A program that set a locale with a decimal comma, such as
`de_DE.UTF-8`, read 53.3498053 in a response as 53, and sent it as
`53,3498`, which a server reads as two numbers in a list and refuses in a
map. Both now read and write `53.3498053` in every locale.

In `lua` and `zig`, a map key that held a quote or a backslash, or a string
that held a control character, could make the body invalid JSON. Keys and
control characters are now escaped as `JSON.stringify` escapes them.

The server now reads the value the caller passed, so an application needs no
change for this. A test of the project's own that compares a body's text, or
a recorded fixture that holds it, needs the new digits. The `hmac` feature
signs the body as the transport sends it, so its signature follows.

### Keep what an `elixir` callback stores

This part breaks one kind of code in an `elixir` SDK's application: a
function you supply that stores a struct node the SDK hands it, and reads
that node after the call returns. Code that reads what it is handed and
returns, as a transport does, needs no change.

Struct nodes are rows in an ETS table, and nothing collects them. Until
4.78.0 every call left the rows it made there for as long as the program
ran. Each entity operation, `direct/2`, `graphql/4`, `prepare/2` and an
entity's `stream` now runs in a struct scope, `Voxgig.Struct.scope/1`. When
the call returns, the scope frees the rows the call made. Two kinds of row
stay: those the call's result reaches, and those the call wrote into a node
that outlives it. The client is such a node.

The SDK's own `test/heap_test.exs` measures this against a control. In an
SDK with every feature on, 20 rounds of 11 calls left no row that neither a
result nor a client holds. Three rounds of the same calls with the scopes
switched off left more than 160,000 such rows.

What the SDK hands a callback is among the rows the call frees: the fetch
definition that `system.fetch` receives, the arguments of a function in the
`utility` option, the context a feature's hooks receive, the record the
`log` logger receives and the counters the `metrics` sink receives. A
callback that puts such a node somewhere outside the struct heap, such as
an Agent, an ETS table of its own or the process dictionary, finds it gone
after the call: the read raises `ArgumentError` with `3rd argument: not a
list` from `Voxgig.Struct.getprop/2`. Pass the node through
`Voxgig.Struct.keep/1` where you store it, or store plain data taken from
it:

| 4.77.0 | 4.78.0 |
| --- | --- |
| `Agent.update(seen, fn _ -> fetchdef end)` | `Agent.update(seen, fn _ -> Voxgig.Struct.keep(fetchdef) end)` |
| `Agent.update(seen, fn _ -> fetchdef end)` | `Agent.update(seen, fn _ -> Voxgig.Struct.jsonify(fetchdef) end)` |

`keep/1` makes the node, and everything it reaches, permanent. A callback
that keeps one node per call therefore grows the heap as every call did
before, which suits a test. A callback that runs in production stores plain
data.

Three generated test files keep what their callbacks store:
`test/codec_test.exs`, `test/feature/binary/binary_test.exs` and
`test/feature/hmac/hmac_test.exs`. A project that keeps an edited copy of
one in `.sdk/tm/elixir/test/` takes this release's change to it, or the
test fails with that `ArgumentError`.

Two more rules follow from the scope, and the generated README states both
under "Memory: struct scopes":

- Build a client outside every scope, or return it from the scope that
  builds it. A client a scope does not return is freed with the scope.
- A long-running program wraps each unit of its own work in
  `Voxgig.Struct.scope/1` and returns plain Elixir data from it. The rows a
  result reaches stay while the program runs, so an entity returned from
  each call still adds its rows to the heap.

### Move a `haskell` or `lean` target to the language pack 0.11.0

The language pack takes the same checkpoint in its 0.11.0, so the library
change to key order is in its `dart`, `haskell` and `lean` copies too. Its
`haskell` and `lean` targets also change for code a project wrote itself.
Update the pack as
[Move apidef, the language pack and docgen with the generator](#move-apidef-the-language-pack-and-docgen-with-the-generator)
describes, then regenerate.

A `haskell` SDK now holds a string as `Data.Text`. The `VStr` constructor
of the struct value type takes a `Text`, and so does each key of a map, so
code that builds or matches a `VStr` with a `String` no longer compiles.
Write the `Str` pattern in its place, which takes and gives a `String`:

| 0.10.3 | 0.11.0 |
| --- | --- |
| `VStr "mercury"` | `Str "mercury"` |
| `case v of VStr s -> s` | `case v of Str s -> s` |

A module that names `Str` turns on `PatternSynonyms` and imports it as
`import VoxgigStruct (Value (..), pattern Str)`. A `VStr` with a literal
also compiles under `OverloadedStrings`. The helpers `jo` and `getp` still
take `String` keys, and the generated cabal file now depends on `text`.

A `lean` SDK now releases what each operation made when the operation
returns, apart from its result and what it wrote into a node that existed
before the call. A `Value` handle kept past its operation, in an `IO.Ref`,
a closure or a structure field, raises `struct: a node handle ... was used
after the scope that made it ended` when it is next used. The same holds
for a transport passed to `SdkRuntime.mkClientWith` and for a feature the
project defines: each may keep strings, numbers, and its own Lean data
between operations, and may not keep a node it was handed. The generated
README states the rules under "Memory", among them one struct context for
each thread.

### Expect a `go` client's features to count requests made at once

Each feature of a `go` client keeps one record of what it did for the
client, such as the request count and last request id of `clienttrack` or
the records of `audit`, and every request the client makes updates it.
Requests made at once on one client, from several goroutines, updated it
with no lock between them: counts came out short, records went missing, and
`go test -race` reported a data race inside the SDK. In one run of the
generated suite, twenty rounds of eight list requests at once on one client
left `clienttrack` counting 151 of the 160 requests and `audit` holding 136
of their records. Fifteen features raced in that way: `audit`, `cache`,
`clienttrack`, `cost`, `debug`, `idempotency`, `metrics`, `netsim`,
`paging`, `proxy`, `rbac`, `retry`, `streaming`, `telemetry` and `timeout`.

Each of those features now updates its record under a lock of its own, so
it counts each request once. A field that holds a last value, such as
`LastRequestID` or `Last`, holds the value of the request that updated the
record most recently, which need not be the request that started last. The
fields stay exported, and a program reads them once the requests they
describe have returned, since a read takes no lock.

The `test` feature's mock kept the records of a test-mode client in maps
that every request of the client read and wrote, so requests made at once on
one test-mode client could stop the program with
`fatal error: concurrent map read and map write`. The mock now reads and
writes those records for one request of the client at a time.

Two new tests check this. `TestConcurrentFeatures`, in
`test/concurrency_test.go`, makes requests at once on a client with each
feature of the SDK active in turn, and checks the count each one keeps.
`TestConcurrentTestModeRequests`, in `test/concurrency_testmode_test.go`,
loads a record from one test-mode client on eight goroutines at once. The
first defines `concurrentFeature`, `concurrentFeatures`, `concurrentFetch`,
`concurrentList`, `concurrentLister`, `concurrentCount` and
`concurrentFeatureClient` in the `test` package, and a test of the project's
own in that package that defines one of those names renames it. A project
that keeps an edited copy of one of these feature files in its
`.sdk/tm/go/` takes this release's change to it, or that feature keeps
racing.

### Give a moved feature option the values it takes at home

A feature option that a project's model moves out of `feature.<name>` was
typed by its default at its new path, and was required there. A client
refused a value its feature takes at home: a fraction at a moved
`retry.delay.min`, whose default is the whole number `50`, in every target
that reads options through the table. The option now takes the type its
feature declares, and a client made without it is built, at any path the
model gives it. Its default is what it was, since the config holds it at
that path. The change reaches only a project that moves a feature option,
and only where a value refused before is now taken.

### Catch a lapsed `c` deadline as the feature's timeout

The `c` transport bounds a record request by the deadline the `timeout`
feature gives it, and reported a lapse of that deadline as its own failure,
`fetch_transport`, with `the request failed: timed out`. The feature times
the call by its own clock, so the error a request met at the deadline
depended on which clock reached it first, and the feature counted only the
lapses its own clock measured. Such a request now fails with `timeout`,
`Request exceeded timeout of <ms>ms`, and the feature counts each lapse. The
same holds at the feature's default of 30 seconds, which is also the
transport's own limit. A file transfer's connect and idle limits are
unchanged, and their errors still carry the limit in `timeout`.

### Know which generated files change in 4.78.0

The files of each target change as follows.

| Target | File | What changes |
| --- | --- | --- |
| Every target | each vendored `struct`, `omni`, `plugin` and `sekreto` file | Its header names the checkpoint `sdk-20261216-1154-0`, and a file that one of this release's library changes reaches changes in content. |
| Each SDK target, in a project that moves a feature option | its generated `Schema` module | The moved option takes its feature's type, and a client made without it is built. |
| `c` | `utility/http.c` | A lapse of the `timeout` feature's deadline is reported as that feature's `timeout`. |
| `c` | `feature/timeout.c` | The feature counts the lapse its transport reports. |
| `c` | `core/sdk.h` | It declares `request_timeout_error`, the error both report. |
| `c` | `tests/transport_test.c` and `tests/feature_test.c` | Three checks of a lapse, one on a clock that never moves. |
| `elixir` | `lib/pipeline.ex` | Gains `scoped/1`, which runs a call in a struct scope. |
| `elixir` | `lib/<name>.ex`, `lib/<name>/entity_base.ex` and each `lib/entity/<entity>_entity.ex` | `prepare/2`, `direct/2`, `graphql/4`, `stream` and each operation run through `scoped/1`. |
| `elixir` | `lib/config.ex`, `lib/schema.ex`, `lib/<name>/make_options.ex`, and `lib/<name>/feature/secrets.ex` in a project that has the `secrets` feature | Each keeps what it caches outside the struct heap. |
| `elixir` | `lib/<name>/transfer.ex`, and `lib/<name>/feature/timeout.ex` in a project that has the `timeout` feature | The process that sends the request joins the call's scope. |
| `elixir` | `test/heap_test.exs`, new | Measures the rows that calls leave, against a control that runs without scopes. |
| `elixir` | `test/codec_test.exs`, and `test/feature/binary/binary_test.exs` and `test/feature/hmac/hmac_test.exs` in a project that has those features | Each keeps what its callback stores. |
| `elixir` | `README.md` | Gains "Memory: struct scopes". |
| `go` | `feature/<feature>_feature.go` | Each feature named in [Expect a `go` client's features to count requests made at once](#expect-a-go-clients-features-to-count-requests-made-at-once) updates its record under a lock of its own. |
| `go` | `feature/test_feature.go` | The `test` feature's mock reads and writes its records for one request at a time. |
| `go` | `test/concurrency_test.go` | A new test, `TestConcurrentFeatures`, makes requests at once on a client with each feature active. |
| `go` | `test/concurrency_testmode_test.go` | A new test, `TestConcurrentTestModeRequests`, loads a record from one test-mode client on eight goroutines at once. |
| `go` | `test/feature_test.go` | Two cases check that a sensitive key named `seq` masks the sequence number of an `audit` and a `cost` record. |

## Upgrade to 4.79.0

The options table of 4.67.0 reaches the `clojure`, `swift`, `lua`, `csharp`,
`ocaml`, `kotlin`, `elixir`, `scala` and `zig` targets in 4.79.0, as it
reached `rust`, `c` and `cpp` in 4.77.0, so every bundled SDK target now reads
its options through it. Construction builds a table of the options, and the
client reads each option once, from the table, at the path the project's
model gives it. The parts from
[Catch a refused option by its new code in the remaining targets](#catch-a-refused-option-by-its-new-code-in-the-remaining-targets)
to
[Move an option for every bundled target](#move-an-option-for-every-bundled-target)
say which words a test of one of these SDKs must change. Code of a project's
own changes where it calls a helper whose arguments changed, as
[Call the helpers of the remaining targets by their new arguments](#call-the-helpers-of-the-remaining-targets-by-their-new-arguments)
lists, or where it switches a `lua` client's credential off after the client
is built: read
[Switch a `lua` client's auth off when it is built](#switch-a-lua-clients-auth-off-when-it-is-built).

A `java` client's root context now holds a copy of the options, as the root
contexts of the other targets do, so a write into it reaches no request: read
[Expect a write into a `java` root context to reach no request](#expect-a-write-into-a-java-root-context-to-reach-no-request).

4.79.0 also lets the `secrets` feature send its credential where the API's
scheme carries one: in a header, in the query, or in a cookie. Nothing an
application calls changes, and under a scheme that carries the credential
in a header every target sends what it sent before. An API whose scheme
carries it in the query or in a cookie now receives the feature's
credential where it reads one: read
[Expect the `secrets` feature to send its credential where the scheme carries it](#expect-the-secrets-feature-to-send-its-credential-where-the-scheme-carries-it).

### Expect the `secrets` feature to send its credential where the scheme carries it

An API's scheme carries the credential in a header, in a parameter of the query
or in a cookie, and `prepareAuth` places the client's own credential there. The
`secrets` feature wrote its credential to a header whatever the scheme said. It
did so with the token it refreshes after a refusal, when it sends the request
again. In every target but `ts`, `js` and `py`, it also did so with the
credential its provider chain resolves, which it writes onto each request.
Under a scheme that carries the credential in the query or in a cookie, the API
received the refused token again where it reads one, or no credential at all,
beside a header named after the parameter that it does not read. Each attempt
was refused, and the call ended with the API's refusal although the feature
held a good token.

The feature now places its credential as `prepareAuth` places the client's:
in the header the scheme names, with the scheme's prefix or as the HTTP
Basic pair; in the query, escaped as the SDK escapes a parameter, in place
of the refused one; or in the `cookie` header, beside the request's other
cookies. With auth switched off for the client, the feature takes that
parameter or cookie away, as it already took the header away. Under a
scheme that carries the credential in a header, every target sends what it
sent before.

The generated secrets suite of each target now reads the credential where the
scheme places it, and prints
`secrets: re-placed N refreshed token(s) in the <place> as prepareAuth places one`
once its check of a refreshed token passes. A project that keeps an edited copy
of a secrets feature file in its `.sdk/tm/` takes this release's change to it,
or its feature keeps writing a header under a query or cookie scheme.

### Catch a refused option by its new code in the remaining targets

A `clojure`, `swift`, `lua`, `csharp`, `ocaml`, `kotlin`, `elixir`, `scala`
or `zig` client given an option at a path the model has moved it from is
refused with `option_moved`, naming the path the option is set at now. One
given a retired option is refused with `option_retired`, giving the reason
the model records. 4.78.0 refused both as keys the spec does not hold, with
`options_invalid` or with the `struct` library's own
`Unexpected keys at field <root>` error. The refusal takes the form each
target's other construction refusals take: an `SdkError` in `kotlin` and
`scala`, the SDK's own error in `clojure`, `csharp` and `elixir`,
`Sdk_error_exc` in `ocaml`, an error raised as `auth_required` is raised in
`lua`, the error a `zig` constructor returns, and in `swift` a trap that ends
the process, since a `swift` constructor cannot throw. So a test that
expects `options_invalid` or the `struct` error for a moved or retired
option expects the new code instead. Any other invalid option is refused as
in 4.78.0.

### Expect a refusal where an option is required in the remaining targets

Where the project's model marks an option `required`, a client of these nine
targets made without it is refused with `option_required`, naming its path,
unless the client is in test mode. 4.78.0 did not read the mark in them. As
in the targets that read the table before them, the mark is not read on an
option a declared security scheme authenticates with.

### Read options without `__derived__` in the remaining targets

The copy of its options each of these clients returns no longer carries
`__derived__`, which held the values construction derives. That copy is
`(options-map client)` in `clojure`, `optionsMap()` in `swift`, `kotlin` and
`scala`, `options_map()` in `lua` and `zig`, `OptionsMap()` in `csharp`,
`Sdk_helpers.client_options_map client` in `ocaml`, and
`<Name>.options_map(client)` in `elixir`. Nor do the options each client
holds, such as `@(:options client)` in `clojure`, `client.options` in `lua`
and `zig`, `client.cl_options` in `ocaml`, `client["options"]` in `elixir`,
and the root context's options, nor the map make-options returns. A hook or
component reads those values through the accessor, by the entries of
`DERIVED`, as [the API reference](../reference/api.md#options-in-a-template)
describes. Where the API declares a scheme and auth is on, a `zig` client's
options hold the name of the scheme it uses at `auth.scheme`, as in `ts`;
4.78.0 recorded it only where the options already held an `auth` map.

### Build another client for other options in the remaining targets

A client of these nine targets now reads each option once. The options it
holds are copies made when it is built, so a change written into them at any
depth, or a new map assigned in their place, reaches no request, and the copy
it returns no longer shows such a change. In 4.78.0 they were the map the
client read on each call, with these results:

| Target | Options | What reached a request in 4.78.0 |
| --- | --- | --- |
| `clojure` | `(:options client)` | A header written inside `headers`, a new `base`, and a new map: one without `allow` made each `direct` call fail. |
| `swift` | `getRootCtx().options` | A header written inside `headers`, a new `base`, and the `base` of a new map. |
| `lua` | `client.options` | A header written inside `headers`, a new `base`, a new `apikey`, an `auth` set to `nil`, and a new map: one without `allow` made each `direct()` call fail. |
| `csharp` | `GetRootCtx().Options` | A header written inside `headers` and a new `base`. A new map made each operation throw, naming `allow.method`. |
| `ocaml` | `client.cl_options`, and the root context's `c_options`, the same map | A header written inside `headers` and a new `base`. A new map without `allow` in `cl_options` made each `direct` call fail. |
| `kotlin` | `getRootCtx().options` | A header written inside `headers` and a new `base`. A new map gave each entity operation its `base` and permissions: one without `allow` refused each operation. |
| `elixir` | `client["options"]` | A header written inside `headers`, a new `base`, and a new map: one without `allow` made each `direct/2` call fail. |
| `scala` | `getRootCtx().options` | A header written inside `headers` and a new `base`. |
| `zig` | `client.options`, and `get_root_ctx().options`, the same map | A header written inside `headers`, a new `base`, and a new map, whose `base` and `allow` lists `direct()` read. |

A feature's `init` now receives a map of its own options in all nine, so a
key it writes there leaves the client's options as they were. Build another
client for other options, or give one call its own headers, as the next
section describes.

### Give one call its own headers in the remaining targets

An entity operation of a client of these nine targets takes `headers` in its
control, for that call alone, as
[the API reference](../reference/api.md#a-calls-headers) describes. Each
header replaces the client's header of the same name, in any case. One given
as the language's null is removed from that call, and in `lua`, whose tables
hold no `nil`, one given as `false`. A header named as the scheme's
credential header carries the call's own credential, so the client places
none for that call. 4.78.0 ignored a `headers` key in the controls of these
targets, so a call that passed one now sends those headers.

`Control` gains a field `headers` in `swift`, `kotlin`, `scala` and `zig`, and
`Headers` in `csharp`, and `ocaml`'s control record gains `ctrl_headers`.
Each takes an empty default where the SDK builds a control, so only code
that builds an `ocaml` control with a full record literal changes, as the
next section describes.

### Call the helpers of the remaining targets by their new arguments

The `hmac` feature's signing-format helper takes the call's context in place
of an options map: `HmacFeature.SigningFormat` in `csharp`,
`HmacFeature.signingFormat` in `kotlin` and `scala`,
`Hmac_feature.signing_format` in `ocaml`, `signing_format` in `zig`,
`Feature.Hmac.signing_format/1` in `elixir`, and
`sdk.features/hmac-signing-format` in `clojure`. Only the feature calls it in
a generated SDK. A call written for the old argument stops compiling in the
first five, and returns `nil` in `elixir` and `clojure`.

Other helpers change as follows.

- `ocaml`: `Sdk_option.secrets_active ctx` replaces
  `Sdk_helpers.secrets_active options`. In `sdk_prepare_auth.ml`,
  `auth_name`, `own_header`, `own_spelled` and `credential_mark` take the
  call's context, and `option_apikey`, `option_secret` and `not_found` are
  gone. `Sdk_transfer.timed_transfer`, `transfer_hosts` and `hop_refusal`
  take the call's context, `Sdk_fetcher.follow_redirects` drops its options
  argument, and `Sdk_make_options.secret_scan` is gone. The client, context
  and control records gain `cl_held`, `c_optable` and `ctrl_headers`, so code
  that builds one with a full record literal stops compiling; the SDK builds
  them through `make_client_base`, `make_context_impl` and `new_control`.
- `lua`: `require("utility.tls").trust(options)` becomes
  `trust(fingerprint, ca)`, and given an options table it now returns `nil`.
  Only the fetcher calls it.
- `clojure` and `scala`: the generated `prepare_auth` drops its constants
  `OPTION-APIKEY`, `OPTION-SECRET` and `NOT-FOUND` in `clojure`, and
  `PrepareAuth` drops `OPTION_APIKEY`, `OPTION_SECRET` and `NOT_FOUND` in
  `scala`.
- `kotlin`, `scala` and `elixir`: an `apikey`, or a Basic `secret`, that
  holds the text `__NOTFOUND__` is now sent like any other value, where
  4.78.0 read it as unset.
- `swift`: the internal `allowed(_:_:)` gives way to the public `allowSet` and
  `allows`, with the same matching; only `@testable` code could call it. The
  public names `OptionEntry`, `OptionSlot` and `OptionDerived` join those the
  SDK declares, so an entity named for one of them takes a suffixed type
  name, as one named for any other declared name does.
- `scala`: `object MakeOptions` moves from `utility/Make.scala` to the new
  `utility/MakeOptions.scala`, with the same package and members. A project
  that keeps its own copy of `utility/Make.scala` drops the object from it,
  or the build defines it twice.

`Helpers.Allowed` in `csharp`, `Helpers.allowed` in `kotlin`, `allowed?` in
`clojure`, and `h.allow_list_has` and `h.secrets_active` in `zig` stay, and
answer as before, though the SDK no longer calls them.

### Switch a `lua` client's auth off when it is built

A `lua` client reads its options once, when it is built, so an `auth` set to
`nil` in `client.options` afterwards no longer stops the client sending its
credential. 4.78.0's `secrets` feature named that write as the way to stop
the credential it resolves, and its suite pinned it. Pass `auth = false`
when the client is built instead, which 4.78.0 honoured as well. The two
suite tests of it are renamed from "clearing options.auth suppresses the
chain credential" to "auth = false suppresses the chain credential", on
`direct()` and on the entity path.

### Expect a write into a `java` root context to reach no request

A `java` client's root context, which `getRootCtx()` returns, held the map
the client's table was built from, and the table held that map's own nested
maps. So a header written inside the root context's `headers` went with
every later request. The root context now holds a copy, as those of the
other targets do, and a write into it at any depth, or a new map assigned in
its place, reaches no request. A test that changed a client's options that
way builds another client instead. A test that gives a context options of
its own sets the context's `optable` to `null`, so the context reads them as
given.

### Move an option for every bundled target

A project's model can move an option to another `path`, and every bundled
SDK target now reads it there. Generation warns of a move, as
`option-unread`, only for a target that still reads each option at the
generator's path, such as one supplied by a package that has not moved to
the table. A feature, hook or component of the project's own reads a moved
option at its new path where it reads the option through the accessor
[the API reference](../reference/api.md#options-in-a-template) describes.

### Know which generated files change in 4.79.0

The files of each target change as follows.

| Target | File | What changes |
| --- | --- | --- |
| `clojure` | `src/sdk/option.clj` | New: the accessor every read of an option goes through, over the table construction builds. |
| `clojure` | `src/sdk/make_options.clj`, `src/sdk/schema.clj`, `src/sdk/client.clj` and `src/sdk/core.clj` | Construction builds the table from the option records `src/sdk/schema.clj` now carries as `OPTION`, refuses a moved, retired or missing required option, and keeps the map it reads; the options the client holds are a copy, and a feature's `init` receives a map of its own. A context holds the client's table, and a call's control takes `headers` for that call alone. |
| `clojure` | `src/sdk/prepare_auth.clj`, `src/sdk/features.clj` and the other files under `src/sdk/` that read an option | Each reads it through the accessor, at the option's path. |
| `clojure` | The tests under `test/` | Test the refusals, a call's headers, and that a write into the options reaches no request, and set each option at its path. |
| `swift` | `Sources/<Name>Sdk/utility/Option.swift` | New: the accessor, as in `clojure`. |
| `swift` | `Sources/<Name>Sdk/core/Schema.swift`, `utility/MakeOptions.swift` and `utility/Feature.swift` | The same as in `clojure`, with the root context's options the copy. A schema or config whose JSON does not parse now traps when first read. |
| `swift` | `Sources/<Name>Sdk/core/Context.swift`, `core/Control.swift` and `utility/Prepare.swift` | A context holds the client's table, and `Control` takes `headers` for that call alone. |
| `swift` | `Sources/<Name>Sdk/utility/PrepareAuth.swift` and the other files under `utility/` and `feature/` that read an option | The same as in `clojure`. |
| `swift` | The tests under `Tests/` | The same as in `clojure`. |
| `lua` | `utility/option.lua` | New: the accessor, as in `clojure`. |
| `lua` | `schema.lua`, `utility/make_options.lua` and `utility/feature_init.lua` | The same as in `clojure`, with `client.options` the copy. |
| `lua` | `core/context.lua`, `core/control.lua` and `utility/prepare_headers.lua` | The same as in `clojure`, with a header given as `false` removed from the call. |
| `lua` | `utility/prepare_auth.lua`, `utility/tls.lua` and the other files under `utility/` and `feature/` that read an option | The same as in `clojure`; `trust` in `utility/tls.lua` takes the fingerprint and the CA. |
| `lua` | The tests under `test/` | The same as in `clojure`; the `secrets` suite switches auth off with `auth = false` when the client is built. |
| `csharp` | `utility/Option.cs` | New: the accessor, as in `clojure`. |
| `csharp` | `core/Schema.cs`, `utility/MakeOptions.cs` and `utility/FeatureInit.cs` | The same as in `clojure`, with the root context's `Options` the copy. |
| `csharp` | `core/Context.cs`, `core/Control.cs` and `utility/PrepareHeaders.cs` | The same as in `swift`. |
| `csharp` | `utility/PrepareAuth.cs`, `feature/HmacFeature.cs` and the other files under `utility/` and `feature/` that read an option | The same as in `clojure`; `HmacFeature.SigningFormat` takes the call's context. |
| `csharp` | The tests under `test/` | The same as in `clojure`. |
| `ocaml` | `sdk_option.ml` | New: the accessor, as in `clojure`. |
| `ocaml` | `sdk_schema.ml`, `sdk_make_options.ml`, `sdk_feature_init.ml`, `sdk_make_context.ml` and `sdk_types.ml` | The same as in `clojure`, with `cl_options` and the root context's `c_options` the copies; the client, context and control records gain `cl_held`, `c_optable` and `ctrl_headers`. |
| `ocaml` | `sdk_prepare_headers.ml` | A call's control takes `headers` for that call alone. |
| `ocaml` | `sdk_prepare_auth.ml`, `sdk_helpers.ml`, `sdk_transfer.ml`, `sdk_fetcher.ml` and the other files that read an option | The same as in `clojure`, with the helpers that took an options map taking the call's context. |
| `ocaml` | `Makefile` | Compiles `sdk_option.ml` after `sdk_schema.ml`, and links `test/testutil.ml` into the binary suite. |
| `ocaml` | The tests under `test/` | The same as in `clojure`. |
| `kotlin` | `utility/Option.kt` and `core/OptionEntry.kt` | New: the accessor, as in `clojure`, and the type of its entries. |
| `kotlin` | `core/Schema.kt`, `utility/MakeOptions.kt`, `utility/FeatureInit.kt` and `core/SdkClient.kt` | The same as in `clojure`, with the root context's options the copy. |
| `kotlin` | `core/Context.kt`, `core/Control.kt` and `utility/PrepareHeaders.kt` | The same as in `swift`. |
| `kotlin` | `utility/PrepareAuth.kt`, `feature/HmacFeature.kt` and the other files under `utility/` and `feature/` that read an option | The same as in `clojure`; `HmacFeature.signingFormat` takes the call's context. |
| `kotlin` | The tests under `test/` | The same as in `clojure`. |
| `elixir` | `lib/<name>/option.ex` | New: the accessor, as in `clojure`. |
| `elixir` | `lib/schema.ex`, `lib/<name>/make_options.ex`, `lib/<name>/feature_init.ex` and `lib/<name>/core.ex` | The same as in `clojure`, with `client["options"]` the copy and the map the client reads under `"_options"`. |
| `elixir` | `lib/<name>/context.ex` and `lib/<name>/prepare_headers.ex` | A context holds the client's table, and a call's control takes `headers` for that call alone. |
| `elixir` | `lib/<name>/prepare_auth.ex`, `lib/<name>/feature/hmac.ex` and the other files under `lib/<name>/` that read an option | The same as in `clojure`; `Feature.Hmac.signing_format/1` takes the call's context. |
| `elixir` | The tests under `test/` | The same as in `clojure`. |
| `scala` | `utility/Option.scala` | New: the accessor, as in `clojure`. |
| `scala` | `core/Schema.scala`, `utility/MakeOptions.scala`, `utility/Make.scala`, `utility/FeatureUtils.scala` and `core/SdkClient.scala` | The same as in `clojure`, with the root context's options the copy; `MakeOptions` moves out of `utility/Make.scala` into a file of its own. |
| `scala` | `core/Context.scala`, `core/Control.scala` and `utility/Prepare.scala` | The same as in `swift`. |
| `scala` | `utility/PrepareAuth.scala`, `feature/HmacFeature.scala` and the other files under `utility/` and `feature/` that read an option | The same as in `clojure`; `HmacFeature.signingFormat` takes the call's context, and `PrepareAuth` drops three constants. |
| `scala` | The tests under `sdktest/` | The same as in `clojure`. |
| `zig` | `utility/option.zig` and `utility/make_options.zig` | New: the accessor, as in `clojure`, and make-options, which moves out of `core/utility.zig`. |
| `zig` | `core/schema.zig` | Carries the option records as `OPTION`, from which construction builds the table as in `clojure`, with `client.options` and the root context's `options` the copies. |
| `zig` | `core/context.zig`, `core/control.zig` and `core/utility.zig` | The same as in `swift`. |
| `zig` | `core/prepare_auth.zig`, `core/helpers.zig`, `core/transfer.zig` and the other files under `core/` and `feature/` that read an option | The same as in `clojure`; `signing_format` in `feature/hmac.zig` takes the call's context. |
| `zig` | `build.zig` | Adds the tests' shared helpers as the module `fh`. |
| `zig` | The tests under `test/` | The same as in `clojure`. |
| `java` | `core/SdkClient.java` | The root context holds a copy of the options. |
| `java` | `test/ConstructionTest.java` | A new test: a write into the options reaches no request. |
| `java` | `test/PrimaryUtilityTest.java` | The feature `init` tests give their context options of its own. |

The `secrets` feature changes these files in each target.

| Target | File | What changes |
| --- | --- | --- |
| `ts` | `src/feature/secrets/SecretsFeature.ts`, `test/feature/secrets/Secrets.test.ts` | The `secrets` feature places a token it refreshes where the scheme carries the credential, and the suite reads the credential there. |
| `js` | `src/feature/secrets/SecretsFeature.js`, `test/feature/secrets/Secrets.test.js` | The `secrets` feature places a token it refreshes where the scheme carries the credential, and the suite reads the credential there. |
| `go` | `feature/secrets_feature.go`, `test/feature/secrets/secrets_feature_test.go` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `py` | `<name>_sdk/feature/secrets_feature.py`, `test/feature/secrets/test_secrets.py` | The `secrets` feature places a token it refreshes where the scheme carries the credential, and the suite reads the credential there. |
| `rb` | `feature/secrets_feature.rb`, `test/feature/secrets/secrets_feature_test.rb` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `php` | `feature/SecretsFeature.php`, `test/feature/secrets/SecretsTest.php` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `perl` | `feature/secrets_feature.pm`, `t/feature/secrets/secrets.t` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `java` | `feature/SecretsFeature.java`, `test/feature/secrets/SecretsFeatureTest.java` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `kotlin` | `feature/SecretsFeature.kt`, `test/feature/secrets/SecretsTest.kt` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `csharp` | `feature/SecretsFeature.cs`, `test/feature/secrets/SecretsFeatureTest.cs` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `scala` | `feature/SecretsFeature.scala`, `sdktest/feature/secrets/SecretsTestMain.scala` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `c` | `feature/secrets.c`, `tests/feature/secrets/secrets_test.c` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `cpp` | `feature/secrets.hpp`, `test/feature/secrets/secrets_test.cpp` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `rust` | `feature/secrets.rs`, `tests/feature/secrets/main.rs` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `zig` | `feature/secrets.zig`, `test/feature/secrets/secrets_test.zig` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `lua` | `feature/secrets_feature.lua`, `test/feature/secrets/secrets_feature_test.lua` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `elixir` | `lib/<name>/feature/secrets.ex`, `test/feature/secrets/secrets_test.exs` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `ocaml` | `feature/secrets_feature.ml`, `test/feature/secrets/t_secrets.ml` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `swift` | `Sources/<Name>Sdk/feature/SecretsFeature.swift`, `Tests/<Name>SdkTests/feature/secrets/SecretsFeatureTest.swift` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |
| `clojure` | `feature/secrets/sdk/feature/secrets.clj`, `test/sdk/test/feature/secrets.clj` | The `secrets` feature places the credential it resolves, and a token it refreshes, where the scheme carries the credential, and the suite reads the credential there. |

## Upgrade to 4.80.0

4.80.0 lets a target word a surface of its own with `term`, and carries
the fixes that follow. Nothing an application calls changes. A project on
[the safe path](#the-safe-path) needs no edit for `term`. Read
[Word a surface of the target's own with `term`](#word-a-surface-of-the-targets-own-with-term)
if a package's target declares a surface other than `sdk`, `cli` or `mcp`.

The publish workflow of a `ts` or `js` SDK runs its tests with no build step
before them, as
[Expect a `ts` or `js` publish workflow to run no build step](#expect-a-ts-or-js-publish-workflow-to-run-no-build-step)
describes, and a copy of a `py`, `php` or `lua` client's utility keeps every
member, as
[Expect a copy of the utility to keep every member in `py`, `php` and `lua`](#expect-a-copy-of-the-utility-to-keep-every-member-in-py-php-and-lua)
describes.

Each feature also counts every request that one client makes at once, in
each target whose client can make them: `java`, `kotlin`, `scala`,
`csharp`, `cpp`, `swift`, `py`, `rb`, `clojure`, `elixir` and `ocaml`, as
4.78.0 did in `go`. A program reads a feature's record once the requests it
describes have returned: read
[Expect each feature to count requests made at once on one client](#expect-each-feature-to-count-requests-made-at-once-on-one-client).
A `clojure` client's `audit` feature also stops keeping each call it
records: read
[Expect a `clojure` client's `audit` feature to keep no finished call](#expect-a-clojure-clients-audit-feature-to-keep-no-finished-call).

Each SDK target's struct corpus runner runs six more `validate` groups, and
skips them by name on a project corpus that predates them, as
[Expect the struct runner to run the newer validate groups](#expect-the-struct-runner-to-run-the-newer-validate-groups)
describes.

### Word a surface of the target's own with `term`

The generator words three surfaces itself: `sdk`, `cli` and `mcp`. A target
words any other surface with `term`. Its `word` names the surface in a list
of surfaces, and its `noun` follows the target's title in the documents.
The bundled `py-data` now declares
`term: { word: 'data', noun: 'data package' }`, and the safe path brings
that line into the project's copy. A copy of `py-data` from an earlier
release keeps the same words without it.

A target in a package that declares any other surface gives it a `term`:

```aontu
# .sdk/model/target/<name>.aontu
surface: 'plugin'
term: { word: 'plugin', noun: 'plugin' }
```

Earlier releases also worded `data` and `seneca-provider`. 4.80.0 words
them only for a copy of the bundled `py-data`. Any other target that
declares one of them, or any other word, without a `term` is named by its
title, and `package check` warns about it. A release before 4.80.0 ignores
`term`, and `package check` notes that when the package's `engines.sdkgen`
admits one.

### Expect a `ts` or `js` publish workflow to run no build step

The `verify` job of the publish workflow generated for a `ts` or `js` target
that publishes to npm, `.github/workflows/publish-ts.yml` or
`publish-js.yml`, runs `npm install` and then `npm test`. Earlier releases
ran `npm run build` between the two. A `js` package has no `build` script,
so that step failed, and the job stopped before the tests and the release.
The `npm test` of a `ts` package builds it first, so the step built it
twice. The workflow of every other npm target keeps its build step.

The agent guide of a `ts` or `js` SDK names `make test` alone for the same
reason, with no `make build` before it. A target's language module says
whether its package needs a build before its tests as `commands.buildFirst`,
which
[the project layout reference](../reference/project-layout.md#the-language-module)
describes, so a target that a package supplies keeps the build step until its
own module answers `false`.

### Expect a copy of the utility to keep every member in `py`, `php` and `lua`

`get_utility()` returns a copy of the client's utility. In `py`, `php` and
`lua` that copy named each member it took and left out `graphql_body` and
`graphql_errors`, so it held their defaults where the client's utility held
a replacement. It now takes every member the client's utility holds, as in
`rb` and `perl`, any member that a project's own code added as well, and a
copy of the `custom` map. Requests are unchanged: the SDK reads the client's
utility through the context, not through a copy.

### Expect each feature to count requests made at once on one client

4.78.0 gave each feature of a `go` client a lock of its own, as
[Expect a `go` client's features to count requests made at once](#expect-a-go-clients-features-to-count-requests-made-at-once)
describes. The same features raced in the same way in each other target whose
client can make requests at once: `java`, `kotlin`, `scala`, `csharp`,
`cpp`, `swift`, `py`, `rb`, `clojure`, `elixir` and `ocaml`. Each feature
keeps one record of what it did for the client, and requests made at once
updated it with no lock between them. In one run of each generated suite,
twenty rounds of eight list requests at once on one client left `metrics`
counting 143 of the 160 requests in `java` and `proxy` routing 156 of them in
`kotlin`, and the 160 records of `audit` in `rb` carried 107 distinct
sequence numbers. In `ocaml`, 1,600 requests left 1,599 `audit` records. In
`csharp` a `cost` request could throw, since another request changed the
table it read, and in `cpp` and `swift` such requests could stop the program.

The features that raced are the ones that raced in `go`: `audit`, `cache`,
`clienttrack`, `cost`, `debug`, `idempotency`, `metrics`, `netsim`,
`paging`, `proxy`, `rbac`, `retry`, `streaming`, `telemetry` and `timeout`,
and `hmac` as well in `kotlin`, `scala`, `csharp`, `elixir` and `ocaml`, with
`ratelimit` and `secrets` in `elixir` and `ocaml`. A `py` or `rb` client
keeps no record for `paging`. Each of them now updates its record under a
lock of its own, and takes a sequence number together with the record it
numbers, so the records stay in the order of their numbers. A feature calls
its `sink` outside the lock, and hands it a copy of anything that another
request can still change. A field that holds a last value holds the value of
the request that updated the record most recently, which need not be the
request that started last, and a program reads a record once the requests it
describes have returned.

In `elixir` and `ocaml` the `secrets` feature now refreshes one token at a
time, as in `go`: requests at once that find no token, or find it expired or
spent, wait for one refresh and send the token it refreshed, where each of them
refreshed a token of its own before. When that refresh fails, each of them
fails with its error, and no lock is held while the token is refreshed. An
`elixir` SDK grants each feature's lock to one process at a time, in the order
the processes asked, through a process of its own, `<Name>.Feature.Lock`, which
it starts when a feature first takes a lock. A process that dies holding a
lock, as the `timeout` feature's worker can, passes it on, and the lock process
takes `init` as its group leader, so an application that stops does not stop it
too.

The `test` feature's mock kept the records of a test-mode client where each
request of the client read and wrote them, so requests made at once on one
test-mode client could fail with a `404` for a record the mock held. In
`kotlin`, `scala`, `csharp` and `swift` each request also copies the
client's options, which held the records of the mock, while another
request changed them. The mock now answers one request of the client at a
time, and in those four targets it answers from a copy of the records that it
keeps itself.

Each of these targets gains at least two tests, as `go` did: one makes
requests at once on a client with each feature active in turn and checks the
count each one keeps, and one loads a record from one test-mode client on
eight threads at once. The table in [Know which generated files change in
4.80.0](#know-which-generated-files-change-in-4800) names them. A project
that keeps an edited copy of one of these feature files in its `.sdk/tm/`
takes this release's change to it, or that feature keeps racing.

The other targets need no change, since in them no two requests run a
feature's code at the same moment. A `rust` client cannot be sent to another
thread, and a `zig`, `lua`, `perl` or `php` client runs on one thread, as a
`ts` or `js` client runs on its event loop. A `c` client is built for one
thread, and its `timeout` feature waits on the request's own thread.

### Expect a `clojure` client's `audit` feature to keep no finished call

The `audit` feature of a `clojure` client kept the context of each call it
recorded in a set, so that it records a failed call once, although such a
call reaches `PreDone` and then `PreUnexpected`. Nothing took a context out
of the set, so it grew with every call for as long as the client lived. The
feature now marks the call on the call's own context, as the other targets
do, and keeps nothing of a call once it has finished.

### Expect the struct runner to run the newer validate groups

`struct`'s `validate` gained the `$KEYS`, `$MATCH`, `$CONTAINS`, `$UNIQUE`,
`$IF` and `$DEFS` commands in 4.78.0, and the `struct` corpus pins them in the
groups `keys`, `match`, `contains`, `unique`, `if` and `defs`. Each SDK
target's struct corpus runner now names the six groups and runs each with
`null: false`, as `struct`'s own runners do. The `lua` runner leaves out the 12
cases that turn on a stored JSON null, which a Lua table cannot hold, as
`struct`'s own `lua` runner does.

A project corpus from before these groups does not hold them. The runner
skips each such group by name, with
`corpus predates struct.validate.<group>`, so the suite passes until a
re-scaffold refreshes `.sdk/test/struct` from create-sdkgen. A group that a
corpus holds and the runner does not name still fails the runner, as before.

### Know which generated files change in 4.80.0

The files of each target change as follows.

| Target | File | What changes |
| --- | --- | --- |
| `ts`, `js` | the repository's `.github/workflows/publish-ts.yml` and `publish-js.yml` | The `verify` job runs no `npm run build`. |
| `ts`, `js` | the target's agent guide | Names `make test` alone. |
| `ts`, `js` | `test/live.test.ts`, `test/live.test.js` and `test/definition.test.js` | Each passes its plan as `JSON.parse` of a JSON string, as the entity tests pass theirs, so the compiler no longer types it key by key. |
| `ts` | each entity's test in `test/entity/` | The flow steps it passes `runLiveEntity` no longer carry an `index$` key, as in `js`. Nothing read it. |
| `js` | `src/Context.js` | `resolveOp` keeps an operation it resolves under the entity's name and the operation's, as in `ts`. With the operation's name alone, a context that shared its `opmap` with another entity's would be given that entity's operation. The SDK gives no context an `opmap`, so no request changes. |
| `ts`, `js` | `test/pipeline.test.ts`, `test/pipeline.test.js` | A new test: contexts that share an `opmap` keep each entity's operation. |
| `py` | `<name>_sdk/core/utility_type.py` and `test/test_pipeline.py` | The copy of the utility takes every member, and a new test checks that it does. |
| `php` | `core/UtilityType.php` and `test/PipelineTest.php` | The same as in `py`. |
| `php` | `test/ReadmeExamplesTest.php` | Parses each code block it does not run with `token_get_all` in the test process, where it started `php -l` once per block. A duplicate declaration within one block, which only `php -l` refuses, now passes this check. |
| `perl` | `t/readme_examples.t` | Checks the syntax of each code block in the test process, compiling it as the body of a sub that nothing calls, in a package of its own. It started `perl -c` once per block, which for a model of 40 entities took 2.1 seconds for 380 blocks, and takes 0.08 seconds now. |
| `lua` | `core/utility_type.lua` and `test/pipeline_test.lua` | The same as in `py`. |
| `java` | `core/Schema.java` | Parses its option spec, entity spec and option table as the config is parsed, so the module holds each distinct key once. The values it returns are unchanged. |
| `kotlin` | `core/Schema.kt` | The same as in `java`. |
| `scala` | `core/Schema.scala` | The same as in `java`. |
| `java`, `kotlin`, `scala` | `README.md` | Where a type has more fields than a JVM method takes parameters, names each such type and says that it is a class with a member per field. A model with no such type keeps its text. |
| `clojure` | `test/sdk/test/codec_test.clj`, `test/sdk/test/primary.clj`, `test/sdk/test/feature/hmac.clj`, `test/sdk/test/feature/secrets.clj` and `test/sdk/test/feature/binary/binary_test.clj` | Each reads the shared config, where it only reads it, rather than building a config of its own. |
| Each SDK target | its struct corpus runner | Runs the `validate` groups `keys`, `match`, `contains`, `unique`, `if` and `defs`, and skips each one a project's corpus does not hold, by name. |
| `rust` | `tests/omni_resolver/mod.rs` | Gains `predates`, which records such a group, and `report` names the groups it recorded. |
| `ocaml` | `test/primary_utility_test.ml` | Gives each case of the primary corpus a control of its own. A case's `transfer` was written into the client's control, so the fetch definition of a later case carried it, and an SDK with the body codecs failed `makeFetchDef.encoded[0]`. |
| `java` | `feature/<Name>Feature.java` for each feature that [Expect each feature to count requests made at once on one client](#expect-each-feature-to-count-requests-made-at-once-on-one-client) names | The feature updates its record under a lock of its own. |
| `java` | `feature/TestFeature.java` | The mock answers one request of the client at a time. |
| `java` | `test/ConcurrencyTest.java` | Two new tests: `concurrentFeaturesCountEachRequestOnce` makes requests at once with each feature active, and `concurrentTestModeRequestsSucceed` loads from one test-mode client on eight threads at once. |
| `java` | `test/FeatureTest.java` | Two cases check that a sensitive key named `seq` masks the sequence number of an `audit` and a `cost` record. |
| `kotlin` | `feature/<Name>Feature.kt` for each feature named there, and `HmacFeature.kt` | As in `java`. |
| `kotlin` | `feature/TestFeature.kt` | The mock answers one request of the client at a time, from a copy of the records that it keeps itself. |
| `kotlin` | `test/ConcurrencyTest.kt` | The two tests of `java`, under the same names. |
| `kotlin` | `test/FeatureTest.kt` | A case checks that a sensitive key named `seq` masks the sequence number of an `audit` record. |
| `scala` | `feature/<Name>Feature.scala` for each feature named there, and `HmacFeature.scala` | As in `java`. |
| `scala` | `feature/TestFeature.scala` | As in `kotlin`. |
| `scala` | `sdktest/ConcurrencyTest.scala` | Two new checks, `concurrency.features` and `concurrency.testmode`, which test what the two tests of `java` test. |
| `csharp` | `feature/<Name>Feature.cs` for each feature named there, and `HmacFeature.cs` | The feature updates its record under a lock of its own, or with `Interlocked` where the record is one counter. |
| `csharp` | `feature/TestFeature.cs` | As in `kotlin`. |
| `csharp` | `test/ConcurrencyTest.cs` | A new test, `ConcurrentFeatures`, makes requests at once with each feature active. |
| `csharp` | `test/ConcurrencyTestModeTest.cs` | New, where an entity's load takes a path parameter: `ConcurrentTestModeRequests` loads it from one test-mode client on eight threads at once. |
| `csharp` | `test/FeatureTest.cs` | As in `kotlin`. |
| `cpp` | `feature/<name>.hpp` for each feature named there | As in `java`. |
| `cpp` | `feature/test.hpp` | As in `java`. |
| `cpp` | `test/concurrency_test.cpp` | Two new tests, `concurrent_features` and `concurrent_test_mode_requests`, which test what the two tests of `java` test. |
| `swift` | `Sources/<Name>Sdk/feature/<Name>Feature.swift` for each feature named there | As in `java`. |
| `swift` | `Sources/<Name>Sdk/feature/TestFeature.swift` | As in `kotlin`. |
| `swift` | `Tests/<Name>SdkTests/ConcurrencyTest.swift` | Two new tests, `testConcurrentFeaturesCountEachRequestOnce` and `testConcurrentTestModeRequestsSucceed`, which test what the two tests of `java` test. |
| `py` | `<name>_sdk/feature/<name>_feature.py` for each feature named there but `paging` | As in `java`. |
| `py` | `<name>_sdk/feature/test_feature.py` | As in `java`. |
| `py` | `test/test_concurrency.py` | Two new tests, `test_concurrent_features_count_each_request_once` and `test_concurrent_test_mode_requests_succeed`, which test what the two tests of `java` test. |
| `rb` | `feature/<name>_feature.rb` for each feature named there but `paging` | As in `java`. |
| `rb` | `feature/test_feature.rb` | As in `java`. |
| `rb` | `test/concurrency_test.rb` | The two tests of `py`, under the same names. |
| `clojure` | `src/sdk/features.clj` | Each feature named there updates its record under a lock of its own, and the mock answers as in `kotlin`. The `audit` feature marks a call it records on the call's own context. A `cache` whose `max` is 0 or less no longer stops the first request it stores; it keeps the latest entry, as in `go`. |
| `clojure` | `test/sdk/test/concurrency.clj` | Two new checks: one makes requests at once with each feature active, and one runs the check of `test/sdk/test/concurrency_testmode.clj` where the SDK has that file. |
| `clojure` | `test/sdk/test/concurrency_testmode.clj` | New, where an entity's load takes a path parameter: a check loads it from one test-mode client on eight threads at once. |
| `clojure` | `test/sdk/test/feature.clj` | A check that twenty calls, half of them failing, leave the `audit` feature holding none of them. |
| `elixir` | `lib/<name>/feature.ex` | `locked/2` takes a feature's lock from `<Name>.Feature.Lock`, which grants it to one process at a time in the order they asked, and `flight/2` runs a function once for every process that asks while it runs. |
| `elixir` | `lib/<name>/feature/<feature>.ex` for each feature named there, and `hmac.ex`, `ratelimit.ex` and `secrets.ex` | As in `java`. The `secrets` feature shares one refresh of a token, and its error. |
| `elixir` | `lib/<name>/feature/test.ex` | As in `java`. |
| `elixir` | `test/concurrency_test.exs` | Four new tests: "concurrent requests count once in each feature's record" makes requests at once with each feature active, "concurrent first requests refresh one token and are each signed once" makes first requests at once on new clients with `hmac` and `secrets` active, "concurrent first requests share one failed refresh" makes them on one client while the token endpoint fails, and "the lock server outlives the application of the process that started it" stops every process of a stand-in group leader. |
| `elixir` | `test/concurrency_testmode_test.exs` | New, where an entity's load takes a path parameter: "concurrent requests on one test-mode client keep every record" loads it from one test-mode client at once. |
| `ocaml` | `sdk_helpers.ml` | Gains `locked`, which runs a section holding a lock; a thread that waits for the lock sleeps between tries, so the holder can run. |
| `ocaml` | `sdk_features.ml` | Each feature named there, and `ratelimit`, updates its record under a lock of its own, and the mock answers as in `java`, reading the body of a write only once it has found the record, outside its lock. A `cache` whose `max` is 0 or less no longer stops the first request it stores; it keeps the latest entry, as in `go`. |
| `ocaml` | `feature/hmac_feature.ml` and `feature/secrets_feature.ml` | As in `java`. The `secrets` feature shares one refresh of a token, and its error. |
| `ocaml` | `sdk_clean.ml` | The registry takes its lock through `locked`. |
| `ocaml` | `test/concurrency_test.ml` | Five new tests: "concurrent requests count once in each feature's record", "concurrent requests on one test-mode client keep every record", "requests pass a cache that keeps nothing", "concurrent first requests refresh one token and are each signed once" and "concurrent first requests share one failed refresh". |
| `ocaml` | `test/t_transfer.ml` | "store.missing" also checks that a write to a missing record answers `404` without reading its body. |

## Upgrade to 4.80.1

4.80.1 makes the `go` and `kotlin` suites run again when a file they read
changes. Up to 4.80.0, `make test` in either SDK could report its last
result after a change to the project's test corpus, its entity test data or
`.env.local`, because Go and Gradle replay a result while the SDK's own code
is unchanged, and neither checks a file a test opens outside its sources.

The `go` Makefile's `test` recipe now passes `-count=1`, and so does the live
test command in the README. A `kotlin` SDK's `test` task now declares what
its tests read as inputs: the files under `.sdk/test`, `.env.local`,
`test/sdk-test-control.json` and the README files. Gradle still skips the
task when none of them changed. [The safe path](#the-safe-path) is the whole
upgrade.

## Upgrade to 4.81.0

4.81.0 gives a few entities and fields a suffix in `c`, `rust`, `zig`, `java`
and `scala`, where the name stopped the SDK from compiling, as
[Expect a suffix on a name the compiler refuses](#expect-a-suffix-on-a-name-the-compiler-refuses)
describes. A target's language module can also say how a statement keeps the
result of an example call, as
[Say how an example keeps its result with `example.bind`](#say-how-an-example-keeps-its-result-with-examplebind)
describes. [The safe path](#the-safe-path) is the whole upgrade.

The generator's range for `aontu` is now `>=0.76.3 <0.77.0`. The model files
write a type, `top`, that aontu is renaming to `any`, so a release with the
new name would not read them. Nothing changes for a project on 0.76.3.

### Expect a suffix on a name the compiler refuses

A generated name can meet one that the language or the SDK already uses. In
five targets such a name stopped the build, and it now takes a suffix:

| Target | Name in the model | Generated name |
| --- | --- | --- |
| `c` | An entity named as a type in the SDK's headers, such as `utility`, `context` or `spec` | The data type takes `Type`, as in `UtilityType`. |
| `rust` | An entity named `value` | The data type is `ValueType`. |
| `zig` | An entity named as a member or a variable of the client, or as a primitive type, such as `status`, `query` or `type` | The accessor takes an underscore, as in `client.status_`. |
| `java` | A field or a parameter named as a method of `Object`, such as `wait` or `notify` | The member of the typed model takes an underscore, as in `wait_`. |
| `scala` | The same names, and four that a case class holds, such as `productPrefix` | The same as in `java`. The code writes the field as `` `wait_` ``, as Scala asks of a name that ends in an underscore. |

The name on the wire does not change. An SDK that compiled before keeps its
names, with one exception. A `java` type with more fields than a record takes
is a class, which may have a field named `wait`. That field is now `wait_`.

### Say how an example keeps its result with `example.bind`

A target's language module can say how a statement keeps the result of an
example call, as `example.bind`, which
[the project layout reference](../reference/project-layout.md#the-language-module)
describes. It is the part docgen needs to write the examples on an entity's
page from the target's own module rather than a table of its own. The
bundled `ts`, `js`, `py`, `rb`, `php`, `lua` and `go` targets answer it as
that table does, so nothing a generated SDK contains changes for it. The
safe path brings the project's copies of those modules up to the ones that
answer it.

A target that a package supplies answers `bind` in its own module. Until it
does, its entity pages show no example, as before.

## Upgrade to 4.82.0

4.82.0 makes the `log` feature's `level` mean the same in every target, as
[Expect every target to honour the log level](#expect-every-target-to-honour-the-log-level)
describes. In `ts` and `js` the feature also logs an entity's match being
set, as
[Expect a line for an entity's match in `ts` and `js`](#expect-a-line-for-an-entitys-match-in-ts-and-js)
describes. A next link that the `paging` feature follows keeps the ending the
server gave it, as
[Expect a followed link to keep its own ending](#expect-a-followed-link-to-keep-its-own-ending)
describes. The feature corpus also passes in an SDK that lists nothing, as
[Read two corpus sections as inert in an SDK that lists nothing](#read-two-corpus-sections-as-inert-in-an-sdk-that-lists-nothing)
describes. A path parameter no longer goes out in the body as well, as
[Expect a path parameter in the URL alone](#expect-a-path-parameter-in-the-url-alone)
describes, and a `go-mcp` tool asks for no `query` where its entity needs none,
as
[Leave `query` out where a `go-mcp` load needs none](#leave-query-out-where-a-go-mcp-load-needs-none)
describes. [The safe path](#the-safe-path) is the whole upgrade.

### Expect every target to honour the log level

The `log` feature writes each of its lines at `info`, so its `level` option
decides whether an SDK writes them at all: `trace`, `debug` and `info` write
one line per hook, and `warn`, `error`, `fatal` and `silent` write none. Only
`ts` and `js` read every one of those names. The other targets now do too, so
an SDK with one of the levels in this table stops writing the lines it wrote
before:

| Target | `level` that still wrote every line |
| --- | --- |
| `py`, `rb`, `php`, `perl`, `lua`, `elixir`, `clojure`, `ocaml` | `warn`, `error`, `fatal` and `silent`. The option was not read. |
| `go`, `java`, `kotlin`, `scala`, `csharp`, `swift`, `rust`, `c`, `cpp`, `zig` | `fatal` and `silent`. Each was read as `info`. |

Set `level` to `info`, or leave it out, where you want the lines. A name
outside the seven still reads as `info` in these targets, and `ts` and `js`
still refuse it.

The option is the built-in logger's. In `rust`, `c` and `cpp` it filtered the
records handed to a `logger` you supply as well. That logger now receives each
one, as in the other targets, so filter there.

In `java`, `kotlin` and `scala` every client writes to one `java.util.logging`
logger, `<Name>SDK.log`, and the client made last set the level of them all.
Each client now keeps its own, and opens the shared logger to `Level.ALL`. An
application that sets that logger's level itself does so after it makes its
clients, as before.

### Expect a line for an entity's match in `ts` and `js`

In `ts` and `js` the `log` feature now writes a line when your code sets an
entity's match, as `client.Planet().match({ id: 'p1' })` does. Every other
target already wrote it. A test of the project's own that counts the log lines
of such code counts one more.

The feature also refuses a `level` that is the name of something every
JavaScript object has, such as `constructor` or `toString`, as it refuses any
other name it does not know. It took one for a level and wrote every line.

### Expect a followed link to keep its own ending

Where an operation's route ends in a slash, as the routes of a Django API do,
an SDK in any target ends the path it sends in one too. The `paging` feature's
request for a next URL took that slash as well: for a body `next` or a `Link`
header that names `/v1/items?page=2`, it asked for `/v1/items/?page=2`. The
request now keeps the path the server wrote. An operation whose route has no
slash at its end sent the right path before, and still does.

Three templates of each target change together: the request spec, the function
that builds a request's URL and the `paging` feature. A project that edited its
own copy of one in `.sdk/tm/` takes the change to all three.

### Read two corpus sections as inert in an SDK that lists nothing

The `paging` and `streaming` features act on the operations that their `ops`
option names, `list` by default. In an SDK with no list operation the feature
corpus ran their cases over another operation, on which neither feature acts,
so all nine `paging` cases failed, and two of the three `streaming` cases. The
runner of `ts`, `js`, `go`, `py`, `rb`, `php`, `perl` and `java` now takes a
section's operations from those the feature's generated config names in `ops`.
Where the SDK has none, the section is inert, and a line says so:

```
feature.paging: inert (this SDK has no usable operation the feature acts on: list)
```

For the runner to read it, the default of `ops` is now part of both features'
models. It joins the generated config, and the options tables of each README
and REFERENCE show it. The features act as before. A feature of your own that
acts on some operations alone can name them the same way, as
[Add corpus cases](./add-a-feature.md#4-add-corpus-cases) shows.

### Leave `query` out where a `go-mcp` load needs none

The `load` and `remove` tools of a `go-mcp` server required `query` for every
entity, so an agent had to send an empty map for a record that nothing names,
such as the API's status. Where a tool serves an entity like that, `query` is
now optional, and the tool's help says which entities need none:

```text
match map naming the record, such as {"id":"example_id"}; status needs none
```

An empty map still works. A call that leaves out a parameter the entity does
need fails with an error that names the parameter, as it did when the map was
empty.

### Expect a path parameter in the URL alone

A create, update or patch fills its path from the call's data, and it sent
that data whole as the body. So `update({ id: 'p1', title: 'Mars' })` put `id`
in the URL and in the body, and a server that refuses a property its schema
does not declare refused the call. The body now leaves each path parameter
out, together with the record field that the entity keeps its identity in,
unless the definition's JSON body declares the name. Where the model does not
say what the body declares, a parameter that is also a field of the record is
still sent, as before.

A test that compares the whole body of such a call expects one property less.
Where the server reads the parameter from the body although the definition does
not say so, declare the property in the definition's request body and
regenerate.

## Upgrade to 5.0.0

5.0.0 is a major release, and it changes what a caller passes to a
generated client. Each client and feature option sits at its id unless the
project's model moves it. Before it validates anything, a constructor
refuses an option set where an earlier release took it, naming what to pass
now. [Option keys that 5.0.0 moves, retypes and retires](../reference/option-migration.md)
lists every key, generated from the option records a constructor refuses
by.

Generation changes as well: it refuses a target that does not read its
options through the option table of sdkgen 5, so resync every target first,
as [Resync every target before you generate](#resync-every-target-before-you-generate)
describes. The parts after it say what a caller, a test and a project's
model each change. Each part states the change for every SDK target, then
the words and forms particular to a target, starting with `ts` and `js`.

### Resync every target before you generate

A target declares the option table it reads in its model file, as
`provides: { option: 5 }`. 5.0.0 generates the table of sdkgen 5 alone, so
it refuses to generate an active target that declares the table of sdkgen
4, `provides: { option: true }`, or none, and names the target:

```text
Target "ts" reads the option table of sdkgen 4 (`provides: { option: true }`), and this
release generates the table of sdkgen 5. To generate it, resync it from this release
(`voxgig-sdkgen target add ts`), or port it to the table and declare
`provides: { option: 5 }`: the 5.0.0 section of the upgrade guide
(docs/how-to/upgrade-the-generator.md) lists what changed.
```

Every bundled target declares `option: 5` in 5.0.0, and
[the safe path](#the-safe-path) brings that line into the project's copy
of each. Four kinds of target need more:

- **An alias** (`target add go~go2`) keeps its own model file through an
  add. Resync its trees with the same `target add`, then change
  `option: true` to `option: 5` under `provides` in
  `.sdk/model/target/<alias>.aontu`.
- **A target from a package** takes a release of that package written for
  sdkgen 5: run `npx voxgig-sdkgen package update <package>`. Until the
  package has one, keep the project on 4.x, or set the target
  `active: false` in the project's model, which keeps it out of the
  generation.
- **A target the project defines itself** is ported to the table, as
  [Port a target to the option table of sdkgen 5](#port-a-target-to-the-option-table-of-sdkgen-5)
  describes, and then declares `provides: { option: 5 }`.
- **A consumer target** (`go-cli`, `go-mcp`, `py-data`) follows the target
  it wraps, so resync both.

4.x warned of such a target with `option-unread` and generated it.
5.0.0 refuses it, so a release of sdkgen and a release of a package each
generate the table they declare.

### Set each option at its 5.0.0 key

A client given an option at a key it has left refuses it with
`option_moved`, naming the key to set now:

```text
<Name>: the prefix option has moved: set path.prefix instead
```

The keys that move for every SDK:

| Key before 5.0.0 | Key in 5.0.0 |
| --- | --- |
| `prefix`, `suffix` | `path.prefix`, `path.suffix` |
| `maxBuffer` | `limit.buffer` |
| `server`, a string | `server.name` |
| `server`, a map of variables | `server.variable` |
| `feature.secrets.exchange.clientid`, `clientsecret`, `scope` | `client.id`, `client.secret`, `client.scope` |
| `feature.secrets.exchange.refresh` | `refresh` |

Each feature option is set at its canonical name: `feature.retry.retries`
becomes `feature.retry.count`, `feature.paging.pageParam` becomes
`feature.paging.param.page`, and so on for each key
[the migration page](../reference/option-migration.md#feature-options)
lists. A feature's own source reads the keys it always read, so a
feature, hook or extension that reads a feature's options through that
feature changes nothing. The array form of `feature` is refused the same
way: an entry's keys are the feature's options.

Where several options take over one key, the message names each, joined by
`or`. A client refuses a key only where none of its own options uses it,
so an SDK whose API declares an API key scheme keeps `apikey`.

### Pass the credential its scheme names

The credential option is named for the kind of the scheme the API
declares, where 4.x took `apikey`, and `secret` beside it, for all of them:

| Scheme the API declares | Options in 5.0.0 |
| --- | --- |
| `apiKey` | `apikey` |
| `http` with the Basic scheme, sent in a header | `username` and `password` |
| `http` with any other scheme, `oauth2` or `openIdConnect` | `token` |
| `hmac`, which signs each request | `key.id` and `key.secret` |

HTTP Basic sent anywhere but a header carries one credential, so its
option is `apikey`.

An API that declares more than one scheme of a kind gives each scheme
options of its own, named for the scheme: `<scheme>` for an API key or a
token, `<scheme>.user` and `<scheme>.pass` for HTTP Basic, and
`<scheme>.id` and `<scheme>.secret` for a signature, where `<scheme>` is
the declared name in lower case with only its letters and digits kept. A
client given `apikey` or `secret` where its own options took the key over
refuses it with `option_moved`, naming them:

```text
<Name>: the apikey option has moved: set token instead
```

A project whose model switches auth on for an API that declares no scheme
gets the kind its configuration has the shape of: HTTP Basic where it sets
`basic: true` in a header, a bearer token where its prefix is `Bearer` in
the `Authorization` header, and an API key otherwise.

Every SDK target refuses a credential option that none of its schemes reads
with `option_unused`, before it validates anything, in the same words. The
reason says why:

```text
<Name>: the apikey option is not used: this API declares no credential
```

| Reason | When |
| --- | --- |
| `this API declares no credential` | The API declares no scheme, and the project's model configures none, so the client takes no credential option at all. |
| `this API's credential is set with the apikey option` | The scheme reads other options, and the reason names them: `secret` under an API key scheme gives this one, and `token` under HTTP Basic gives `this API's credential is set with the password and username options`. |
| `this SDK sends no credential` | The project's model switches auth off, so the client sends no credential. |

4.x accepted `apikey` and `secret` in every SDK, whatever its scheme, and
ignored any the scheme did not read. A key that one of the client's
own options took over is refused as moved instead, as `apikey` is under a
bearer scheme.

`auth.scheme` chooses a scheme by its declared name, or by a kind exactly
one scheme has: `apikey`, `bearer`, `basic` or `hmac`. 4.x named the kind
of an API key and of a bearer token `key`, and a client given `key` now
refuses it with `scheme_unknown`, which lists the declared names.

### Give the new form where an option's type changed

An option that took a comma-separated string takes a list, one that took a
number written as a string takes an integer, and a latency takes a range.
A client given the earlier form refuses it with `option_retyped`, showing
both forms:

```text
<Name>: the allow.method option is a list now: pass ['GET', 'POST'] in place of 'GET,POST'
```

| Option | Before 5.0.0 | In 5.0.0 |
| --- | --- | --- |
| `allow.method` | `'GET,POST'` | `['GET', 'POST']` |
| `allow.op` | `'load,list'` | `['load', 'list']` |
| `clean.keys`, `clean.values` | `'key,secret'` | `['key', 'secret']` |
| `clean.hint`, `clean.min` | `'4'` | `4` |
| `feature.proxy.bypass` | `'localhost,.internal'` | `['localhost', '.internal']` |
| `feature.netsim.latency`, `feature.test.net.latency` | `20` | `{ min: 20, max: 20 }` |

`clean.keys` replaces the key names the client masks, as the string did.

### Switch auth off with `auth.active`

`auth: null` switched auth off in 4.x. In 5.0.0, pass
`auth: { active: false }`; a client given `null` refuses it with
`option_retyped`:

```text
<Name>: the auth option is a map now: pass { active: false } in place of null
```

The refusal of a client made without a credential its project requires,
`auth_required`, ends with the new switch in every SDK target:
`set auth.active to false`. 4.x ended with `pass auth: null` in `ts` and
`js`, and with the same pair in each language's own syntax elsewhere, such
as `pass "auth": nil` in `go` and `pass auth = false` in `lua`.

`auth.basic` and `auth.in` are retired, because the API definition decides
whether a scheme is HTTP Basic and where it sends the credential. A client
given either refuses it with `option_retired`, giving that reason. So are
`entity` and `test.entity`, which no client read: the `test` feature reads
its own `entity` option, as `SDK.test()` sets it.

### Expect `test.active` to switch the mock transport on

In 4.x, `test: { active: true }` relaxed construction alone: no credential
check, and a templated base URL built without its variables. Its requests
still went to that URL. In 5.0.0 it puts the client in test mode as
`feature.test.active` does, so the `test` feature's mock transport answers
them too. A test that passes `test.active` beside a transport of its own
keeps that transport with `feature: { test: { active: false } }`.

### Expect a feature's maps to merge with the configured ones

A feature's options start from the defaults the generated config holds, and
the caller's sit on top. In 4.x the caller's replaced the configured ones
key by key at the first level only, so a map the caller passed, such as the
`secrets` feature's `exchange`, replaced the configured map whole. In 5.0.0
maps merge at every depth: `feature: { secrets: { exchange: { active: true } } }`
keeps the endpoint, the grant and the response field the generated config
gives. A list still replaces the configured one whole. An option that moved
to a nested key keeps its configured siblings the same way, so
`feature: { retry: { delay: { min: 100 } } }` keeps the default `delay.max`,
as `minDelay` kept `maxDelay` in 4.x.

### Keep the secret store's name

The `secrets` feature asks its provider chain for the credential by the id
of the option the scheme reads: `token` under a bearer scheme, `username`
under HTTP Basic, `key.id` under a signature. 4.x asked for `apikey`
whatever the scheme. A provider reads the id as its own name for a secret:
the environment provider reads `TOKEN`, after any prefix it is given,
where it read `APIKEY`. Keep a store's name with
`feature: { secrets: { name: 'apikey' } }`, or rename the secret.

### Catch a construction refusal by its code

Every SDK target raises each refusal of the preceding parts as the SDK's
error, which carries its code:

| Target | Catch the refusal | Read its code |
| --- | --- | --- |
| `ts`, `js` | `catch (err)` around `new <Name>SDK(options)` | `err.code` |
| `go` | `err.(*sdk.<Name>Error)` on the error `sdk.New<Name>SDK(options)` returns | `Code` |
| `py` | `except <Name>Error as err` | `err.code` |
| `rb` | `rescue <Name>Error => err` | `err.code` |
| `php` | `catch (<Name>Error $err)` | `$err->sdk_code` |
| `perl` | `$@` after an `eval` around `<Name>SDK->new($options)` | `$@->code` |
| `lua` | `pcall(sdk.new, options)`, which returns `false` and the error | `err.code` |
| `java` | `catch (SdkError err)` | `err.code` |
| `kotlin` | `catch (err: SdkError)` | `err.code` |
| `scala` | `case err: SdkError` in a `catch` | `err.code` |
| `csharp` | `catch (<Name>Error err)` | `err.Code` |
| `swift` | `catch let err as <Name>Error` around `try <Name>SDK(options)` | `err.code` |
| `rust` | `Err(err)` from `<Name>SDK::new(options)` | `err.code` |
| `c` | `<name>_sdk_new(options, &err)`, which returns `NULL` and sets `err` | `err->code` |
| `cpp` | `catch (const SdkErrorPtr& err)` around `std::make_shared<<Name>SDK>(options)` | `err->code` |
| `zig` | the `.err` case of what `sdk.<Name>SDK.new(options)` returns | `code` on that error |
| `ocaml` | `exception Sdk_error_exc e` in a `match` on `Sdk_client.make options` | `e.err_code` |
| `elixir` | `rescue err in <Name>.Error` around `<Name>.new(options)` | `err.code` |
| `clojure` | `catch clojure.lang.ExceptionInfo e` around `(api/make-sdk options)` | `(:code (sdk.core/ex->sdk e))` |

Two refusals that were something else in 4.x take that form in every
target:

- A value the option spec refuses is `options_invalid`, whose message is
  the spec's, cleaned of any credential. 4.x raised the `struct` library's
  own error, with no code, in `ts`, `js`, `py`, `rb`, `php`, `perl`, `lua`,
  `clojure`, `elixir` and `ocaml`. `java` threw `IllegalArgumentException`,
  `csharp` threw `InvalidOperationException` unless cleaning masked part of
  the message, and `swift` ended the process. The other targets coded it
  already. The message no longer starts `invalid options: ` in `c`, nor
  `<Name>SDK: invalid options: ` in `cpp`, and in `php` it keeps the
  `Invalid data: ` that its `struct` port writes.
- A server variable with no value is `server_var_required`, cleaned, whose
  message shows the variable under `server.variable`, in the words of `ts`:

  ```text
  <Name>: the server variable 'tenant' is required: the API base URL is 'https://{tenant}.example.com' — pass { server: { variable: { tenant: '...' } } } in the SDK options
  ```

  `zig`, `ocaml` and `elixir` write that map in their own syntax:
  `.server = .{ .variable = .{ .tenant = "..." } }`,
  `jo [("server", jo [("variable", jo [("tenant", Str "...")])])]` and
  `%{"server" => %{"variable" => %{"tenant" => "..."}}}`. 4.x named the
  variable directly under `server`, and raised the refusal with no code in
  `ts` and `js` (a plain `Error`), `py` (`ValueError`), `rb`
  (`ArgumentError`), `php` (`InvalidArgumentException`), `java` and
  `clojure` (`IllegalArgumentException`) and `lua` (a string), while
  `swift` ended the process. Only `php` cleaned its message.

### Construct a `swift` client with `try`

In `swift`, `init` and `<Name>SDK.testSDK` throw, so a refusal is the
SDK's error, `<Name>Error`, where 4.x ended the process on every refusal.
Build a client with `try`, and catch the error to read its code:

```swift
do {
  let client = try <Name>SDK(options)
} catch let err as <Name>Error {
  print(err.code)
}
```

The generated README's examples write `try` too. A project that replaces
`utility.makeOptions` gives it a function that throws: its type is
`((Context) throws -> VMap)!`.

### Read a client's options through `options`

The accessor that returns the options a client reads is named `options` in
every SDK target, in the language's own form, and the name it replaces is
gone, with no alias. It returns what that accessor returned: a copy of the
validated options, keyed by path, so a write into it changes no request.

| Target | Before 5.0.0 | In 5.0.0 |
| --- | --- | --- |
| `ts`, `js` | `client.options()` | `client.options()`, unchanged |
| `go` | `client.OptionsMap()` | `client.Options()` |
| `py` | `client.options_map()`, or the `client.options` property | `client.options`, a property with no setter |
| `rb` | `client.options_map`, or `client.options` | `client.options`, with no writer |
| `php` | `$client->options_map()`, or `$client->options` | `$client->options`, a `readonly` property |
| `perl` | `$client->options_map`, or `$client->{options}` | `$client->options`, beside a read-only `$client->{options}` |
| `lua` | `client:options_map()`, or `client.options` | `client:options()` |
| `java`, `kotlin`, `scala`, `swift` | `client.optionsMap()` | `client.options()` |
| `csharp` | `client.OptionsMap()` | `client.Options()` |
| `rust` | `client.options_map()` | `client.options()` |
| `zig` | `client.options_map()`, or `client.options` | `client.options()` |
| `c` | `sdk_options_map(client)`, or `client->options` | `sdk_options(client)` |
| `cpp` | `client->optionsMap()`, or the member `client->options` | `client->options()` |
| `ocaml` | `Sdk_helpers.client_options_map client`, or `client.cl_options` | `Sdk_helpers.client_options client` |
| `elixir` | `<Name>.options_map(client)`, `<Name>.Helpers.opts_map(client)`, or `client["options"]` | `<Name>.options(client)` |
| `clojure` | `(api/options-map client)`, or `@(:options client)` | `(api/options client)` |

What held the options beside the accessor is gone, or refuses a write.
Assigning `client.options` raises `AttributeError` in `py`, `NoMethodError`
in `rb` and `Error` in `php`. In `lua` it raises `the client's options are
fixed at construction: build another client for other options`, and reading
`client.options` gives the method. `$client->{options}` in `perl` refuses a
new map, and `(:options client)` in `clojure` refuses `reset!` and `swap!`
with `IllegalStateException`. `c`, `cpp`, `zig`, `ocaml` and `elixir` drop
the field or key. In `java`, `kotlin` and `scala` the client's own map, a
`protected` member in 4.x, is private, so a subclass reads `options()` as
any caller does.

A context's options follow. Only the SDK assigns them in `kotlin`,
`csharp` and `swift`, and in `ocaml` the field is immutable. In `rust` and
`cpp` they are the SDK's own, and a hook reads a copy with `ctx.options()`
in `rust` and `ctx->options()` in `cpp`. The root context holds a copy of
the options in `go`, `py`, `rb`, `perl`, `lua`, `clojure` and `c`, where
4.x gave it the map the client reads, so a write into the root context's
options no longer reaches a request. In `py`, `rb`, `perl`, `lua` and
`clojure` the root context refuses a new map as well.

### Expect two values to read as the default

Two option values that some targets took literally in 4.x read as the
option's default in 5.0.0, as they do in `ts`:

- An empty `feature.idempotency.header` names the default header,
  `Idempotency-Key`. In 4.x the `idempotency` feature of `rb`, `perl`,
  `lua`, `clojure` and `ocaml` sent the key under an empty name. The check
  the `retry` feature makes before it sends a streamed write again looked
  for an empty name in `rb`, `php`, `perl`, `lua`, `java`, `kotlin`,
  `rust`, `zig` and `ocaml`, so it never retried that write.
- A `limit.buffer` that is not a whole number reads as unset, so the
  default of 16 MiB applies. In 4.x `go` and `scala` cut it to a whole
  number where they read a caller's stream into memory before sending it,
  and `java` and `kotlin` did so where they read a response body.

### Change what a test expects

A generated SDK's own tests are regenerated with it. A test of the
project's own, and an application's, change where they build a client
with a 4.x key, catch a 4.x message or error type, read the options
through the accessor 4.x named, or rely on `test.active` sending live
requests, as the preceding parts describe. A test that expected a client
to take a credential option its scheme does not read expects
`option_unused` now, and a `swift` test builds each client with `try`.
Options that a project's `sdk-test-control.json` gives the live client
under `test.client.options` take the 5.0.0 keys too.

A message that names an option names it at its 5.0.0 key:

- The ending a `401` or `403` adds to a `request_status` message names the
  options the scheme reads: `the token option is not set` under a bearer
  scheme, and `the username and password options are not set` under HTTP
  Basic. 4.x named `apikey`, and `secret` beside it under HTTP Basic,
  whatever the scheme.
- `hmac_credential` and `hmac_secret` name `key.id` and `key.secret`, where
  4.x named `apikey` and `secret`.
- The `secrets` feature's exchange errors name `refresh`, `client.id` and
  `client.secret`, where 4.x named `feature.secrets.exchange.refresh`,
  `feature.secrets.exchange.clientid` and
  `feature.secrets.exchange.clientsecret`.
- The `binary` feature's errors name `feature.binary.digest.required` and
  `feature.binary.size.max`, where 4.x named `requireDigest` and
  `maxBytes`.

The shared corpus names options by id. The corpus runners of `ts`, `js`,
`go`, `py`, `rb`, `php`, `perl` and `java` translate a case's options to
the SDK's keys before they build a client, and translate a key or form
from 4.x as well, so a project's materialised `.sdk/test/test.json` from
4.x runs unchanged.

### Write each option as a record

A project's model declares a client option as a record under
`main: kit: option`, and 5.0.0 refuses what 4.x only warned about. Each
refusal starts `sdkgen options:` and says what to write:

- `main: kit: optspec` and `main: kit: optdoc`, read as records with the
  `option-adopted` warning, are refused, naming the record to write for
  each key.
- A record whose default its type refuses, set under a map whose keys a
  caller chooses, or at a path segment that is not a word, generated with
  the `option-deferred` warning, is refused.
- `required: true` on a credential record is refused. A project that
  refuses a client made without its credential sets
  `main: kit: config: auth: required: true`.

A record that moves a credential is keyed by its 5.0.0 id. Under a bearer
scheme, a 4.x record `apikey: { path: 'login.key' }` becomes
`token: { path: 'login.key' }`.

A record that moves an option lists each path a caller set it at before in
`was`, or a client given the option there is not refused but ignored. A
project's `was` takes the place of the base model's, so it names the base
model's earlier paths as well as its own:

```aontu
# .sdk/model/sdk.aontu
main: kit: option: token: { path: 'access.token', was: ['apikey', 'token'] }
``` A record for an option the scheme does not
read is switched off: a client given the option at its path is refused
with `option_unused`, and generation warns with `credential-unused`.

A project chooses which options a scheme reads with
`main: kit: config: auth: bind`, which names an option for each slot of a
scheme. An API that
declares two key schemes, `ApiKeyHeader` and `ApiKeyQuery`, gets the
options `apikeyheader` and `apikeyquery`; to keep `apikey` for the first:

```aontu
# .sdk/model/sdk.aontu
main: kit: config: auth: bind: ApiKeyHeader: { key: 'apikey' }
```

A slot is `key` for an API key, `token` for a bearer token, `user` and
`pass` for HTTP Basic, and `id` and `secret` for a signature. Generation
warns with `credential-name` where a scheme's options take a number,
because another option holds the name.

### Port a target to the option table of sdkgen 5

A target in a package, or one a project defines, reads its options through
the table its `Schema` carries, and declares `provides: { option: 5 }`. A
package that ships one raises `engines.sdkgen` in its manifest to
`>=5.0.0`, and its `peerDependencies` and `devDependencies` ranges on
`@voxgig/sdkgen` with it: `package update` raises a project's
`@voxgig/sdkgen` only as far as the package's peer range asks, and the
package's own tests run on the release its development range installs.
`package check` reports a target that declares another table as the error
`target-option-contract`.

What a port changes, beside the keys the preceding parts list:

- `clientOptions(model)` gives the rows of `optionDocs(model)`. A
  component that printed a row's `kind` reads its `type`.
- `credentialIds(model)` lists the active options the primary scheme
  binds, in slot order, and leaves out any the model retires. A component
  that printed `apikey` or `password` reads the ids there, and their keys
  through `optionPath` or `optionPairs`. A component that needs one slot,
  such as Basic's user or a signing key's id, reads it from the scheme's
  `slot` map, not from a position in that list.
- `optionPath(model, 'apikey')`, `optionPath(model, 'password')` and
  `optionPairs` name an option only where the model has an active record
  by that id. The 4.x ids do not read as the primary scheme's slots, so a
  component reads the scheme's own ids.
- `configOptions(model)` holds `server.variable` where it held `server`,
  `auth` with `prefix` and `name` alone, and no `entity`. The generated
  config, the `def` that `configDefinition(model)` returns, lists under
  `schemes` every declared scheme, or the implicit one, with its `kind`
  (`apikey`, `bearer`, `basic` or `hmac`, where 4.x wrote `key` for the
  first two) and the option each slot reads, under `slot`. The primary
  scheme's map is also the `slot` of the `auth` fact.
- The `secrets` feature's exchange takes `client.id`, `client.secret`,
  `client.scope` and `refresh` as client options. The feature's source
  reads each at its own key, such as `exchange.clientid`: the table's
  entry carries the feature and that key, under `feature` and `key`.
- Each entry of the table may carry `earlier`: a form at a path that the
  constructor refuses with that entry's `code` and `text`, before the
  entry's `was` paths and its retirement.
- An inactive entry may carry `unused`, the reason a credential no scheme
  reads is refused with `option_unused`, at its path and at its `was`
  paths. A path an active entry lists in its own `was` is refused as moved
  instead, so the moved refusal reads `was` from active entries alone.

- The accessor that returns a copy of a client's options is `options`, in
  the language's own form, as `ts` names it. `optionsMap`, `options_map`,
  `OptionsMap`, `sdk_options_map` and `client_options_map` are gone, with
  no alias.

The constructor raises the first refusal it meets, in the order `ts`
checks them, so every target refuses the same options with the same code:

1. An option the table refuses: a former form with its entry's code, a
   former path as `option_moved`, a retired option as `option_retired`,
   and a credential no scheme reads as `option_unused`. Where several
   apply, the one at the deepest path wins, and at one depth the entry
   that comes first in the table.
2. The scheme the caller or the named server chooses: `scheme_ambiguous`,
   `scheme_unknown` and `scheme_placement`.
3. The options against their specification: `options_invalid`.
4. A required option left unset, outside test mode: `option_required`.
5. A server the caller names that the API does not declare:
   `server_unknown`. Then a server variable with no value, outside test
   mode: `server_var_required`.
6. An active feature the SDK neither generates nor carries in `extend`:
   `feature_unknown`.
7. A credential the project requires, unless auth is off, the client is
   in test mode or its `secrets` feature is active: `auth_required`.
8. A signing scheme whose `hmac` feature is not active, outside test
   mode: `hmac_inactive`.

A signing scheme's slots are `key.id` and `key.secret`, and the `hmac`
feature computes the signature on each request. A consumer target that
hands credentials to the SDK passes those two options. One that writes
requests of its own, such as a Postman collection, cannot sign them
without a script of its own.

A package's tests that set `apikey` on a model that declares no scheme,
and configures none, fail at construction with `option_unused`. Such a
test sets no credential, or declares the scheme it means to test.

The `ts` target is the archetype: its `OptionUtility` and
`MakeOptionsUtility` templates and its `PrepareAuth_ts` component read the
table as a port does.

### Delete the `rust` entity tests left under `tests/`

A `rust` SDK first generated before 4.75.0 can still hold an entity's
`tests/<entity>_entity_test.rs` and `tests/<entity>_direct_test.rs` beside
`tests/entity/`, where a regeneration left them. Cargo builds each as a test
target of its own, so a test they hold that 5.0.0 no longer supports fails
`cargo test`. `doctor` reports each as superseded, and `doctor prune`
deletes them, as [Leftover output and model files](#leftover-output-and-model-files)
describes.

### Know which generated files change in 5.0.0

| Target | File | What changes |
| --- | --- | --- |
| `ts` | `src/utility/OptionUtility.ts` | Refuses an option at a key it has left, of a type it no longer takes, retired, or a credential no scheme reads, and reads a scheme's options by slot (`authScheme`, `slotId`, `slotOption`). |
| `ts` | `src/utility/MakeOptionsUtility.ts` | Refuses before it validates, raises `options_invalid` and `server_var_required` as the SDK's error, switches the `test` feature on with `test.active`, merges a feature's maps at every depth, reads `server.name` and `server.variable`, and places a chosen scheme's options. |
| `ts` | `src/utility/CleanUtility.ts` | Reads `clean.keys` and `clean.values` as lists, and `clean.hint` and `clean.min` as integers. |
| `ts` | `src/utility/PrepareAuthUtility.ts` | Places the credential of the client's scheme from the options its slots read, and switches auth off with `auth.active`. |
| `ts` | `src/Config.ts` | Holds `server.variable`, `auth` with `prefix` and `name`, no `entity`, and each scheme's `kind` and `slot`. |
| `ts` | `src/types.ts` | `OptionEntry` gains `earlier`, of the new type `OptionEarlier`, and `unused`. |
| `ts` | `src/feature/secrets/SecretsFeature.ts` | Asks for the credential by its option's id, and reads `client.id`, `client.secret`, `client.scope` and `refresh`. |
| `ts` | `src/feature/hmac/HmacFeature.ts` | Reads `key.id` and `key.secret`. |
| `ts` | `src/feature/binary/BinaryFeature.ts` and `plugin/resume/ResumePlugin.ts` | Name `feature.binary.size.max` and `feature.binary.digest.required` in their errors. |
| `ts` | `README.md` and `REFERENCE.md` | Examples and tables name each option at its 5.0.0 key. |
| `ts` | The tests under `test/` | Set each option at its 5.0.0 key, test the refusals, and translate a corpus case's options to the SDK's keys. |
| `js` | The files of the same names under `src/` and `test/`, as `.js` | The same as in `ts`. |
| `go` | `core/option.go`, `core/types.go` and `utility/make_options.go` | The same as `OptionUtility.ts`, `types.ts` and `MakeOptionsUtility.ts` in `ts`. |
| `go` | `core/<name>_sdk.go` | `OptionsMap()` becomes `Options()`, and the root context holds a copy of the options. |
| `go` | `utility/clean.go`, `utility/prepare_auth.go`, `utility/media.go`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`; `utility/media.go` reads a `limit.buffer` that is not a whole number as unset. |
| `py` | `<name>_sdk/utility/option.py` and `<name>_sdk/utility/make_options.py` | The same as `OptionUtility.ts` and `MakeOptionsUtility.ts` in `ts`. |
| `py` | `<name>_sdk/__init__.py` and `<name>_sdk/core/context.py` | `options_map()` is gone, and `options` is a property with no setter, copied at each read; the root context holds a copy and refuses a new map. |
| `py` | `<name>_sdk/utility/clean.py`, `<name>_sdk/utility/prepare_auth.py`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`. |
| `rb` | `utility/option.rb` and `utility/make_options.rb` | The same as in `py`. |
| `rb` | `<Name>_sdk.rb`, `core/context.rb` and `core/helpers.rb` | `options_map` is gone, and `options` is a method that returns a copy, with no writer; the root context holds a copy and refuses a new map with `FrozenError`. |
| `rb` | `utility/clean.rb`, `utility/prepare_auth.rb`, `utility/transfer.rb`, the generated config, the `secrets`, `hmac`, `binary` and `idempotency` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`; `utility/transfer.rb` and the `idempotency` feature read an empty idempotency header as `Idempotency-Key`. |
| `php` | `utility/Option.php` and `utility/MakeOptions.php` | The same as in `py`. |
| `php` | `<name>_sdk.php` | `options_map()` is gone, `$options` is a `readonly` property, and `test()` keeps a feature given in `extend`. |
| `php` | `utility/Clean.php`, `utility/PrepareAuth.php`, `utility/Transfer.php`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`; `utility/Transfer.php` reads an empty idempotency header as `Idempotency-Key`. |
| `perl` | `utility/option.pm` and `utility/make_options.pm` | The same as in `py`. |
| `perl` | `lib/<Name>SDK.pm` and `core/context.pm` | `options_map` becomes `options`, `$client->{options}` is a read-only copy, and the root context holds a copy and refuses a new map. |
| `perl` | `utility/clean.pm`, `utility/prepare_auth.pm`, `utility/transfer.pm`, the generated config, the `secrets`, `hmac`, `binary` and `idempotency` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `t/` | The same as in `rb`. |
| `lua` | `utility/option.lua` and `utility/make_options.lua` | The same as in `py`. |
| `lua` | `<name>_sdk.lua` and `core/context.lua` | `client:options_map()` is gone, `client:options()` returns a copy, and assigning `client.options` raises an error; the root context holds a copy and refuses a new map. |
| `lua` | `utility/clean.lua`, `utility/prepare_auth.lua`, `utility/transfer.lua`, the generated config, the `secrets`, `hmac`, `binary` and `idempotency` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `rb`. |
| `clojure` | `src/sdk/option.clj` and `src/sdk/make_options.clj` | The same as in `py`; a `station` feature goes just after `test`, as in `ts`. |
| `clojure` | `src/sdk/client.clj`, `src/sdk/api.clj` and `src/sdk/core.clj` | `options-map` becomes `options` in `sdk.client` and `sdk.api`, and `client-options-map` becomes `client-options` in `sdk.core`; `(:options client)` and the root context's options refuse a change, and a feature given in `extend` is added only where it is active, in the place `ts` gives it. |
| `clojure` | `src/sdk/prepare_auth.clj`, `src/sdk/features.clj`, `feature/secrets/sdk/feature/secrets.clj`, the generated config, the other files under `src/sdk/` that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`, but for the `binary` feature, which does not change; `src/sdk/features.clj` reads an empty idempotency header as `Idempotency-Key`. |
| `java` | `utility/Option.java`, `core/OptionEntry.java` and `utility/MakeOptions.java` | The same as in `go`. |
| `java` | `core/SdkClient.java` | `optionsMap()` becomes `options()`, and the client's own map is private. |
| `java` | `utility/Clean.java`, `utility/PrepareAuth.java`, `utility/Transfer.java`, `utility/codec/RawCodec.java`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`; `utility/Transfer.java` reads an empty idempotency header as `Idempotency-Key`, and `utility/codec/RawCodec.java` reads a `limit.buffer` that is not a whole number as unset. |
| `kotlin` | `utility/Option.kt`, `core/OptionEntry.kt` and `utility/MakeOptions.kt` | The same as in `go`. |
| `kotlin` | `core/SdkClient.kt` and `core/Context.kt` | `optionsMap()` becomes `options()`, the client's own map is private, and only the SDK assigns a context's `options`. |
| `kotlin` | `utility/Clean.kt`, `utility/PrepareAuth.kt`, `utility/Transfer.kt`, `utility/codec/RawCodec.kt`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `java`. |
| `scala` | `utility/Option.scala`, `core/Types.scala` and `utility/MakeOptions.scala` | The same as in `go`. |
| `scala` | `core/SdkClient.scala` | `optionsMap()` becomes `options()`, and the client's own map is private. |
| `scala` | `utility/Misc.scala`, `utility/PrepareAuth.scala`, `utility/Media.scala`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `sdktest/` | The same as in `ts`; `utility/Media.scala` reads a `limit.buffer` that is not a whole number as unset. |
| `csharp` | `utility/Option.cs`, `core/Types.cs` and `utility/MakeOptions.cs` | The same as in `go`. |
| `csharp` | `core/<Name>SDK.cs` and `core/Context.cs` | `OptionsMap()` becomes `Options()`, and only the SDK assigns a context's `Options`. |
| `csharp` | `<Name>SDK.csproj` | Lets the test project, `<Name>SDKTest`, reach the SDK's internal members. |
| `csharp` | `utility/Clean.cs`, `utility/PrepareAuth.cs`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`. |
| `swift` | `Sources/<Name>Sdk/utility/Option.swift`, `core/Types.swift` and `utility/MakeOptions.swift` | The same as in `go`, raising each refusal where 4.x ended the process. |
| `swift` | `Sources/<Name>Sdk/core/<Name>SDK.swift`, `core/Context.swift` and `core/Utility.swift` | `init` and `testSDK` throw, `optionsMap()` becomes `options()`, only the SDK assigns a context's `options`, and `utility.makeOptions` throws. |
| `swift` | `Sources/<Name>Sdk/utility/ResultUtil.swift`, `utility/PrepareAuth.swift`, the generated config, the `secrets`, `hmac` and `binary` features, the other files under `utility/` and `feature/` that read an option, `README.md`, `REFERENCE.md` and the tests under `Tests/` | The same as in `ts`, with `try` where an example or a test builds a client. |
| `rust` | `utility/option.rs` and `utility/make_options.rs` | The same as in `go`. |
| `rust` | `core/sdk.rs` and `core/context.rs` | `options_map()` becomes `options()`, and a context's `options` field is the SDK's own, read through `options()`. |
| `rust` | `utility/clean.rs`, `utility/prepare_auth.rs`, `utility/transfer.rs`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `tests/` | The same as in `ts`; `utility/transfer.rs` reads an empty idempotency header as `Idempotency-Key`. |
| `c` | `utility/option.c` and `utility/make_options.c` | The same as in `go`; an invalid option's message no longer starts `invalid options: `. |
| `c` | `core/client.c`, `core/sdk.h` and `core/utility.c` | `sdk_options_map` becomes `sdk_options`, `client->options` is gone, the root context holds a copy of the options, and `OptionEntry` gains `earlier`, of the new type `OptionEarlier`, and `unused`. |
| `c` | `utility/clean.c`, `utility/prepare_auth.c`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `tests/` | The same as in `ts`. |
| `cpp` | `utility/option.hpp`, `utility/option.cpp` and `utility/make_options.cpp` | The same as in `go`; an invalid option's message no longer starts `<Name>SDK: invalid options: `. |
| `cpp` | `core/types.hpp` | The client's member `options` and a context's become the method `options()`, which returns a copy, `optionsMap()` is gone, and `OptionEntry` gains `earlier`, of the new type `OptionEarlier`, and `unused`. |
| `cpp` | `utility/clean.cpp`, `utility/prepare_auth.cpp`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`. |
| `zig` | `utility/option.zig` and `utility/make_options.zig` | The same as in `go`. Each name an allow list holds is trimmed before it is compared, as in `ts`, where 4.x trimmed each name of the comma string it split. |
| `zig` | `core/sdk.zig` | `options_map()` becomes `options()`, the field `options` is gone, and `new` and `new_with` take `options_in`. |
| `zig` | `core/prepare_auth.zig`, `core/helpers.zig`, `core/transfer.zig`, the generated config, the `secrets`, `hmac` and `binary` features, the other files under `core/` and `feature/` that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`; `core/transfer.zig` reads an empty idempotency header as `Idempotency-Key`. |
| `ocaml` | `sdk_option.ml`, `sdk_make_options.ml` and `sdk_types.ml` | The same as in `go`; the client drops `cl_options`, and a context's `c_options` is immutable. Each name an allow list holds is trimmed before it is compared, as in `ts`, where 4.x trimmed each name of the comma string it split. |
| `ocaml` | `sdk_helpers.ml` | `client_options_map` becomes `client_options`. |
| `ocaml` | `sdk_clean.ml`, `sdk_prepare_auth.ml`, `sdk_features.ml`, the generated config, the `secrets`, `hmac` and `binary` features, the other files that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`; `sdk_features.ml` reads an empty idempotency header as `Idempotency-Key`. |
| `elixir` | `lib/<name>/option.ex` and `lib/<name>/make_options.ex` | The same as in `go`. |
| `elixir` | `lib/<name>.ex` and `lib/<name>/helpers.ex` | `options_map/1` becomes `options/1`, `Helpers.opts_map/1` is gone, and the client holds no `"options"` key. |
| `elixir` | `lib/<name>/clean.ex`, `lib/<name>/prepare_auth.ex`, the generated config, the `secrets`, `hmac` and `binary` features, the other files under `lib/<name>/` that read an option, `README.md`, `REFERENCE.md` and the tests under `test/` | The same as in `ts`. |
| `go-cli`, `go-mcp` | `main.go` and `README.md` | `<NAME>_APIKEY` and `<NAME>_SECRET` set the options the scheme reads, such as `token` under a bearer scheme, where they set `apikey` and `password`. |
| `py-data` | `<name>_data/__init__.py` | The `token` and `secret` arguments of `data()` set the options the scheme reads, where they set `apikey` and `password`, and its documentation switches auth off with `auth.active`. |

The generated schema of every target changes as well: an option's entry
carries `earlier` and `unused`, as the
[port](#port-a-target-to-the-option-table-of-sdkgen-5) describes. In
`java`, the constructor of the record `OptionEntry` takes both, `unused`
after `retired` and `earlier` after `dflt`. The refusal a client finds
before it validates holds its code, the path and the words that follow:
`refusedOption` in `ts` returns `code`, `at` and `text`, where it returned
`entry`, `at` and `moved`, and the `OptionRefusal` that `RefusedOption`
returns in `go` holds `Code`, `At` and `Text`, where it held `Entry`, `At`
and `Moved`.

## Upgrade to 5.1.0

5.1.0 types an operation by what its request takes. Up to 5.0.0 the record
stood in for the request wherever the generator read no names from its body.
What a call sends does not change, but for a file in a typed `go` call, which
used to arrive corrupted. A typed call can need an edit, so compile the code
that calls the SDK once you have taken [the safe path](#the-safe-path).

The data of an upload holds the parts that the definition names and no field
of the answer, as
[Pass an upload its own parts](#pass-an-upload-its-own-parts) describes. A part
that takes a file has the type of the file's content, as
[Pass a file as its content](#pass-a-file-as-its-content) describes. A list
or a load that sends a body takes the members of that body, as
[Pass a search the body it sends](#pass-a-search-the-body-it-sends) describes.

A header or a cookie that an operation declares is an argument of the typed
call too, and a required one is required. A `ts` call that leaves one out
compiles only with a control argument beside it: read
[Pass a header or a cookie as an argument](#pass-a-header-or-a-cookie-as-an-argument).
A `ts` call that selects an action no longer passes what the plain call
requires, as
[Call an action by what its own route takes](#call-an-action-by-what-its-own-route-takes)
describes.

Three things change in a running client. The `paging` feature asks
for a followed link's path as the server wrote it, and a link can no longer
name another host, as
[Expect a followed link's path as the server wrote it](#expect-a-followed-links-path-as-the-server-wrote-it)
describes. The `proxy` feature finds the proxy the environment names, as
[Read the proxy from the environment in every target](#read-the-proxy-from-the-environment-in-every-target)
describes. A list option set to an empty list names nothing, as
[Expect an empty `methods` or `ops` list to name none](#expect-an-empty-methods-or-ops-list-to-name-none)
describes.

Your model can now replace any default of a bundled feature: read
[Change a feature's defaults in your own model](#change-a-features-defaults-in-your-own-model)
if it sets one already. The other parts cover the README, the REFERENCE, the
tests that generation writes, the `logger` option in `zig`, and what `go-cli`
and `go-mcp` print. None of them asks for a change to the code that calls the
SDK.

### Pass an upload its own parts

A create whose body is a form or a multipart one took every field of its
entity as its data. Where such a create answers with a shape of its own, the
fields of the answer were arguments of the upload. The types required them,
and the examples of every README and REFERENCE passed them:

```ts
const item = await client.Item().create({
  box_id: 'example_box_id',
  count: 1,
  files: [],
  items: [],
  queued: [],
})
```

The data now holds the parts that the definition names, beside the path and
query parameters:

```ts
const item = await client.Item().create({
  box_id: 'example_box_id',
  files: [],
})
```

The examples change in every target, and the types in each target that
generates them. An update or a patch that sends a form follows the same rule.
[The typed-models reference](../reference/typed-models.md) says when a part is
required.

Two calls that compiled before do not compile now:

- A call that passes a field of the answer. The request carried the field as a
  part that the definition does not have, so take it out of the call.
- A call that passes a part by the model's name where the definition's is not
  an identifier, such as `expand` for `expand[]`. The request carried the
  model's name, so the server never saw the part it declares. Pass
  `'expand[]'`.

Code that builds the request type itself, as in `java` or `rust`, gives it the
parts and nothing else.

A body that the definition names no parts of, such as raw bytes, leaves the
type nothing to hold, and so does a create that takes no body. Their types keep
the fields of the record, each of them optional, and their examples pass none.

The `validate` feature reads the same names. With it on, an upload that left
out a required field of the answer was refused, and is now sent. With
`strict: true`, it admits the parts that the definition names, and refuses a
field of the answer.

### Pass a file as its content

A part that takes one file had the type of the record's field, which is a
string. In `go` a typed call wrote that string through JSON, which replaces
each byte that is not UTF-8, so an image reached the server corrupted and no
error said so. Bytes in a list of files arrived as base64 text, and a source
there arrived as a description of itself. A typed call now sends each file as it
is, and the part has the type of the file's content:

```go
photos := client.Photo(nil).(*entity.PhotoEntity)
photo, err := photos.CreateTyped(entity.PhotoCreateData{Title: "a", File: data}, nil)
```

What to change depends on the target:

- In `go` the part is a `[]byte`, required or not, and a `string` does not
  compile there any more. Pass `[]byte(text)` where the file is a text. A file
  that needs a name or a media type goes through the untyped call, with a
  source.
- In `java`, `kotlin`, `scala`, `csharp`, `swift` and `rust`, code that builds
  the request type gives the part the language's bytes. In `c` it gives a
  `BinarySource`, which `binary_bytes` makes.
- In `ts`, `js`, `py`, `lua` and `elixir` the part takes bytes or a source as
  well as a string, so a call needs no change. Code that reads the member back
  as a string narrows it first.

The request type of every target now names the content of a raw body too, where
only that of `ts` did. It is the optional `$body`, after every other member. In
`go` it is the field `Body`. Code that builds such a type in `java` or `rust`
passes one more value. In `kotlin`, `scala`, `csharp`, `cpp` and `php`, where
`$body` is not an identifier, the type names it in a comment.

The type of the record does not change, and neither does a file that a JSON
body carries as text. [File content](../reference/typed-models.md#file-content)
lists the type in each target.

### Pass a search the body it sends

A list, a load or a remove can send a body, as a search that a project routes
to `POST` does. The call sent each member that the body declares, and the typed
request had none of them, so a typed call needed a cast. The typed request now
has them, in every target that generates one:

```ts
await client.Trace().list({ project_id, match: { kind: 'none' }, limit: 20 })
```

Each of them is optional, because the model names what the body holds and not
what it requires. In a list each is of any type, since the record's field of
that name is typed by the answer, which can differ from the request. In a load
or a remove it takes the type of the record's field, where there is one.

A `ts` call that compiled before still compiles. With `strict: true`, the
`validate` feature admits these members, which it refused before.

### Pass a header or a cookie as an argument

A call could already pass a header or a cookie parameter of its operation, by
its snake-cased name: `idempotency_key` for `Idempotency-Key`. The call sent
it, but the typed request did not have it and no document named it. The typed
request of every target now has it, and requires it where the definition does.
The REFERENCE lists each one under the entity's "Headers and cookies", with
the name it goes out as, and an example passes each one its operation requires:

```ts
await client.Thing().create({ name: 'a', idempotency_key: key })
```

A header that carries the client's own credential is no argument, because the
client sends it. One that the model's `main: kit: config: headers` gives to
every request is an optional one.

In `ts`, a call without a header that its operation requires still compiles
where it passes a control argument, so a call that gives the header there needs
no change:

```ts
await client.Thing().create({ name: 'a' }, { headers: { 'Idempotency-Key': key } })
```

A call that leaves the header to the client's `headers` option, and passes no
control argument, does not compile any more. Do one of these:

- Pass the header as the argument, where each call has a value of its own.
- Pass `{}` as the control argument, which leaves the header to the client.
- Set the header in the project's `main: kit: config: headers`, where every
  client sends the same value, which makes the argument optional.

An action that requires a header takes it as the argument alone. The SDK
refuses the call of an action that lacks an argument its route requires, and it
does not look for the header elsewhere.

A file is read and written through a handle, such as
`entity.binary().bytes()`, and in this release a handle takes none of these
arguments. Give the header in the control object, which each method of a
handle takes as its last argument, or in the client's `headers` option, as
before. From 5.7.0 [the entity's match gives
it](#expect-a-file-handle-to-send-what-the-match-holds).

With `strict: true`, the `validate` feature admits these arguments, which it
refused before.

### Give a request type its new members

In `java`, `kotlin`, `scala` and `rust`, code that builds a request type gives
every member a value. A type that gains a search's body or a header needs one
more value for each, which is `null` or `None` for an optional member. The new
members come last, so a value passed by position keeps its place. In `go`,
`csharp`, `c` and `cpp`, code that names the members it sets compiles as
before.

A search can also change the type of a member it had. Where the type held the
fields of the record, one that the body names too is now of any type: `*any` in
`go`, `Option<Value>` in `rust`. Code that builds the type passes it that way.

In `py`, a type checker asks the data of a call for each header that its
operation requires, even where the control argument holds the header. Pass it
as the argument.

### Call an action by what its own route takes

An operation that has actions beside its plain route had one `ts` type for the
plain call and for every action. A call that selected an action had to pass
what the plain call requires, although its own route does not take it. The call
now passes what the route of its action requires:

```ts
await client.Job().create({ box_id, $action: 'launch' })
```

The operation takes either of two types. `JobCreateData` is the type of the
plain call and does not change, so an action given as a variable, a member of
your own, and an interface that extends the type compile as before.
`JobCreateAction` is new, and is a union with one type for each action, which
holds the parameters, the headers and the body members of that action.

The `validate` feature still checks the call of an action against the plain
operation. With it on, a call that leaves out what the plain call requires is
refused before it is sent, as it was.

### Read the root README's example entity from the `quick.top.entity` fact

The root README's quick starts, one per language, used to show the first
active entity by key. Where that entity had neither a `list` nor a `load`,
each stopped after the client it had made, and the `ocaml` one did not
compile. They now show the first entity with a `list`, or failing that the
first with a `load`. Where no entity reads, they show the first `create` with
its required members, and then any other operation. Expect a different entity
in the root README where your first one has no `list`.

The new fact `main.kit.fact.quick.top.entity` names that entity, as
[the model reference](../reference/model.md#what-a-quick-start-shows-of-the-credential)
describes. The safe path brings the project's copies of the
`ReadmeTopQuick_<target>` components up to the ones that read it. If you
changed one of them, or keep a target of your own, take the entity from the
fact. The sentence below the example says whether the calls need the
credential, and it speaks of that entity alone.

### Expect a quick start to say which variables to set first

This affects a project that sets `main.kit.config.auth.required`. Its clients
refuse to be made without the credential, and the quick starts made one from
an environment variable without saying so. A C++ reader who had not set it
saw the program abort, without the reason. The root README's quick starts and
each target README's tutorial now say it before the steps, with your SDK's own
variables: ``Set the `ACME_APIKEY` environment variable first: making a client
without its credential fails with the code `auth_required`.``

The sentence is [`main.kit.quickdoc.required`](../reference/model.md#mainkitquickdoc),
which you can replace in your own model. In every project, the `ocaml` README
now passes an unset variable on as the empty string. Its examples used to stop
at the variable, with `Not_found`, before the client could say what was
missing.

### Read the auth-off ending in the README where your scheme signs

This affects an SDK whose primary scheme signs each request. A client of it
with auth switched off has had an ending on the message of a `401` or `403`
since 4.65.0, and no target README mentioned it:
`request: 401: Unauthorized: auth is switched off for this client`. The
"Error handling" section of each target README now gives that ending, and
says that a signed request gets none. The SDK itself does not change.

### Read how to switch off a feature that is on by default

This affects an SDK whose model switches a feature on by default, with
`main: kit: feature: <name>: config: options: active: true`. The README told
the reader to set `feature.<name>.active` to enable that feature, and the
REFERENCE to set it to true. Both now say that the feature is on by default,
and how to switch it off. The "Ordering" section of a REFERENCE that covers
both `cost` and `cache` no longer prints a backslash before their names.

### Read a feature's options by the names a client takes

The option tables of each feature, in a target's README and its REFERENCE,
listed 31 options in 5.0.0 under the names the feature's source reads, such
as `retries` for `retry`, `onEntry` for `debug` and `pageParam` for `paging`.
A client refuses each of those with `option_moved`. The tables now list the
names a caller sets, here `count`, `sink` and `param.page`, where a dotted
name is a key inside a block. An option your model moves is listed under its
new name, with a sentence on where to set it where that is outside the
feature's entry. One your model retires, or keeps from the target, is left
out.

A component of your own that calls `featureDocs`, or reads the `option` fact
beside a feature, finds each option under the same names.

### Expect test mode to find a record by a number

A seed's keys are text, so in test mode a call with a number found no
record. Where a route types its id as a number, `load({ id: 8 })` answered
`404` for the record seeded under `8`. In PHP, which holds such a key as a
number, the text `'8'` found none instead. Every SDK target's mock now also
compares a number by its text. A test that relied on that `404` needs an id
that no seed has.

In TypeScript and JavaScript, the mock also wrote a record's key over the
parameter that ends its route. It now leaves a seed's own value in place
where the route takes `{id}` as well, as with `filename` in
`/files/{id}/{filename}`. The other targets already did.

### Expect a file example that ends in a 404 to fail the SDK's tests

The README example tests of `go`, `lua`, `perl`, `php`, `py`, `rb` and `ts`
run the file examples in the README and the REFERENCE against records they
seed. They seeded none for a file whose route has no `{id}`, such as
`GET /boxes/{box_id}/export`. The Go test failed with a `404`, and the other
six passed without reading the file. Each example now has a record under the
values it passes, and in all seven a file example that ends in a `404` fails
the test. If a component of your own writes a file example, let it pass the
values that the generated example passes.

### Expect `go-cli` and `go-mcp` to name an unset variable where your scheme signs

This affects a project that sets `main.kit.config.auth.required` and whose
primary scheme signs each request. While a credential variable is unset, its
`go-cli` and `go-mcp` exit with the SDK's `auth_required` error. They now add
the line that they add under any other scheme, such as
`ACME_SECRET is not set`, and the README of each describes it. The error
itself does not change. A script that reads the error output gets one more
line.

In a project that requires its credential and has the `secrets` feature on by
default, a client is made without those variables. Under a scheme that does
not sign, the README of each said that the client is refused. It now
describes the line that follows a `401` or `403`, which is what you get.

### Read the proxy from the environment in every target

With `env` on, the `proxy` feature reads `HTTPS_PROXY` or `HTTP_PROXY` where
its `url` is empty, and `NO_PROXY` where its `bypass` is. Only `go`, `py`,
`lua` and `elixir` read all three. The other targets took the defaults of
those two options for a value the caller had set:

| Target | Did not read |
| --- | --- |
| `ts`, `js`, `php`, `java`, `kotlin`, `scala`, `csharp`, `swift`, `rust`, `c`, `cpp`, `zig` | `NO_PROXY` |
| `ocaml` | `HTTPS_PROXY` and `HTTP_PROXY` |
| `rb`, `perl`, `clojure` | any of the three |

So a client with `env` on now reaches a host that `NO_PROXY` names without the
proxy, and in `rb`, `perl`, `clojure` and `ocaml` it finds the proxy the
environment names. An option you set still comes before the environment.

A client whose `proxy` feature is on and names no proxy now leaves each request
as it is. In `ts`, `js`, `py`, `rb`, `perl`, `elixir`, `ocaml` and `clojure` it
put an empty proxy on the request and called your `agent` function with an
empty address.

### Expect a followed link's path as the server wrote it

A `Link` header or a body's next URL can name a path with a double slash in
it, such as `/v1//items?page=2`. For one of those the `paging` feature asked
for `/v1/items?page=2`, in every target but `java`, `kotlin` and `scala`. The
request now keeps the path as the server wrote it.

The change also keeps the request on the right host where the client's `base`
names none, as `/api` does in a web page that calls its own server. A next URL
of `/.//other.example/items` resolves to the path `//other.example/items`,
which a browser reads as a URL on `other.example`, so the request went there
with the client's credential. It now starts with one slash, and stays on the
page's own host.

### Expect an empty `methods` or `ops` list to name none

Five feature options are lists that name what the feature acts on: `methods` of
`cache`, `methods` and `ops` of `idempotency`, and `ops` of `paging` and
`streaming`. In `go`, `py` and `elixir` an empty one was read as the option's
default, so `methods: []` still cached each `GET`. It now names none, as in
every other target. Leave the option out where you want its default.

### Change a feature's defaults in your own model

A project can now set any default of a bundled feature under
`main: kit: feature: <name>: config: options:` in its own model, and a list
it sets replaces the bundled list whole. Before, generation stopped with
`Cannot unify values` on nearly every number, string and boolean set there,
the `active` of `binary` included.

A list was worse, because nothing said that it had no effect: one that
matched the start of the bundled list was read as the bundled list. A model
that sets `statuses: [408, 425]` for `retry`, for example, now retries those
two alone. If your model sets a list for `cache`, `debug`, `idempotency`,
`retry` or `secrets`, check that it names everything you want.

### Pass a `logger` to the `log` feature in `zig`

The `zig` target ignored the `log` feature's `logger` option and wrote its line
to standard error. A function you pass as `logger` now receives each record
instead, cleaned of secrets as the line is, and at every `level`, as in the
other targets.

In `java`, `kotlin` and `scala` the feature asks a logger you supply whether it
writes the record's level before it builds the record, so a logger that you
have turned down costs a call nothing.
[The `log` feature's reference](../reference/features.md#log) lists what
`logger` takes in each target.

### Read a corpus section as inert where no case of it can run

The feature corpus of `ts`, `js`, `go`, `py`, `rb`, `php`, `perl` and `java`
failed in two kinds of SDK that have nothing wrong with them. One is an SDK
whose every operation needs an argument, such as a path parameter, so the
runner has no call to make. The other is an SDK whose project switched an
option off that a case sets, as `main: kit: option: 'feature.retry.jitter':
active: false` does. Such a case is now skipped with a line that names what it
needs, and a section left with no case to run says so:

```text
skip "a transient failure is retried until the transport answers": needs the feature.retry.jitter option, which this SDK does not have
feature.retry: inert (this SDK can drive none of its cases)
```

Where a project's compiled corpus has no `feature` or `option` section, the
runner's skip now says how to get one: re-scaffold the project with the current
create-sdkgen.

### Expect the definition suite to check two more kinds of operation

In `ts` and `js`, `test/definition.test.*` holds each operation to the API
definition, as
[How to check a generated SDK against its API definition](check-against-the-definition.md)
describes. It now covers two kinds of operation that it did not:

- **An operation whose security scheme only your guide declares.** The suite
  expected no credential there, so nothing checked that the SDK sent one. It
  now checks the credential as your model describes it, and can find a key
  that goes out in the wrong place.
- **A file whose endpoint takes a header or a cookie.** The suite reads and
  writes a file through the entity's `binary(slot)` handle, and it left the
  header out of the handle's call, so the test failed with `header parameter
  not sent as a header`. It now gives each header and cookie to the call. If
  your `test/sdk-test-control.json` skips such an operation, remove the skip.

### Expect a short `Config.d.ts` in `ts`

The declarations that a `ts` package publishes no longer spell out its whole
configuration as a type, which took 232 KB in an SDK of 38 entities. The
compiler of every project that installs the package reads that file. Each part
of the configuration is now declared as a record of `any`.

## Upgrade to 5.2.0

An active `station` feature exempts a client as an active `secrets`
feature does: a project that requires its credential makes the client
without it, and the message of a `401` or `403` to its call ends at the
status. That holds where a caller's `extend` supplies the feature, as
station's `adopt()` does. Station places the credential after the auth
step, except under a scheme that signs, where it places nothing and the
`hmac` feature refuses a call while the key is unset.

In an SDK that carries the feature, the README says which ways of
building the client keep the key out of its options, names
`<instance>.secret` beside `<instance>.apikey` under HTTP Basic, and under
a scheme that signs says the signing key stays with the SDK. Where the
project requires its credential and switches `station` on by default, the
quick start no longer says that a client made without it fails, and the
README of `go-cli` and of `go-mcp` describes the line that follows a `401`
or `403`, as it does with `secrets` on.

Where a `ts` or `js` SDK writes its config as data, `new Config()` now
builds the whole config, as it does where the config is a literal. The
config is written as data where `main.kit.config.repr` is `'data'`, where
it passes 256 KB of JSON and `repr` is not `'literal'`, and wherever the
option records move or switch off a default it holds. The SDK's
shared-config test then runs, where it skipped with `this SDK has no
entity`.

The [4.68.0 section](#move-apidef-to-9-with-this-release-not-before) now
gives the `@voxgig/apidef` range the generator declares, from 8.25.0 up to
11.0.0, which it excludes. apidef 11.0.0 is on npm and outside that range.
[The safe path](#the-safe-path) is the whole upgrade.

## Upgrade to 5.3.0

Two things change in how a client takes the options it is built with, in
every target. Construction now refuses a value given where an option takes a
map, where it used to put a map of defaults in its place and build the
client: read
[Pass a map where an option takes one](#pass-a-map-where-an-option-takes-one).
With auth switched off, the `secrets` feature now names its secret as it does
with auth on, so a client that exchanges a refresh token is built, as
[Expect a client with auth off to name its secret](#expect-a-client-with-auth-off-to-name-its-secret)
describes.

### Pass a map where an option takes one

`allow` and `clean` are maps that hold options with defaults: `allow.method`
and `allow.op`, and `clean.keys` among others. A value of another kind given
in place of such a map was replaced by a map of those defaults, so
`allow: 123` built a client as if `allow` had not been given. Construction now
refuses such a value where it used to accept it with defaults. The error is
`options_invalid`, with the validation message that names the option:

```text
Expected field allow to be map, but found integer: 123.
```

The map that test mode switches the mock on in is held to the same rule.
Beside `test: { active: true }`, a `feature` that is not a map, or a
`feature.test` that is not one, was replaced by the switch, and is now refused
as well.

A map given there is read as before, an empty one included, and `null` still
reads as an option left out. Where construction now refuses a value, pass the
map the option takes, or leave the option out to take its defaults.

### Expect a client with auth off to name its secret

The `secrets` feature asks its provider chain for the credential by the id of
the option the API's scheme reads it from, such as `apikey`, unless its `name`
option gives another. With auth switched off it named that secret `''`, so it
could not seat a refresh token given as the `refresh` option. A client built
with the refresh grant, auth off and no `name` failed in one of three ways,
by target: the constructor threw, as the `ts` one did with
`sekreto: invalid name:`, the client refused every request, or the token was
left out of the chain.

The secret now has the same name with auth on or off. Auth off still means what
it did: the feature asks the chain for nothing, refreshes no access token and
retries no refusal. An SDK whose config declares no auth, as for an API whose
spec declares none, has no scheme to name the secret by. There an empty `name`
names no secret, construction goes ahead, and a `refresh` given in code stays
out of the chain unless `name` is set, as [the `secrets`
reference](../reference/features.md#secrets) describes.

## Upgrade to 5.4.0

5.4.0 sends the schemes that an API declares together as one set, where
5.3.0 sent one scheme, and chooses among the sets where the client names
none. The generator now needs apidef 9 or 10, as
[Move apidef to 9 or 10 with the generator](#move-apidef-to-9-or-10-with-the-generator)
describes. Then take [the safe path](#the-safe-path).

A client of an API that declares one scheme sends what it sent before,
unless that scheme signs, refreshes its token, or is one the generator cannot
send. Where an API declares more than one way to authenticate, four things
can change what a test of a client expects: the set a client sends where
it names none, the end of `scheme_placement`, `hmac_inactive` only where
the project requires its credential, and the words of `auth_required`
where several sets carry a credential. The parts below describe each, with
two new refusals and a new ending of the message of a `401`. Every SDK
target bundled with the generator takes the change in this release. The
language pack's dart, haskell and lean SDKs take it in the pack's first
release that requires 5.4.0, and until then behave as in 5.3.0.

### Move apidef to 9 or 10 with the generator

The generator accepts `@voxgig/apidef` from 9.0.0 up to 11.0.0, which it
excludes, where 5.3.0 accepted it from 8.25.0. `package update` raises a
project's apidef 8 in the same install, as it raises any library that the
release's range excludes, and the next `npm run generate` builds the model
with it. A project that moves from apidef 8 reads
[Move apidef to 9 with this release, not before](#move-apidef-to-9-with-this-release-not-before)
first, since apidef 9 writes the API's schemes in another form.

### Expect a client to send the set it holds a credential for

5.3.0 sent the scheme of the server a client chose, else the API's primary
scheme. A client now sends a set: the one its `auth.scheme`
option names, else the chosen server's, else the first set whose every
credential option holds a value, else the API's first set, with whatever
the client holds. So a client that sets only the option of another scheme,
such as `token` where the primary scheme reads `apikey`, sends the token,
where 5.3.0 sent no credential. A set of several schemes sends each of
them, where 5.3.0 sent the first by name. A client that names its scheme
sends it as before. [Sets of schemes](../reference/model.md#sets-of-schemes)
describes the sets.

### Name a set, or a scheme by its new kind

`auth.scheme` names a set: a scheme sent alone, by the name the API
declares, as before; schemes sent together, by their names joined by `+`
in any order; or a kind that only one scheme has. A name is matched before
a kind. A server's `scheme` in the guide may name a set in the same way.

Two kinds are new: `client`, for an `oauth2` scheme whose token the client
refreshes with its own id and secret, and `refresh`, for one that refreshes it
with a refresh token. 5.3.0 gave such a scheme the kind `bearer`, so a client
that names it `bearer` is refused with `scheme_unknown`, or sends another
bearer scheme where the API declares one. Name it by its declared name, or by
`client`.

`scheme_unknown` and `scheme_ambiguous` list the sets by name. A scheme that
the API sends only together with another is refused by its own name with
`scheme_unknown`, naming the sets that hold it: name the set instead. A
server in the guide whose `scheme` names such a scheme fails generation, as
in 5.3.0, and the error now names the sets, unless the scheme is the one
5.3.0 took as primary, as described under
[Expect no credential from a set the generator cannot send](#expect-no-credential-from-a-set-the-generator-cannot-send).

### Expect each scheme of a set where the API declares it

5.3.0 placed a credential where the primary scheme places it, and refused a
client that chose a scheme placed elsewhere with `scheme_placement`. A
client places each scheme where the API declares it, under the
scheme's own name and with its own prefix, so that refusal is gone, and
such a client sends its credential where the API reads it.

`auth.name` and `auth.prefix` still apply to a set of one scheme. A client
whose set holds several schemes, and that sets either option, is refused
with `set_placement`, naming the set:

```text
<Name>: the auth set 'apiemail+apikey' places each of its schemes where the API declares it, so it takes no auth.name option
```

### Expect `hmac_inactive` only where the project requires its credential

5.3.0 refused a client whose scheme signs while the `hmac` feature is off,
outside test mode, with `hmac_inactive`, although the API can leave an
operation open. A client is refused so only where the project
sets `main.kit.config.auth.required`, and there whether or not its
`secrets` or `station` feature is active. Elsewhere the client is built,
sends its requests unsigned, and, unless one of those two features is
active, the message of a `401` or `403` to one ends by naming the feature:

```text
request: 401: Unauthorized: the hmac feature is not active
```

A test that expects the refusal from a project that does not require its
credential expects a client instead. A set whose token the `secrets`
feature refreshes gets the same kind of ending where the client holds no token
and the feature is off, after the options that are not set. The README of
an SDK says so where one of its sets signs or refreshes its token.
Three or more options, which only a set of several schemes takes, read as a
list:

```text
request: 401: Unauthorized: the key.id, key.secret and apikey options are not set, and the hmac feature is not active
```

### Read the refusal that names every set

Where the project requires its credential, a client that names
no set and holds no set's credential is refused with `auth_required`. Where
more than one set carries a credential, the refusal now names each of them
in declared order, sets joined by "or" and options by "and", since any one
of them would do:

```text
<Name>: the API requires a credential: set `apiemail` and `apikey`, or `token`, or, for a client that calls only endpoints needing no credential, set auth.active to false
```

A client that names a set, or whose server names one, gets the options of
that set that hold no value, in the words of 5.3.0, and so does a client of
an API with one such set. The exemptions are those of 5.3.0: auth switched
off, test mode, and an active `secrets` or `station` feature.

### Ask the `secrets` feature for each credential of a set

A client asks the feature's chain for each option its set
reads, by the option's id, and each scheme sends what the chain resolved for
its own options, or the option where the chain holds none. A client whose
set holds several schemes refuses `feature.secrets.name` with
`secrets_name`, naming the set, since one name cannot stand for several
options. In a set of one scheme, the name still replaces the id of the
option that the scheme sends as its credential: an API key, a token, the
user name of HTTP Basic or the key id of a signature.

5.3.0 asked the chain for that one option alone. Where the chain also holds
the password of HTTP Basic or the key of a signature, the client now sends
what the chain holds, and the `hmac` feature signs with it.

A scheme that refreshes its token reads its own `client.id`, `client.secret`
and `client.scope` options, spends a `token` given in code before it refreshes
one, and takes the exchange that the definition declares for it beneath the
`exchange` options that the caller sets. Where an API declares one such
scheme, those are the options 5.3.0 read. 5.3.0 took a declared exchange
only from the API's primary scheme, though, and placed a refreshed token as
that scheme places its credential. So where such a scheme is not the
primary, a client that sets its `refresh` option, or its `client.id` and
`client.secret`, now refreshes from the exchange the definition declares for it
and sends the token as it declares, where 5.3.0 refreshed with the feature's
own `exchange` options and sent the token as the primary scheme's
credential. A scheme that refreshes its
token with a refresh token asks the chain for it by the id of its own
`refresh` option, then, where the chain holds nothing under that id, by the
name 5.3.0 asked: the name of the credential.

A set whose schemes all sign has no scheme to send a refreshed token, so with
the exchange on, its client refreshes none, where 5.3.0 refreshed one, and each
request goes out as the `hmac` feature signs it.

### Expect no credential from a set the generator cannot send

The fact pass drops a set that holds two schemes which each refresh a token,
and a set that holds a scheme whose name holds `+` where another set has
the same name once each name is split at `+`, since a client could not tell
the two apart. Generation warns of each as `security-set-dropped`, in every
target. Where no set is left, the SDK sends no credential. Unless its set
is dropped so, every scheme 5.3.0 sent is still sent with the options it
read. That includes a Digest scheme and a mutual TLS scheme.

A server whose `scheme` names something 5.3.0 accepted and no set holds
chooses no set: the primary scheme where it opens a set of several, a join
of declared schemes that matches no set, or a scheme only a dropped set
holds. Its clients choose as they would with no default there, and
generation warns of it as `server-scheme-unchosen` rather than failing.

Generation also warns, as `security-set-feature`, where the API's first set
needs a feature that the project's model leaves off: `hmac` for a set that
signs, and `secrets` for one that refreshes its token. Neither warning stops
generation.

### Read the sets from the model

`main.kit.fact.sets` lists the sets a client can send, in declared order,
and each server's fact names its `set`. `main.kit.fact.schemes`, each
scheme's `primary`, `needs` and `credential`, and `main.kit.fact.auth` keep
their values from 5.3.0, so a component that reads them, a pack's among
them, reads what it read before. The generated config of an
SDK carries `sets` beside `schemes`, and each server its `set` where it
names one.

## Upgrade to 5.4.1

5.4.1 fixes six cases of the credential sets that 5.4.0 introduced, in every
SDK target bundled with the generator. Each case needs an API that declares
more than one scheme, or a project that binds a credential to an option of
its own. It also runs the credential cases of the feature corpus in an SDK
whose base URL needs a server variable, and makes the generated clean test
pass for two shapes of API where it could not build a client.
[The safe path](#the-safe-path) is the whole upgrade.

### Expect no credential from a set of two signing schemes

The fact pass also drops a set that holds two schemes which each sign a
request, since the `hmac` feature signs with one. 5.4.0 signed such a
request with the first of the two alone. Generation warns of the set as
`security-set-dropped`, as it does for the sets that
[Expect no credential from a set the generator cannot send](#expect-no-credential-from-a-set-the-generator-cannot-send)
describes, and where no set is left the SDK sends no credential.

### Expect a call's own header to keep only that header

Where a call passes a header of its own under a name that a scheme of the
client's set sends as a header, 5.4.0 also left on the request a query
parameter or a cookie of that name that a scheme of the API's first set, or
of the client's set, sends. 5.4.1 keeps the call's header and removes the
others, as 5.4.0 did for a call that passes no such header.

### Expect each credential given in code under its own record

The `secrets` feature asks for the credentials that a client is given in
code before it asks its providers. 5.4.0 kept them under the names that an
environment variable would take, so two records whose names differ only in
`.` and `_` read one value. 5.4.1 keeps each under its record's own name.
The records that the generator binds by default never met so; a project's
own binding could.

Where code gives a credential under a record name that sekreto refuses,
as the `auth.name` option can set, the first request that resolves it
fails with sekreto's error in every target. In ts and js, 5.4.0 refused
to build such a client.

### Expect the declared scope in the chosen scheme's token request

Where the client's set refreshes its token with a client credentials scheme
whose scope has an option of its own, as a second such scheme's does, 5.4.0
put the scope that the API declares at the `secrets` feature's
`exchange.scope`, which that scheme does not read, and its token request
went without a scope. 5.4.1 puts the declared scope at the scheme's own
scope option, unless the caller set that option.

### Expect a partial resolution to be asked again

Where the client's set refreshes its token beside a credential that the
providers supply, and the providers did not supply it, 5.4.0 kept the
resolution while the feature's `cache` option was on, so the providers were
not asked again. Zig kept such a resolution for a set that refreshes no token
as well. 5.4.1 keeps only a resolution that supplied every credential of
the set. OCaml keeps no resolution and asks its providers on every
request, so nothing changes there.

### Read the empty parts of a set's name in Ruby, Lua and C++

`auth.scheme` names a set by its schemes' names joined by `+`, in any
order. Ruby dropped the empty parts at the end of such a name, and Lua and
C++ dropped every empty part, so where a scheme's own name ends in `+`, the
name of its set could choose another set. Every other target kept them
already, and 5.4.1 keeps them in Ruby, Lua and C++ too.

### Expect the credential cases to run where a server variable is required

The feature corpus runners of `ts`, `js`, `go`, `py`, `rb`, `php`, `perl`
and `java` build a live client for each case that sets `test.active` to
`false`, as several credential cases in the corpus of create-sdkgen 0.41.0
do. Where the API's base URL names a server variable with no default, 5.4.0
built that client without the variable, so construction failed with
`server_var_required` and the case failed. 5.4.1 gives such a client
`test-<name>` for each variable that the case leaves out, as test mode does.

### Expect the clean test to pass where a set sends several schemes

Each SDK target generates a clean test, `test/clean.test.<ext>`, that
builds its client with canary credentials and searches everything that
leaves the SDK for them. One of its clients renames the credential at run
time through `auth.name`, which a client whose set sends more than one
scheme refuses, so for such an API the 5.4.0 test failed before it searched
anything. 5.4.1 leaves the rename out where the set sends more than one
scheme.

### Expect the clean test to pass where an option moves a credential

The clean test also gives a canary to each credential record that the
client's set does not send, so that a record registered as a secret is
searched for as well. 5.4.0 set each such canary under the record's id,
which a client refuses where the project's model moves that option to
another path, so the test failed before it searched anything. 5.4.1 sets
each canary at the path the client reads.

## Upgrade to 5.5.0

5.5.0 changes what a generated SDK does with a call that times out and with a
header you set yourself, and corrects documents that did not do what they print.
Most projects need do nothing beyond [the safe path](#the-safe-path). Three kinds
of code of your own can need an edit:

- a feature that wraps the transport, where
  [a timed out call](#a-timed-out-call-holds-nothing-its-attempt-wrote) runs its
  attempt on another thread,
- a README component that prints a mock client, which can need
  [a seed](#expect-a-readme-test-to-run-a-mock-client-as-printed),
- a JavaScript file that names a type of the `js` SDK, which needs
  [the new name](#name-a-type-of-the-js-sdk-by-its-import).

### A timed out call is charged to its operation

The `cost` feature priced an attempt when its answer arrived. The `timeout`
feature gives up on an attempt before that, so a call that timed out ended with
nothing spent. Its attempt was charged when it landed, as a second call filed
under `_.direct`, and an attempt that never landed was not charged at all. In
`elixir` and `rb`, where the deadline ends the attempt, no timed out attempt was
charged.

An attempt that is still running when its operation ends is now charged at that
moment, to that operation, at the price in `rates` or at `unit`. An answer that
arrives later changes nothing. You can notice this where calls time out:

- `total`, `ops` and `actors` hold the spend as soon as the call has failed,
  and one request counts as one call.
- `_.direct` holds the calls of `direct()` and `graphql()` alone.
- With `overrun: 'deny'` a timed out call uses up its share of the budget, so
  the next call can be refused where it was sent before.

`py`, `php`, `perl`, `lua`, `rust`, `zig`, `c` and `ocaml` charged a timed out
attempt to its operation already.

### A timed out call holds nothing its attempt wrote

In `go`, `java`, `kotlin`, `scala`, `csharp`, `swift`, `cpp` and `clojure` the
`timeout` feature runs each attempt on another thread. An attempt that it gave
up on went on writing to the call while your code read the error. The attempt
now works on a copy of the call, and the call takes what it wrote only where
the answer arrived in time.

So the `explain` record of a call that timed out no longer holds what a feature
inside the deadline wrote there, such as its `netsim` entry, and the headers on
the error's request are the ones the call was prepared with.

A feature of your own that wraps the transport in one of these targets reads
its call from that copy, so two habits need a change:

- State it finds by the context object itself is not there, because the copy is
  another object. Keep it on the call's `out`, which the copy carries.
- An object it keeps on `out` and changes in the wrapper is the same object in
  the copy and in the call, so change it under a lock.

### Tests without a credential skip where a feature supplies it

Two tests of each target's construction suite build a client with no credential.
One checks that its request carries none, or that construction refuses it, and
the other reads what a `401` to it says. Where your project's model starts the
`secrets` feature, or a `station` feature, that feature supplies the credential,
so both tests could fail on an SDK with nothing wrong in it. They skip there,
and each names the feature:

```text
keyless: skipped, the secrets feature resolves the credential
```

`test_data_keyless`, in the `test/test_keyless.py` of `py-data`, skips the same
way. A test of the suite that needs a client the SDK refuses switches both
features off for that client. If your project changed its copy of a construction
test to get past this, take the change out.

### An upload reports nothing after its call has ended

A server can answer an upload before it has read all of it, with a `413` for
example, and a transfer can be cancelled or run out of time while the transport
is reading its source. That last read landed after the call had returned, and
in `ts`, `js`, `go`, `java`, `kotlin`, `scala`, `swift` and `clojure` it was
still counted, so `progress` could be called once more. It now changes nothing.

### Expect a test-mode example to seed the record it loads

The example under "Use test mode" in each SDK target's README, and the one
under "Offline unit testing" in the root README, now seed the mock client
with the record that they load:

```ts
const client = DemoSDK.test({
  entity: {
    planet: {
      '1': { id: 1 },
    },
  },
})
const planet = await client.Planet().load({ id: 1 })
```

In 5.4.1 most of them made a mock client that holds no record, and the
TypeScript one in the root README seeded another id than the one it loads,
so as printed they ended in a `404`. An id has the type that the model gives
it, and the key of a record is text, as
[the `test` feature](../reference/features.md#test) says.

### Expect a README test to run a mock client as printed

The README example tests of `go`, `lua`, `perl`, `php`, `py`, `rb` and `ts`
put a seeded client in the place of a mock client that a block makes, and
took a `404` for a pass. They now run such a block as it is printed, and a
`404` fails it. `go` used to compile the block without running it. A project
whose own README component prints a block that makes a mock client, and
loads a record that the block does not seed, now has a failing README test,
which quotes the block. Seed the record there, as the generated examples do.
A block that uses the `client` a page made before it still runs against a
seeded client, where a `404` passes.

### Read the corrected documents

These parts of a generated SDK's documents did not say what its code does. The
code is the same, and the documents now agree with it:

- **`REFERENCE.md`, "Field Usage by Operation"** marks each operation whose
  call takes the field. It used to mark only an operation that gives the field a
  type or a need of its own, so a field that every create requires showed `-`.
- **`REFERENCE.md`, "Features"** switches on the features that start off, and
  no other. Where every feature starts on, it has no such example.
- **`REFERENCE.md` of `go`, `java`, `js`, `kotlin` and `ts`** shows the imports
  that its examples use, and so does the root README's quick start in `go` and
  `java`.
- **The README of `ts` and `js`, "Entity instances are stateful"**, shows a
  match that holds the id of the entity's parent too.
- **`REFERENCE.md` of `ts`, an example that writes a file,** names the record
  with `match()` where the record has no field for a parameter of the route.
  With `data()`, as it was, the example did not compile.
- **The README of `go-cli` and `go-mcp`** says of each credential variable what
  the API's scheme does with it. Where the scheme signs a request, the secret is
  the signing key and is never sent.

### Name a type of the `js` SDK by its import

The JSDoc types of the `js` SDK, in `src/DemoTypes.js`, belong to a module now.
They used to be global to a project that checks the SDK's JavaScript, so an
entity named `Blob` met the browser's own `Blob`. A file that named a type bare,
as `{Planet}`, names it by the file that holds it:

```js
/** @type {import('@voxgig-sdk/demo-sdk-js/src/DemoTypes').Planet} */
const planet = { id: 'p1', title: 'Mars' }
```

A list field is typed `Array<*>`, since TypeScript 7 refuses a plain `Array` in
a checked file. The argument of `patch()` has the type of a patch, where it had
the type of an update.

### Expect a caller's credential header to go out in any case

An application can set the header its API takes the credential in, such as
`Authorization`, in the client's `headers` option. The client now compares
that name without case. Earlier releases looked for the name in lower case
alone, so two spellings of one header went two ways:

| The client | `authorization` in `headers` | `Authorization` in `headers` |
| --- | --- | --- |
| Places no credential: it holds none, `auth.active` is `false`, or its scheme signs and the `hmac` feature is off | Goes out as set. It was removed. | Goes out as set, as before. |
| Places a credential | Gives way to the credential, as before. | Gives way to the credential. The request held both. |

So a client that holds no credential now sends an `authorization` header you
give it, and the message of a `401` to that request no longer names an option
that is not set. A client that places a credential sends one header under
that name. To send a header of your own in place of the credential, leave the
credential option unset, or pass the header on the call.

In a set of several schemes, a header named as the header of a scheme that
the client holds no credential for goes out beside the credentials of the
others, where a lower-case one was removed. A header named as one of the
API's first set gives way as soon as the client sends a credential of another
set. [The model reference](../reference/model.md#sets-of-schemes) gives the
rule. The client registers the value as a secret under any name the API
declares, so no error or log line shows it, and a redirect to another origin
does not carry it.

A credential that the API takes in the query or in a cookie is placed as
before. [5.6.0 gives both the same rule](#expect-a-credential-you-set-in-a-cookie-or-in-the-query-to-go-out).

### Expect a direct call's `headers` to replace the client's in any case

A header that you pass in the `headers` of `direct()` or `prepare()` now
replaces the client's header of that name whatever the case of either, as a
header of an entity operation's control does. Earlier releases compared the
two names as written, so a request held both the client's `X-Trace` and the
call's `x-trace`.

The same holds for the header that carries the credential: one that you pass
there goes out in place of the client's credential, as one in the call's
control does. In 5.4.1 the credential replaced a lower-case `authorization`
passed there, and an `Authorization` was in the request beside it.

### Expect the client's `headers` to replace a default in any case

A header that you set in the client's `headers` option now replaces the
project's default header of that name whatever the case of either. The default
is what the model's `main.kit.config.headers` sets, and in most projects it is
`content-type` alone. Earlier releases compared the two names as written, so
beside a `Content-Type` of yours the default went out too. In `rb` and `perl`
the default was the one sent, and in `go` one of the two, by chance.

### Expect the `secrets` feature to leave the header a call passes

A call can pass the credential header itself: as a header argument that its
operation declares, in the `headers` of its control argument, or in the
`headers` of `direct()`. With the `secrets` feature active, that header now
goes out as the call passed it, and the client refreshes no token when the API
refuses it. Earlier releases replaced it with a credential of the client's:
in most targets on every request, and in `ts`, `js`, `py`, `rb` and `php` on
the request sent again with a token refreshed after the refusal.

The feature also leaves a header of the `headers` option alone while its
chain resolves nothing, and with auth off, as a client without the feature
does. Several targets removed it.
[The features reference](../reference/features.md#secrets) describes both.

## Upgrade to 5.6.0

5.6.0 accepts apidef 11, lets one program hold two generated SDKs, and sends the
same request whatever the language of the machine. Most projects need do nothing
beyond [the safe path](#the-safe-path). Read the part that names your project:

| Your project | Read |
| --- | --- |
| moves to apidef 11, now or later | [Move apidef to 11 with this release, not before](#move-apidef-to-11-with-this-release-not-before) |
| names a part of a `lua`, `php`, `rb` or `cpp` SDK other than its client | [Use two generated SDKs in one program](#use-two-generated-sdks-in-one-program) |
| builds or reads a type from a type module of `c`, `rust`, `swift`, `cpp` or `java` | [Expect other members in the type modules of C, Rust, Swift, C++ and Java](#expect-other-members-in-the-type-modules-of-c-rust-swift-c-and-java) |
| publishes a `lua` or `perl` SDK, or names its rockspec | [Install a `lua` or `perl` SDK as a package](#install-a-lua-or-perl-sdk-as-a-package) |
| marks an option `required`, or gives an option of a feature a `default` | [A feature's required option is asked for only where the feature is on](#a-features-required-option-is-asked-for-only-where-the-feature-is-on) |
| sets a credential of its own in a cookie or in the query | [Expect a credential you set in a cookie or in the query to go out](#expect-a-credential-you-set-in-a-cookie-or-in-the-query-to-go-out) |
| has an API definition that names the API's own key, or a header of `main.kit.config.headers`, as a parameter of its operations | [Leave out what the client sends by itself](#leave-out-what-the-client-sends-by-itself) |
| passes `direct()` or `prepare()` a path that holds a query | [Expect a path to keep the query it holds](#expect-a-path-to-keep-the-query-it-holds) |
| sends a write without a body from a `php`, `rust`, `lua`, `perl`, `elixir` or `rb` SDK, or a `DELETE` without one from any SDK | [Expect a write without a body to state its length](#expect-a-write-without-a-body-to-state-its-length) |
| gives the `validate` feature a `sink` | [Expect a `validate` sink to be called for a wrong file, with masked values](#expect-a-validate-sink-to-be-called-for-a-wrong-file-with-masked-values) |
| reads the errors that the `retry` feature records | [Expect a masked error in the record of `retry`](#expect-a-masked-error-in-the-record-of-retry) |
| runs a `c`, `cpp`, `lua`, `java`, `scala`, `clojure` or `csharp` SDK in a language other than English | [Send the same request in every language](#send-the-same-request-in-every-language) |

### Move apidef to 11 with this release, not before

The generator accepts `@voxgig/apidef` from 9.0.0 up to 12.0.0, which it
excludes. Each release from 5.4.0 to 5.5.0 accepts versions below 11.0.0 alone,
so a project that installs one of them beside apidef 11 fails at `npm install`
with a peer conflict. Move the generator first, by the safe path.

Then read which `@tabnas/jsonic` the project holds:

```bash
node -p "require('./node_modules/@tabnas/jsonic/package.json').version"
```

A project first installed since September 28, 2026 holds 0.7.2 or later, and
there an ordinary install moves apidef:

```bash
npm pkg set 'devDependencies.@voxgig/apidef=~11.1.0'
npm install
npx voxgig-sdkgen doctor
npm run generate
```

An older version, which an older lockfile or `node_modules` holds, needs a new
install. Delete both before `npm install`:

```bash
rm -rf node_modules package-lock.json
```

apidef needs a newer `@tabnas/parser` than the one that `aontu` pins, and an
ordinary install keeps the version of each package that the project holds. The
older `@tabnas/jsonic` is then left on the newer parser, and every command that
reads the model stops with this error, which a new install repairs:

```text
[jsonic/unexpected]: unexpected character(s):
```

### Pass arguments under the names the API declares

From apidef 11, a query, header or cookie argument has the name that its
parameter declares. Earlier versions write the name in snake case and in the
singular:

| The definition declares | apidef 9 and 10 | apidef 11 |
|---|---|---|
| the query parameter `include_sources` | `include_source` | `include_sources` |
| the query parameter `pageSize` | `page_size` | `pageSize` |
| the query parameter `filter[name]` | `filter_name` | `filter[name]` |
| the header `X-Request-Id` | `x_request_id` | `X-Request-Id` |
| the cookie `session-id` | `session_id` | `session-id` |

The URL and the headers of a request stay the same, for each argument was
always sent under its declared name. A path parameter keeps its argument's
name too. So once apidef has moved, change every call that passes one of these
arguments:

```ts
// before
await client.Item().list({ box_id: 'b1', page_size: 10, x_request_id: 'r1' })

// after
await client.Item().list({ box_id: 'b1', pageSize: 10, 'X-Request-Id': 'r1' })
```

Change the entries of the client's `params` option that give a query argument a
default as well, unless they have the declared name already, and the project's
own tests and documents. The diff of `.sdk/model/entity` after `generate` lists
the names that changed, each on an `n:` line. The `or:` line that follows it
holds the declared name.

**No client refuses an earlier name.** A list, load, or remove sends it as a
query parameter that the API does not declare, and a create, update, or patch
sends it in the body. The types of `ts` report one that a call writes out in
its argument.

To keep an earlier name, rename the argument in the project's guide,
`.sdk/model/guide/guide.aontu`, under the path and by the kind of parameter it
is:

```aontu
guide: entity: item: path: "/boxes/{box_id}/items": rename: {
  query: { include_sources: include_source }
  header: { "X-Request-Id": x_request_id }
  cookie: { "session-id": session_id }
}
```

The request still sends the declared name. A rename that the guide already has
for such an argument keeps working, whether its key is the declared name or the
name that apidef 10 gave.

A declared name need not be an identifier. A call passes it as a string key,
`'page[size]'` in `ts`, and the typed structs of `go` hold it in a field's
`json` tag. [Typed models](../reference/typed-models.md#names-in-a-type-module)
lists what each type module declares for such a name.

### Expect no body where the definition declares none

From apidef 11, the model marks a `POST`, `PUT` or `PATCH` operation whose
definition declares no request body, with `nb: true` on its point. When a call
passed nothing beyond the arguments of such an operation, a create, update or
patch sent `{}` as JSON, or the arguments that share a name with a field of the
record. It now sends no body and no `Content-Type`, because some servers refuse
a request that declares JSON and holds none. A `Content-Type` that the call
passes in its own `headers` still goes out. A list, load, or remove that the API
routes to such an operation sent no body before, and now sends no
`Content-Type` either.

**A name beyond the arguments is still sent, as JSON.** A definition can have
left its body out by mistake, and the SDK does not drop what a call passes:

```ts
// POST /sessions declares no request body.
await client.Session().create({})             // sends no body
await client.Session().create({ note: 'n' })  // sends {"note":"n"}
```

The operation's type takes its arguments alone, where it took every field of
the record before. The types of `ts` report a field that a call writes out, but
not on an operation without an argument, such as `POST /sessions`.

Look for these operations once apidef has moved:

```bash
grep -rn 'nb: true' .sdk/model/entity
```

Then ask of each whether the API takes a body after all. A definition can
forget one: of 189 such operations in nine definitions of real APIs, about 20
look like it, among them updates that name nothing to change. That count comes
from reading the definitions, and not from calling the APIs. Where the API
takes a body, declare it in the definition, and the operation sends it and is
typed by it. Where the definition is not yours to change, name the body's media
type in the project's guide, `.sdk/model/guide/guide.aontu`, under the path and
the operation:

```aontu
guide: entity: member: path: "/members/{member_id}": op: update: body: media: "application/json"
```

The operation then sends its body as before, `{}` included. Its type names no
field of it, since only a definition says which it takes.

### Use two generated SDKs in one program

Two SDKs that sdkgen generated shared names, so in some languages one program
could not hold both. `lua` and `cpp` gave no sign of it: the second client
sent its API key to the first SDK's server. In `php` the program stopped with a
fatal error. The parts that two SDKs shared now carry the name of their own SDK:

| Target | What moved | What the earlier name does |
| --- | --- | --- |
| `lua` | Every module but the main one is in a `<name>_sdk/` folder: `core.context` is now `<name>_sdk.core.context`. | It answers once the main module is loaded, unless your program has a module of that name. |
| `php` | The entity classes, the typed models and the libraries the SDK carries are in the namespace `<Name>SDK`: `PlanetEntity` is now `<Name>SDK\PlanetEntity`. | It answers, unless your program has a class of that name. The names in `Voxgig\Sekreto` and `Voxgig\Plugin` are gone. |
| `rb` | The two libraries of the `secrets` feature are `<Name>Sekreto` and `<Name>Plugin`, as the struct library has been `<Name>Struct`. | `VoxgigSekreto` and `VoxgigPlugin` are gone. |
| `cpp` | The names in `sdk`, and in the namespaces of the libraries, are in an inline namespace, `<name>_sdk`. | `sdk::Value` still names the same type. |

In `perl`, a second SDK no longer replaces the struct library that the first one
loaded, which printed about two hundred warnings.

The client class, its accessors and its options keep their names, so most
programs need no change. These do:

- A custom provider of the `secrets` feature that raises the library's own
  error names it anew: `<Name>Sekreto::SekretoError` in `rb`, and
  `\<Name>SDK\Sekreto\SekretoError` in `php`.
- A `cpp` program that declares an SDK class itself, rather than including
  `core/sdk.hpp`, includes the header.

A project that keeps source of its own under `.sdk` checks two more things:

- A `cpp` file that opens `namespace sdk {` closes it with a line that reads
  `}  // namespace sdk`, as the templates do. Generation adds the inner
  namespace at both, so a file without the comment no longer compiles. The same
  holds for `sekreto`, `plugin` and `structlib`.
- A component writes the new names itself. `luaPackage(model)`,
  `phpNamespace(model)` and `ownNamespace(model)` give them, each in its
  target's `utility_<target>.ts`. A template needs no change, because generation
  rewrites the shared names it finds there. An entity fragment of your own in
  `php` writes a global class with a leading backslash, as in `\DateTime`, since
  the fragment is in a namespace now.

A project that last generated its `lua` SDK with a generator older than 4.73.0
has no record of its own output, so the modules stay at their earlier places as
well. Delete the `lua/` folder there before you generate.

### Expect other members in the type modules of C, Rust, Swift, C++ and Java

This part concerns a project on any version of apidef. The types of `c` and
`rust` write a member's words in snake case, where they ran them together:

| The model's name | Earlier member | 5.6.0 |
|---|---|---|
| `createdAt` | `createdat` | `created_at` |
| `pageSize` | `pagesize` | `page_size` |
| `expand[]` | `expand__` | `expand` |
| `$body` | `_body` | `body` |

Where two names met in one member, as `page[size]` and `page_size` did, a type
of `c`, `rust`, `swift`, `cpp` or `java` left the second out. It now numbers one
of the two, `page_size2`, and a comment gives the name on the wire. No operation
takes one of these types, so only code of the project's own that builds or reads
one has to change.

### Install a `lua` or `perl` SDK as a package

An SDK installed as a rock, or with `perl Makefile.PL` and `make install`, did
not load. LuaRocks refused the rockspec because of its filename and two of its
fields, and the rockspec listed few of the modules that the SDK holds. On the
Perl side, `make install` installed the files of `lib/` and no others. Now each
package installs every module, and the SDK loads from where the package put it.

| Target | Before | Now |
| --- | --- | --- |
| `lua` | `<name>.rockspec` | `<package>-<version>-1.rockspec`, the only name that LuaRocks reads |
| `perl` | the main module alone is installed | the other modules are installed too, in a `<Name>SDK/` folder beside the main one |

The name of the rockspec now changes with each release of your SDK, and `npm run
generate` deletes the file of the release before. A project that last generated
with a generator older than 4.73.0 has no record of its own output, so delete
`<name>.rockspec` there by hand: where the folder holds two of them, `luarocks
make` stops and asks for one.

The `lua` folder also holds a new file, `.busted`, which makes `busted` test the
checkout where LuaRocks has the SDK installed too. It replaces a `.busted` file
of your own in that folder.

A rock carries no compiled file. The providers of the `secrets` feature that run
a helper written in C work from the source folder, once `make build` has built
the helper there, as the README of such an SDK now says.

### Build a `lua` SDK that has a `binary` plugin

In a `lua` SDK with a plugin of the `binary` feature and without the `secrets`
feature, `make build` and `make test` stopped for a source file that the SDK
does not hold. Both run again.

### A feature's required option is asked for only where the feature is on

Where the model marks an option of a feature as required, a constructor asked
for it whether the client had the feature on or not. With this line, a client
that never retries could not be made without a `jitter`:

```aontu
main: kit: option: 'feature.retry.jitter': required: true
```

The refusal, `option_required`, now goes to a client that has the feature on and
no value for the option. It is the same however the feature came to be on: by
its `active` option, by the list form of `feature`, or by the model. A client
that has the feature off is made without the option, in every target.

### A test client is made without a required option of any type

An option of your own declared with a `type` alone and marked `required` was
refused by validation instead: with `options_invalid`, in test mode as well.

```aontu
main: kit: option: region: { type: '`$STRING`', required: true }
```

A client that leaves out such an option is now refused with `option_required`,
naming it, and a client in test mode is made without it.

### The generated tests and examples set each required option

Marking an option `required` broke the tests that an SDK is generated with, and
the examples in its README: both made clients without the option outside test
mode, and each of those was refused. Every one now sets it, in all twenty
languages and in `py-data`, so the suite of a project that requires an option
passes.

The value is one that the option's `type` takes, such as `1` for a number. If
your API or your project needs a better one, write it as the record's `example`,
a key that is new here:

```aontu
main: kit: option: region: {
  type: '`$STRING`', required: true, example: 'eu-west-1'
}
```

[The model reference](../reference/model.md#what-an-example-gives-a-required-option)
lists the values the generator picks, and the options that get none. If you
changed a test or a component under `.sdk/` to set the option yourself, you can
take that change out.

The documents also say what a client needs: the client options table marks each
required option, and the section of a feature names those it asks for while the
feature is on.

### Set the default of a feature's option in the feature's config

A `default` on the record of a feature's option changed no client, because a
client starts the option from the feature's own config. Nothing said so, and the
README and the REFERENCE printed the record's value as the default. Both now
print the one the client starts from, and generation warns of each such record
(`option-default`). The warning ends with the line that sets it:

```aontu
main: kit: feature: retry: config: options: retries: 5
```

Write that line in your model in place of the record's `default`.

### Take the flag off a required option that has a default

`required: true` on an option each client starts with a value of refuses no
client. Generation now warns of it (`option-required`), and prints the value: it
says so of `headers`, and of `base` where the API definition names a server.
[The model reference](../reference/model.md#a-required-option-every-client-starts-with)
lists the cases, and how to declare an option that a caller has to set.

### Expect a credential you set in a cookie or in the query to go out

Some APIs take their credential in a cookie, such as `sid`, or in a query
parameter, such as `api_key`. An application can set that cookie or parameter
itself. It now follows the rule that 5.5.0 gave
[a credential header](#expect-a-callers-credential-header-to-go-out-in-any-case):
a request carries the client's own credential where the client holds one, and
otherwise what the caller wrote. What a call passes itself goes out either way,
unless it is a query argument that the operation declares. Earlier versions
asked for that argument on every call where the API definition requires it, so
the client's own credential takes its place where the client holds one:

| Where the application sets it | The client places no credential | The client places a credential |
| --- | --- | --- |
| For every request: a cookie in the client's `headers` option, or a parameter in its `params` option | Goes out as written. It was removed. | Gives way to the credential, as before. |
| For one call: a query argument that the operation declares | Goes out as written. It was removed. | Gives way to the credential, as before. |
| For one call: a cookie in the `headers` of the call's control or of `direct()`, a cookie argument that the operation declares, or a parameter in the `query` of `direct()` | Goes out as written. It was removed. | Goes out in place of the credential. The credential replaced it. |

A client places no credential where it holds none, where `auth.active` is
`false`, and where its scheme signs and the `hmac` feature is off. So a client
that holds none now sends a key that you keep in its `params` option, such as a
demo key, and the message of a `401` to that request no longer names an option
that is not set. To send the client's credential on a call, leave the cookie or
the parameter out of the call.

These follow from the rule, or go with it:

- With the `secrets` feature active, the client refreshes no token when the API
  refuses a credential that the call passed.
- The names of cookies and of parameters have a case, so a `SID` cookie is not
  the credential of a scheme that names `sid`.
- One `cookie` header goes out, and it holds your cookies and the client's.
  5.5.0 read only a header written `cookie`, so one written `Cookie` went out as
  a second header.
- The client registers the value as a secret, under the name of any scheme that
  the API declares. No error or log line shows it, and a redirect to another
  origin does not carry it.
- `direct()` and `prepare()` leave the `query` object that you pass them as it
  is. Every SDK but the PHP one wrote the credential into it.

[The model reference](../reference/model.md#sets-of-schemes) gives the rule for a
set of several schemes.

### Leave out what the client sends by itself

An API definition can name its key twice: as the security scheme, and as a
parameter that each operation requires. The client sends its own key by itself,
in a header, a cookie, or the query. It does the same with a header that the
project sets for every request in `main.kit.config.headers`, such as
`X-Version`. Yet a call that left such a parameter out could reach another
route, because the parameter was among the names that choose one. Here each
route of the operation requires the key:

| The call | Before | Now |
| --- | --- | --- |
| `list({ author_id: 'a1' })` | `/books?author_id=a1` | `/authors/a1/books` |
| `list({ author_id: 'a1', api_key: 'KEY01' })` | `/authors/a1/books` | the same |
| `list()` | `/books` | the same |
| `list({ $action: 'latest' })` | refused with `point_no_match` | `/books/latest` |

An argument that the client sends by itself does not choose the route now, so a
call goes where the same call with that argument went already. It still chooses
where its route would otherwise take the calls of another. Where `/mine/books`
requires the key and `/books` does not, `list({ api_key: 'KEY01' })` reaches the
first, and `list()` the second.

A key that the definition requires in the query was also a required member of
the request's type, and each example passed one. Now it is an optional member,
and no example, no README and no help of the command line or the MCP server asks
for it. What an application can notice:

- **A typed call in `go` that sets the member does not compile.** An optional
  member is a pointer there, so leave the key to the client, or pass its
  address:

  ```go
  // before
  book.ListTyped(entity.BookListMatch{ApiKey: "KEY01"}, nil)

  // after
  key := "KEY01"
  book.ListTyped(entity.BookListMatch{ApiKey: &key}, nil)
  ```

  The member of a `rust` or a `swift` type is optional as well. Code of your
  own that reads it has to change, and in `rust` code that builds the type too.
  In every other language a call that passes the key stays as it is.
- With the `validate` feature on, a call without the key is not refused.
- A client in test mode compares the key with no record. A seed that holds an
  `api_key` for this reason alone can lose it.

A component of your own under `.sdk` that reads the names in a point's `q.exist`
calls [`pointSelect`](../reference/api.md#typing-helpers) instead, which leaves
these arguments out.

### The C++ SDK takes a kind for a scheme without a name

`auth.scheme` chooses a scheme by its name, or by a kind that one scheme alone
has. Where the model gives that scheme no name, the C++ SDK refused the kind with
`scheme_unknown`. It now sends the scheme, as every other target does.

### The PHP SDK takes an empty map for an option moved out of its feature

`feature.cost.rates` and `feature.rbac.rules` start as an empty map. Where the
model gives one of them a `path` outside its feature, such as `pricing.rates`,
the PHP SDK refused a client that passed it an empty map: `Expected field
pricing.rates to be at least 1 of map, nil, but found list: []`. It now creates
the client, as the `js`, `py`, `rb` and `perl` SDKs do.

### Expect a path to keep the query it holds

The `path` of a `direct()` or `prepare()` call can hold a query, and so can a
route in your API definition. Earlier releases took that query for a part of
the route. The parameters of the request then started a second query, and a `//`
inside the path's own query lost a slash. The parameters now follow the query
that the path holds, and a fragment ends the URL:

| The call | The URL before | The URL now |
| --- | --- | --- |
| `path: '/x?page=2'` | `/x?page=2` | `/x?page=2` |
| `path: '/x?page=2', query: { size: 5 }` | `/x?page=2?size=5` | `/x?page=2&size=5` |
| `path: '/x?page=2'`, where the API takes its credential in `api_key` | `/x?page=2?api_key=KEY01` | `/x?page=2&api_key=KEY01` |
| `path: '/x?api_key=OWN'`, where the API takes its credential in `api_key` | `/x?api_key=OWN?api_key=KEY01` | `/x?api_key=OWN` |
| `path: '/x?page=2#top', query: { size: 5 }` | `/x?page=2#top?size=5` | `/x?page=2&size=5#top` |
| `path: '/x?next=https://a/b'` | `/x?next=https:/a/b` | `/x?next=https://a/b` |

A `{param}` placeholder in the path's own query is still filled, and one that no
parameter fills is still refused. A path without a `?` or a `#` makes the URL
it made before. If your code worked around the second `?`, by writing every
parameter into `path`, it can stay as it is.

### Expect a write without a body to state its length

This part concerns a project on any version of apidef. A `POST`, `PUT` or
`PATCH` that carries no body now states `Content-Length: 0` in `php`, `rust`
and `lua`, as does a `PATCH` in `perl`. Every other built-in transport already
states it. Some servers answer `411` to a write that states no length. Such a
request comes from `direct()` without a body, and from a list or a load that the
API routes to one of these methods when the call passes nothing to put in it.

In `elixir`, whose HTTP client refuses a `POST` or a `PATCH` without a body, such
a request failed. It is now sent, with an empty one. In `rb`, such a request
declared its empty body as a form where it had no `Content-Type`, and now
declares none.

In every target, a `DELETE` without a body no longer states the client's
`Content-Type`, because Fastify 5 answers `400` to an empty body that is declared
as JSON. A `Content-Type` that the call passes in its own `headers` still goes
out.

### Expect a `validate` sink to be called for a wrong file, with masked values

The `sink` of the `validate` feature is now called for a file field that holds
something other than file content. Before, the sink was not called: the
operation failed without it, and with `mode: 'report'` the request was sent and
nothing said so. `go` and `py` called theirs already. An operation with a wrong
file and a wrong field calls the sink once, with both errors.

The record the sink receives is now a masked copy, as the record of every other
feature is. A value under a name such as `password` or `token` reads
`[redacted]` there, and so does a value the client holds as a secret. If your
sink reads such a value, read it from the data your code passed instead, or name
the keys to mask in the client's [`clean.keys`](../explanation/secret-redaction.md)
option.

### Expect a masked error in the record of `retry`

The `retry` feature keeps the message of each failed attempt's error in its
record, which is `client._retry.retries` in `ts`. That message can quote the URL
of the request, and with it a key that goes in the query. The record now holds
the message masked, as the error that the operation throws does.

### Send the same request in every language

Seven targets let the language of the machine change what an SDK sends, reads
and hides. In German and in many other languages the number 2.5 is written
`2,5`, and in Turkish and Azerbaijani the small letter of `I` is `ı`, so a name
in capitals was read as another name. `clojure`, `csharp`, `java` and `scala`
take their language from the system. `c`, `cpp` and `lua` do so only in a program
that asks for it, with `setlocale(LC_ALL, "")` or `os.setlocale("")`.

Each of them now folds names, writes and reads numbers, and puts names in order
in the same way on every machine. These are the changes you can notice:

| Target | Before | Now |
| --- | --- | --- |
| `c`, in German | a header given the number 2.5 was sent as `2,5`, and a price of `0.25` in a response header counted as 0 | `2.5`, and 0.25 |
| `lua`, in German | a query parameter given the number 2.5 was sent as `2,5` | `2.5` |
| `lua`, in every language | a number in a header or a query had 14 digits at most | as many digits as the number needs |
| `cpp` and `scala`, in Turkish | the value of a key such as `AUTHORIZATION`, written in capitals, was not masked in logs and errors | masked |

The message that refuses a call over the budget of the `cost` feature now writes
both amounts with a point in every language. In German, `c`, `cpp`, `csharp`,
`java` and `lua` wrote a comma. `c`, `cpp` and `lua` also rounded the amounts, in
every language, and now write them in full. A test of your own that compares the
whole message can need the new text.

A feature or a component of your own that changes a name's case or writes a
number still follows the machine. In `c`, `cpp` and `lua`, call the helpers in
`core/ascii.h`, `core/ascii.hpp` and `utility/ascii.lua` instead. On the JVM pass
`Locale.ROOT`, and in `csharp` pass `CultureInfo.InvariantCulture`.

The validation library inside a `c`, `cpp`, `lua` or `clojure` SDK still reads
its own type names by the language of the machine. So in Turkish, no `c`, `lua`
or `clojure` client can be created, nor a `cpp` client that sets the options of
a feature. Until a later release brings the corrected library, start such a
program in another language, for example with `-Duser.language=en` for
`clojure`, or without its call of `setlocale`.

## Upgrade to 5.7.0

5.7.0 walks a paged list to its end in more APIs, bounds what `cache`, `retry`,
`telemetry` and `netsim` keep in memory, and builds SDKs of APIs whose resources
are called like a part of the client. Most projects need do nothing beyond
[the safe path](#the-safe-path). Read the part that names your project:

| Your project | Read |
| --- | --- |
| has the `paging` feature on, or makes tables with `py-data` | [Expect `paging` to follow what the definition says of a list](#expect-paging-to-follow-what-the-definition-says-of-a-list), and the two sections after it |
| has the `cache` feature on | [Expect the cache to hold at most 32 MiB of text](#expect-the-cache-to-hold-at-most-32-mib-of-text) |
| has the `cache` feature on beside `clienttrack` or `telemetry` | [Expect the cache to answer beside `clienttrack` and `telemetry`](#expect-the-cache-to-answer-beside-clienttrack-and-telemetry) |
| has the `timeout` feature on | [Expect `timeout` to cover the body of an answer](#expect-timeout-to-cover-the-body-of-an-answer) |
| has the `retry` feature on | [Expect `retry` to give up at once on what the SDK refuses](#expect-retry-to-give-up-at-once-on-what-the-sdk-refuses) |
| reads the records that `retry`, `telemetry` or `netsim` keeps | [Expect a feature to keep its last 1000 records](#expect-a-feature-to-keep-its-last-1000-records) |
| gives a client a transport of its own as `system.fetch` | [Give a transport's answer a `body` only where it has one](#give-a-transports-answer-a-body-only-where-it-has-one) |
| tests against the mock of the `test` feature | [Expect test mode to find a record by the name its endpoint uses](#expect-test-mode-to-find-a-record-by-the-name-its-endpoint-uses), and the two sections after it |
| sends a boolean in a query or a path from a `py`, `rb`, `php` or `perl` SDK | [Expect a boolean in a query or a path to go out as `true` or `false`](#expect-a-boolean-in-a-query-or-a-path-to-go-out-as-true-or-false) |
| sends a write without a body to a server that asks for a type | [Expect a write without a body to state no `Content-Type`](#expect-a-write-without-a-body-to-state-no-content-type) |
| reads or writes a file through a handle, such as `episode.binary('audio')` | [Expect a file handle to send what the match holds](#expect-a-file-handle-to-send-what-the-match-holds) |
| handles the error of a call that an event stream answers | [Expect the text of an event stream where a call failed](#expect-the-text-of-an-event-stream-where-a-call-failed) |
| calls an API whose JSON starts with a byte-order mark | [Expect JSON after a byte-order mark to be read](#expect-json-after-a-byte-order-mark-to-be-read) |
| has an entity named like a part of the client, such as `direct` or `string` | [Expect another name for an entity called like a part of the client](#expect-another-name-for-an-entity-called-like-a-part-of-the-client) |
| has a `ts` or `js` SDK of an API whose definition declares servers for an operation | [Expect a `ts` or `js` operation to go to the server it declares](#expect-a-ts-or-js-operation-to-go-to-the-server-it-declares), and the section after it |
| prices calls by a response header with the `cost` feature of a `ts` or `js` SDK | [Expect `cost` to read a price only from the API's answer](#expect-cost-to-read-a-price-only-from-the-apis-answer) |
| bundles a `ts` or `js` SDK, or replaces `node:fs` in a test of one | [Expect a TypeScript or JavaScript SDK to load an entity on its first use](#expect-a-typescript-or-javascript-sdk-to-load-an-entity-on-its-first-use) |
| sends a raw body from a `rust` SDK | [Expect a `rust` raw body that is not bytes to be refused](#expect-a-rust-raw-body-that-is-not-bytes-to-be-refused) |
| compiles a `rust` or `csharp` SDK, or sets `main.kit.config.repr` | [Expect the config of a Rust or C# SDK as JSON text](#expect-the-config-of-a-rust-or-c-sdk-as-json-text) |
| has a `py-data` package | [Expect `py-data` to pass on what the API requires](#expect-py-data-to-pass-on-what-the-api-requires) |
| marks an option `required` and has a `go-cli` or `go-mcp` program | [Set what your project requires of a client in `go-cli` and `go-mcp`](#set-what-your-project-requires-of-a-client-in-go-cli-and-go-mcp) |

### Expect a `ts` or `js` operation to go to the server it declares

An operation's definition can declare servers of its own, and apidef records
them from 11.0.0. The generated config of every SDK target now carries them
on the operation's point, as `servers`, each with its `url` and the defaults
of its variables.

A `ts` or `js` client sends such an operation to the first of those servers,
where it used to send it to the client's base. A client that sets `base`
still sends every operation there. A variable of the server's URL takes the
value of the `server.variable` option under its name, as a variable of the
base URL does, else the default its definition gives. A model that carries
the server's `template` lets the option set every variable; one without it
lets the option set only those its definition gives no default. A call that
leaves one without a value fails with `server_var_required`, naming the
variable, and a client in test mode puts `test-` and the variable's name in
its place.

The `paging` feature follows a link to one of those servers, where the walk
used to end with the link recorded as `foreign`. A model that an apidef older
than 11.0.0 built declares no such servers, and the client generated from it
behaves as before. The other bundled targets sent every operation to the
client's base for longer: the clients of six of them go to the declared server
from [5.12.0](#upgrade-to-5120), of six more from [5.13.0](#upgrade-to-5130),
and of the last six from [5.14.0](#upgrade-to-5140).

### Expect a `ts` or `js` client to keep its credential on a redirect to an operation's server

A `ts` or `js` client follows a redirect itself. A hop that changes origin
goes without the `authorization`, `cookie` and `proxy-authorization` headers
and without any header the SDK holds as a secret, such as the header an
`hmac` scheme signs into, so a redirect from the client's base to another
server of the same API arrived there without the credential.

In `ts` and `js` the servers an operation declares are origins of the API
for that operation's requests: a hop from the client's base to one of them,
from one of them to the base, or between two of them keeps those headers.
The `hmac` feature signs such a hop again, as it signs a hop on one origin,
while the chain stays on the API's origins; once a hop leaves them, no later
hop is signed, even one that comes back. A hop to any other origin goes
without the credential as before. A `direct()` call, which has no
operation, counts the client's base, or, on a client without one, the
origin of the URL it was given.

### Expect `cost` to read a price only from the API's answer

The `cost` feature of a `ts` or `js` SDK never reads the response header
that `header` names from an answer on another origin than the API's. Where a
redirect took the request to another origin, the attempt is priced as one
without the header is: by the rate table, else by `unit`. Another origin
cannot set the price of a call.

### Expect a `rust` raw body that is not bytes to be refused

A `rust` SDK carries bytes as a list of byte values, the whole numbers from
0 to 255 that `bytes_value` makes, since its `Value` has no type of its own
for bytes. Before 5.7.0, a raw body given as a list that held any other
value, such as `256`, `-1` or `1.5`, went out as a request with no body,
and the call answered as if the body had gone. From 5.7.0 the call fails
before anything is sent, with the code `binary_source_refused` and a
message that names the first such item and its index: `The raw body is a
list, which is sent as bytes, but it holds 256 at index 1, which is not a
byte (a whole number from 0 to 255).`

The `hmac` feature hashes a body as the transport reads it. Before 5.7.0 a
`rust` client hashed such a list, or a number or boolean its transport sends
as nothing, as JSON text. From 5.7.0 it hashes the body the transport sends.

A string, or bytes made with `bytes_value(&[u8])`, goes as before. So does a
raw body in every other target, which sends a list as its JSON text.

### Expect the config of a Rust or C# SDK as JSON text

`core/config.rs` and `core/Config.cs` hold the part of the model that a client
reads when it runs. Up to 256 KB of JSON, both held it as code that builds each
value, which costs a compiler far more than a string does. `core/config.rs` now
holds the JSON at every size, and `core/Config.cs` does from 64 KB on. The SDK
parses the text once, where the first client needs it, and in Rust once in each
thread.

Compiling the crate of a Rust SDK in release mode took, in processor time and
in memory at its peak:

| Entities, each with an `id` and ten more fields | As code | As JSON |
| --- | --- | --- |
| 2 | 23 s, 448 MB | 23 s, 433 MB |
| 10 | 42 s, 1.2 GB | 33 s, 461 MB |
| 21 | 84 s, 2.7 GB | 37 s, 503 MB |
| 40 | 244 s, 7.9 GB | 57 s, 575 MB |

A C# SDK of 100 such entities took 23 to 24 seconds where it took 31 to 33, and
its compiler 490 MB where it held 640 to 750 MB.

`make_config`, `shared_config`, `MakeConfig` and `SharedConfig` return the same
values as before, so no code that calls them changes. A project that sets
`main.kit.config.repr` to `'literal'` still gets the code in C#, and in Rust now
gets the JSON.

### Expect a TypeScript or JavaScript SDK to load an entity on its first use

Making a client no longer loads the module of every entity. An accessor such as
`client.Planet()` loads its entity's module on its first call, so a program
loads the entities it uses and no others.

For a program that loads the SDK, makes a client and takes one entity, the
processor time and the heap in use were, in a JavaScript SDK:

| Entities, each with an `id` and ten more fields | All at the start | On first use |
| --- | --- | --- |
| 38 | 73 ms, 7.8 MB | 67 ms, 6.4 MB |
| 276 | 157 ms, 19.9 MB | 76 ms, 9.1 MB |

The accessors, their types and what they return are the same, and `esbuild`,
`rollup` and `webpack` still put every entity in a bundle. A test that replaces
`node:fs`, or a process that gives up its access to the SDK's folder, must call
each accessor it needs once beforehand.

### Expect a write without a body to state no `Content-Type`

A `POST`, `PUT` or `PATCH` that carries no body no longer states the client's
`Content-Type`, and neither does any other request without one but a `GET` and a
`HEAD`. Release 5.6.0 did the same for a `DELETE`. Fastify 5 answers `400` to an
empty body that is declared as JSON. Such a write comes from `direct()` without
a body, and from a list or a load that the API routes to one of these methods
when the call passes nothing to put in it.

Where a server wants the type all the same, pass it in the call's own `headers`,
which still go out, or pass an empty body.

### Expect `py-data` to pass on what the API requires

An accessor of `py-data` that returns one record took the record's id alone, so
it could not fetch a record that lies beneath another. It now takes the API's
other arguments as keywords, as an accessor that returns a table does:
`ad.isotope("c14", element_id="C")`. Both take `params` for an argument whose
name the accessor keeps for itself, or that no Python keyword can have:
`params={"limit": 50}` is the API's own `limit`. An API argument that is itself
named `params` goes in that map too, where a keyword passed it before.

Where the name of an entity ends in `s`, its table and its record had one name
for their accessors, and Python kept the record's alone. The table's is now
`all_<name>()`, such as `all_series()`.

The README and the notebook start with an entity whose list needs no argument,
where there is one, and otherwise show the arguments the API requires.

### Expect test mode to find a record by the name its endpoint uses

An endpoint can name the record's own id otherwise than `id`, as
`/nova/{nova_id}` does. In test mode, a record that you seed without a
`nova_id`, or that a call creates without one, now holds its key there in every
target, as it already did in `ts` and `js`. In the other targets a call such as
`load({ nova_id: 'n1' })` ended in a `404` before, and the entity's own
generated test failed.

If a test of yours compares a whole mock record of such an entity, add the name
to what it expects.

A seed that does say what `nova_id` holds now keeps it in `ts` and `js`, as in
the other targets. A record seeded as `n1: { nova_id: 'x' }` is found by
`load({ nova_id: 'x' })`, and a `list` answers `x` there. The two wrote the key,
`n1`, over it before.

### Expect test mode to find a record created with a number as its id

In test mode, a record that a call creates with a number as its id is now found
by that number and by its text, and a `remove` with either removes it. Some
targets found it by the number alone before, and the others by neither. The
answer still holds the id as the call gave it.

### Expect test mode to compare with the endpoint a call takes

An operation can have several endpoints, such as `GET /books` and
`GET /authors/{author_id}/books`. In test mode the mock compared each call with
one of them, whichever the call took. So `Book().list({ author_id: 'a2' })`
answered the books of every author, and `Book().remove({ author_id: 'a2' })`
could remove a book of another one.

A record that holds another `author_id` is now left out, and one that holds none
is found as before. The same goes for a parameter that the entity holds, as
after `page.match({ author_id: 'a2' })`.

A test of yours that reads a record through a parent other than the one that
its seed names needs its seed or its expectation corrected.

### Expect `paging` to follow what the definition says of a list

apidef records where the response of a list keeps its cursor, its "more" flag,
its next link, and its total. The `paging` feature now reads each of them there,
and only the others under the usual names. In an API that answers with
`meta.total`, the paging record of a call now holds a `totalCount`.

A cursor, a page size or a page number goes into the request body where the
list declares a body field of that name. Each went into the query before, where
such a list does not look for it.

The first call of a list that takes a cursor and declares no page number no
longer sends `page=1`. A test of yours that expects that parameter there needs
the expectation removed. Every other list still sends it.

Where a property has another name or another place than those apidef
recognizes, name it in the project's guide, as
[the `paging` reference](../reference/features.md#paging) shows.

The paging cases of the shared test corpus now run on a list that is asked for
by page number. An SDK that has none skips them, and its test output says
`feature.paging: inert`.

### Expect a page walk to end, and to ask for each page once

A program that passes one control object from call to call, for as long as its
`paging.hasMore` is true, could ask for one page without end. The `paging`
feature now asks with something new each time, or ends the walk:

- An empty cursor, next link or next page is none, and so is a next cursor or a
  next page of `0` or `false`. `ts` and `js` read an empty `X-Next-Page` header,
  which GitLab sends with its last page, as page 0.
- `has_more: true` with nothing beside it asks for the page after, where the
  endpoint declares a page number. It asked for the first page again before.
- A link, a page number or a cursor that would repeat the request just sent is
  passed over for another part of the answer. A scroll, which sends one cursor
  until a page is empty, still works where the endpoint declares the cursor.
- A page number that the endpoint declares comes before a cursor that it does
  not declare.
- Beside `nextCursor` or `next_cursor`, a `cursor` in the body is that of the
  page at hand, so a last answer with `next_cursor: null` ends the walk.
- A link in `next_page` is followed. It went out as the page number before.
- A whole number in `next` is the number of the next page, where the endpoint
  declares a page number and no cursor. It went out as a cursor before. Set the
  `next` option to `'cursor'` where your API means a cursor.
- `next: true` and `next: false` say whether another page follows, and an object
  in `next` is read for the link in its `href` or `url`. An object or a list is
  a cursor only for an endpoint whose body declares the cursor.

Where the server says that another page exists and gives nothing new to ask for
it with, `hasMore` is false and the record holds `unreachable: true`. A link to
another origin sets it as well. A test of yours that compares the whole record
of such an answer needs the key added.

With `start: 0`, the first request asks for page 0. `ts`, `js`, `py` and
`elixir` read the zero as unset before, so a walk or a `py-data` table lacked
the first page.

`ocaml` now follows the link of a `Link` header that is named `next`. Where the
header listed a previous page first, it went back to that one before.

`c`, `rust` and `zig` now follow such a link where its URL holds a comma, as in
`?fields=id,name&page=2`. The walk ended there before.

A table that `py-data` fetches now goes on where a cursor comes back unchanged,
and past an empty page that brings a new cursor. It stopped at both before. An
accessor also warns where the server holds more rows than it can ask for.

### Expect a page walk to go on where an answer counts its pages

Some APIs state how many pages or records there are and name no next page, as in
`meta: { page: 1, totalPages: 3 }`. The `paging` record of such an answer said
`hasMore: false`, so a program that lists for as long as `hasMore` is true took
the first page for all of it. Where the endpoint declares a page number, the
record now names the page after the one asked for, until the count is reached or
a page holds no records. [The `paging` reference](../reference/features.md#paging)
lists the names it reads.

Such a program now sends one request for each page and holds every record. A
table that `py-data` fetches holds every page as well, up to `max_pages`. A
program that wants the first page alone makes one call.

### Expect a feature to keep its last 1000 records

`retry`, `telemetry` and `netsim` each list what they did on the client, as
`client._retry.retries`, `client._telemetry.spans` and
`client._netsim.applied`. Each list grew for as long as the client lived. It now
keeps the last 1000 records, and the feature's new `max` option sets another
number, as it does for `audit` and `debug`. The counts beside the lists still
count every record, and the `exporter` of `telemetry` is still given every span.

A program that reads more than 1000 records from one of these lists sets `max`
higher, or takes its spans from `exporter`.

A `max` below zero reads as zero, which keeps no record. With `audit` or
`debug`, a client that had one failed on its first call, or never returned from
it.

### Expect the cache to hold at most 32 MiB of text

The `cache` feature bounded its store by the number of entries alone, so 256
large answers could take any amount of memory. A new option, `size.max`, also
bounds the length of the stored bodies together, at 33554432 unless you set
it. The oldest entry goes first. A body longer than that by itself is not
stored, and counts as a `bypass`. A program that caches larger answers sets
`size.max` higher. With a `max` of zero or below the cache now stores nothing;
at zero it kept one entry.

An entry now keeps the text of a body and no parsed value beside it, and each
answer from the cache is parsed from that text. So each call gets a value of its
own, at the cost of one parse. Until now every answer from one entry was the
same value, and a program that changed it changed what the next call got.
TypeScript and JavaScript parsed the text for each call already. Where a
transport hands over values that its text does not give, as the mock of the
`test` feature does, the entry keeps a copy of them, as
[the `cache` reference](../reference/features.md#cache) describes.

A Zig SDK never frees the values of a call, nor does a C SDK from before 5.9.0.
There, each answer from the cache now adds its parsed body to the memory the
program holds.

### Give a transport's answer a `body` only where it has one

A function given as `system.fetch` answers `status`, `headers`, `json` and
`body`. Where it left out `body`, as the example in most generated README files
does, an operation returned an empty record and no error, while `direct()`
returned the data. An answer that names no `body` is now read by its `json` in
both.

A program that passed a `body` of its own making to get its records needs no
change. One that leaves `body` out to say there is nothing to read, and still
answers a `json`, passes a null `body` instead. A status of `204` or `304`, or a
`Content-Length` of `0`, says the same.

An answer whose `body` is null has no content anywhere now: `direct()` and the
`cache` feature called its `json` before.

Where the `json` of an answer of status `400` or more fails, as it does on the
HTML page that a proxy sends with a `502`, an operation now ends in that HTTP
failure, with its status. In some targets, `py`, `rb`, `php`, `perl` and `lua`
among them, it ended in whatever `json` had raised.

### Expect JSON after a byte-order mark to be read

Some servers begin a JSON body with a byte-order mark. In most targets such a
body ended the call in a `response_json_invalid` error. Every target now drops
one mark at the start of a body that it reads as JSON, the body of an error
included. What an answer gives as text or as bytes stays as it was.

### Expect `retry` to give up at once on what the SDK refuses

`retry` took every error for a passing failure. A write that the GET-only guard
blocks, an upload that is redirected to another origin, or a request under a
`tls.fingerprint` that is no fingerprint was refused three times, with two waits
between and two records in `client._retry`. The first refusal is now final: the
call fails at once, with the same error, and leaves no record. The
[`retry` reference](../reference/features.md#retry) lists the codes it goes by.
A connection that fails, a timeout and a failure that `netsim` simulates are
retried as before.

A `tls.fingerprint` that is no fingerprint now fails with the code `fetch_tls`
in every language whose SDK opens its own connections. In C the code was
`fetch_transport`, and in Go, Python, Ruby, PHP, Perl and Lua the error had none:
`direct()` gave a plain string for it in the last five. Its text is the same. A
`tls.ca` that holds no certificate has the code `fetch_tls` in Go, Java, Kotlin
and Scala too.

### Expect the cache to answer beside `clienttrack` and `telemetry`

Each of these two features writes headers whose values are new for each call,
and the key of the `cache` feature covered them. So a client with `cache` on
beside either of them never got an answer from its cache. The key now leaves
those headers out, and two equal calls send one request, as they do without the
two features.

An answer from the cache sends no request, so the request id or the trace of
that call is in no log of the server. A program that needs each call to reach
the server leaves `cache` off.

A feature of your own that writes such a header adds the header's name to the
list in `ctx.out.percall`, as
[the hooks reference](../reference/hooks.md#operation-pipeline-in-order)
describes.

### Expect the text of an event stream where a call failed

A server can answer with an event stream, a body of the type
`text/event-stream`, where the API declares JSON. A chat API does so when a
request sets its `stream` field, for example. Such an answer made every call
fail with the code `response_content_type`. Where its status is below 400, the
call now returns, and the entity's data holds the text of the whole stream
under `$body`:

```ts
const chat = await client.Chat().create({ model: 'm1', stream: true })
const text = (chat.data() as any).$body
```

`direct()` and `graphql()` answer with `ok: true` and the text as their `data`.
A program that caught the error to handle such an answer must now take the text
from what the call returns. In `go`, read it from the entity's `Data()`, because
the struct that a `...Typed` variant returns has no field for it.

A `list` still fails with that code, because a stream is no list of records,
and so does any call whose answer is of another type that is not JSON, such as
an HTML page. A body that is one JSON value is still read as JSON, whatever its
type says.

An operation holds the text in memory, so a stream longer than the
`limit.buffer` option, which is 16 MiB unless the client sets it, fails it with
the code `response_too_large`. In `ts`, `js`, `go`, `py`, `java`, `kotlin`,
`scala`, `rust` and `c`, that bound now holds for JSON sent under this type too.

A call still returns only when the server has ended the stream. What ends a call
to a server that goes on sending depends on the target, as
[Event streams](../reference/model.md#event-streams) says. A program that needs
the events one by one still reads them in a transport of its own, given as
`system.fetch`.

### Expect a file handle to send what the match holds

A file is read and written through a handle, such as
`episode.binary('audio')`, whose calls take no record. Where the file's
endpoint declares an argument in the query, a header or a cookie, a value the
entity's match held for it was dropped, and a slot that requires one could not
be reached beside the operation's other endpoints. In every target, a call
through a handle now sends each argument its endpoint declares from the match:

```ts
const episode = client.Episode()
episode.match({ id: 'e01', rendition: 'low', x_region: 'eu' })
const audio = await episode.binary('audio').bytes()
```

This holds for each method of a handle, whether it reads or writes, and for each
request of an upload session's `send()`. [The
handle](../reference/features.md#the-handle) lists where else a value may come
from. A plain operation such as `load()` takes its arguments as before. In `ts`,
`go` and `py`, the type `<Name>Match` has a member for each argument a handle
takes.

The targets that wrap an SDK do the same. The map of a file word in `go-cli`,
and the `query` of a file tool in `go-mcp`, send each argument they name. The
save method of `py-data` takes them as keywords:
`ad.save_episode_slot("e01", "downloads", rendition="low")`.

Where your code uses a handle, check these:

- **A value that went nowhere now goes out.** That includes a query parameter
  that an earlier `load` of the same entity left in its match, where the file's
  endpoint declares it too.
- **The match comes before the client's options.** A call that took a query
  argument from the client's `params` option, or a header from its `headers`
  option, takes the match's value where the match has one. A header or cookie
  that the match holds under the name of the client's own credential stands in
  for that credential, as the same argument of a `load` does.
- **The match stays as it was.** It used to keep only the path parameters after
  a call. The next call, a plain one included, now finds everything you set.
- **A resume token names the whole match.** To resume a `save()`, set the match
  that the first one had, or the token is refused with `binary_resume_invalid`.
- **An upload session's token leaves out a list or a map** that the match holds,
  which `resume()` does not accept.
- **`match_set([])` empties the match in `php`**, as it does in every other
  target. It used to leave the match as it was.

The generated examples of a write now name the record in the match. They used to
set the entity's data, which still gives a write its path parameters, and only
those.

The binary suite of a generated SDK has a block for these arguments, whose last
line reads `binary: arguments ran N case(s), F failed`. The flow test of an
entity's files gives each argument the endpoints require. Offline it makes one
up. In a live run it reads one from `<PROJ>_TEST_<ENTITY>_ENTID`, under the
argument's name or a key such as `rendition01`.

### Set what your project requires of a client in `go-cli` and `go-mcp`

Neither program had a way to set an option that the project marks
`required: true`, and each stopped with a line such as `the region option is
required`. Each such option now has an environment variable, `ACME_REGION` for
`region` say, which the program's README lists with the credential's. [What an
example gives a required
option](../reference/model.md#what-an-example-gives-a-required-option) says how
the variable is named and what it holds. While one is unset, the program names
it after the SDK's error, as it does for a credential.

Nothing changes for a project that requires no option of a client.

### Expect `timeout` to cover the body of an answer

The deadline of the `timeout` feature now runs until the body of the answer has
been read. In some SDKs it ended with the headers, or covered a body only in
part:

| Target | Before |
| --- | --- |
| `ts`, `js` | A body was under no deadline, and while the feature was on, a `signal` did not end its read either. |
| `go` | A declared text could fail although it arrived in time, and a large one mostly did. |
| `java`, `kotlin`, `scala`, `csharp`, `swift` | A declared text was under no deadline. |
| `py` | A body sent slowly was read to its end before the call failed. |
| `rust` | Any body was read to its end before the call failed. |

A call whose body takes longer than the `ms` of the feature therefore fails with
the code `timeout` where it returned before. Give `ms` a larger value where an
API takes that long, as one that answers with an event stream often does. A file
transfer still has no deadline, but the two limits of its own.

Where `retry` wraps a `timeout`, an attempt whose body is late is sent again. The
[`timeout` reference](../reference/features.md#timeout) says what each target does.

### Expect a boolean in a query or a path to go out as `true` or `false`

A query argument or a path value of `false` used to be left out of the
request in `rb`, and in `perl` when it was one of the SDK's own boolean
values, so a filter such as `archived: false` was not applied, and nothing
said so. It now goes out as `false`.

A boolean also goes out in JSON's words in the three targets that wrote it in
another form: `py` sent `True` and `False`, `php` sent `1` and an empty text,
and `perl` sent `1` and `0` for a boolean of `JSON::PP`. A `perl` caller who
passes a plain `1` or `0` still sends that number. An API that came to rely
on one of the old forms takes it as text: pass `'1'` in place of `true`.

### Expect another name for an entity called like a part of the client

Each entity gives the client a method and the SDK a data type. Where the client
already had a member of that name, or the language a type, most SDKs did not
build or load: an entity `string` broke the build in Go, Rust and Scala, `error`
broke it in Swift, and `place` stopped PHP. Such a method now ends in an
underscore, as in `client.String_()`, or in `_entity` in Elixir, and such a data
type ends in `Type`.

Some of these SDKs did build, and took a wrong name without a word. A program
that uses such an entity there needs the new name:

- In `cpp`, `clojure` and `ocaml`, the entity's method stood in the place of the
  client's own function. For an entity `direct`, `client->direct()` is the
  client's function again, and `client->direct_()` the entity.
- In `java`, `kotlin` and `py`, the entity's data type stood in the place of the
  language's type in the other data types, as `String` did for an entity
  `string` in Java. It is now `StringType`.

## Upgrade to 5.8.0

Most projects need do nothing beyond [the safe path](#the-safe-path). Read the
part that names your project:

### Expect `paging` to follow a next page given as an object

Some APIs give the next page as an object, such as a `next_page` that holds an
`offset`, a `path` and a `uri`. The walk took the first page for all of it
before. The `href`, `url` or `uri` of the object is now followed as a link, in
`next`, `nextPage` and `next_page` alike, in every target.

### Expect one error where the `json` of an answer fails

The `json` of an answer that a `system.fetch` gives can fail: the body is not
JSON, or it stops before its end. An operation then failed with whatever `json`
had raised. `direct()` raised it too, or answered `ok: true` without any data,
depending on the language. Both now report the same error, `direct()` as its
`err`, with `ok: false`, the status and the headers:

| What the answer is | `err.code` |
| --- | --- |
| Its status is no success | `request_status`, whatever its `json` does |
| Its body is not JSON | `response_json_invalid`, or `response_content_type` where the body is labelled as another type |
| Its body could not be read to its end | `response_body_read` |

A program that catches the failure of its own `json`, a `SyntaxError` for
example, reads `err.code` instead. The failure itself is the `cause` of a
`response_body_read` error, except in C++ and OCaml, whose errors hold none of
that kind. An error of the SDK's own that `json` raises stays as it is. In Go,
Rust, C, Zig and Swift a `json` gives a value and cannot fail, so nothing
changes there.

### Expect a text answer to end at `limit.buffer`

An answer that the API declares as text is read into memory up to the client's
`limit.buffer` option, which is 16 MiB unless the client sets it. So is an event
stream that answers a call for JSON. A longer one fails with the code
`response_too_large`. In `rb`, `php`, `perl`, `lua`, `elixir` and `clojure`, the
SDK read all of the answer before it refused one, so a long answer took its
whole size in memory, and a stream without an end never failed. In `csharp` and
`swift` that was so for an event stream. The SDK now stops reading at the bound
and closes the connection.

Such a call fails in one more case. JSON that a server sends as an event stream,
under the type `text/event-stream`, was read whole in these languages, and fails
where it is longer than the bound, as it does in the others since 5.7.0. To read
a longer one, raise `limit.buffer`:

```rb
client = AcmeSDK.new({ "limit" => { "buffer" => 64 * 1024 * 1024 } })
```

### Expect an error where a text breaks off

A connection can drop before the whole answer has come. Where that answer was a
text, `py` and `rb` gave the part that had come, as if it were all, and so did
`php` without cURL. A text here is an answer that the API declares as text, or
an event stream that answers a call for JSON. Such a call now fails there too.

Where the SDK reads a text itself, such as one from a `system.fetch` that gives
a body to read, the error of a failed read now has the code
`response_body_read`, with the status and the content type, or `request_aborted`
where the caller cancelled the call. It was the exception of the HTTP library in
most targets, had the code `binary_truncated` in `elixir` and `clojure`, and
`response_body` in `ocaml`. A program that looks for one of those looks for the
new code instead. Where the transport reads the text first, as it does in `rb`,
`php`, `perl`, and `lua`, the error stays that of a request that got no answer.

Two kinds of break stay without an error in some targets, because their HTTP
library does not report it:
[Answers that break off](../reference/features.md#answers-that-break-off) lists
them.

### Expect `direct()` to send the method you name

In `rb`, `direct()` sent a method other than `GET`, `POST`, `PUT`, `PATCH`, or
`DELETE` as a `GET`. That includes `OPTIONS`, which a client may send unless its
`allow.method` option leaves it out. Each method now goes out under its own
name.

In `php` with cURL, a `HEAD` waited for a body until the server closed the
connection or the time ran out. It now ends with the headers.

In `elixir`, a method that `:httpc` does not know, such as `PURGE`, failed with
the text `:invalid_method` and no code. The error now has the code
`fetch_invalid` and names the method. A `system.fetch` of your own can send it.

### Expect the `timeout` feature of an Elixir SDK to count in milliseconds

An Elixir SDK with `timeout` on ended each call after a thousandth of its `ms`,
in every release from 4.61.0 to 5.7.0: with the default of 30 seconds, a call
had 30 milliseconds. It now has the whole of its `ms`. Where a client sets a
value a thousand times as long to get past this, set the real one again.

A `system.fetch` of your own finds the deadline in milliseconds under
`"timeout"` in the fetch definition, where it was in seconds.

### Expect a feature to have your model's settings wherever its switch is

A project can move the switch of a feature, such as `feature.retry.active` to
`repeat`. A client that set only the moved switch ran the feature with the
generator's defaults, and left out the settings that your model gives it. Those
settings now hold, in every target. With `retries: 5` in the model, for example,
a client made with `{ repeat: true }` sent a failing request 3 times, and now
sends it 6 times.

The README and the `REFERENCE.md` of such a project name each switch where it is
set, and its generated tests look for it there. If your project moves no switch,
nothing changes.

## Upgrade to 5.8.1

Regenerate your SDK, then update the programs that use it, in either of these
cases. Other projects need do nothing beyond [the safe path](#the-safe-path):

- It uses the `idempotency` feature, in any language but PHP, Elixir, or Swift.
- It is a C SDK, and a program makes calls with it on more than one thread.

With `idempotency` on, an SDK sends an `Idempotency-Key` with each write. A
server that knows such keys answers a second write under a known key with the
first one's answer. Before this release an SDK could send a key twice. A
`create` then returned an earlier record, or that of another program: nothing
was created, and no error said so. When that happened depends on the language:

| Language | When a key went out twice |
| --- | --- |
| C++, Zig, OCaml | In every run. Each program sent the same keys in the same order, and in C++ each client did. |
| C, Rust | Where many programs started at nearly the same time. |
| Perl | In processes forked from one that had made its client, and in a program that seeds `rand`. |
| Python, Ruby, Go, Lua | In a program that seeds the generator of its language, and in Lua 5.3 in every run. |
| JavaScript, TypeScript | In a program that replaces `Math.random` with a seeded function. |
| Java, Kotlin, Scala, Clojure, C# | In processes restored from one snapshot of a running program, as some cloud platforms do to start faster. |

Each key now comes from the system's random source, in the same form as before:
24 hex digits. So do the ids that `clienttrack` sends. A `keygen` or an `idgen`
of your own is called as before.

If you ran a C++, Zig, or OCaml program with `idempotency` on, check the records
it was to create. A server keeps a key for some time, often a day, and the first
writes of a program that started again within that time may be missing.

In a C program that has a client for each thread, a request could go out with the
method of another thread's request. A `load` sent as `DELETE` removed the record,
and a `remove` sent as `GET` removed nothing, though the call succeeded. That
happened in 20 of 120,000 calls on two threads that did nothing else. Each call
now sends its own method. Make the clients one after the other, before the
threads start, since two made at once can still stop the program.

## Upgrade to 5.9.0

Most projects need do nothing beyond [the safe path](#the-safe-path). Read the
part that names your project:

### Expect a new entity from each call of an accessor in PHP and Lua

An accessor of the client, such as `$client->Planet()`, gave the same entity each
time. So a program that loaded two records held the second one twice, and a write
after a `load` could go to the record that was loaded before:

```php
$client->Planet()->load(['id' => 'b']);
$client->Planet()->update(['id' => 'c', 'name' => 'm']);
```

The `update` went to `/planet/b`, with the data of `c`. Each call of an accessor
now gives an entity of its own, as in every other target, and the `update` goes to
`/planet/c`.

Look for these in your program:

- Records that it wrote before. One may hold the data that was meant for another.
- Code that loads a record, or sets the data or the match of an entity, and reads
  it from a later call of the accessor. Keep the entity in a variable:

```php
$planet = $client->Planet();
$planet->load(['id' => 'a']);
print_r($planet->data_get());
```

### Expect the entities of a `go`, `c`, `rust` or `zig` SDK to share their code

The file of each entity held its own copy of the code that runs an operation,
beside the methods that are the same in every entity. The SDK now holds that
code once, and the file of an entity holds what is its own. Nothing that a
program calls changes. For 40 entities of ten fields:

| Target | The shared code | `entity/` before | `entity/` now |
| --- | --- | --- | --- |
| `go` | `entity/entity_base.go` | 754 KB | 345 KB |
| `c` | `core/entity_base.h` and `core/entity_base.c` | 779 KB | 323 KB |
| `rust` | `core/entity_base.rs` | 818 KB | 366 KB |
| `zig` | `core/entity_base.zig` | 707 KB | 371 KB |

A project that keeps an edited copy of the entity fragment,
`Entity.fragment.<ext>`, in its `.sdk/src/cmp/<target>/fragment/` moves an edit
of the shared code to `EntityBase.fragment.<ext>`, beside it. A copy that holds
the old code still generates and builds, except in C, where
[a call now frees what it made](#expect-a-call-of-a-c-sdk-to-free-what-it-made).

In Go, a file of your own in the `entity` package makes an entity with its
constructor, since a struct literal no longer names the shared fields. In C, an
edited copy of an operation's fragment that calls a shared function by the
entity's own name, such as `entyvar_data`, calls it by the shared one,
`entity_data`. One that calls an operation the file defines further down calls it
through `e->vt`.

### Expect another layout in a Go SDK

Every Go file of a generated SDK is now as `gofmt` writes it. In three real
projects it would have changed 30% to 56% of them before. So the first
regeneration changes white space and line breaks in many files, and `git diff -w`
leaves most of those lines out. A step of your own that runs `gofmt` after a
generation has nothing left to change.

### Expect an entity to hold its answer's own record

An operation copied the body of its answer two or three times on its way to the
entity, in every target but TypeScript and JavaScript, so a long answer took
several times its size in memory. A Zig SDK, which never frees the values of a
call, kept each of those copies, as a C SDK did before this version. Where the
model gives a plain path to the record, such as `` `body` `` or
`` `body.item` ``, a `load`, `create`, `update`, `patch` or `remove` now takes
the record as it was read, and a `list` copies each record once. In Zig, each of
them copies its record once. The data of a request is copied once as well, where
it was copied twice. With the SDK's own transport, the `cache` feature no longer
parses an answer a second time before it stores it.

What a program gets is the same, and `data()` still gives it a copy. Two kinds
of code of your own can tell the difference, as they could in TypeScript and
JavaScript before:

- A hook or a feature that writes into `ctx.result.resdata` writes into the
  record inside `ctx.result.body` too, since the two are one value. PHP keeps
  them apart, as its arrays are values.
- A function given as `system.fetch` whose `json` gives one value to several
  answers shares it between the entities those answers become. Let it give each
  answer a value of its own.

In C, C++, Rust, Zig, and OCaml, a `list` made the entity of each record twice,
and dropped one of the two. It now makes one. A hook of your own at
`PostConstructEntity`, `SetData`, or `GetData` therefore runs once for each
record of a `list`, where it ran twice. In C and Rust, a `list` of 100,000
records takes about half the time.

### Expect the deadline of `timeout` to hold in Lua

In a `lua` SDK the feature counted time in whole seconds, and it looked at the
clock only once the answer was in. So a call with a limit of 500 ms failed as
timed out whenever a new second began while it ran, and a call to a server that
stopped answering waited for the 60 seconds that LuaSocket gives a request by
itself. The call now fails at its deadline, and only there.

If your program raised `feature.timeout.ms` to keep quick calls from failing,
set it to the limit you want. A `system.fetch` of your own receives the limit in
two new keys of its fetch definition, `timeout` and `deadline`: see
[the features reference](../reference/features.md#timeout).

### Expect durations in milliseconds in Lua

Seven other features of a `lua` SDK read the same clock of whole seconds. So
`metrics`, `telemetry` and `debug` recorded a call of 100 ms as 0 or as 1000 ms,
an entry of `cache` lived up to a second longer or shorter than its `ttl`, and
`ratelimit` held calls back for longer than its `rate` asks. They now count in
milliseconds, by the clock of LuaSocket. If you collected durations from such an
SDK, don't compare the old ones with the new.

### Expect the deadline of `timeout` to hold on Windows in Perl

Elsewhere the feature ends a request by an alarm, which Perl has no way to set
on Windows. A call to a server that stopped answering waited there for the
60 seconds that `HTTP::Tiny` gives each wait by itself, and a body that came in
small pieces had no limit at all. The call now fails at its deadline there too.
A `system.fetch` of your own receives the limit on Windows in two new keys of
its fetch definition, `timeout` and `deadline`: see
[the features reference](../reference/features.md#timeout).

### Read the code `timeout` on Windows in Python

On Windows, the clock that a `py` SDK reads moves about 16 ms at once in Python
3.12 and earlier. A request could end at its deadline before that clock had
reached it, and the call then failed without the code `timeout`. It now always
has the code. If your program catches such an error by its message, `timed out`,
it can look at `err.code` instead.

### Expect a call of a C SDK to free what it made

A function of yours that keeps a value it was given during a call, such as the
fetch definition of a `system.fetch` or the record of a sink, could read it
afterwards. It now reads freed memory, unless it takes a reference with
`voxgig_retain`:

```c
voxgig_value* definition = voxgig_list_get(voxgig_as_list(args), 1);
LAST = voxgig_retain(definition); // It was: LAST = definition;
```

A C SDK never freed the values of a call, and it now frees them when the call
returns. Nothing reports a function that lacks the line, so look through those
that your program gives the SDK. A build of both with `-fsanitize=address` stops
at the first read of freed memory. In such a function:

- The text that `get_str` or `voxgig_as_string` gives lives as long as its
  value. Copy it to keep it.
- The value that the function answers with becomes the SDK's. Retain it to keep
  it too.
- The `Context` that a feature's hook is given ends with the call, with the
  spec, the response, and the result it points to. A hook can retain a value
  they hold, such as `ctx->result->body`, but can't keep the structs.
- Release only a reference that the function took. Before, one release too many
  could do no harm.

A program that frees nothing works as it did, and keeps only what it built and
what it was handed. These functions, new in this version, free the rest:

| What you hold | What frees it |
| --- | --- |
| An entity, which its own operations return again | `entity_free`, once |
| What `list` returned, with its entities | `entity_list_free` |
| An error | `pn_error_free` |
| The client, before its entities or after them | `<name>_sdk_free` |

If your program has a function of its own by one of these names, rename it, or
the program no longer builds. A value that you built, or that `data` or
`direct()` returned, goes with `voxgig_release`, as before. The README of the
SDK shows a program that frees everything it holds. After 20,000 loads and
lists, such a program took 5 MB of memory, where it took 527 MB before, and its
calls took no longer.

A program can now make its clients on several threads at once, which could stop
it before. Use each client, its entities, and their values on one thread at a
time.

If your project keeps an edited copy of a C template or component in its `.sdk`,
move the edit into the new text, and don't keep the old file whole. A source of
the SDK now includes `scope.h` in place of `sdk.h`. What it is handed is then
recorded, and released once, when the call ends:

- `voxgig_release` doesn't compile there, so drop it from your edit.
- A reference that `voxgig_retain` takes there ends with the call too. To keep a
  value past it, set the field with `v_hold`, and name the field once with
  `v_slot` where its struct is made, as the bundled features do.
- The old copy of an entity's or an operation's fragment stops the build, and
  so does the old copy of most utilities. The old copy of a bundled feature
  builds and works, and never frees the values it always kept.

A source or a feature of your own that includes `sdk.h` needs no such edit. It
frees what it takes, as a program does.

### Expect a call to send every value in its JSON form

This part is for the targets whose calls take values of any type: `ts`, `js`,
`py`, `rb`, `php`, `perl`, `lua`, `go`, `java`, `kotlin`, `scala`, `csharp`,
`clojure`, and `elixir`.

If a program passed a date, an enum, a UUID, or a set, most of these targets sent
`null` in its place, or its printed text, and no error said so. An `update` could
clear a field on the server that way. Such a value now goes out in its JSON form:
a date as its ISO 8601 text, a UUID as text, a set or an array as a list, and a
map of any kind as an object. An entity of the SDK goes out as its data. The
section "Values a call takes" in the `REFERENCE.md` of each target lists the types
that it knows. What a hook of your own puts into the record, the match, the query,
the path parameters, or the headers of a call goes out the same way.

Look for these in your program:

- Records that it wrote before. A field that it passed as such a value may be
  empty there, or hold a text such as `~D[2026-01-02]`.
- A hook or a feature of your own that reads `ctx.reqdata` or `ctx.reqmatch`. It
  finds the JSON form there, so the text of a date and not the date.
- An id of a type of your own or of another library, such as a record with a
  `toString` of its own. In `ts`, `js`, `py`, `rb`, `php`, `perl`, `lua`, `java`,
  `kotlin`, and `scala`, test mode now finds the record that it names, and the
  `validate` feature and the client's `params` option take it. In a body it goes
  out as what it holds, where some of them sent `null`. One that has a text and no
  JSON form fails an `update` or a `create`, so pass its text there.
- A body with a value that has no JSON form, such as a map that holds itself, or
  in most targets a function. It is no longer sent: the call fails with the code
  `request_body_encode`, and the error names the place of the value.

Five targets change in more than this:

- In `py`, a boolean in a header goes out as `true`, where it went out as `True`.
  A member of an `Enum` goes out as its value in a URL and a header, where a text
  such as `Status.OPEN` went out. An object given as the whole record, such as one
  of a `@dataclass`, goes out as its fields, where `{}` went out.
- In `rb`, `ctx.reqdata` and `ctx.reqmatch` hold their names as text, also where
  the call gave symbols. A hook that reads `ctx.reqdata[:name]` has to read
  `ctx.reqdata['name']`. A `Time` in a URL goes out in its ISO form, where a text
  such as `2026-01-02 03:04:05 UTC` went out. A `Range` goes out as its items in a
  body, and as its text, such as `1..3`, in a URL and a header. A `Struct` given as
  the whole record, also one of the types that the SDK defines, goes out as its
  fields, where `{}` went out.
- In `php`, an empty object goes out as `{}`, where it went out as `[]`. In a body,
  a date went out as an object with the names `date`, `timezone_type`, and
  `timezone`, so look for a server of yours that reads those. An enum with a value,
  given as `status` in a query, went out as `name=Open&value=open`, and now goes
  out as `status=open`. An exception, a closure, an `SplFileInfo`, and an object
  whose properties are all private went out as `{}` in a body, and now fail the
  call. To send such an object, let its class implement `JsonSerializable`.
- In `perl`, an object that overloads `""` goes out as that text, and one with a
  `TO_JSON` method as what the method gives. Both went out as their own fields. To
  send the fields of the first, pass `{ %$object }`. In a body, `\1`, `\0`,
  `JSON::PP::true`, and `JSON::PP::false` went out as `null`, and now go out as
  `true` and `false`. Code in a body went out as the text `<function>`, and a
  pattern, a file handle, or a reference to a text as `null`. Each of these now
  fails the call.
- In `lua`, the null of a JSON library goes out as `null`, where it went out as
  `{}`. In a body, a table with items and names, such as `{ 'x', a = 1 }`, lost its
  names, and now fails the call. So does a function in a list, which went out as
  `null`. One in a field is left out, as before. A table whose number keys don't
  count up from 1 goes out as an object with those keys, where `{}` went out.

In these five, a `system.fetch` of your own gets each header of a call as text,
such as `'5'` or `'true'`, where it got the number or the boolean. A header that a
hook writes into `ctx.spec.headers` still reaches it as the hook wrote it.

A fraction such as `1767225600.123456` keeps all its digits in a URL, a header and
a form field of a `php` or `perl` SDK, where it had 14 or 15, and in a header of a
`lua` SDK. In a URL and a header of the first two, and in a header of a `lua` SDK, a
float such as `1e16` goes out as `10000000000000000`, where `1.0E+16` or `1e+16`
went out.

### Expect a raw request to read every kind of map

In the same targets, `direct` and `prepare` dropped headers, a query, path
parameters, or a body that came in another type than the SDK's own, and took a
method given as an enum or a symbol for `GET`. They now read them all. A query can
also be a text, such as `a=1&b=2`, and a body that is a number or a boolean goes
out as its JSON text.

Where the headers, the query, or the path parameters are in a type that the call
can't read, it fails with the code `request_args_invalid`. So does a call that
gives a list as its `params`, which filled `{0}` and `{1}` in the path before.
Pass a map with the names that the path has.

In `php`, a raw request with a long body takes longer to write, since the call
reads each of its values first. A list of 100,000 records, 10 MB as text, takes
about 0.15 seconds of processor time, where it took 0.04.

In C, C++, OCaml, Rust, Swift, and Zig, a raw request dropped its headers, query,
or path parameters where they were no map, without an error. A query given as a
text now goes out, after the one in the path. Any other value but a map fails with
the same code.

### Expect a list in a path or a header as its items

In every target, a list in a path or a header goes out in the form that OpenAPI
calls `simple`: its items with commas between them, such as `a,b`. A map goes out
as its names and values in turn. Most targets sent the printed text of the list,
such as `[a,b]`. An empty list fills nothing, so a call that gives one for a path
parameter fails with the code `url_param_missing`.

A header that a call gives as a number or a boolean now goes out in every target.
Many of them dropped it.

In a query, a null inside a list or a map now goes out as an empty value in every
target: the items `a`, null, and `b` under the name `q` go out as `q=a&q=&q=b`.
Python sent the text `None` in its place, and most other targets sent `null`. To
send nothing for such an item, leave it out of the list.

### Expect a large id to keep its digits in Java, Kotlin, Scala, and Go

An id larger than 9,007,199,254,740,992 lost its last digits in a path, a query,
and a header. In Go, only the typed calls such as `LoadTyped` did so, and they
lost them in a body too. For the id 9007199254740993, the call asked for
9007199254740992, so a `load`, an `update`, or a `remove` reached another record.
It now reaches the one that your program names. If your program passes such ids as
numbers, check the records that it updated or removed.

### Expect the failure of your own transport on an event stream

A `system.fetch` of yours can answer a JSON call with an event stream, and its
`json` can fail. In `perl`, `lua`, `java`, `kotlin`, `scala`, `csharp`, `clojure`,
`elixir`, `cpp`, and `ocaml`, the call then returned the text as its record, and
the failure was lost. The call now fails, as it does where such a function fails
on a JSON answer. Only a text that is no JSON still becomes the record.

### Read the code `fetch_no_transport` in C

A C SDK has no transport of its own on Windows, nor for `https://` in a build made
with `TLS=none`. A call without a `system.fetch` failed there with the code
`fetch_transport`, and `retry` repeated it. The code is now `fetch_no_transport`,
as in C++, Zig, and OCaml, and `retry` doesn't repeat it.

## Constructors in Go, Rust, Zig and C return an error

From 4.48.0, a Go, Rust, Zig or C client reports a missing value for a
required server variable as an error from its constructor, where it used to
stop the process. The error's code is `server_var_required`, and its message
names the variable and quotes the base URL. The constructors change shape:

| Target | Constructor | Refusal |
|---|---|---|
| Go | `New<Name>SDK(options)` and `New()` return `(*<Name>SDK, error)` | a non-nil `error` |
| Rust | `<Name>SDK::new(options)` and `new()` return `Result<Rc<<Name>SDK>, <Name>Error>` | `Err` |
| Zig | `<Name>SDK.new(options)`, `new_with` and `new()` return `NewResult` | `.err`, where `.ok` holds the client |
| C | `<name>_sdk_new(options, &err)` takes a `PNError**` as well | `NULL`, with `*err` set |

A call written for the old shape no longer compiles against the regenerated
SDK, so the compiler finds each one: in the application, and in any
component or template the project keeps in `.sdk` that builds a client.
Handle the error where the client is made, as the regenerated README's quick
start does. The test-mode constructors, `TestSDK` in Go and `test_sdk`
elsewhere, keep their single result, because test mode fills every server
variable and so cannot refuse.

## An API that declares no authentication receives no key

From 4.48.0, the SDK of an API whose spec declares no authentication places
no credential, unless the project switches auth on. Earlier releases
documented no authentication for such an API and still sent an API key the
caller passed. A caller that relies on that key reaching the API now sends
none. Where the API takes a key its spec does not declare, switch auth on
in the project's model, as
[`isAuthActive`](../reference/api.md#isauthactivemodel--boolean) describes,
and regenerate.

## The secrets feature follows the same rule

From 4.49.0, the secrets feature places a credential only where the rest of the
SDK does. Over an API whose spec declares no authentication it resolves no key,
refreshes no access token, and retries no refusal, where 4.48.0 and 4.48.1
still sent the key it resolved, and refreshed a token when an exchange was
configured. A project that relies on that key reaching such an API switches
auth on, as the preceding section describes, and regenerates.

Under HTTP Basic, the feature now writes the header `prepareAuth` writes:
`Basic` and the base64 of the resolved key or refreshed token joined to the
`secret` option. Earlier releases wrote `Basic` and the bare value, which
dropped the secret.

## Upgrade to 5.10.0

Most projects need do nothing beyond [the safe path](#the-safe-path). Read the
part that names your project:

### Expect a `remove` to send the body its `DELETE` declares

Some definitions declare a JSON body for a `DELETE`. GitHub's
`DELETE /applications/{client_id}/token` requires the token to delete in it. A
`remove` sent the fields of such a body in the URL's query string, and no body.
The endpoint could not be called through its entity where it requires one of
them, and a secret among them stood in the URL. Every SDK now sends them as
JSON, as it does for a `remove` that is a `POST`. A call that gives none of the
fields sends no body, as before, and a `DELETE` whose definition declares no
body stays as it is.

The type of such a `remove` gains the names of the body, each optional. A Rust
program that lists every field of the type, and a Go program that sets them by
position, have more to give.

If your server reads one of these fields from the query although its definition
declares it in the body, declare it as a query parameter in the definition, or
send the request with `direct()`.

### Expect a form without its path parameter

A `create`, `update`, or `patch` with a form-encoded or multipart body sent a
path parameter twice where the record has a field of its name: in the URL, and
as a field of the form. For an endpoint `POST /pet/{petId}` that takes a form,
`create({ id: 5, name: 'n' })` sent `name=n&id=5` to `/pet/5`. An API that
refuses a field it does not declare refused the call. The parameter now goes
out in the URL alone, as it does for a JSON body, unless the form declares a
field of its name. The same holds for a header, a cookie, or a query argument
that shares its name with a field of the record. The generated config decides
this, so it is the same in every language.

### Expect a number as JavaScript writes it in a URL, a header, and a form

A number that a call passes in a path, a query, a header, a cookie, or a form went
out in the notation of the SDK's own language. Java sent 12345678.9 as
`1.23456789e7`, and Python sent 0.00005 as `5e-05`. A server that checks such a
value against a pattern of digits refuses that text. Every SDK now sends the text
that `String()` gives the number in JavaScript:

- A number from 0.000001 up to, but not including, 10^21 goes out in digits, such
  as `12345678.9`, `0.00005`, and `100000000000000000000`.
- A smaller or a larger number has an exponent, such as `5e-7` and `1e+21`.
- A whole number has no `.0`, and a negative zero goes out as `0`.

These targets sent another text for some numbers:

| Target | What it sent |
| --- | --- |
| `java`, `kotlin`, `scala` | `1.23456789e7` for 12345678.9, `5.0e-4` for 0.0005, and `2` for a `BigDecimal` of 2.00 |
| `clojure` | `1.23456789E7`, `5.0E-4`, and `1.0E20` for 10^20 |
| `py` | `5e-05` for 0.00005, `1e+16` for 10^16, and `2.0` for a `float` of 2 |
| `rb` | `5.0e-05`, `1.0e+16`, `2.0`, and `0.25e1` for a `BigDecimal` of 2.5 |
| `php` | `5.0e-5`, and `1.0e+18` for 10^18 |
| `csharp` | `5E-05`, and `1E+18` |
| `elixir` | `5.0e-5`, and `1.0e16` |
| `ocaml` | `5e-05`, and `1e+16` |
| `rust`, `zig` | digits alone, however small or large the number |
| `go` | digits for 0.0000005 in a form |

In a form, `rust` and `scala` sent 9223372036854775807 in place of a larger number,
and `clojure` threw an exception for a double of that size. Each now sends the
number.

An integer goes out as its digits, however large it is, as before. A decimal type,
such as `BigDecimal`, or `Decimal` in Python, keeps all its digits, and has an
exponent only where any other number has one. In Elixir, a value of the `decimal`
package goes out in the text the package gives it, as before. A JSON body is as it
was, since JSON allows the exponent.

The new text reads back as the same number, so most programs need no change. Look
for code that compares the text:

- A server, a proxy, or a test of your own that expects a URL, a header, or a form
  in the old notation, and a recorded request that holds one.
- A signature or a cache key that your program computes from the number itself.
  Take the text from the request that goes out, as the `hmac` and the `cache`
  feature do.

### Expect other examples of a `create`

Where a `create` has both an endpoint of the list and one of a single record,
the documents showed the one of the record. An example such as
`client.Pet().create({ id: 1 })` sent `POST /pet/1`, which updates a pet by a
form, and no example showed how to add one. The example now takes the endpoint
of the list, `POST /pet`. The note under it that says how the data is encoded
names its endpoint where the others of the operation send theirs another way.

In a Go SDK, the type of the data of such an operation, such as `PetCreateData`,
holds the path parameter `Id` after the other fields, where it came first. Code
that sets the fields by name is unaffected.

### Move to apidef 11.4.0 for examples a server accepts

apidef 11.4.0 records which fields the body of each endpoint requires, where
earlier versions record it for an operation as a whole. With it, an example
shows each field its endpoint requires, such as the `name` and `photoUrls` of a
new pet, and the comments of the `c`, `cpp`, and `elixir` types name the
endpoints that require a field. The types themselves ask for no more than
before, so a program still compiles.

A model that an earlier apidef wrote generates as before. Regenerate the project
after the move, since the model is rewritten then.

### Expect a GraphQL input object without the names that other variables take

A GraphQL mutation often takes the record's id beside the input object that
holds its fields, as `issueUpdate(id:, input:)` does in the Linear API. A call
such as `client.Issue().update({ id: 'i1', title: 'New' })` sent the id twice:
as the variable `id`, and inside `input`. A server refuses an input object with
a field that its type doesn't declare, so the update failed, except on an entity
that held its id from an earlier call. Each name that another variable takes now
goes out as that variable alone.

Some input objects do declare a field of such a name. In the Linear API
`customerNeedUpdate(id:, input:)` has an `id` in its `input` too. There the `id`
of a call names the record, and `graphql()` sends a request that sets the field.

An id of a type of your own, such as a class with a `toString()`, now goes out
as its text there too, as it does in a URL.

A Kotlin or Scala SDK can again leave out an argument that its operation doesn't
require. 5.9.0 refused such a call with `request_body_encode`, a plain `list()`
among them, and earlier releases sent a `null` for each. An id that the entity
holds is now used there too, as in every other language.

If your project reads a GraphQL schema, move to apidef 11.5.0 and regenerate it.
An apidef before 11.4.1 writes documents that a server refuses where a type has
no `id`, where a field returns a union, and where a mutation takes a list of
input objects, such as `cartLinesAdd(lines:)` of the Shopify Storefront API. One
before 11.5.0 gives two fields of an operation the same call, so that the second
can't be reached: in the Linear API `client.Issue().list({ query: 'x' })` asked
for a page of all `issues`, and not for `issueSearch`. The second now has an
action of its own, here `search`, which the `REFERENCE.md` lists.

### Expect text outside ASCII in a Perl or Ruby URL as UTF-8

A Perl SDK wrote the characters of a text into a URL by their code points, so a
call for the id `日本` asked for `/planet/%65E5%672C`, which a server reads as
`eE5g2C`. The path, the query, and a cookie argument now hold the bytes of the
text's UTF-8, as they do in every other language. It makes no difference
whether the program holds the text as characters or as those bytes. A string of
other bytes is read as one character a byte, in a JSON body too. If your program
encoded its ids by itself to get around this, it may stop.

A Ruby SDK sent a string in another encoding, such as one read from a file in
ISO-8859-1, as the bytes it holds. Its URLs and cookies now hold the text's
UTF-8, as its JSON bodies always did, and test mode finds a record by such an id.

### Find the custom actions of an entity in every reference

An endpoint that is no plain operation of its entity, such as
`GET /pet/findByStatus` for a pet, is a custom action. A call selects it with
`$action`. Only the `REFERENCE.md` of a TypeScript SDK listed the actions, so
no document of the other languages named them. Each `REFERENCE.md` now lists
them under their entity: the operation, the endpoint, and the arguments that
each action requires, with one example. For an action that sends a form, a file,
or a raw body, it says how a call passes them. There is nothing to do.

## Upgrade to 5.11.0

Most projects need do nothing beyond [the safe path](#the-safe-path). Read the
part that names your project:

### Expect other codes for the failures of a GraphQL server

A GraphQL server answers most failures with the status `200`, and names their
kind in the error. An SDK read that kind from `extensions.code` and
`extensions.type` alone. GitHub names it in `type`, beside the message, so a
rate limit and a missing record there had the code `request_graphql`, as any
other failure had. An SDK now looks in all three places for the words that
these servers use:

| The server names | `err.code` before | `err.code` now |
| --- | --- | --- |
| `NOT_FOUND` | `request_graphql` | `request_notfound` |
| `FORBIDDEN`, `INSUFFICIENT_SCOPES` in `type` | `request_graphql` | `request_auth` |
| `ACCESS_DENIED` | `request_graphql` | `request_auth` |
| `RATE_LIMITED` in `type` | `request_graphql` | `request_ratelimit` |
| `THROTTLED` | `request_graphql` | `request_ratelimit` |

The SDK's question whether a record is missing, `err.notFound` in JavaScript, is
now also answered with yes for `request_notfound`. The HTTP status stays on the
error as the server sent it.

A program that looks for one of these failures under `request_graphql` must look
for the new code. [Errors a GraphQL server
reports](./run-a-live-suite.md#errors-a-graphql-server-reports) lists the codes
and the words.

### Expect the SDK's error from `graphql()`

Where the server reports an error, `graphql()` answers with `ok` set to `false`
and with an `err`, which differed by language. It is now the SDK's own error, as
it is after a failed `direct()`: with the code of the failure's kind, the HTTP
status, and the message as before.

| Target | `err` before | What to change |
| --- | --- | --- |
| `js`, `ts`, `py`, `go`, `csharp` | an error without a code | Nothing. |
| `rb`, `php`, `java`, `kotlin`, `scala`, `swift` | an error with the code `graphql_error` | A test for that code. |
| `perl` | a text | Nothing where it is printed: the error reads as its message. |
| `lua` | a text | Write `tostring(err)` to join it to another text. |
| `elixir` | a text | Read `err.msg`. |
| `clojure` | a text | Read `(core/err-msg err)`. |
| `ocaml` | a text | Read `message` from a map of `code`, `message`, and `status`. |
| `cpp` | a map with `message` | Nothing: the map holds `code` and `status` as well. |
| `rust`, `c`, `zig` | a text | Nothing: it is still one. |

In `js` and `ts`, the list of the server's errors is now on the result as
`graphql`, as in every other language. It also stays on `err.graphql`.

### Leave out a name that a GraphQL call never sent

Where a GraphQL operation takes no input object, the type of its request offered
the fields of the record beside the arguments of the operation. A call sent none
of them. In an SDK of the GitHub API, `client.License().list({ key: 'mit' })`
compiled, and returned every license.

The type now holds the arguments alone, so a typed call that gives another name
no longer compiles. The name had no effect: leave it out. To choose among the
records, look for an operation that takes the argument, or filter what the call
returns.

In `js` and `ts`, the type of an operation without any argument, such as that
one, also refuses a value whose type can hold any name, such as a
`Record<string, any>`. Leave the value out there too.

### Expect the status on the error of a raw request

The error that `direct()` and `graphql()` give had the status `-1`, although the
server had answered. It now has the server's, as `status` in the result has. A
raw request that got no answer still gives `-1`.

### Look at the result of a raw request in Go and Lua

The `README.md` of a Go or a Lua SDK said that `Direct`, or `direct`, reports a
failure as its second value, and showed this example:

```go
result, err := client.Direct(args)
if err != nil {
    // handle err
}
```

That value is always `nil`, also after a `404` and where no server answers, so a
program written after the example takes each failure for a success. The code of
the SDK is as before, and its documents now show the result. If your program
follows the old example, test `ok` in the result:

```go
result, _ := client.Direct(args)
if result["ok"] != true {
    fmt.Println("request failed:", result["status"], result["err"])
}
```

### Expect test mode to find the record of a custom action

In test mode, a call that names a custom action with `$action` found no seeded
record, except in PHP: a `list` gave an empty list, and a `load`, an `update`, or
a `patch` a `404`. A call now acts on the record that its `id` names, in every
language:

- A `load` and a `list` answer the record.
- An `update` and a `patch` write what the call passes into the record.
- A `create` whose `id` names a stored record does the same. It replaced that
  record, so the fields that the call left out were gone.
- A `remove` leaves the record. A PHP SDK removed it.

The record no longer holds the `$action`. Change a test that expects the empty
list or the `404`. The mock does not run the action, so seed what your test reads
after it.

In Zig, the mock now also keeps what an `update` or a `patch` writes. A `load`
after it gave the record as it was before.

### Expect more in the documents of an SDK

Each `README.md` now says what the SDK's error holds: its code, its HTTP status,
whether the record is missing, and its message. For a GraphQL API it also lists
the codes that tell a rate limit from a missing record.

The documents of a GraphQL SDK showed raw requests to `/api/resource/{id}`, a
path that no such API has, and never named the method that sends a query of your
own. They now show `graphql()` in the `README.md`, with its arguments in the
`REFERENCE.md`.

A target of your own, or one from a package, writes these parts where its
wording module holds them: `errors.error` and `graphql`. See
[the wording module](../reference/project-layout.md#the-wording-module).

## Upgrade to 5.12.0

Most projects need do nothing beyond [the safe path](#the-safe-path). Read the
part that names your project:

### Expect the word "refresh" in the `secrets` feature

With `exchange.active`, the `secrets` feature sends a long-lived credential to a
token endpoint and gets a short-lived access token. The feature's code, its
documents, and its tests now have one word for that request, a refresh. What the
feature does is as it was.

If a script of yours reads one of these lines from a test run, look for its new
text:

| The line begins with | It now holds |
| --- | --- |
| `secrets: 401 bare with a resolved credential: N,` | `after a refresh: N` |
| `secrets: client credentials grant` | `refreshed N token(s)` |
| `secrets: exchange.url` | `refreshed N token(s)` |
| `secrets: re-placed N` | `refreshed token(s)` |
| `signing:`, in Elixir and OCaml | `refreshed 0 token(s)` and `refreshing clients refreshed N token(s)` |
| `refresh:`, in Elixir and OCaml | `first requests shared 1 failed refresh(s)` |

In C, C++, and OCaml, a program can read how many tokens the feature has
fetched. That count is now `refreshes`, where it was `buys`: the member of the
feature's `track()` in C++, and the key of its record in C and OCaml.

The private names in the code changed with it, such as `_refreshnow` in
TypeScript. An SDK that keeps an edited copy of the feature takes them in the
merge that `package update` makes.

### Expect a new refresh token to take the old one's place

With `exchange.active` and the default grant, the `secrets` feature sends a
refresh token to a token endpoint. Some endpoints answer with a new refresh token
beside the access token. The SDK dropped the new one and sent the first one
again, so an endpoint that takes each refresh token once refused the second
refresh. The SDK now sends the new one at its next refresh.

The SDK holds the new token in memory, and writes it to no store. If your
endpoint refuses a refresh token once its successor has been used, look at two
cases:

- **Several processes start from one stored refresh token.** The first of them to
  use a new token ends the stored one for the others. Give each process a refresh
  token of its own.
- **A program restarts.** Its store still holds the first token. Store each new
  one as the endpoint returns it: every answer of the endpoint passes through a
  `system.fetch` of your own.

In Clojure, Elixir, Perl and Ruby, the `timeout` feature also stopped a refresh
with the call that was making it, so the new refresh token was lost and every
later call failed. The refresh now goes on, as in the other languages, and the
calls after it use what it brings. It ends after 30 seconds at the latest, or
after the limit you set where that is longer. Two things follow:

- **Ruby:** with `timeout` active, a refresh runs on a thread of its own. A
  `system.fetch` that reads a value local to the calling thread does not find it
  there.
- **Perl:** the call fails once the refresh has ended, so it can last longer than
  the limit you set.

An exchange that sends another kind of credential, such as an API key in the
field `api_key`, sends the same value each time, as before. The
[features reference](../reference/features.md#secrets) says which field of the
answer the SDK reads.

### Expect calls at once to share one refresh

Calls that run at once on one client, and that need a new access token, now share
one refresh: its token where it succeeds, and its error where it fails. What
differed before depended on the language:

| Target | Before |
| --- | --- |
| `py` | Each call refreshed a token of its own. |
| `clojure` | The calls waited for one another, and each then refreshed a token of its own. For a client's first token, each did so only where the refresh before it had failed. |
| `cpp`, `rb`, `scala` | The calls waited for one another. Where the refresh failed, each of them tried again. |
| `cpp`, `scala` | A call that needed no new token waited as well. |
| `csharp`, `elixir`, `go`, `java`, `js`, `kotlin`, `ocaml`, `swift`, `ts` | A call could refresh again right after another call had. |

If a test of yours counts the requests to the token endpoint while calls run at
once, expect fewer.

### Find the limit of a refresh in the fetch definition

The feature gives a refresh 30 seconds. In `c`, `cpp`, `ocaml`, and `zig`, it did
not tell a `system.fetch` of yours. The fetch definition of a refresh now holds
`timeout` there too, in milliseconds, and in OCaml in seconds. A `system.fetch`
that does not read it works as before.

### Expect your own alarm to ring during a Perl call

A Perl process has one alarm. A call with the `timeout` feature active, and any
file transfer, used to cancel the alarm that your program had set, so it never
rang. It now rings at its time, during the call or after it, and the call keeps
its own limit. If your program guards a call with `alarm`, it now gets the stop
it asked for. An alarm that has no handler ends the program, as it does anywhere
else in Perl.

### Expect a number or a boolean to go out as its text

A body can be a number or a boolean where its endpoint declares a type other than
JSON, and in a call of `direct()`. Every SDK now sends its text, such as `42` or
`true`. What happened before depended on the language:

| Target | Before |
| --- | --- |
| `rust` | The request went out without a body. |
| `swift` | The request went out without a body, and the `hmac` feature signed the text. |
| `c`, `cpp`, `js`, `ocaml`, `ts`, `zig` | A `system.fetch` of yours, or a hook, found the value itself in the fetch definition's `body`. It now finds the text. |

If an API of yours refused such a call for want of a body, the call now arrives
whole. In `rust` and `swift`, a map or a list that a hook leaves in the fetch
definition was dropped too, and now goes out as JSON.

### Expect a `go`, `py`, `php`, `rb`, `lua`, or `perl` operation to go to the server it declares

These clients now follow the rule that `ts` and `js` have followed since
[5.7.0](#expect-a-ts-or-js-operation-to-go-to-the-server-it-declares). An
operation whose definition declares servers of its own goes to the first of
them, where it used to go to the client's base. A client that sets `base` still
sends every operation there, and a model that an apidef older than 11.0.0 built
declares no such servers.

The `server.variable` option fills the variables of that server's URL by name,
as it fills those of the base URL. A call that leaves one without a value fails
with `server_var_required`, naming the variable, and a client in test mode puts
`test-` and the variable's name in its place.

The `paging` feature follows a link to one of those servers, where the walk used
to end with the link recorded as `foreign`. An upload session that was opened on
one of them resumes there from its token.

### Expect a `go`, `py`, `php`, `rb`, `lua`, or `perl` client to keep its credential on a redirect to an operation's server

The servers an operation declares are now origins of the API for its requests in
these clients too, as in `ts` and `js` since
[5.7.0](#expect-a-ts-or-js-client-to-keep-its-credential-on-a-redirect-to-an-operations-server).
A hop from the client's base to one of them, from one of them to the base, or
between two of them keeps the credential, and the `hmac` feature signs it again.
A hop to any other origin goes without the credential as before. A `direct()`
call counts the client's base, or, on a client without one, the origin of the
URL it was given.

### Expect `cost` to read a price only from the API's answer in six more targets

The `cost` feature of a `go`, `py`, `php`, `rb`, `lua`, or `perl` SDK no longer
reads the response header that `header` names from an answer on another origin
than the API's. An attempt that a redirect took to another origin is priced by
the rate table, else by `unit`, as `ts` and `js` have priced it since 5.7.0.

### Expect a `py` client on the `requests` transport to send its own `Authorization`

With the
[optional `requests` transport](../reference/features.md#connections-are-reused),
an entry for the API's host in the machine's `netrc` file used to replace the
`Authorization` the SDK sends, so the API received the file's credential. The
SDK's own now goes out. The entry still supplies one to a request that has
none.

### Expect a `ts` or `js` client to mask a signed link for its own call alone

A redirect of a file transfer can name a signed link on another origin. The
call that met the link masks it in its errors, explain records, and logs, as
before. The client no longer keeps it afterwards. It used to hold about 14
strings for each such link and to search for all of them whenever it cleaned
anything, so a client that moved many files grew and slowed.

A plain word in the link's query, such as `host` or `3600`, is no longer masked
wherever it occurs. [Secret redaction](../explanation/secret-redaction.md#two-layers)
says which values of the query are. If a hook of yours keeps such a link and
writes it to a log in a later call, mask it there.

### Expect a `ts` or `js` client to mask the fields of an answer in its text

A result keeps the answer of the server twice: parsed, as `body`, and as the
`text` it came in. A field whose name `clean.keys` covers, such as
`access_token`, was masked in `body` and shown in `text`, in each of these:

- `explain.result.text`
- `err.result.text`
- the lines that the `log` feature writes

These clients now mask the field in the text as well. The name decides, as it
does in `body`: `nextPageToken` and `total_tokens` hold `token`, so their values
are masked too. The data of an entity, `result.text` as a hook reads it inside
the pipeline, and what `direct()` returns are not masked. If a program of yours
reads such a field out of `err.result.text` or `explain.result.text`, read it
from one of those instead.

## Upgrade to 5.13.0

Most projects need do nothing beyond [the safe path](#the-safe-path). Read the
part that names your project:

### Expect a list or a map inside another as its JSON text

An argument can be a list or a map that holds another one, such as
`{ a: { b: 1 } }` or `[['x', 'y']]`. The inner one went out as the text that the
language or the SDK prints for it, which no server can read back. In every target
it now goes out as its JSON text, in a path, a query, a header, and a cookie:

| Target | The inner map before | The inner list before |
| --- | --- | --- |
| `js`, `ts` | `[object Object]` | `x,y` |
| `py` | `{'b': 1}` | `['x', 'y']` |
| `rb` | `{"b"=>1}` | `["x", "y"]` |
| `ocaml`, in a query | `[object Object]` | `x,y` |
| Every other target | `{b:1}` | `[x,y]` |
| Every target now | `{"b":1}` | `["x","y"]` |

A list or a map of plain values goes out as before. If a server of yours takes such
a printed text apart, let it read JSON instead.

One list differs. Where the API declares a query parameter as a `deepObject`, a list
of plain values under one of its names goes out as its items, with commas between
them: `{ hp: [500, 1000] }` for the argument `range` sends `range[hp]=500,1000`. In
`js`, `ts`, and `ocaml` it did so before. Every other target sent the text of the
list, such as `[500,1000]`, so a program that passes such a list sends another text
now. In every target, a null item is left out, and an empty list sends nothing for
its name.

### Expect a call to fail for a value that has no text

This part is for the targets whose calls take values of any type: `ts`, `js`,
`py`, `rb`, `php`, `perl`, `lua`, `go`, `java`, `kotlin`, `scala`, `csharp`,
`clojure`, and `elixir`.

A function, an open file, or an object without a text of its own went out in a path,
a query, a header, or a cookie as whatever the language prints for it. So
`client.Pet().load({ id: () => 1 })` asked for `/pet/()%20%3D%3E%201` in JavaScript,
and for a text such as `/pet/%3Cfunction%3E` in several other targets. The call now
fails before it sends anything, with the code `request_param_encode`. The error names
the place of the value and its type:

```text
the value of "id" has no text (Function)
```

Deeper in an argument, the place reads `filter.a.0`. A map that holds itself has no
text either. A raw request refuses such a value as well, and so does a call that
takes it from the entity's match, from the headers of its control, or from a hook. The
`retry` feature doesn't repeat the call.

Look for these in your program:

- A method given without its call, such as `pet.id` for `pet.id()`.
- An argument that the API ignores, such as a callback among the filters of a
  `list`. Leave it out.
- An object of a class of your own that has no text, as an id or in a header. Pass
  its text, or give the class one, such as a `toString` in Java or a `__str__` in
  Python.
- Bytes in `java`, `kotlin`, `scala`, and `clojure`, which went out as a text such as
  `[B@707f7052`. Pass the text that they hold.
- A number that is not finite. In `go`, `php`, and `csharp` it fails the call, as it
  does in a body. In the other targets it goes out as JavaScript writes it, such as
  `NaN` and `Infinity`, where `py` sent `nan` and `inf`, `perl` sent `Inf`, and `lua`
  sent `null`.

### Expect the text of a type of your own in Go and C#

In a path, a header, and a cookie, these two targets sent the fields of an object
that has a text of its own. An id that is an object with the field `Value` asked for
`/pet/Value,r1`. The object now goes out as its text, as in the other targets, so the
call asks for `/pet/r1`. A body still holds its fields, and a query parameter sends
them too where the object is its whole value. Test mode finds the record that such an
id names, and the `validate` feature and the client's `params` option take it.

- In `go`, this is a struct or an array whose type has a `String() string` method,
  and neither `MarshalJSON` nor `MarshalText`.
- In `csharp`, it is an object whose type, or one it derives from, declares a
  `ToString()`. The one that the compiler writes for a record doesn't count.

If a hook or a feature of your own reads such an argument, it now finds the object
itself, where it found a map of the fields. A program that passes `id.String()` or
`id.ToString()` works as before.

### Expect numbers and addresses of .NET as their text in C#

A `BigInteger` inside an object of a class of your own went out as its properties,
such as `IsEven` and `Sign`. It now goes out as its digits. An `IPAddress`, an
`IPNetwork`, and an `IPEndPoint` go out as their text, and a `TimeZoneInfo` as its
id, in a body as well. As an id, an `IPAddress` asked for
`/pet/__STRINGIFY_FAILED__`.

### Give a file of a multipart body as text, bytes, or a source

In place of a file, most targets took a value that holds none of its content, and no
error said so. A Java `File` or `Path` uploaded the text `null`, a PHP `SplFileInfo`
uploaded `{}`, and a Python `Path` uploaded its own name in quotes. In `js` and `ts`,
a function uploaded its source, also where it was the whole body of the request.

Such a call now fails with the code `request_body_encode`, and the error names the
field and the type of the value, such as `the value of "file" has no JSON form
(java.io.File)`. Pass the content instead: see [Send a record with its
file](./move-files.md#send-a-record-with-its-file). Look at the files that your
program uploaded before, too.

A stream in place of a file needs the `binary` feature, as before. In a field that
takes no file, a stream failed with the code `binary_source_refused`. In every target
of the part on [a value that has no text](#expect-a-call-to-fail-for-a-value-that-has-no-text)
but `js` and `ts`, it now fails with `request_body_encode`.

### Expect a native number as its digits in Swift

A `Value` can carry a native value of Swift, as `Value.nat(price)` does. A number of a
type that the SDK didn't know, such as a `Decimal`, a `Float`, or a `UInt64`, went out
as the text `<function>`. It now goes out as its digits. Another native value given as
a whole raw body, such as a `URL`, sent a request without a body. The call now fails
with the code `request_body_encode`.

### Expect a call to reach the endpoint that asks for more

One operation can have two endpoints that a call satisfies at once, where one of
them requires everything that the other does and more. Such a `load`, `list`, or
`remove` went to the endpoint with more parameters in its path, even when the call
gave what only the other one asks for. It now goes to the one that asks for more.

An accounting API, for example, deletes a payment with
`DELETE /apps/{app_id}/payments/{id}`, and undoes the match of a payment and an
invoice with `DELETE /apps/{app_id}/reconcile`, which requires an `id` and a `type`
in its query. The call `client.Payment().remove({ app_id, id, type })` deleted the
payment. It now undoes the match.

Few APIs have such a pair: a search through 2,636 public definitions found four, in
three of them. To see whether yours does, search the SDK's generated configuration,
such as `src/Config.js`, for `unless`. If a program of yours calls such an operation
with the further argument and means the other endpoint, leave that argument out.

The rule also covers a record's identity. A call can name a record by `id` or by the
field that holds its identity. An inventory API, for example, reads the stock of an
item with `GET /inventories/{sku}` and with `GET /inventory`, which requires a `sku`
in its query. The call `client.Inventory().load({ sku: 'A1' })` went to the first, and
no call reached the second. It now goes to the second, and `load({ id: 'A1' })` goes
to the first. The `update` of that API has the same two endpoints and follows the same
rule. One of the 2,636 definitions has such a pair. If a program of yours names such a
record by its field and means the endpoint that holds it in its path, use `id`.

### Read a null as `nil` in the test mode of a Lua SDK

In test mode, a null that a seed or a call holds read back as a table. It now reads
back as `nil`, as it does from a server, and an `update` that sends a null clears the
field. A test that compared such a field with a table has to look for `nil`.

### Take an object where a class overrides a PHP operation

A PHP operation now takes one of the SDK's typed models, such as a `PetCreateData`,
beside an array. Its documents said so before, but the call failed with a
`TypeError`. A member of the model that is unset is left out of the request. One
inside a record went out as null before.

If a class of your own extends an entity class and overrides one of its operations,
give the first parameter the type `array|object|null` as well. PHP refuses a method
that takes less than the one it overrides.

A header whose value is an empty text, or blanks alone, now goes out with an empty
value, as it does in the other languages. A PHP SDK left it out.

### Name a custom action in a type-checked JavaScript program

The declared request of an operation refused `$action`, so a JavaScript program that
is type-checked could not call a custom action, though the documents show that call.
The type now takes the names of the operation's actions, and any further name beside
one. A call that the type took before still compiles.

### Expect the custom actions in `SKILL.md`

The skill file, which a coding agent reads first, said nothing of custom actions, and
said of an entity that has nothing else that it has no operation. It now lists each
entity's actions beneath its operations, and says how a call asks for one. In that
file and in each `README.md`, the route beside an operation is now the one that a
plain call takes. Some named an endpoint that only an action reaches.

The first example of a `README.md` now takes the first entity that has an operation.
Where the API has custom actions alone, it says so and names one. If your project or a
package holds a `ReadmeQuick` component of its own, let it read the entity from the
fact `main.kit.fact.quick.readme.entity` in place of the first active one.

### Expect a `java`, `kotlin`, `scala`, `csharp`, `swift`, or `clojure` operation to go to the server it declares

These clients now follow the rule that `ts` and `js` have followed since
[5.7.0](#expect-a-ts-or-js-operation-to-go-to-the-server-it-declares), and
`go`, `py`, `php`, `rb`, `lua`, and `perl` since [5.12.0](#upgrade-to-5120).
An operation whose definition declares servers of its own goes to the first of
them, where it used to go to the client's base. A client that sets `base`
still sends every operation there, and a model that an apidef older than
11.0.0 built declares no such servers.

The `server.variable` option fills the variables of that server's URL by name,
as it fills those of the base URL. A call that leaves one without a value
fails with `server_var_required`, naming the variable, and a client in test
mode puts `test-` and the variable's name in its place.

The `paging` feature follows a link to one of those servers, where the walk
used to end with the link recorded as `foreign`. An upload session that was
opened on one of them resumes there from its token.

### Expect a `java`, `kotlin`, `scala`, `csharp`, `swift`, or `clojure` client to keep its credential on a redirect to an operation's server

The servers an operation declares are now origins of the API for its requests
in these clients too, as in `ts` and `js` since
[5.7.0](#expect-a-ts-or-js-client-to-keep-its-credential-on-a-redirect-to-an-operations-server).
A hop from the client's base to one of them, from one of them to the base, or
between two of them keeps the credential, and the `hmac` feature signs it
again. A hop to any other origin goes without the credential as before. A
`direct()` call counts the client's base, or, on a client without one, the
origin of the URL it was given.

### Expect `cost` to read a price only from the API's answer in a `java`, `kotlin`, `scala`, `csharp`, `swift`, or `clojure` SDK

The `cost` feature no longer reads the response header that `header` names
from an answer on another origin than the API's. An attempt that a redirect
took to another origin is priced by the rate table, else by `unit`, as `ts`
and `js` have priced it since 5.7.0.

### Expect a `ts` or `js` client to mask the links to a file that an answer hands out

An API can answer with a signed link: the URL to send a file to, or to read one
from. apidef records where such a link stands, as `bn.link`, from 11.9.0. Once a
project builds its model with it, these clients mask the links in their errors,
explain records, and logs. The data of the entity holds them as before, so read
them there.

The [`cache` feature](../reference/features.md#cache) no longer stores such an
answer: the client asks the API each time, and counts a `bypass`. A stored link
may have run out by the time it is used.

## Upgrade to 5.14.0

Most projects need do nothing beyond [the safe path](#the-safe-path). Read the
part that names your project:

### Expect `paging` to ask under the names an endpoint declares

This part is for a project that uses the `paging` feature.

The first request of a list now carries a page number only where the query or the
body of its endpoint declares one. Before, every list that takes no cursor was sent
`page=1`, and a server that checks its parameters refused the call. This holds for a
model from any apidef.

From 11.10.0 on, apidef records in the model what an endpoint calls its cursor, its
page number, and its page size, and whether it counts its pages from zero. With such
a model, the feature asks that way:

| The endpoint declares | Asked before | Asked now |
| --- | --- | --- |
| A cursor named `pageToken` | `?cursor=t1` | `?pageToken=t1` |
| A page number named `pageNumber`, from zero | `?page=1` | `?pageNumber=0` |
| A page size named `pageSize`, where you set `limit: 50` | `?limit=50` | `?pageSize=50` |

A server that ignored those names sent its first page again, so a walk ended after a
page or two. It now goes on to the last page, so a program that walks such a list can
send more requests and read more records than before. The same holds for a list whose
answer gives the next link under a name with a dot, such as `@odata.nextLink`.

A next link that repeats a name in its query, such as `?type=a&type=b`, is now followed
with each value. Before, the request for the next page carried the last one alone, so the
server filtered the later pages by that value.

The options `param.cursor`, `param.page`, `param.limit`, and `start` have no default
any more. One that your project or your program sets still wins over the model, for
every endpoint. If you set one only because your API uses another name, you can leave
it out once apidef 11.10.0 has written your model.

Look for these in your project:

- A server that needs a page number which its definition leaves out. Set `start: 1`,
  and the first request of every list that takes no cursor carries `page=1` again.
- A program, a hook, or a feature of your own that reads one of the four options from
  `client.options()`. It finds a value there only where one is set.
- A test that expects `page=1` on the first request of a list that declares no page
  number. Remove that expectation.

[The `paging` reference](../reference/features.md#paging) says which names and which
first page a request takes.

### Expect a form field and a query list in brackets

Some APIs, such as Stripe's, read nested values in brackets: `metadata[plan]=gold`,
`expand[]=customer`. Their definitions declare the style `deepObject` for this, on a
query parameter or in the `encoding` of a form. An SDK followed that style only for a
map of plain values in a query. Everything else went out in a way that such a server
can't read. In every bundled target it now goes out in brackets, shown here for a value
of `q` and without the percent-encoding:

| Value | Where | Before | Now |
| --- | --- | --- | --- |
| `['x', 'y']` | query and body | `q=x&q=y` | `q[]=x&q[]=y` |
| `[{ a: 1 }, { a: 2 }]` | query and body | `q={"a":1}&q={"a":2}` | `q[0][a]=1&q[1][a]=2` |
| `{ a: 1 }` | body | `q={"a":1}` | `q[a]=1` |
| `{ a: { b: 1 } }` | body | `q={"a":{"b":1}}` | `q[a][b]=1` |
| `{ a: { b: 1 } }` | query | `q[a]={"b":1}` | `q[a][b]=1` |

A body here is a form or a multipart body, which holds each pair as a part of its own.
A query list that declares `explode: false` went out as `q=x,y` before. One list stays
as it was: a list of plain values under a name of a query parameter's map goes out with
commas, as in `range[hp]=500,1000`. [Values in
brackets](../reference/model.md#values-in-brackets) gives the whole rule.

A null or an empty map inside such a value sends nothing now. The JSON text held both
before, and a query list sent `q=` for a null. An empty text goes out: `{ plan: '' }`
for `metadata` is `metadata[plan]=`, which is how a call to Stripe clears a value.

To see whether your API declares the style, search `.sdk/model/entity` for
`deepObject`. A model that an apidef before 11.8.0 wrote has it for query parameters
alone. Move to 11.8.0 or later and regenerate the project to have it for the fields of
a body.

Look for these in your project:

- A test, a mock, or a recorded request that holds the old text of such a value. Give
  it the new text.
- A program that worked around the old text, with a name such as
  `{ 'metadata[plan]': 'gold' }`, or with JSON text that it wrote itself. Both go out
  as before, so the program works on. It can now pass the map or the list.
- A server of your own that reads the JSON text of such a field, or such a list under
  its bare name. Let it read the brackets, or take the style out of its definition.

### Pass what a promise, a response, or an open file gives in `js` and `ts`

JavaScript shows some objects as empty: a promise, a `Response` of `fetch`, or the
`FileHandle` that `fs.promises.open()` gives. A call sent such a value as if it held
nothing, and no error said so:

- In place of a file, a `Response` uploaded the text `{}`, and a `FileHandle` a few
  fields of its own.
- A promise given without `await` went out as `{}` in a JSON body. As the match of a
  `list`, it asked for every record. As the arguments of `direct()`, it asked for the
  root of the server.

The call now fails before it sends anything. The code is `request_body_encode` for a
value in a body or in place of a file, `request_args_invalid` for an argument of
`direct()`, and `request_param_encode` elsewhere. The error names the value and its
type, such as `the value of "file" has no JSON form (Response)`. A stream or an
`ArrayBuffer` inside a JSON body fails in the same way. In place of a file, so does an
object of a class that shows no field.

Pass the content itself: `await response.blob()`, or `await handle.readFile()`. Look at
the files that your program uploaded before, too.

An object of a class that shows no field but has a `toString()` of its own was left out
of a query. It now goes out as its text there, as it does in a path.

### Expect a list to replace the stored one in test mode

This part is for tests that run a client in test mode, where the `test` feature answers.

An `update` or `patch` that gives a list now replaces the list of the stored record. The
mock joined the two item by item before: with `['a', 'b', 'c']` stored,
`update({ id: 'p1', tags: ['x'] })` left `['x', 'b', 'c']`, and `tags: []` changed
nothing. The same holds for a list inside a map, and for a `create` whose action names a
stored record. Maps are still merged name by name.

A test that expects the joined list now fails. Let it expect the list that the call gives.

### Expect a `c`, `cpp`, `zig`, `ocaml`, `elixir`, or `rust` operation to go to the server it declares

These clients now follow the rule that `ts` and `js` have followed since
[5.7.0](#expect-a-ts-or-js-operation-to-go-to-the-server-it-declares), and the
other bundled targets since [5.12.0](#upgrade-to-5120) and
[5.13.0](#upgrade-to-5130). An operation whose definition declares servers of
its own goes to the first of them, where it used to go to the client's base. A
client that sets `base` still sends every operation there, and a model that an
apidef older than 11.0.0 built declares no such servers.

The `server.variable` option fills the variables of that server's URL by name,
as it fills those of the base URL. A call that leaves one without a value
fails with `server_var_required`, naming the variable, and a client in test
mode puts `test-` and the variable's name in its place.

The `paging` feature follows a link to one of those servers, where the walk
used to end with the link recorded as `foreign`. An upload session that was
opened on one of them resumes there from its token.

### Expect a `c`, `cpp`, `zig`, `ocaml`, `elixir`, or `rust` client to keep its credential on a redirect to an operation's server

The servers an operation declares are now origins of the API for its requests
in these clients too, as in `ts` and `js` since
[5.7.0](#expect-a-ts-or-js-client-to-keep-its-credential-on-a-redirect-to-an-operations-server).
A hop from the client's base to one of them, from one of them to the base, or
between two of them keeps the credential, and the `hmac` feature signs it
again. A hop to any other origin goes without the credential as before. A
`direct()` call counts the client's base, or, on a client without one, the
origin of the URL it was given.

### Expect `cost` to read a price only from the API's answer in a `c`, `cpp`, `zig`, `ocaml`, `elixir`, or `rust` SDK

The `cost` feature no longer reads the response header that `header` names
from an answer on another origin than the API's. An attempt that a redirect
took to another origin is priced by the rate table, else by `unit`, as `ts`
and `js` have priced it since 5.7.0.

### Move files that your API hands out links to, in a `ts` or `js` SDK

An API can answer with a link to a file, such as a signed URL at a storage
service, in place of the file. A `ts` or `js` handle now downloads the file
from such a link and uploads a file to one, in one call. It takes a plugin of
the `binary` feature, off until the project turns it on:

```aontu
main: kit: feature: binary: plugin: indirect: active: true
```

apidef records the links from 11.9.0. From 11.10.0 a guide can also state the
operation that ends an upload, the way to send a file to a link, and the media
type of the file. A slot whose file stands behind a link joins the entity's
Files table in `REFERENCE.md` with the next generation.
[Move a file behind a link](./move-files.md#move-a-file-behind-a-link) shows
the calls, and [Files behind a link](../reference/features.md#files-behind-a-link)
gives the rules.

Without the plugin, three things differ. A handle has a method `link()`, which
fails with `binary_slot_direction` or `binary_feature_inactive`, so a class of
yours that implements the handle's type needs it too. In test mode, an answer holds a
link where the model names one, unless the seeded record states its own. A
request that a transport wrapper sends again after `timeout` gave up on it still
counts as a bare one, and goes to another origin unsigned.

### Expect `tls` to judge the API's own servers alone

`tls.fingerprint` and `tls.ca` now judge a server at the API's own origins:
the client's base URL and the servers that an operation declares. The
platform's trust store verifies any other. A client with `tls` set used to
hold every server to it, so a download that a redirect took to a file store
failed there.

One case goes the other way. With `tls.ca`, a client used to accept a file
store whose certificate that same authority signed. It now refuses the store
until the authority is in the platform's trust store, or a `system.fetch` of
yours trusts it.
[Where the TLS trust holds](../reference/model.md#where-the-tls-trust-holds)
has the rule.

### Expect a `perl` SDK to verify every certificate

On a Perl older than 5.38, whose `HTTP::Tiny` is older than 0.083, a `perl`
SDK sent an `https://` request without verifying the server's certificate,
unless `tls` was set. It now verifies one on every version. A server with a
certificate that the platform doesn't trust, such as a self-signed one, is
refused there from now on: name the certificate in `tls.fingerprint` or its
authority in `tls.ca`.

## Upgrade to 5.15.0

Most projects need do nothing beyond [the safe path](#the-safe-path). Read the
part that names your project:

### Expect a client of any target but `ts` and `js` to mask an answer's text and its links

These clients now mask what `ts` and `js` mask, wherever it leaves the client:

- A field whose name `clean.keys` covers, such as `access_token`, in the text of
  an answer as well as in the body parsed from it. The
  [part for `ts` and `js`](#expect-a-ts-or-js-client-to-mask-the-fields-of-an-answer-in-its-text)
  names the places where it showed.
- A signed link that a redirect names,
  [for its own call alone](#expect-a-ts-or-js-client-to-mask-a-signed-link-for-its-own-call-alone).
  The client no longer keeps the link, or masks a plain word of its query
  wherever that word occurs.
- A link to a file that an answer hands out, where
  [the model says that it stands](#expect-a-ts-or-js-client-to-mask-the-links-to-a-file-that-an-answer-hands-out).
  The `cache` feature stores no such answer.

The data of an entity and what `direct()` returns are not masked. If a program
of yours reads such a field or link out of an error, an explain record, or a
log, read it from there instead.

Every client that masks such links, `ts` and `js` among them, now masks a link
that holds more than eight URLs only where it is the whole value. Inside a
sentence such a link shows. A link that repeats `https://` made the search for
it take a time that grew with the square of the text's length: 3.8 seconds for
130 KB in a `js` client.

They also find a link in an event stream, or in an answer that is not valid
JSON, under a field name that the text writes with JSON escapes, as Python's
`json.dumps` writes every letter outside ASCII. Earlier `ts` and `js` clients
showed such a link.

They follow JSON inside JSON strings eight strings deep, and mask a string
with an escape inside the eighth whole. Earlier `ts` and `js` clients had no
such limit, and each string doubled what they wrote: an answer of 3.8 KB that
held a token 26 strings deep became 400 MB, and one of 4.4 KB made the masking
fail.

In a `perl` client, a name in `clean.keys` that has a letter outside ASCII now
matches a field of an answer however the program and the answer write that
letter.

### Expect a `ts` or `js` download to wait for a file that is not ready

A download that the API answers with `202` and a `Retry-After` header used to
fail at once, with the code `request_status`. With the `binary` feature on, a
`ts` or `js` SDK now waits as long as the header says, 30 seconds at most, and
asks again, up to five requests in one call. A call whose file never gets
ready can take two minutes longer to fail. A program that asks again by itself
still works. The feature's `attempts` option bounds these waits, together with
the resumes of a `save()`.

The `cache` feature of a `ts` or `js` SDK no longer stores such an answer, to
a download or to any other request. It used to give each request that asked
again the stored `202`, for five seconds or its `ttl`.

[A file that is not ready](../reference/features.md#a-file-that-is-not-ready)
has the full rule.

### Check that your API speaks revision 16 of the IETF upload draft

An SDK with the `session-rufh` plugin now speaks revision 16 of "Resumable
Uploads for HTTP". Its requests carry `Upload-Draft-Interop-Version: 11`,
where they carried `10`. The two revisions move a file in the same steps, but
a server that takes version 10 alone can refuse the requests, so update the
server first. An upload session that speaks `tus` is as it was.

`send()` also follows the draft where it did not:

- An error that carries `Upload-Complete: ?1`, such as a `422` for a file that
  the API does not take, fails `send()` with that status. Before, `send()`
  read the offset again, found the upload complete, and resolved as if the API
  had taken the file.
- An append answered with `Upload-Complete: ?0` and no offset, as in the
  draft's own example, counts as taken whole. Before, `send()` failed with
  `binary_session_conflict`.
- An upload that the server marks complete before its last byte fails at once
  with `binary_session_conflict`. Before, `send()` went on appending until the
  server refused it.
- A header value that carries parameters, such as `?1;x=y`, is read without
  them.

An upload that the API refused takes no more bytes, and its token holds the
status as `refused`, which `resume()` does not take. Code that writes a whole
token record as a literal has to name the new field: `refused: None` in
`rust`, and `sk_refused = None` in `ocaml`.

In `java`, `kotlin`, and `scala`, the token of a session whose `Location` is a
query alone, such as `?upload_id=s1`, now holds the URL with its whole path.
Before, the path had lost its last segment.

### Send a large file to an upload session that your API hands out, in a `ts` or `js` SDK

A link that an answer hands out can open an upload session, as Microsoft Graph
and Google's APIs do for a large file. A `ts` or `js` handle now sends the
file there, in one `put()`. It takes the `indirect` plugin and that of the
session's dialect, all of them off until the project turns them on:

```aontu
main: kit: feature: binary: plugin: { indirect: active: true, 'session-graph': active: true }
```

A slot whose link opens such a session joins the entity's Files table in
`REFERENCE.md` with the next generation, where the project has both plugins
on.
[Send a large file to an upload session at a link](./move-files.md#send-a-large-file-to-an-upload-session-at-a-link)
shows the calls.

Without those plugins, two things differ in a `ts` or `js` SDK with the
`binary` feature:

- A `put()` with a `resume` option fails with `binary_resume_invalid` where no
  upload session writes the slot. The option used to have no effect.
- `send()` on an upload session waits as long as a `Retry-After` header on a
  `429` or a `503` says, `idle` at most, which is 30 seconds by default. It
  used to go on at once, and could spend its attempts before the server was
  ready.

A link that opens a session has no `method`, since no single request sends the
file. So `method` is now optional in the TypeScript type of what `link()`
resolves to, and code that needs a string has to check it.

Where an operation of the API ends an upload, what `link('write')` resolves to
now also has `complete`: the argument to call that operation with once the
file is at the link.

### Send a large file in numbered parts, in a `ts` or `js` SDK

An API can take a large file as numbered parts, and join them when it is told
that all of them are there. An apidef later than 11.10.0 records such an
upload in the model, and a `ts` or `js` SDK then sends the file with the
`send()` that upload sessions have. It takes the `session-parts` plugin, and
some of these APIs need `indirect` or `digest` as well. All of them are off
until the project turns them on:

```aontu
main: kit: feature: binary: plugin: { 'session-parts': active: true, indirect: active: true, digest: active: true }
```

[Send a large file in parts](./move-files.md#send-a-large-file-in-parts) shows
the calls. Without `session-parts`, the SDK is as it was.

In the documents of every target, the example of an operation no longer shows
the endpoint that ends such an upload, where the operation has another one.

### Move files by a link, and send large ones in pieces, in a `go`, `py`, `php`, `rb`, `perl`, or `lua` SDK

A handle of these SDKs now does what a `ts` or `js` handle does with a file
that the API keeps elsewhere, or takes in pieces:

- It moves a file
  [at a link that the API hands out](#move-files-that-your-api-hands-out-links-to-in-a-ts-or-js-sdk).
- It sends a large file to
  [an upload session at such a link](#send-a-large-file-to-an-upload-session-that-your-api-hands-out-in-a-ts-or-js-sdk).
- It sends a large file in
  [numbered parts](#send-a-large-file-in-numbered-parts-in-a-ts-or-js-sdk).

Each takes the plugins that its part names, off until the project turns them
on. A `go-cli`, `go-mcp`, or `py-data` package follows such a link where the
SDK it wraps does.

Without those plugins, four things differ in one of these SDKs with the
`binary` feature:

- A download that the API answers with `202` and a `Retry-After` header
  [waits for the file](#expect-a-ts-or-js-download-to-wait-for-a-file-that-is-not-ready),
  where it failed at once. The `cache` feature stores no such answer.
- A `put()` with a `resume` option fails with `binary_resume_invalid` where no
  upload session writes the slot. The option used to have no effect.
- `send()` on an upload session waits as long as a `Retry-After` header on a
  `429` or a `503` says, `idle` at most. It used to go on at once.
- In test mode, an answer holds a link where the model names one, unless the
  seeded record states its own.

These faults are gone as well:

- In `perl`, a stream is let go when its upload, or its `stream()` read, has
  ended. What it held stayed in memory as long as the program ran.
- An upload that the server answers before it has read the whole of it ends
  with [that answer](../reference/features.md#the-handle). In `py`, `perl`,
  and `lua`, the call lost the status and failed with the broken connection.
  In `rb`, it did where the server reset the connection, and in `php` where
  the answer to a stream was a success.
- A download that is refused with a compressed answer fails with its status.
  In `perl`, the call ended with a plain `Could not close socket`. In `php`,
  it lost the status where the answer was longer than 64 KiB. In `lua`, the
  error now holds the answer's content.
- In `go`, `py`, `perl`, and `lua`, the error of a transfer that reached a
  time limit names the limit, in `timeout` (`Timeout` in `go`). The field was
  empty.
- A fault that test mode simulates inside a file's bytes strikes a download
  alone. In all six, the answer to an upload used it up, and the read that
  followed came whole.
- In `rb`, on a Ruby whose `uri` library is older than 0.13.2, a redirect or a
  page link that begins with `//` goes to the usual port of the host that it
  names. It kept the API's own port, and the user name and password of the
  base URL.
- In `lua`, a request that cannot connect, or whose answer has no status line,
  fails with the reason. The message named a table instead. A SHA-256 takes
  less than half the time.
- In `perl`, `no_proxy` in the environment does not take a request past the
  proxy that the `proxy` feature names. A request that states a `host` header
  goes out, with the host of its URL. It failed before it was sent.
- In `py`, the caller's signal ends an upload at once, and the wait for the
  answer to a file transfer as well. In `perl`, it ends an upload held in
  memory. The request ran to its end before, and only then did the call fail.
- In `py`, a response header that holds a number of thousands of digits does
  not end a call with a `ValueError`.
- On PHP 8.5, a file transfer raises no deprecation notice. Each one called
  `curl_close`.
- On Python 3.12, a stream that an upload has not read to its end is closed
  when the call ends. It stayed open as long as the call's error.

### Expect an upload from memory to run as long as it moves

The `connect` limit of a file transfer ends with the first byte that moves.
Nothing saw the bytes of an upload held in memory move, so one that took
longer than `connect`, 10 seconds by default, failed with `timeout`. Now it
[runs as long as it moves](../reference/features.md#timeout) in `ts`, `js`,
`go`, `py`, `php`, `perl`, and `lua`, as it did in `rb`. If you raised
`connect` for the sake of such uploads, you can take that out.

A `system.fetch` of yours is given the bytes as before, and has more time for
them: `connect` and one `idle` for each 64 KB.

These faults of the time limits are gone as well:

- In `lua`, a download over `https` that paused for a tenth of a second failed
  as one cut short, and no limit of a file transfer held.
- A connection that is never made ends at `connect`. In `ts` and `js`, the
  upload of a stream ended at `idle`. In `php` and `lua`, the error had no
  `timeout` code, and `lua` gave a host that does not answer the TLS handshake
  a minute.
- The deadline of `timeout` ends a `retry` beneath it. In `perl`, a call to a
  server that stopped answering went on for two minutes. In `php`, each attempt
  had the whole deadline. In `lua`, a call over `https` could raise an error of
  the HTTP library. In `py`, a further attempt could start.

### Expect a stream that breaks or does not fit its `size` to leave no file

An upload from a stream could leave a part of a file, or an empty one, on a
server that took it for the whole. Now the request is cut short or not sent,
and the call fails with `binary_source_refused`, for each of these:

- A stream that breaks on its way. The clients that ended such a request
  properly are those of `php`, `lua`, and `elixir`.
- A stream that gives more bytes than its `size`. In `ts`, `js`, and `go`, the
  call succeeded.
- A stream that gives bytes although its `size` is 0. The clients of `py`,
  `rb`, `perl`, `lua`, `elixir`, `rust`, `c`, and `swift` sent an empty file. In
  `perl` the call succeeded, as the `send()` of an upload session did in every
  target.

In `elixir`, an upload that the caller's signal or the `idle` limit ended
could leave such a part as well.

An upload could also go out a second time without what its first request had
read, and the call succeeded where a server stored the rest:

- After the API refused an access token that `secrets` refreshes. A file at a
  path now goes out whole again. A stream that can be read only once does not:
  the call fails with `binary_source_spent`, and the calls that follow carry the
  new token. In `ts` and `js`, such an upload failed unless it was of bytes.
- After its connection broke, in `rb`, `perl`, and `elixir`, whose HTTP clients
  repeat a `PUT` by themselves. They no longer repeat one whose body is read as
  it is sent, and the call fails with the broken connection.

An empty file that has grown before it is sent again fails the call, and no
second request goes out.

In `ts` and `js`, a stream that fills one buffer again for each piece was sent
with the wrong bytes, and the call succeeded. Each piece is now taken as the
stream gives it.

Leave `size` out where a program of yours does not know it. A call now waits
for a stream that stays open after the last of the bytes that `size` states,
so end such a stream.

A `java`, `kotlin`, `scala`, or `clojure` client can now upload a file or a
stream that holds no bytes, which failed before any request. A `go` client
sends one with `Content-Length: 0` instead of in chunks.

In `kotlin` and `scala`, a checked exception that a `system.fetch` of yours
throws, such as an `IOException`, is now the error of the call, and `retry`
repeats it as any other failed attempt. It passed through the client as it was
before.

### Expect calls from a shared thread pool to be answered

A program can call an SDK from the pool of threads that all its code shares:
with `supplyAsync` or a parallel stream on the JVM, with `Task.Run` in C#, or
from `DispatchQueue.global()` in Swift. Once such calls held every thread of
that pool, a part of the SDK could wait for one as well:

| Target | What happened |
| --- | --- |
| `java`, `kotlin`, `scala`, `clojure` | With `secrets`, calls that started together could wait for each other forever while one of them looked up a credential or refreshed a token. |
| `java`, `kotlin`, `scala` | With `timeout`, a call could fail although the server answered in time, or end long after its deadline. A cancel through `signal` could come late or do nothing, and a file transfer could go on past its limits. |
| `clojure` | A download could fail with its `connect` limit although the server had answered. |
| `csharp` | With `timeout`, calls could end long after their deadline, on whichever thread a program made them. A download could fail with its `connect` limit although the server had answered. |
| `swift` on Linux | As many calls at once as the machine has cores took a second each, and forty of them took 37 seconds. |

These SDKs now run such work on threads of their own. Some of it still needs a
thread of the shared pool:

- In `csharp`, .NET's `HttpClient` and timers, and the output of a command that a
  credential store runs. A program that makes many calls at once from `Task.Run`
  still needs a pool that starts them without delay, which
  `ThreadPool.SetMinThreads` asks for.
- In `swift` on Linux, the lookup of a credential in a remote store, such as a
  vault, or through a command.

In `java`, `kotlin`, `scala`, and `clojure`, a call on a worker of such a pool
now looks up a credential, or refreshes a token, on another thread. A provider
of your own, or a `system.fetch` that carries the refresh, finds none of the
`ThreadLocal` values of the calling thread there.
[The `secrets` reference](../reference/features.md#secrets) says what it does
find.

Two more things change with these threads:

- In `csharp` and `swift`, the deadline of `timeout` also ends the request
  itself, and a `retry` beneath it. Before, the requests of its retries could go
  out after the call had ended.
- In `clojure`, a program that makes its calls with `timeout` on ends with its
  last line. It went on for a minute, unless it called `shutdown-agents` or
  `System/exit`.

### Expect a `swift` client on Linux to report a refused login

On Linux, with Swift 6.3.1 or older, a call never ended when the server answered
with `401` and `WWW-Authenticate: Basic`, as an API with HTTP Basic does for a
wrong password. The call now fails with the status `401`, as on a Mac.

## The Python SDK sends with the standard library

From the release after 4.52.0, a generated Python SDK sends its requests
with the standard library's `http.client`, and its `pyproject.toml` declares
no runtime dependency, where earlier releases required `requests`. Proxies
named in `HTTP_PROXY`, `HTTPS_PROXY` and `NO_PROXY` still apply, cookies are
still not kept between calls, and redirects follow the same rules. The
certificate authorities are the platform's own rather than the `certifi`
bundle `requests` reads.

An application that wants `requests` back installs the package's `requests`
extra and passes the shipped transport as `system.fetch`, as
[the features reference](../reference/features.md#connections-are-reused)
shows.

## Ruby SDK classes live under the SDK's module

From the release after 4.52.0, a generated Ruby SDK declares its entity
classes and typed models under a module named for the SDK, and names its
copy of the struct library for the SDK too: an SDK named `Acme` declares
`Acme::PlanetEntity`, `Acme::Planet` and `AcmeStruct`, where earlier
releases declared `PlanetEntity`, `Planet` and `VoxgigStruct` at the top
level. Two SDKs, or an SDK and the `voxgig_struct` gem, now load into one
process without one redefining the other. A client's accessors are
unchanged; code that names one of these constants directly takes the new
name.

## An empty operation list in a README introduction

From 4.48.0, `introOps` returns no operation for an API none of whose active
entities has one, where it returned `list` and `load` before. A README
introduction copied from an earlier release prints what it returns in
parentheses, so for such an API it prints an empty list, `()`, until the
copy moves on. The safe path moves the copies with the package. Where the
package moved alone, after a bare `npm install` for example, re-add each
target:

```bash
npx voxgig-sdkgen target add <t>
```

## Copies newer than the package

`doctor` reports copies as **ahead** when the copy record dates them from a
newer release than the one installed: the package was moved back, by a
re-scaffold that lowered the pin, say. Move it up again with
`npx voxgig-sdkgen package update @voxgig/sdkgen`. `package update
--no-fetch` and `target add` would put the installed release's older copies
back.

## Related

- [The copies in `.sdk` merge](../explanation/copies-merge.md)
- [Command-line reference](../reference/cli.md)
- [Use an sdkgen package](./use-an-sdkgen-package.md)
