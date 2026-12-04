# Handover: delivery `file-handling-0`, files in the generated SDKs

State on 4 December 2026, about 13:00 UTC, written so that a new session can
continue without the previous one's machine. Everything that existed only on
that machine is in this commit: the local commit line is on the branch, and
the unfinished work is in [`file-transfer-handover/`](file-transfer-handover/)
as patches, notes and tools.

The plan this delivers is [`file-transfer.md`](file-transfer.md) (phases,
work items, rulings, security rules). Read its sections 4 to 7 before
changing behaviour, and section 11 for the work items.

## 1. Where things stand

**Pull request [#557](https://github.com/voxgig/sdkgen/pull/557)**, branch
`claude/dreamy-maxwell-dtvsoh`, open, not merged. It carries Phases 2 and 3 of
the plan (the `binary` feature in all twenty targets, resumable downloads and
upload sessions in nineteen, hardening, documents, the consumer targets) and
its description is the long account of what is in it and how it was verified.

- Its last pushed head before this one, `254720442`, passed every check on
  1 December: the three builds (Linux, macOS, Windows), the text guard, both
  recipes jobs, the comment gate and the prose gate.
- **It now conflicts with `main`.** `main` has moved through releases 4.57.0
  to 4.60.0 (376 files changed since the merge base). Among them: every
  target's results carry the text `ts` gives, a client's options are
  validated against the spec in every target, `secrets` changes (`exchange.url`
  on another host, the refresh grant, Basic), `clean` masks a refresh token by
  key name, php writes its pruned feature map by hand, and
  `.github/workflows/publish.yml` now allows the release job 180 minutes
  (it was 90, shorter than this pull request's suite; that question is
  settled).
- `build.yml` runs on `pull_request` to `main` only, so **no check runs on
  this branch until the conflict is resolved.**
- **Not mergeable yet, besides the conflict**: the generated test suites of
  most targets fail for APIs of other shapes than the lanes' one model, and
  the `test` feature's mock answered 404 to a `create` that sends raw bytes.
  This is section 3. Merging before it is done would ship it to every SDK
  regenerated from `main`.
- Merge conditions (standing): every check green on the head; the shape
  lanes passing for every target that `SHAPE_TARGETS` lists, and that list
  covering every target but `swift`; no conflict. The repository owner gave
  permission to open and merge pull requests for this delivery. **Nothing is
  released from this work**: a release is the owner's, by workflow dispatch.

## 2. The commits on the branch after `254720442`

In order. "Verified" means built and run on the real toolchain where this was
written (Linux; every toolchain but `swift` and `scala-cli`).

| Commit (short subject) | What | Verified |
| --- | --- | --- |
| perl: an entity's files in its generated documents, and the capability canary | docs + canary | lanes |
| kotlin, elixir: ... ; kotlin, scala: a file is known on Windows by what it holds | docs; JVM Windows file identity | lanes, Windows by simulation |
| csharp: ... ; clojure: a file is known on Windows ... | docs; clojure Windows | lanes, simulation |
| rust: an entity's files ... | docs + canary | lanes |
| zig, cpp, ocaml: ... ; a download resumes by a call of its own | docs; `resumeOption.call` in `ReadmeFiles` | lanes |
| c, scala, clojure: ... | docs + canary | lanes (scala by hand) |
| py's file lanes ask for pytest alone | the py lanes run without `requests` | lanes with `requests` hidden |
| The documentation lanes compile the file examples | `files first` documentation lanes | lanes |
| lua, perl: the capability canary runs in an SDK that ships the binary feature ... | two canary defects | lanes |
| Lanes generate each target's suites from APIs of other shapes | the shape lanes (section 3.3) and two apidef fixtures | `ts` |
| The binary, codec and one clean lane hold the other shapes ... | the "mixed" model in the main lanes for `SHAPE_TARGETS` | `ts`, `js`, `go`, `py` |
| A file example can name its entity apart from its own variables | `fileExampleVarName` helper + test | unit |
| The pages say how a binary raw body that is not a slot is sent | how-to and features reference | both prose gates |
| ts, js: the generated suites and the test mock take whatever an API holds | the reference for section 3 | every shape |
| The reference's README lanes compile and run its file examples | two `typescript: the README example tests ...` rows | lanes |
| c: the trickle case's idle limit is several times its gap | fixes `c: make test passes` on macOS | reproduced with 100 ms gaps |
| ts, js: a file example names its entity apart from its own variables | `fileexample_ts/js` | README lanes |
| go, py, rb: the generated suites and the test mock take whatever an API holds | section 3 ported; go entity test build fix | every shape |
| (this commit) | `SHAPE_TARGETS` cut to the five integrated targets; this handover | build, golden, unit suite (one failure, below) |

The unit suite on this commit passes but for one test, `the scaffold pin` in
`ts/test/historicaltree.test.ts`: it builds the component trees of the latest
release from npm (4.60.0) against this checkout, and they import
`routeParams`, which `main` added after this branch left it. Merging `main`
(section 4) is what fixes it.

`SHAPE_TARGETS` (in `ts/test/generatedcompile.test.ts`, near the end) is
`['go', 'js', 'py', 'rb', 'ts']` in this commit, because the other targets'
suites are not on the branch yet and the main lanes give every listed target
the other shapes on every run. A target joins the list when its suites are
integrated and pass (section 3.4).

## 3. The open work: generated suites that pass for any API

### 3.1 The defect

A generated SDK ships its own tests: the codec suite and the clean sweep in
every SDK whose API has a body point, the binary suite where the project adds
the `binary` feature, file flows in the entity tests, README example tests.
Every lane generated them from one model. Run against other plausible APIs,
including the two models apidef builds from its own file definitions
(`ts/test/shape-file-slot.json`, `ts/test/shape-request-body.json`), most
targets failed:

- an API whose only slot is written: the binary suite (a guard demanded a
  slot to read; a case put without the fields its point's selector requires);
- upload sessions and no slot: every block's guard;
- an entity whose `create` or `update` takes raw bytes while `load` answers a
  record: the codec suite, the binary suite and the clean sweep asked for a
  handle or a slot the entity does not have;
- in test mode, the `test` feature's mock took every raw binary body for a
  write to a slot of an existing record, so a `create` that sends raw bytes
  was answered 404. **This is in the SDK, not in a test.**

Found besides, on the way: go's generated entity test declared a variable and
imported a package it did not use for a plain-body file flow (the test package
did not build for apidef's models; fixed on the branch); py's binary suite
skipped its sessions with everything else; zig's session-only SDK imported a
trimmed handle module (fixed in the zig patch, which adds
`tm/zig/utility/session.zig`); clojure's generated test required the handle
codec in an SDK with a file flow and no slot (fixed in the clojure patch).

### 3.2 The rules (the specification)

The briefs the work was done to are in
[`file-transfer-handover/notes/`](file-transfer-handover/notes/):
`brief-shapes.md` (the task), `brief-shapes-addendum-mock.md` (the mock),
`brief-shapes-wording.md` (the exact lines), `brief-file-example-names.md`.
In short:

1. **One definition of a slot, the generator's** (`entitySlots`,
   `ts/src/helpers/opShape.ts`): a read slot is a `load` point whose response
   is raw and binary, named by its `$action` or `''`; a write slot is a
   `create`, `update` or `patch` point whose body is raw and binary, named by
   its `$action`, and an unnamed one only where the entity also has an
   unnamed read. Any other raw binary write is an upload session's append or
   the operation's own body.
2. **A suite never fails for what an API lacks.** A block that needs a kind
   of thing the SDK lacks is left out and prints one line, then its counted
   line at zero, in exactly the reference's words (`brief-shapes-wording.md`).
   For the lanes' own model every counted line keeps its number.
3. **Every call gives its point what it requires**: path parameters
   (`args.params`) and the fields its selector requires (`select.exist`), from
   one helper per suite.
4. **A plain raw binary body is sent through its operation** under `$body`,
   with a bytes source; the codec suite checks what arrived and its type.
5. **The `test` feature's mock applies rule 1**: a raw binary body that is no
   slot's is answered as the operation it is (a `create` makes a record, an
   `update` changes one), and the bytes are not kept. The codec suite's store
   cases hold that offline (`<e>.<op>: a plain raw binary body answers a
   record offline`).
6. **A file example names its entity apart from its own variables**: one
   `LOCALS` list per `fileexample_<t>.ts` and `fileExampleVarName`.

The reference is `ts` and `js` on the branch; read their diff in commit
"ts, js: the generated suites and the test mock take whatever an API holds".

### 3.3 The lanes that hold it

At the end of `ts/test/generatedcompile.test.ts`:

- `<t>: the binary suite | the codec suite | the clean sweep passes for an API
  with <shape>`, and `<t>: the file flows pass for an API with ...`, for every
  target in `SHAPE_TARGETS`. Shapes: a slot only written, a slot only read,
  plain raw bodies and no slot, upload sessions and no slot, and apidef's two
  models; the file-flow shapes give apidef's plain-body entities the names
  `artwork` and `episode`, which every target's file-flow lane runs by name.
  They run with `SDKGEN_SHAPES=1`; `SDKGEN_WHOLE_SUITES=1` (the nightly) runs
  the subset each shape's `nightly` field names.
- The main binary lane, codec lane and one clean lane (Basic auth) add the
  other shapes' entities to their own model for `SHAPE_TARGETS`, so every push
  runs them (`MIXED`, `CLEAN_MIXED`).
- For the codec suite, `shape.codec` says whether the generator emits it: an
  API whose only raw points are request bodies gets no codec suite, because
  `modelCodecs` counts `raw` only for responses. That is an open question
  (section 6), not a defect of a target.

Run one target's shape lanes and its main lanes:

```
cd ts && PATH=/opt/node24/bin:$PATH npm run build
SDKGEN_SHAPES=1 node --enable-source-maps --test \
  --test-name-pattern="^<t>: (the (binary suite|codec suite|clean sweep|file flows) pass|binary lane|codec lane: every|file flow lane|no credential leaves the SDK|the binary corpus)" \
  dist-test/generatedcompile.test.js
```

About 25 to 28 tests per target, 5 to 20 minutes depending on the toolchain.

### 3.4 Status per target

| Target | State | Where its work is |
| --- | --- | --- |
| `ts`, `js` | done, on the branch, file-example names too | branch |
| `go`, `py`, `rb` | done, on the branch | branch |
| `go`, `py`, `rb` follow-up | the exact wording and the file-example names: written, partly verified; a py codec cell (shape "read only") failed in the last run, not diagnosed | `patches/current/go-py-rb-followup.patch` (against the branch) |
| `php` | **verified** version passed every lane; the later version with the wording breaks its codec suite (`CodecTest::params()` given `null`, `CodecTest.php` line 459) | `patches/verified/php.patch`; `current/php-perl-lua.patch` |
| `perl` | verified version passed every lane; the later version with the wording passed its final run | `verified/perl.patch`; `current/php-perl-lua.patch` |
| `lua` | done in the worker's final run (no failing cell), wording included | `current/php-perl-lua.patch` |
| `java` | verified version passed every lane; the wording is applied in the later version and not re-run | `verified/java.patch`; `current/java.patch` |
| `kotlin` | drafted, never compiled; its before-measurements exist in the notes | `drafts/kotlin.patch` |
| `scala` | drafted, never compiled (no `scala-cli` here; see `notes/scala-handoff.md` for running it on the compiler jars) | `drafts/scala.patch` |
| `csharp` | verified version passed every lane; the later version with the wording passed its final run | `verified/csharp.patch`; `current/csharp-rust.patch` |
| `rust` | done per cell; its final run failed `binary_limits_at_the_transport` in `tests/codec_test.rs` line 1189 on the lanes' own model, probably the timing of the L7 case under load: check | `current/csharp-rust.patch` |
| `cpp`, `c` | verified versions passed every lane; the later versions with the wording passed their final runs | `verified/cpp.patch`, `verified/c.patch`; `current/cpp-c-zig.patch` |
| `zig` | done in its final run, with the session-only fix | `current/cpp-c-zig.patch` (adds `tm/zig/utility/session.zig`) |
| `elixir` | verified version passed every lane; the later version with the wording passed its re-run | `verified/elixir.patch`; `current/elixir-clojure.patch` |
| `clojure` | its last run (complete, after the wording) had no failing cell | `current/elixir-clojure.patch` |
| `ocaml` | drafted, never compiled, no before-measurements | `drafts/ocaml.patch` |
| `swift` | written without a compiler, on a series of its own (section 5) | `patches/swift.mbox` |

`verified/*.patch` are the states that passed every lane in an independent
run (the main lanes with the mixed model, every shape lane, the corpus and
the file flows), before the wording was aligned, so their skip lines use the
worker's own words. `current/*.patch` are the last states, with the wording.
All patches touch only `ts/project/.sdk/` and apply to this commit
(`git apply --3way`); `go-py-rb-followup.patch` was taken against the commit
that integrated go, py and rb, and applies here too. The per-worker notes
(`notes/shapes-*.md`) hold the before and after tables, the counted lines of
the lanes' model per target, and the decisions.

**Integrating a target**: apply its `current` patch (or the `verified` one
where the current one fails), `npm run build`, regenerate the golden
(`SDKGEN_GOLDEN_UPDATE=1 node --test dist-test/characterize.test.js`), add the
target to `SHAPE_TARGETS`, run its lanes (section 3.3) and its trim lane
(`^<t>: binary trim`), check its counted lines on the lanes' model are the
numbers in its notes, `make comments`, commit per target. Then do rule 6 for
it (`brief-file-example-names.md`).

## 4. Order of work for the next session

1. **Merge `main` into the branch** (it conflicts; a merge, not a rebase, as
   the branch is published). Expect conflicts in
   `ts/test/generatedcompile.test.ts`, the golden files under
   `ts/test/golden/`, templates `main` changed in every target (result text,
   option validation, secrets, clean), `ts/dist/`, and the docs. After it:
   build, regenerate the golden, run the unit suite and the full text guard
   (`SDKGEN_TEXTGUARD_FULL=1 node --test dist-test/textguard.test.js`), then
   push: the pull request's checks start again (about two to two and a half
   hours for the builds).
