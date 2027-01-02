# Covering what OpenAPI Generator generates

**Status:** Ruled, 2027-01-01. The maintainer answered every question under
[Rulings](#rulings), and F# (L01) is written, each of its parts on a branch.
The other items follow in the order under [Suggested order](#suggested-order).
**Basis:** a comparison of what sdkgen generates with what
[OpenAPI Generator](https://github.com/OpenAPITools/openapi-generator)
generates, read at the commits under [What was measured](#what-was-measured).
**Rulings it applies:** the maintainer's, of 2026-12-15, and R1 to R10, of
2026-12-26 and 2027-01-01.

| What OpenAPI Generator has | Where it goes |
|---|---|
| Client languages sdkgen lacks, and F# | the language pack, `@voxgig/sdkgen-langpack` |
| Its other targets, documentation apart | the infrastructure pack, `@voxgig/sdkgen-infrapack` |
| Its documentation outputs | docgen, `@voxgig/docgen` |
| Its server generators, the two for WireMock among them | not covered. The validation pack's `ts-mock` is the packs' mock server. |

## What is assigned

OpenAPI Generator lists 173 generators: 82 client, 73 server, 9
documentation, 8 schema and 1 configuration.

| Its generators | Count | Here |
|---|---|---|
| Clients in a language sdkgen has | 57 | Covered. sdkgen has one target for each language, and these are library variants of 21 languages. |
| Clients in a language sdkgen lacks | 17 | Sixteen languages for the language pack: [L02 to L17](#the-language-pack-seventeen-languages). |
| Clients that write a tool's format | 8 | The infrastructure pack: [T02 to T09](#the-infrastructure-pack-sixteen-targets). |
| Schema and configuration | 9 | The infrastructure pack: T01 and T12 to T18. `postman-collection` is one of the schema generators, and the pack's `postman` target already covers it. The configuration generator, `apache2`, is left out (R9). |
| WireMock servers | 2 | Not covered (R5). |
| Documentation | 9 | docgen: [six editions](#docgen-nine-outputs-six-editions). |
| Other servers | 71 | Not covered. Its two F# generators are among them. F# joins the language pack as a client language, L01. |

That is seventeen languages, sixteen infrastructure targets of which one
exists, and six documentation editions.

## The decisions this plan keeps

Each item below follows a decision that is already recorded. Where one of
them makes a target awkward, the plan says so and asks for a ruling. It
does not reopen the decision.

| Decision | Recorded in | What it means here |
|---|---|---|
| The model is the only input | ADR-001, [ADR.md](../ADR.md) | No target parses an OpenAPI document. A target reads the model, and the facts apidef resolved from the definition where the build publishes them (`resolvedFor(ctx$)`), as `postman` and the validation pack's two targets do today. |
| A generated SDK carries only what it uses | ADR-002 | A new language's templates are trimmed by feature, and its secret-provider groups ship one by one. |
| Diagnostics are redacted by default | ADR-003 | A new language implements `clean` and ships the canary sweep in its first release. |
| Generated text states only what the model declares | ADR-004 | New README components and new editions read facts. None guesses. |
| Every SDK target carries test mode and its entities | ADR-005 | A new language ships the `test` feature and its entity classes in its first release. |
| File bytes are neither data nor diagnostics | ADR-006, proposed | A new language describes a binary body in a cleaned copy and never copies it. |
| The ts target is the archetype of structure | ADR-007, proposed | A new language follows the ts target's files, names and flow. A departure is written down with its language reason. |
| Every target behaves identically, and an entity operation returns the entity | [AGENTS.md](../AGENTS.md), "Language parity is CRITICAL" and "Entity operations return ENTITIES" | A new language returns the entity from every operation, and the entity gives its data. None is an exception (R3). A language with no mutable object returns the entity in the form its own programs use, which its design note settles. |
| A generated SDK never refuses what the API would accept | AGENTS.md, "A declared scheme is not a required credential" | No new target adds a default that refuses, throws or exits. |
| A structural guard is not a build | AGENTS.md, "Verify on the real toolchain" | A language is not listed in the pack until it is complete (R1), and its generated SDK compiles and its suite runs in CI on that language's toolchain. |
| Vendored libraries come from one tag by one tool | AGENTS.md, "Vendored libraries", and [the checkpoint how-to](../docs/how-to/cut-a-checkpoint-and-revendor.md) | struct, omni, plugin and sekreto are ported upstream first and vendored at a shared tag. No library code is written in the pack. |
| A library port has no third-party runtime dependency | voxgig/struct's agent guide, prime directive 3 | This decides what a Bash port can be: see L14. |
| sdkgen ships no packages, and a pack's suite runs against the published generator | [pack-repositories.md](../docs/design/pack-repositories.md) | Every item lands in a pack or in docgen. What an item needs from sdkgen's core is a [prerequisite](#prerequisites), released first. |
| Nothing is published from a workstation | AGENTS.md, "Releasing" | Each pack and docgen releases by workflow dispatch. |

## What one target costs

Measured on the targets that exist, as lines in tracked files. The figures
size the work. They are not estimates of effort.

**A language target.** Own code is its components and templates, less the
files the vendoring routes name.

| Where | Targets | Own code, lines | Vendored, lines |
|---|---|---|---|
| The language pack | `lean`, `haskell`, `dart` | 12,012, 15,279 and 23,809 | 11,775, 14,180 and 11,552 |
| Bundled in sdkgen | twenty | 23,281 (`clojure`) to 51,343 (`go`), median 38,074 | 9,322 to 27,422 |

The bundled targets have grown since. Measured again at sdkgen 5.14.0, they
run from 33,688 (`clojure`) to 70,099 (`go`) lines of own code, with a
median of 53,400, and `csharp`, which F# is ported from, has 63,392.

**The four vendored libraries.** Each has 23 ports. The lines are a port's
whole directory, with its tests and documents.

| Library | Smallest | Median | Largest |
|---|---|---|---|
| struct | 3,924 | 7,212 | 13,690 |
| omni | 1,437 | 2,260 | 4,094 |
| plugin | 3,490 | 4,423 | 6,842 |
| sekreto | 4,973 | 6,822 | 15,232 |
| All four, for one language | 14,210 (`clojure`) | 20,544 | 39,858 (`c`) |

**A consumer target.** `postman` is 1,359 lines, `go-cli` 1,399, `go-mcp`
1,536, `py-data` 2,909 and `seneca-provider` 7,169.

**A documentation edition.** Each of docgen's three editions, `summary`,
`github-pages` and `presentation`, is a component of one statement that
hands over to the shared renderer, and at most six template files.
The content is in docgen's core: `ts/src/content.ts` is 742 lines and
`ts/src/docgen.ts` 616.

A language at the pack's bar was therefore some 30,000 to 60,000 lines
across five repositories: struct, omni, plugin, sekreto and the pack. At
the sizes of sdkgen 5.14.0, a complete one is nearer 75,000. F#, the first
written, came to 67,000: about 47,300 in the pack and 19,700 in its four
library ports. Seventeen of them come to over a million lines. That is why
this plan stages the work, orders the languages, and asked for a ruling
before the expensive or doubtful ones.

Sizes below use this scale.

| Size | Meaning | Like |
|---|---|---|
| S | under 2,000 lines | `postman`, `go-cli` |
| M | 2,000 to 8,000 lines | `py-data`, `seneca-provider` |
| L | 12,000 to 25,000 lines; over 50,000 for a complete language at sdkgen 5.14.0 | one language target in the pack |
| XL | L, and four library ports of some 20,000 lines | one new language, whole |

## The language pack: seventeen languages

### The bar

The pack's README states it: a pack target produces a full SDK with the
same entity model, the same operation pipeline and the same feature set as
a bundled target. A language reaches that in four stages, and is listed in
the pack, and released, at the end of the last (R1). The stages order the
work, and each one's check shows that it is done.

| Stage | Holds | Done when |
|---|---|---|
| A, core | struct and omni ports upstream. The target definition, the pipeline and its utilities, the entity classes, authentication, errors, `clean` with its sweep, and the `test` feature. Parity `FULL`: the suite drives all 22 sections of the shared corpus through the omni port. | its lane builds the generated SDK and passes its suite under the `open`, `required` and `public` models |
| B, features | The features that need no capability tag: `log`, `retry`, `timeout`, `ratelimit`, `cache`, `idempotency`, `paging`, `streaming`, `proxy`, `telemetry`, `metrics`, `debug`, `audit`, `clienttrack`, `rbac`, `cost` and `netsim`, each with its offline suite. | each feature's suite passes in the same lane |
| C, capabilities | plugin and sekreto ports upstream, then the `secrets` feature and the tag `sekreto`. After it the tags `schema`, `sign` and `binary`, which gate the `validate`, `hmac` and `binary` features, and `option`, which says the target reads its options through the option table. | the target's `provides` names the tag and the lane exercises it |
| D, documents | Every README component, the reference and the agent guide. Generation continues without an optional component a target lacks, and logs `require-missing` for it. | generation logs no `require-missing` for the target |

Stage A asks for the `FULL` tier because of `haskell`, which was `MIRRORED`
until it had an omni port: its first corpus run then found two defects.

While a language is being built, its target names the features it carries
so far (P2), so each stage generates and runs its suite on the pack's
branch before the next begins. The pack's own three targets were listed
before they were complete: each provides `sekreto` and `option` and none of
`schema`, `sign` and `binary`. R1 holds for the languages in this plan.

### The route for one language

1. Port struct and omni in their repositories. A struct port passes the
   shared corpus, `build/test/test.json`, and takes no third-party runtime
   dependency.
2. For stage C, port plugin and sekreto.
3. Cut a checkpoint tag across the four libraries, and add the language's
   routes to the pack's `vendor/routes.json`.
4. Write `.sdk/model/target/<lang>.aontu`, with the `provides` tags the
   language truly has and a `publish` block for its registry.
5. Write the templates in `.sdk/tm/<lang>/`, from the ts target's, and the
   components in `.sdk/src/cmp/<lang>/`. `Main`, `Entity` and `Test` are
   required. Write the language module with them, `Language_<lang>.ts`:
   the type names, the string literal, the reserved words and the
   package's name reach the generator from there and from nowhere else,
   and a part left out reads as a neutral form.
6. Add the language to `provides.target` and `parity` in
   `sdkgen-package.json`, once it is complete (R1).
7. Add its lane to `test/sdks.js` and `.github/workflows/sdks.yml`: install
   the toolchain, generate, build, run the suite and read its pass count.
8. Add its sections to the pack's README.

[Authoring a new language](../docs/how-to/author-a-new-language.md) covers
steps 4 and 5 in detail.

### The languages

"Nearest target" is the existing target to port from. It is a judgment,
made on runtime and object model.

| ID | Language | OpenAPI Generator | Nearest target | Its lane needs | Group |
|---|---|---|---|---|---|
| L01 | F# | servers only | `csharp` | the .NET SDK | A |
| L02 | Groovy | `groovy` | `java` | a JDK, and Groovy through the build tool | A |
| L03 | Erlang | `erlang-client`, `erlang-proper` | `elixir` | Erlang/OTP and rebar3 | A |
| L04 | Crystal | `crystal` | `rb` | the Crystal compiler | A |
| L05 | PowerShell | `powershell` | `py` | PowerShell 7 and Pester | A |
| L06 | Julia | `julia-client` | `go` | Julia | B |
| L07 | R | `r` | `py` | R | B |
| L08 | Nim | `nim` | `go` | the Nim compiler | B |
| L09 | Objective-C | `objc` | `swift` | clang and Foundation, on macOS | B |
| L10 | Ada | `ada` | `c` | GNAT and Alire | B |
| L11 | Eiffel | `eiffel` | `java` | EiffelStudio, or Gobo Eiffel | B |
| L12 | GDScript | `gdscript` | `py` | Godot 4, run headless | B |
| L13 | Elm | `elm` | `haskell` | the Elm compiler, and Node for its tests | C |
| L14 | Bash | `bash` | none | bash, curl and a JSON tool | C |
| L15 | Apex | `apex` | `java` | a Salesforce org | D |
| L16 | Xojo | `xojo-client` | `csharp` | the Xojo IDE | D |
| L17 | N4JS | `n4js` | `ts` | the N4JS compiler | D |

**Group A: the object model fits, and the toolchain is close.** F#, Groovy
and Erlang run on runtimes sdkgen's own lanes use already, for `csharp`,
`java` and `elixir`. Crystal reads like Ruby and has an HTTP client in its
standard library. PowerShell has classes, and reaches .NET's HTTP client.
Each is XL.

**Group B: an ordinary new toolchain, each with one thing to settle.**
Each is XL.

- Julia has no classes. An entity is a mutable struct with functions over
  it, as in `go`.
- R has reference classes in its base. Its HTTP client is a package, not
  the base.
- Nim has an HTTP client in its standard library.
- Objective-C is written against Apple's Foundation, so its lane would run
  on macOS alone. GNUstep on Linux is untried. sdkgen's nightly has macOS
  jobs, which run on the schedule and on request.
- Ada has no HTTP client in its standard library. Its value model would be
  a closed variant record, so it joins rust, c, zig, ocaml and cpp on the
  far side of the `options.utility` boundary.
- Eiffel takes its HTTP client from EiffelStudio's libraries.
- GDScript runs inside Godot, where a request is asynchronous. Its
  operations would be awaited, and its suite run under a headless Godot.

**Group C: the language has no mutable object to return.** Neither is an
exception (R3): every language has some way to hold JSON data, even if only
by convention, and its target uses the one its own programs use. Each needs
a design note before any code, to say what that is.

- Elm has no mutable state, no synchronous I/O and no access to files or
  the environment. It holds JSON data as `Json.Encode.Value`, and state as
  a value a function returns. So an operation returns a task that gives an
  entity value, and the entity gives its data. A secret provider that reads
  a file or the environment cannot exist, so a sekreto port would hold only
  the providers that work over HTTP.
- Bash has no nested data and no JSON reader. Its programs hold JSON as
  text, or flattened into an associative array keyed by path, and its
  design note picks between them. A struct port would need a JSON reader
  written in Bash, or an external JSON tool, which struct's rule forbids:
  the note settles that too. The elementdemo reference SDK already defines
  a `bash` target of its own, and is the place to start.

**Group D: the toolchain is a vendor's service, a vendor's IDE, or not
released.** These three wait behind the other fourteen (R4). None starts
before a spike shows that a lane can compile the generated SDK and run its
suite in CI.

- Apex compiles and runs only inside a Salesforce org. Its lane needs a
  Dev Hub credential and a scratch org for each run.
- Xojo has no standalone compiler. A build goes through its IDE, which a
  script can drive. Linux desktop and console builds have needed no
  licence since 2024r1. Whether a hosted runner can build this way is not
  shown.
- N4JS is an Eclipse project still in incubation, with no official
  release. Its compiler ships as nightly builds on npm.

## The infrastructure pack: sixteen targets

Every target here declares `CONSUMER` parity. The identifiers are OpenAPI
Generator's. The pack names each target when it is built.

"Stand-in server" is the pack's `test/mock.js`. It is built from an API
definition alone and refuses any request the definition does not describe.
The `postman` suite runs against it today.

| ID | OpenAPI Generator | Produces | Built on | Checked by | Size |
|---|---|---|---|---|---|
| T01 | `postman-collection` | Postman collections by entity, and the model's flows | the model | the Postman CLI's linter and runner, against the stand-in server | built |
| T02 | `terraform-provider` | a Terraform provider in Go, on HashiCorp's plugin framework | the `go` SDK | `go build`, then `terraform plan` against a test server | L |
| T03 | `n8n` | an n8n community node package: node definition, credentials and manifest | the model, or the `ts` SDK | the TypeScript build and n8n's node linter | M |
| T04 | `zapier` | a Zapier integration | the `js` SDK | the Zapier platform CLI's validation and tests | M |
| T05 | `jetbrains-http-client` | `.http` request files and their environment file | the model | JetBrains' HTTP Client CLI, against the stand-in server | S |
| T06 | `k6` | a k6 load script | the model's flows | `k6 run`, against the stand-in server | S |
| T07 | `jmeter` | a JMeter test plan | the model's flows | JMeter without its interface, against the stand-in server | S |
| T08 | `scala-gatling` | a Gatling simulation | the model's flows | a Gatling run, against the stand-in server | M |
| T09 | `typescript-playwright` | end-to-end API tests for Playwright | the model's flows | `playwright test`, against the stand-in server | S |
| T12 | `avro-schema` | an Avro schema for each entity | the schema walk, P5 | Avro's own parser | S |
| T13 | `protobuf-schema` | Protocol Buffers messages and gRPC services | P5 | `protoc` | M |
| T14 | `graphql-schema` | GraphQL types, queries and mutations | P5 | a GraphQL parser builds the schema | S |
| T15 | `wsdl-schema` | a WSDL document | P5 | validation against the WSDL schema | M |
| T16 | `mysql-schema` | MySQL tables | P5 | the script runs in MySQL | S |
| T17 | `postgresql-schema` | PostgreSQL tables | P5 | the script runs in PostgreSQL | S |
| T18 | `ktorm-schema` | Ktorm table definitions in Kotlin | P5 | the Kotlin compiler | S |

Notes on these.

- **T02** has a design:
  [terraform-provider-target.md](../docs/design/terraform-provider-target.md).
  Its hard part is schema metadata, which needs two changes in apidef
  (P7). The design lets the derivation and the Go emission start before
  those are released, provided the output says which signals it lacked.
- **T03.** n8n's rules for verified community nodes need checking before
  the node wraps the `ts` SDK: a node that may carry no run-time dependency
  has to be generated from the model alone.
- **T06 to T09** all replay the model's flows, as the `postman` flows
  collection does, with the model's own checks as the assertions: a
  created record is listed, an update reads back, a removed record is
  gone.
- **T10 and T11** were the two WireMock generators, and **T19** was
  `apache2`. R5 and R9 leave them out, and their numbers are not reused.
- **T12 to T18** need nested types. The model's `$ARRAY` and `$OBJECT`
  carry no element or nested schema, so a schema from the model alone is
  one level deep. The resolved definition has the rest, where the build
  publishes it: `postman` samples its request bodies from it, and falls
  back to placeholders by field type without it. Each schema target does
  the same, and lists in its output what it left out, as `postman` does.

## docgen: nine outputs, six editions

docgen renders an edition from a component and templates, installed by
`voxgig-sdkgen edition add`. Its shared renderer, `renderEdition`, knows
three kinds and throws on any other. Each edition below is a new kind
there, with its model file and templates in docgen's own package, listed
in that package's `provides.edition`.

| ID | Edition | OpenAPI Generator | Output | Needs | Checked by | Size |
|---|---|---|---|---|---|---|
| E1 | `markdown` | `markdown` | the API reference as Markdown files | the pages `content.ts` builds already | Vale, as now, and a link check | S |
| E2 | `html` | `html`, `html2` | the reference as one HTML file | the same pages through one template, and a single-file output path | Vale, as now | S |
| E3 | `openapi` | `openapi`, `openapi-yaml` | the API definition, as apidef resolved it, in JSON or YAML | the resolved definition, and a single-file output path | an OpenAPI validator, and apidef building the same model from the output | S |
| E4 | `plantuml` | `plantuml` | a diagram of the entities, their fields and their relations | the model | PlantUML's syntax check | S |
| E5 | `asciidoc` | `asciidoc` | the reference as AsciiDoc | structured pages, P6 | Asciidoctor renders it, and Vale reads it | M |
| E6 | `cwiki` | `cwiki` | the reference as Confluence wiki markup | P6 | a syntax check | M |

`dynamic-html` gets no edition (R6). It generates a site for a Node server
to serve, and the `github-pages` edition already generates a site any static
server serves.

Three changes in docgen's core go with these.

- `summary` is the one single-file kind today, and its path must end in
  `.md`. E2 and E3 extend that rule to `.html`, `.json` and `.yaml`.
- The text check reads `.md`, `.html` and `.vue` outputs. E5 adds `.adoc`.
- docgen reads a GraphQL definition as well as an OpenAPI one. E3 has
  nothing to write for a project whose definition is GraphQL. It says so
  and writes no file.

## Prerequisites

| ID | Where | What | Needed by |
|---|---|---|---|
| P1 | sdkgen, then each pack | Done, and in general. This row first asked only that a target supply its own column of type names. The maintainer ruled the cause a design flaw: what a target's language is belongs only to that target's templates and builders. sdkgen's own source now names no target (its ADR-008). Each target, in sdkgen and in both packs, carries a language module, `src/cmp/<lang>/Language_<lang>.ts`, and a guard test fails on a target's name in the generator. The answers sdkgen keeps frozen for a caller that passes a name go at 6.0.0, as ruled. Each new language in this plan supplies its module from the start. | every language |
| P2 | sdkgen | Done in 4.81.0. A target names the features it carries (`feature.carries`), and generation leaves out any other with the `feature-not-applicable` warning. An SDK target must carry `test`. | a language built in stages |
| P3 | the language pack | The `sdks` workflow runs every target under three models on each push, each pull request and each night: nine jobs for three targets, and sixty for twenty. On a push or a pull request, run only the lanes of a target whose trees changed, as sdkgen's fingerprinted lanes do, and keep the whole matrix for the night. | from the pack's seventh target |
| P4 | struct, omni, plugin, sekreto | One checkpoint tag for each batch of new ports, cut as the how-to describes. | every language |
| P5 | the infrastructure pack | One schema walk: an entity's fields from the model, and its nested types from the resolved definition where the build publishes it, as a neutral tree each schema target prints. The validation pack's `ts-seed` already walks a definition's schemas, through nested objects, lists, `allOf` and `$ref`, and is the place to start. | T12 to T18 |
| P6 | docgen | Pages as structured blocks. `content.ts` builds a page as a Markdown string. Printing AsciiDoc and wiki markup needs the blocks. Characterise the Markdown and HTML output first, so the change leaves it byte for byte the same. | E5, E6 |
| P7 | apidef | The two changes the Terraform design names: a field's `readOnly`, `writeOnly`, `deprecated` and `format`, and which fields each of create and update accepts. The design records the first as opened and the second as not started. This plan did not check apidef. | T02, complete |
| P8 | docgen | Done in docgen 0.32.0, on sdkgen 4.81.0. docgen phrases an entity example from the target's language module, so a new language's page shows one from the start. | each language at stage D |

## Rulings

The maintainer's, in answer to this plan's ten questions: R1 to R4 and R8 to
R10 on 2026-12-26, and R5 to R7 by 2027-01-01. Two differ from what the plan
recommended, R1 and R3.

| ID | Question | Ruling |
|---|---|---|
| R1 | Does a language enter the pack at stage A, with its gaps declared, or only at stage D? | Only at stage D, complete. The plan recommended stage A. |
| R2 | Do F# and Groovy get their own ports of the four libraries, or call the C# and Java ports? | Their own. |
| R3 | Do Elm and Bash enter as written exceptions to the entity contract? | No. Every language has some way to represent JSON data, even if only by convention, and its target uses that language's convention. The plan recommended an exception for each. |
| R4 | Apex, Xojo and N4JS: spike, defer or drop? | Deferred behind the other fourteen. Then one spike each. Apex's needs the maintainer to supply a Dev Hub. |
| R5 | Where do the WireMock stubs go? | Nowhere. The packs do not use WireMock: they generate code of their own. The validation pack's `ts-mock`, a mock server an SDK in any language can call, is enough, and no Java or Kotlin one joins it. |
| R6 | Is `dynamic-html` covered by `github-pages`? | Yes. |
| R7 | One `html` edition for `html` and `html2`, and one `openapi` edition with a format setting? | Yes to both. |
| R8 | Does `erlang-proper` need more than the Erlang target? | No. The target generates a client only. |
| R9 | Build `apache2`? | No. It is left out until someone asks for it. |
| R10 | Is F# first? | Yes. |

## Suggested order

The order is by cost and by reuse of what exists. This plan has no measure
of demand. A customer asking for a language moves it up.

| Wave | Items | Why here |
|---|---|---|
| 0 | P1 in the packs, and P2 | Done. No new language waits on an sdkgen release. |
| 1 | L01 F#. E1 `markdown` and E3 `openapi`. T05 `jetbrains-http-client`. | One item of each kind, to prove each route and measure it. Everything after is estimated again from what these cost. |
| 2 | L02 Groovy and L03 Erlang. P3, before the pack holds a seventh target. E2 `html` and E4 `plantuml`. T06 `k6`, T07 `jmeter`, T09 `typescript-playwright`. | The cheap rest: runtimes already in use, pages already built, flows already in the model. |
| 3 | L04 Crystal and L05 PowerShell. P5, then T12 to T18. P6, then E5 `asciidoc` and E6 `cwiki`. | Each needs one shared piece built once. |
| 4 | L06 Julia, L07 R, L08 Nim, L09 Objective-C. T03 `n8n`, T04 `zapier`, T08 `scala-gatling`. | Ordinary new toolchains, and the two automation platforms. |
| 5 | L10 Ada, L11 Eiffel, L12 GDScript. L13 Elm and L14 Bash, after their design notes. T02 `terraform-provider`, complete once P7 is released. | Smaller audiences, or a prerequisite outside this plan. |
| 6 | L15 Apex, L16 Xojo, L17 N4JS, each after its spike. | R4. |

A language takes all four stages in its wave (R1).

## When an item is done

**A language** is done when it is complete, the pack's manifest lists it
with its true tier, its `provides` names only what its suite exercises, its
lane in the `sdks` workflow passes under the three models and reports a
pass count, `voxgig-sdkgen package check` passes, and a second generation
changes no file.

**An infrastructure target** is done when it generates from each API
definition the pack vendors, its own tool accepts the output in the pack's
CI, and a run without that tool says that it skipped, as the `postman`
suite does.

**An edition** is done when `edition add` installs it, `doctor` reports no
drift, a second generation changes no file, a retired page is pruned, and
its text passes the check.

## Not proposed

- **The 73 server generators.** Ruled out. They implement an API, and an
  sdkgen target calls one. The two for WireMock are among them (R5).
- **A second client in a language sdkgen has.** OpenAPI Generator's 57
  such generators are choices of HTTP library or framework. sdkgen has one
  target for each language by design.
- **Reading the OpenAPI document in a target.** ADR-001.
- **Splitting the language pack.** It stays one package, as ruled. Its
  README names the cost: a fix to one language bumps the version every
  language ships under. It names the exit too: a language that grows its
  own cadence is split out.
- **PropEr generators for Erlang.** R8.
- **A served documentation application.** R6.
- **An Apache access-control file.** R9.

## What was measured

These are the commits the plan was written from. The bundled targets were
measured again on 2027-01-01, at sdkgen `5a584fb9`, version 5.14.0.

| Repository | Commit | Version |
|---|---|---|
| voxgig/sdkgen | `22d26392` | 4.74.0 |
| voxgig/sdkgen-langpack | `7b8efc2` | 0.10.2 |
| voxgig/sdkgen-infrapack | `96924fb` | 0.0.21 |
| voxgig/sdkgen-validpack | `c799ab4` | 0.0.1 |
| voxgig/docgen | `81e27fb` | 0.30.11 |
| voxgig/struct | `4569d61` | |
| voxgig/omni | `b0776be` | |
| voxgig/plugin | `2202a61` | |
| voxgig/sekreto | `00e809f` | |
| OpenAPITools/openapi-generator | `a3bd73e`, master of 2026-12-15 | 7.29.0-SNAPSHOT |

Line counts are newline counts over tracked files. OpenAPI Generator's
counts and descriptions come from its `docs/generators` pages.

**What was not checked.** No compiler or tool was run for any new target,
so every "checked by" above is a proposal, and so is every "nearest
target" and every statement about what a new language's own tools provide.
OpenAPI Generator was read and not run. The toolchain facts for Apex, Xojo
and N4JS come from the pages below and not from a build. apidef was not
read. Demand for any language or target was not measured.

- Apex tests run in an org:
  <https://developer.salesforce.com/docs/platform/sfdx-dev/guide/sfdx-dev-testing.html>
- Xojo's free Linux builds: <https://blog.xojo.com/2024/03/26/free-linux-builds/>
- Xojo builds without the IDE's window:
  <https://forum.xojo.com/t/build-server-headless-ide/55227>
- Eclipse N4JS: <https://projects.eclipse.org/projects/technology.n4js>