2. **Integrate the remaining targets** (section 3.4), one commit per target,
   each verified on its lanes, extending `SHAPE_TARGETS`. php: take
   `verified/php.patch` or fix the `params(null)` call in the current one.
   kotlin, scala, ocaml start from drafts that were never compiled.
3. **The wording and file-example names** for every target (rules 2 and 6).
4. **Push, watch the checks, dispatch the full-toolchain job**
   (`gh api -X POST repos/voxgig/sdkgen/actions/workflows/nightly.yml/dispatches -f ref=claude/dreamy-maxwell-dtvsoh`),
   update the description (it predates this handover: say what changed).
5. **Merge #557** when section 1's conditions hold.
6. **Swift** as its own pull request (section 5).
7. The plan's remaining items: `p1-demo-sdk` (a reference SDK repository),
   `p2-rust-bytes` (the struct library), `p4-indirect`, `p4-parts`,
   `p4-packs`, `p0-ci-coverage`, and what section 6 lists.

## 5. Swift

`swift` has no compiler where this work was done, so its share past the
streamed tier was written by reading, reviewed by seven separate readers
(no definite compile error found), and kept off #557 so that #557's checks
compile only what was built. `patches/swift.mbox` is the series (9 commits:
hardening, resumable download, upload sessions, the lists and tier, the model
reference, the readers' fixes, documents and canary, the canary slot rule, the
shape rules), made with `git format-patch` against "The documentation lanes
compile the file examples". Apply with `git am -3` on a new branch from the
merged line, then compile on CI (the push runners build swift on Linux and
macOS); expect a few rounds. The readers' compile risks and run risks with
their fallbacks are in `notes/shapes-swift.md` and the commit messages.
`SHAPE_TARGETS` gets `swift` only once its suites run.

## 6. Open questions and known observations

Questions for the repository owner, open at handover:

- An API whose only raw points are request bodies gets no codec suite
  (`modelCodecs` counts `raw` for responses only). Generating it wherever a raw
  body exists would run the plain-body cases there; for `ts` and `js` nothing
  would break (the suite imports no codec source). Change the generator, or
  keep the rule.
- `py-data`'s lanes need pandas in `.github/py-requirements.txt` to run in the
  full-toolchain job.
- Four review threads on #557 (in `ResumePlugin.ts`, `BinarySession.ts`,
  `StreamPlugin.ts`) are security findings fixed in code and left open for the
  owner to decide on.
- Redaction does not see a secret written JSON-escaped (all targets): an
  escape-tolerant matcher would be an item of its own.
- `swift` on Linux cannot hold a download back (corelibs): state it as a
  platform limit, or write a transport.
- Shortening `swift`'s compile rounds by narrowing `npm test` on its branch
  while it is being fixed.

Observations, not changed:

- The macOS full-toolchain job on `fd2f7ed17` failed in `elixir: make test
  passes`: two ExUnit tests timed out after 60 s on that runner (`secrets
  active: a dead provider cell is rebuilt`, `make_point: an allow list entry
  may name an action`). `main` has since made the elixir secrets suite hold
  on a slow runner; check after the merge.
- The H30 case (an idle limit of 200 ms against a reader that sleeps 300 ms)
  failed twice in `py` on a loaded machine; every target uses the same values.
- `boundedText` loops on a body that yields empty chunks for ever (every
  target, the reference included).
- `scala` has no entity-driven origins case; a mutant of `unchanged` survives
  in `kotlin` and `scala`; csharp's canary swaps a private handler by
  reflection; elixir warns in an SDK with no slot (`Demo.BinaryHandle`).
- The corpus runner's `slotFor` builds parameters from `point.parts` only.

## 7. What each check job can run

- Push builds (`build.yml`, Linux, macOS, Windows): about 2 to 2.5 hours each
  with this work (`main` alone about 1 to 1.5). The binary trim lanes are the
  largest share (about 33 minutes of test time on Linux).
- The full-toolchain job (`nightly.yml`, Linux and macOS, every toolchain,
  `SDKGEN_WHOLE_SUITES=1`): `scala`, `clojure`, `ocaml`, `zig`, `elixir` run
  their lanes only here; about 3 to 5 hours.
- Skipped everywhere: `lua`'s lanes that need LuaSocket and LuaSec, `py-data`'s
  (pandas), the two example-app lanes (their dependencies are not installed).
  On macOS `go`'s and `php`'s binary lanes skip; on Windows `c`, `kotlin`,
  `swift`, `perl` and `php`'s do.
- A lane whose toolchain is missing skips by name and never passes silently.

## 8. Working here

- Read `AGENTS.md` first. The rules most often met in this work: parity across
  all targets; templates against components; never edit generated output;
  `ts/dist/` is committed with `ts/src/`; `make comments` (no counts in
  comments), `make deps`, `make scan-prose`; nothing is published from a
  workstation.
- Node 24 for the build (`/opt/node24/bin` where this was done; check
  `node --version`). Build the whole thing with `npm run build` in `ts/`.
- Never rebuild a checkout while lanes run in it: the lanes read the staged
  scaffold. Templates are read live; components need a build.
- One heavy compile at a time on a small machine; a whole
  `generatedcompile.test.js` run takes hours, so run targets by name pattern.
- Toolchains differ per machine: check with `command -v`. `tools/` here has a
  stand-in for the Clojure CLI over the system's Clojure jars
  (`clojure-standin.py`, put on `PATH` as `clojure`), helpers that generate
  one target's SDK from any model fragment (`gen-model-sdk.js`,
  `gen-binary-sdk.js`, `gen-model-proj.js`; read their headers), and the
  script that builds the apidef fixtures from apidef's own definitions
  (`apidef-shape-fixture.js`).
- Remove `docs/design/file-transfer-handover/` and this file before the
  pull request merges, once their contents are on the branch or no longer
  needed.
