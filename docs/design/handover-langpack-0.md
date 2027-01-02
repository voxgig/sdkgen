# Handover: delivery langpack-0, OpenAPI Generator's targets and each target's language

Written on 2026-12-16 at about 14:00 UTC, so that a new session can continue
this delivery. Every state below is a fact about that moment: check each
against GitHub before acting on it. The companion file
`handover-langpack-0-appendix.md` holds the scripts that compared generated
output, branch against main.

Updated on the same day at about 15:47 UTC, once next step 1 was built.
The rows and the step that changed say so.

Updated again at about 17:25 UTC: 4.76.0 shipped without next step 1, so
its branch took main and moved to 4.77.0. The rows and steps that changed
say so.

Updated again at about 19:00 UTC: the pull requests of next steps 1 and 3
are open, on the maintainer's word for both chains, and a CodeQL alert on
the first waits on the maintainer's ruling. The rows and steps that changed
say so.

Updated again at about 19:40 UTC: 4.77.0 shipped at 19:30 UTC without next
step 1, so it moved to 4.78.0, and next step 3's pull request merged. The
rows and steps that changed say so.

Updated again at about 20:25 UTC: main at `efb0e398` merged in as
`8f44f1d5`, with fixes to moved feature options and to the c timeout race
that one of next step 1's lanes met. Every lane runs again. The rows and
steps that changed say so.

Updated again at about 21:00 UTC: main at `239a5892` merged in as
`5543c410`. It vendors a new checkpoint, so the generator's struct copy
moves to it too, and struct 0.5.3 still holds the expression CodeQL flags.
Every lane runs again. The rows and steps that changed say so.

Updated again at about 23:10 UTC: every lane passed on `cd2728e1`, but
4.78.0 shipped at 22:03 UTC without next step 1, so it moves to 4.79.0,
and main at `e1470828` merged in as `8c0921ac`. Every lane runs again.
The rows and steps that changed say so.

Updated again at about 23:30 UTC: main at `a9bc8287`, with
voxgig/sdkgen#858 and an "Upgrade to 4.78.1", merged in as `f145baac`,
so every lane runs again on the head that follows. The rows and steps
that changed say so.

Updated again at about 00:40 UTC on 2026-12-17: main at `9cc3d8c2`, with
voxgig/sdkgen#860 and an "Upgrade to 4.79.0" of its own, merged in as
`f7414f35`. The lanes wait for a fix to main's own `lua` lane and for
main's 4.79.0 version bump, voxgig/sdkgen#864. The rows and steps that
changed say so.

Updated again at about 01:50 UTC: 4.79.0 shipped at 01:21 UTC from main
at `29258ff0` without next step 1, which moves to 4.80.0, and main
merged in as `d302711c`, with the fix to its own `lua` lane. Every lane
runs again on the head that follows. The rows and steps that changed say
so.

Updated again at about 03:51 UTC: every lane passed on `e6eba978`, and
main at `86320d00`, with voxgig/sdkgen#866 and an "Upgrade to 4.79.1",
merged in as `278e0fb2`, so every lane runs again on the head that
follows. Main at `412e3643`, with voxgig/sdkgen#867, merges cleanly and
changes none of this branch's files, so it stays out. The rows and steps
that changed say so.

Updated again at about 20:55 UTC: voxgig/sdkgen#851 merged at 17:52 UTC on
the maintainer's ruling, with CodeQL's alert left open and
voxgig/struct#227 filed for the fix, and 4.80.0 shipped at 20:19 UTC with
it. Next steps 1 and 2 are done, and the language pack's 0.12.0 carries
next step 3. The rows and steps that changed say so.

Updated again at about 13:50 UTC on 2026-12-22: this handover's last
update, voxgig/sdkgen#873, merged at 12:40 UTC. Next step 4 is built on
three branches, each waiting on the maintainer's word for its pull
request: the infrastructure pack's; sdkgen's `example.bind`, for 4.81.0,
which the branch that carries this update adds; and docgen's, which can
follow only once 4.81.0 is published. Next step 5's questions are put to
the maintainer. The rows and steps that changed say so.

Updated again at about 17:50 UTC on 2026-12-22: at the maintainer's word
for next step 4's chain, the infrastructure pack's pull request merged at
15:54 UTC and sdkgen's at 17:37 UTC, once every lane had passed, two of
them on a rerun after Maven Central's rate limit. docgen's waits for
4.81.0, which is the maintainer's to release. P2, the first half of next
step 6, is built on the branch that carries this update. The rows and
steps that changed say so.

Updated again at about 14:00 UTC on 2027-01-01: P2 merged and shipped in
4.81.0, docgen's part merged and shipped in docgen 0.32.0, and the
maintainer ruled on the plan's ten questions and on the frozen tables.
Next steps 4 and 5 are done, and next step 6 goes on to F#, whose library
ports are started. The rows and steps that changed say so.

Updated again at about 19:35 UTC the same day: F#'s ports of omni, struct,
plugin and sekreto are written, each on a branch without a pull request.
Main at `7a8b321e` is merged in, which moves the `csharp` target that F# is
ported from: voxgig/sdkgen#1099 changed its streams, its retries and its
secrets feature. Next step 6 says what each port waits for.

Updated again on 2027-01-02: the four ports are level with that day's main
branches, and the `fsharp` target is written in the language pack, stages A
to D. Nothing has a pull request yet. Main at `f7d1ee78` is merged in. Next
step 6 says what is left.

## Read first

- `sketch/OPENAPI-GENERATOR-COVERAGE-PLAN.0.md` (on main): what is assigned
  where, the four stages a new language passes through, prerequisites P1 to
  P8, the suggested waves, and the maintainer's ten rulings, R1 to R10.
- ADR-008 in `ADR.md`: a target's language is known only to that target.
  `AGENTS.md`, "The generator names no target", is the working summary.
- `docs/how-to/upgrade-the-generator.md`, "Upgrade to 4.76.0", the parts from
  "Let the upgrade add each target's language module" to "Read placeholders
  from the target in a package's suite": what that change asks of a project,
  a package and a component. "Upgrade to 4.80.0", "Word a surface of the
  target's own with `term`", is next step 1's.
- ADR-007: the ts target is the archetype of every target's structure. The
  plan ports each new language from a nearest target, which follows ts.

## The delivery and its rulings

Delivery `langpack-0` covers what OpenAPI Generator generates and sdkgen
does not. The maintainer has ruled:

| Subject | Ruling |
| --- | --- |
| Languages | The language pack, `@voxgig/sdkgen-langpack`, takes each client language OpenAPI Generator has and sdkgen lacks. |
| Other targets | The infrastructure pack, `@voxgig/sdkgen-infrapack`, takes OpenAPI Generator's other targets, documentation excepted. |
| Documentation | docgen takes the documentation outputs, since it renders editions from templates as sdkgen renders targets. |
| Servers | OpenAPI Generator's server generators are left out. The first ruling excepted its two WireMock generators; R5 took them out again, since the packs generate code of their own and the validation pack's `ts-mock` is their mock server. |
| F# | F# joins the language pack as a target, although OpenAPI Generator has F# only as servers. |
| The plan | An implementation plan goes in sdkgen's `sketch` folder. Merged as voxgig/sdkgen#796. It assigns 17 languages to the language pack, 16 targets to the infrastructure pack, and 9 outputs, as 6 editions, to docgen. |
| The plan's ten questions | Ruled by 2027-01-01, in the plan's "Rulings". The two that differ from its recommendations: a language is listed in the pack only when complete (R1), and Elm and Bash get no exception from the entity contract (R3). |
| The frozen tables | `ts/src/legacy/` goes at sdkgen 6.0.0, with an upgrade note. |
| A target's language | What a target's language is belongs only to that target's templates and builders, and this was to be fixed in general before anything else proceeds. sdkgen's per-language tables, with a column of Dart type names in sdkgen although the dart target lives in the pack, were ruled a fundamental design flaw. Done in sdkgen as ADR-008, merged as voxgig/sdkgen#834. |

## Standing instructions from the maintainer

- Releases go through the publish workflow's dispatch only, as `AGENTS.md`
  "Releasing" describes, and only when the maintainer asks for one.
- Every merge into a main branch in this delivery has been on the
  maintainer's word for that pull request. They have given it for a whole
  chain at once: open the pull request, run every target's lanes, answer the
  automated review, merge once all of it passes, then record it. Ask for the
  chain in one question that names each merge, rather than stopping at each
  step.
- A pull request for this work opens with "Delivery `langpack-0`, task
  `<task>`.": task `language` for next steps 1 to 4 below, and task
  `rulings` for step 5.
- The session's own instructions also say where progress is recorded and
  which branches may be pushed. Follow them.

## Where everything is

| Work | Where | State |
| --- | --- | --- |
| The plan | `sketch/OPENAPI-GENERATOR-COVERAGE-PLAN.0.md`, voxgig/sdkgen#796 | Merged. R1 to R10 are ruled, and the branch that carries this update writes them in. |
| Each target's language, in sdkgen | voxgig/sdkgen#834, merge commit `d3ab055b` | Merged at 13:32 UTC. Released in 4.76.0. |
| Two places in sdkgen that named a target | `ts/src/helpers/option.ts`, `ts/src/helpers/surface.ts` | Fixed on branch `claude/pensive-ride-09ve7m`, commit `8ef19bda`. Main merged in at `2adb29ac`, after 4.76.0, and moved to 4.77.0 by `bf8e83a0`; main merged in again at `418c0f28` (`119d7724`), `9c8ce459` (`6912c232`), `012f930d` (`707e36b8`) and `8cfa981f` (`7924d146`), and moved to 4.78.0 by `42899dfc`, once 4.77.0 shipped without it; main at `c708a097` merged in after that as `33ba25f3`, main at `efb0e398` as `8f44f1d5`, and main at `239a5892`, with the 2026-12-16 checkpoint, as `5543c410`. 4.78.0 shipped from `239a5892` without it; main at `e1470828` merged in as `8c0921ac`, `e331096b` moves it to 4.79.0, main at `a9bc8287` merged in as `f145baac`, and main at `9cc3d8c2` as `f7414f35`. 4.79.0 shipped from `29258ff0` without it; main at `29258ff0` merged in as `d302711c`, and `1a1ebd20` moves it to 4.80.0; main at `86320d00` merged in as `278e0fb2`. Pull request voxgig/sdkgen#851, opened at 18:27 UTC, merged at 17:52 UTC on 2026-12-17 as `e7fd0158`, from `fa29d903`, with CodeQL's one alert left open on the maintainer's ruling; voxgig/struct#227 asks for the fix in struct. Released in 4.80.0. No `pending:` pin remains. See next step 1. |
| The release that carries #834 | 4.76.0, tag `v4.76.0` at `ead640bc` | Published to npm at 16:44 UTC, without next step 1. |
| The release after it | 4.77.0, tag `v4.77.0` at `8cfa981f` | Published to npm at 19:30 UTC, without next step 1. |
| The release after that | 4.78.0, tag `v4.78.0` at `239a5892` | Published to npm at 22:03 UTC, without next step 1. |
| The release after 4.78.0 | 4.79.0, tag `v4.79.0` at `29258ff0` | Published to npm at 01:21 UTC on 2026-12-17, without next step 1, which now goes in 4.80.0. |
| The release after 4.79.0 | 4.80.0, tag `v4.80.0` at `41af4064` | Published to npm at 20:19 UTC on 2026-12-17, with next step 1. voxgig/sdkgen#872, which carried the version bump, folded the notes written for 4.79.1 into "Upgrade to 4.80.0". See next step 2. |
| The language pack's targets: `dart`, `haskell`, `lean` | voxgig/sdkgen-langpack#118, merge commit `93a8e00` | Merged at 19:29 UTC, after the pack's main at `4dfb9f0` and then at `45c3045`, which carries 0.11.0, merged in without conflicts. Its floor, 4.76.0, is published. Released in 0.12.0, tag `v0.12.0` at `916abb0`, published at 01:59 UTC on 2026-12-17. See next step 3. |
| How a statement keeps an example call's result | sdkgen, `Language.example.bind`, voxgig/sdkgen#878, merge commit `23a9184d` | Merged at 17:37 UTC on 2026-12-22, once every target's lanes passed; `ts`, `js`, `py`, `rb`, `php`, `lua` and `go` answer it as docgen's table did. Released in 4.81.0. See next step 4. |
| docgen's example table | voxgig/docgen#46, merge commit `3121ba7` | Merged at 18:24 UTC on 2026-12-23, on sdkgen 4.81.0: the table is gone, and docgen reads `example.bind` from the target's module. Released in docgen 0.32.0 on 2026-12-26. See next step 4. |
| The infrastructure pack's calls by name | voxgig/sdkgen-infrapack#41, merge commit `4bda41a` | Merged at 15:54 UTC on 2026-12-22: `postman` and `seneca-provider` each carry their language in a module of their own. Ships in the pack's next release. See next step 4. |
| A target names the features it carries (P2) | sdkgen, `feature.carries`, voxgig/sdkgen#879, merge commit `ad6a4f3c` | Merged at 12:33 UTC on 2026-12-23, once every lane passed. Released in 4.81.0, published at 17:48 UTC that day. See next step 6. |
| F#'s ports of the four libraries | voxgig/omni, voxgig/struct, voxgig/plugin and voxgig/sekreto, each `fsharp/`, on branch `claude/pensive-ride-09ve7m` | Written on 2027-01-01 and level with each main since 2027-01-02, with no pull request yet. See next step 6. |
| The `fsharp` target | voxgig/sdkgen-langpack, `.sdk/tm/fsharp` and `.sdk/src/cmp/fsharp`, on branch `claude/pensive-ride-09ve7m` | Written by 2027-01-02, stages A to D, with no pull request yet. See next step 6. |
| The frozen tables | sdkgen, `ts/src/legacy/` | Kept for a target that supplies no module and a caller that passes a name, until 6.0.0, when they go. |
| A question to the maintainer | the session that built next step 1 | Its chain was approved, with next step 3's: open each pull request, run every target's lanes, answer the automated review, and merge once all of it passes. Asked since, and answered on 2026-12-17: merge voxgig/sdkgen#851 with its CodeQL alert open, and file an issue on struct for the expression, which is voxgig/struct#227. Both are done. Asked on 2026-12-22: the chain for next step 4's three pull requests, approved the same day, and next step 5's ten rulings, answered by 2027-01-01. |

## Next steps, in order

1. **The second sdkgen pull request**, so that a release carries the whole
   rule. 4.76.0, 4.77.0, 4.78.0 and 4.79.0 shipped without it, so it
   targets 4.80.0. Built, and its pull request is open: see the bullets on
   its lanes below. Each pin named what was left:
   - `option.ts`, `structValidate`, loads the struct port vendored into the
     js templates (`tm/js/src/utility/StructUtility.js`) to validate an
     option's default, because the published struct package gives other
     verdicts. The pin asks for a copy of the generator's own.
   - `surface.ts` holds a closed vocabulary of surfaces, `sdk`, `cli`, `mcp`,
     `data` and `seneca-provider`, with a version, word and noun for each.
     The last is a packaged target's. The pin asks that a target supply the
     word and noun of a surface the generator does not branch on.

   Fix each, delete its pin (a pin that matches nothing fails), and verify
   as #834 was verified (below).

   **Built** on branch `claude/pensive-ride-09ve7m`, not yet a pull request:
   - `option.ts` validates with struct's TypeScript port at the targets'
     tag. The vendor tool writes that file for the generator itself, by a
     route whose `root` is `generator` (`ts/src/vendor/StructUtility.ts`),
     and the build compiles it into the committed `ts/dist/vendor/`. Over
     the bundled option records, the ts and js ports give the same verdict
     and error text for all 3,013 (default, type) pairs; the installed
     struct package differs on 50, and `test/option.test.ts` pins two.
   - The surface words are the `term` fact. The generator words `sdk`,
     `cli` and `mcp`; a target words any other with `term: { word, noun }`
     in its model, as `py-data` now does. An older copy of the bundled
     `py-data` keeps its words through `ts/src/legacy/consumer.ts`.
     `package check` gained `target-term-since` and `target-term-ignored`.
     The infrastructure pack's `seneca-provider` declares no surface, so
     nothing changes for it.
   - Verified: the baseline matches main byte for byte (89 variants,
     178,336 files), and so does the out-of-tree run (23 variants, 66,562
     files) once the checkout's path is normalised. The pull-request suite
     ran 4,832 tests in 27 minutes: none failed, 5 skipped (no `erl`,
     `elixir` or `dotnet`) and 1 to do, as on #834. The comment, prose,
     dependency and vendor gates are clean. The lanes wait on the pull
     request's chain.
   - After 4.76.0 shipped, main at `2adb29ac` merged in with no conflicts
     (`8d725e8b`), and `bf8e83a0` moves the first release that reads `term`
     (`TERM_SINCE`), `package check`'s note and the upgrade part to 4.77.0.
     Verified again on `bf8e83a0`: the baseline matches main at
     `2adb29ac` byte for byte (89 variants, 178,502 files), with no lookup
     in the frozen tables on either side, and so does the out-of-tree run
     (23 variants, 66,622 files) once the checkout's path is normalised.
     The pull-request suite ran 4,838 tests in 28 minutes: none failed, 5
     skipped (no `erl`, `elixir` or `dotnet`) and 1 to do. The comment,
     prose, dependency, vendor and model gates are clean.
   - Main at `418c0f28` merged in after that as `119d7724`. Its go stream
     part and this branch's `term` part both went into "Upgrade to 4.77.0";
     both are kept, the go part first. The build, the affected suites and
     the gates pass there; the full suite and the comparisons ran on
     `bf8e83a0`.
   - Main at `9c8ce459` merged in as `6912c232`, and main at `012f930d`,
     with the options table for `rust`, `c` and `cpp`, as `707e36b8`. Each
     added 4.77.0 material where `term`'s went, and each merge keeps both,
     main's first. Neither brought a change under `ts/src`, `ts/dist`,
     `ts/bin` or `ts/model`. On each, the build leaves `ts/dist` unchanged,
     and the affected suites and the gates pass.
   - **The pull request**, voxgig/sdkgen#851, opened at 18:27 UTC on
     `6912c232`, and every target's lanes run on each head it has. Codex's
     review found nothing. On `6912c232`, Maven Central answered `429 Too
     Many Requests` to two kotlin shards and one java shard before they
     compiled anything.
   - **CodeQL** fails it with one high alert, a polynomial regular expression
     used on uncontrolled data, at line 542 of `ts/src/vendor/StructUtility.ts`.
     There, struct's `R_INJECTION_FULL`, `` /^`(\$[A-Z]+|[^`]*)[0-9]*`$/ ``,
     takes quadratic time on a backtick followed by many digits and no closing
     backtick: 342 ms at 32,000 characters. Main's `structValidate` runs the
     same `validate` on the js templates' copy, through a computed `require`
     path CodeQL does not follow, so the exposure is not new. The expression
     is in 18 of the bundled struct ports, so the fix belongs upstream, and
     the vendoring rules forbid editing the file here. The maintainer rules:
     merge with the alert open, a declared backport in `ts/vendor/routes.json`
     that names an upstream struct issue, or a new struct tag. The session's
     token cannot dismiss an alert. The 2026-12-16 checkpoint,
     `sdk-20261216-1154-0`, is such a tag, but its struct 0.5.3 keeps the
     expression, so the alert stands on the head that merges it.
   - **4.77.0 shipped** at 19:30 UTC from main at `8cfa981f`, the version
     bump that merged in as `7924d146`, without this change. `42899dfc`
     moves `TERM_SINCE`, `package check`'s note and the CLI
     reference to 4.78.0, and the `term` part out of "Upgrade to 4.77.0",
     which is main's again, into a new "Upgrade to 4.78.0". Main at
     `c708a097`, with the go feature records, merged in after that as
     `33ba25f3`; its go part went into "Upgrade to 4.78.0" too, and the
     merge keeps both, main's first. Every lane runs again on the head that
     follows; the run on `7924d146` was stopped part-way.
   - **The lanes on `c783e36a`**, run 49887572981, failed two jobs for
     reasons outside this change, and a comment on the pull request
     explains each. `c 3/5` met a timing race in the c `timeout` feature:
     the transport ended the feature's 50 ms deadline by its own clock and
     reported its own error. Main fixed that in `ada41d55`, with
     voxgig/sdkgen#855. `kotlin 5/5` stopped when the Gradle plugin portal
     failed to serve the Kotlin plugin's BOM, which Maven Central serves.
     Main at `efb0e398` merged in as `8f44f1d5`; its `option.ts` change
     applies unchanged beside this one, and "Upgrade to 4.78.0" keeps
     main's parts first. Every lane runs again on the head that follows.
   - **The lanes on `21adf8db`**, run 49896791516: `java 2/4` failed on
     Maven Central's `429 Too Many Requests` before anything compiled, as
     `java 1/4` had in the first run. Main at `239a5892` then merged in as
     `5543c410`, with voxgig/sdkgen#810, which vendors the 2026-12-16
     checkpoint, and voxgig/sdkgen#850. The generator's struct route
     follows the typescript port to 0.5.3, and `make vendor` rewrites
     `ts/src/vendor/StructUtility.ts` and its manifest entry at the new tag;
     the copy matches the scaffold's ts copy below its header, and
     `option.test.ts`'s two pinned verdicts hold. "Upgrade to 4.78.0"
     takes main's text, with the `term` paragraph after main's two and the
     `term` part before the list of changed files. Every lane runs again on
     the head that follows.
   - **The lanes on `cd2728e1`**, run 49902692866, passed all 88 jobs, and
     every other check passed but CodeQL's alert. Main at `142d5e33`, with
     voxgig/sdkgen#847, stayed out then: it touched this branch only in the
     add-output golden, on other lines. **4.78.0 then shipped** at 22:03
     UTC from main at `239a5892`, the commit `5543c410` merged, without this
     change. Main at `e1470828`, with voxgig/sdkgen#847 and
     voxgig/sdkgen#859, merged in cleanly as `8c0921ac`, and `e331096b`
     moves `TERM_SINCE`, `package check`'s note, the CLI reference and the
     `term` part to 4.79.0: "Upgrade to 4.78.0" is main's again, and the
     part has a new "Upgrade to 4.79.0" of its own. The build changes
     nothing in `ts/dist` but the floor's copy, the five gates are clean,
     and 29 suites pass, 1,336 tests, among them every one that reads the
     floor or the generator's version. The lanes on `a3c20217` were
     stopped as they started, when main at `a9bc8287` gained
     voxgig/sdkgen#858, which puts the `secrets` feature's credential where
     the scheme carries it in every target and adds "Upgrade to 4.78.1"
     where "Upgrade to 4.79.0" went. It merged in as `f145baac`, with
     main's part first. This branch touches no template, and the
     add-output golden takes both sides' lines. The build leaves `ts/dist`
     unchanged, the five gates are clean, and the 11 suites the merges
     touch pass, 815 tests. Every lane runs again on the head that follows.
   - **The lanes on `dd4f9f61`**, run 49931615273, passed 87 of 88 jobs.
     `kotlin 2/5` failed before it compiled anything: Maven Central
     answered 429 Too Many Requests for the BOM of the Kotlin Gradle
     plugin. Main at `9cc3d8c2` then gained voxgig/sdkgen#860, which reads
     the options of the nine remaining SDK targets through the generated
     table and opens main's own "Upgrade to 4.79.0", so the job was not
     re-run. It merged in as `f7414f35`: the `term` paragraph joins that
     section's introduction, and the `term` part sits before its list of
     changed files. The model reference, the add-output golden and the
     option tests merged cleanly, and main changed nothing under `ts/src`,
     `ts/model` or `ts/bin`. The build leaves `ts/dist` unchanged, the five
     gates are clean, and 19 suites pass, 1,163 tests, among them every
     suite main changed outside the lanes' file. Main's own lanes on
     `9cc3d8c2` fail `lua 1/2`: "a required option given false is set",
     which voxgig/sdkgen#860 added, builds a client without its credential,
     and a project that requires one refuses it with `auth_required`. The
     lanes here would fail the same way until main fixes it, and main's
     4.79.0 version bump, voxgig/sdkgen#864, is open, so the lanes on the
     head that follows wait for that fix and for 4.79.0 to ship or stay
     open, rather than run twice.
   - **4.79.0 then shipped** at 01:21 UTC, from main at `29258ff0`, which
     merged voxgig/sdkgen#864: the version bump, the notes written for
     4.78.1 moved into "Upgrade to 4.79.0", and `096ee51c`, which builds
     the lua construction test's client with auth off, so main's lanes on
     `29258ff0` passed. Main merged in as `d302711c`, with the `term` part
     in main's section, and `1a1ebd20` moves `TERM_SINCE`, `package
     check`'s note, the CLI reference, the test pins and the `term` part to
     4.80.0: "Upgrade to 4.79.0" is main's again, and the part has an
     "Upgrade to 4.80.0" of its own. The build changes nothing in `ts/dist`
     but the floor's copy, the five gates are clean, and 34 suites pass,
     1,592 tests, among them every one that reads the floor or the
     generator's version. Every lane runs again on the head that follows.
   - **The lanes on `e6eba978`**, run 49954043090, passed all 88 jobs, and
     every other check passed but CodeQL's alert. Main at `86320d00` then
     gained voxgig/sdkgen#866, which fixes seven smaller findings and adds
     "Upgrade to 4.79.1" where "Upgrade to 4.80.0" went. It merged in as
     `278e0fb2`, with main's part first, and the add-output golden takes
     both sides' lines. The build leaves `ts/dist` unchanged, the five
     gates are clean, and 19 suites pass, 1,039 tests, among them every
     suite main changed but `generatedcompile.test.ts`, which the lanes
     run. Main at `412e3643` then gained voxgig/sdkgen#867, which merges
     cleanly and changes none of this branch's files, so it stays out; this
     pull request's own build runs on the merge with main. Every lane runs
     again on the head that follows.
   - **The lanes on `fa29d903`**, run 49970962507, passed all 88 jobs, and
     every other check passed but CodeQL's alert.

   **Merged** as voxgig/sdkgen#851 at 17:52 UTC on 2026-12-17, merge commit
   `e7fd0158`, from `fa29d903`, on the maintainer's ruling to merge with
   CodeQL's alert open. voxgig/struct#227 asks struct for the fix, which
   reaches the generator's copy with the first vendor checkpoint whose
   struct carries it. Main's checks on `e7fd0158` passed but one lane job:
   `java 4/4`, in run 50119142860, failed when Maven Central answered `429
   Too Many Requests`. Main's next lanes run, 50125937036 on `87135bc4`,
   passed every job, the four java jobs included. 4.80.0 carries it: see
   next step 2.
2. **The release.** 4.76.0 shipped at 16:44 UTC with voxgig/sdkgen#834,
   and 4.77.0 at 19:30 UTC, 4.78.0 at 22:03 UTC and 4.79.0 at 01:21 UTC
   the next day without step 1.

   **Shipped** as 4.80.0 at 20:19 UTC on 2026-12-17, from main at
   `41af4064`, tag `v4.80.0`, with step 1. voxgig/sdkgen#872, which carried
   the version bump, folded the notes written for 4.79.1, a number that
   never shipped, into "Upgrade to 4.80.0", beside the `term` part. Main's
   lanes on `41af4064`, run 50130882245, passed.
3. **The language pack's pull request.** The branch adds `Language_<t>.ts`
   and `Wording_<t>.ts` for `dart`, `haskell` and `lean`, and raises the
   floor to sdkgen 4.76.0 in `package.json` and `sdkgen-package.json`. Its
   suite runs against the published generator.

   **Merged** as voxgig/sdkgen-langpack#118 at 19:29 UTC, merge commit
   `93a8e00`, whose tree is the head every check ran on, `52f13bb`. It opened
   at 18:42 UTC. Main at `4dfb9f0` merged in as `5c4accf` with no
   conflicts. Main changed sixteen
   components under `.sdk/src/cmp` since `7b8efc2`, and none passes a
   language to a helper by name, so none needed a change. Against the
   published 4.76.0, at apidef 10.1.0 and at the floor's 8.25.0, the build,
   `npm test` and `package check` pass. The generation suite, run from main
   and from the branch, writes 67 trees, 6,912 files, identical but for the
   timestamp in each generation's log. Codex's review found nothing. In CI,
   one lean job's toolchain download got a 504 from the Lean release server,
   and it passed on its one re-run. Then main at `45c3045`, which carries
   0.11.0, merged in as `52f13bb` with no conflicts: its 19 further
   component changes pass no language by name, the suite passes (148 of
   150, 2 skipped), and the 67 trees, 6,944 files, match main's but for
   the timestamps. Every check passed on `52f13bb` before the merge. The
   pack's 0.12.0, published at 01:59 UTC on 2026-12-17, carries it.
4. **docgen and the infrastructure pack**, where the rule is not yet met:
   - docgen's `examples.ts` phrases an example call from a table keyed by
     seven languages. It should read the phrasing from the target's
     language module (the plan's P8).
   - In the infrastructure pack, `postman` calls `primaryOpCall('ts', …)`,
     and `seneca-provider` calls `packageName(model, 'npm')` and
     `packageVersion(model, 'ts')`. A consumer target carries the language
     of the target it wraps in its own module, as `go-cli` and `go-mcp`
     carry `goModule`.

   Both read sdkgen's frozen tables until they move.

   **Built on 2026-12-22**, on a branch named `claude/pensive-ride-09ve7m`
   in each repository, with no pull request open:
   - The infrastructure pack, commit `f5e27d5`: `Language_postman.ts`
     names `yaml` and carries the ts example phrasing that postman's
     catalogue shows; `Language_seneca-provider.ts` names `ts` and carries
     the helpers its components called by language name. The pack's floor
     rises to 4.76.0. Its suite passes, `check-package` finds nothing, and
     both targets' generated trees match main's by content. A generation
     with it reads the frozen tables for no target, where main read them
     for `postman`, `seneca-provider` and `ts`.
   - sdkgen, the branch that carries this update: docgen's table said how a
     statement keeps a call's result, which no part of `Language` said, so
     `example.bind` takes a call, as `primaryOpCall` returns it, to that
     statement. The seven bundled targets answer it as the table did; the
     consumer targets answer nothing, as docgen shows them no example.
     Nothing in sdkgen reads it, so no generated SDK changes.
   - docgen, commit `a483105`: reads `example.bind` through
     `targetLanguage`, from the bound model or, run on its own, from the
     project's compiled copies under `.sdk/dist/cmp/`, so `view` takes the
     project root. Three of its tests failed on current sdkgen before the
     change, which reads their hand-built models differently from the
     4.35.0 docgen's lockfile pins; they now model what apidef emits. A
     site generated for every bundled target is identical to one from
     docgen's main.

   The order is fixed: sdkgen's pull request, its merge, the maintainer's
   4.81.0 release, then docgen's lockfile and pull request. The pack's
   pull request depends on none of them.

   **Merged on 2026-12-22**, at the maintainer's word for the chain:
   voxgig/sdkgen-infrapack#41 at 15:54 UTC, merge commit `4bda41a`, once
   its four checks passed, and voxgig/sdkgen#878 at 17:37 UTC, merge commit
   `23a9184d`, once every check and all 88 lane jobs passed. Two of those
   jobs, `java 2/4` and `kotlin 4/5`, first failed fetching build plugins
   from Maven Central, which answered 429, and passed on their one rerun.
   The rerun's request met 502 answers and left 25 queued records of the
   two jobs that never ran; the commit's check runs filtered to `latest`
   show one of them, so read the attempt's jobs, where the job that ran is
   the completed one. docgen's followed 4.81.0: voxgig/docgen#46, merge
   commit `3121ba7`, at 18:24 UTC on 2026-12-23, and docgen 0.32.0 carries
   it.

   Left for later, and outside P8: docgen names targets in other places.
   `surface()` in `content.ts` keys a table by `go-cli`, `go-mcp` and
   `py-data`, where `target.fact.surface` says the same; the tutorial
   prefers `ts` by name and writes its steps in ts and js; the reference's
   tool contracts default to `go-mcp`; `exampleValues` calls the frozen
   `goModule` and `packageName` by name; and the setup templates are keyed
   by `origname` or `name`. The language pack's `dart`, `haskell` and
   `lean` answer no `bind`, so docgen shows them no example, as before.
5. **The plan's ten rulings.** **Ruled by 2027-01-01**, and written into
   the plan under "Rulings".
6. **P2, then F#**, by the plan's waves 0 and 1: a target declares the
   features it carries, and F# is the first new language, ported from
   `csharp`.

   **P2 built on 2026-12-22**, on the branch that carries this update, on
   main at `23a9184d`: a target names the features it carries under
   `feature.carries` in its own model. A feature set to `true` makes the
   map the whole list, one set to `false` is never carried, and a target
   that names none carries every feature, so no bundled target changes.
   `featureApplies` asks `carries` first, so generation leaves an
   uncarried active feature out of the target's source, configuration and
   documents, and warns `feature-not-applicable`; it refuses an SDK target
   whose map leaves out `test`, which its generated tests need. `feature add` still
   copies the source it finds, so doctor compares what it compared before,
   and says at info level, as `feature-not-carried`, why a target that
   does not carry the feature got none. `package check` warns about a name
   no feature has. ts generated with `secrets` active but not carried
   matches, byte for byte, ts generated with `secrets` switched off.
   **Merged on 2026-12-23** as voxgig/sdkgen#879, at the maintainer's word,
   and released in 4.81.0.

   **F# started on 2027-01-01**, at rulings R10, R1 and R2: it is the first
   new language, it is listed in the pack only when complete, and it has its
   own ports of the four libraries. The order:
   1. The ports, each as `fsharp/` on its repository's branch
      `claude/pensive-ride-09ve7m`. **Written on 2027-01-01**, level with
      each main since 2027-01-02, and with no pull request yet. Each is
      translated from the canonical TypeScript rather than from `csharp`,
      targets .NET 8, has no package reference, and is in its repository's
      CI, gates and documents. Each was compared with the canonical on random
      input, and tested against single faults put into its source. What is
      left open, and the order in which they can merge:
      - **omni**, first, since the others test through it. On 24,000 specs
        drawn at random it gives the canonical's verdict and failure text
        but for six, which row 4.45 of omni's register explains. csharp parts
        from the canonical on 1,913 of the same specs, by six causes that row
        4.46 lists as work not started.
      - **plugin**, on its own, since its runner does not use omni. Row 6.32
        of its register is the port. Row 6.33 asks for a decision: in six
        places the canonical does not do what its design says. The worst: a
        host that renames its document keys loses every option the document
        states.
      - **struct**, after omni. Its CI pins omni by commit in `build.yml`,
        `lint.yml` and `publish.yml`, and the pinned commit has no F# port,
        so its pull request moves the pin in all three.
      - **sekreto**, after omni and plugin, whose default branches its CI
        checks out. The comparison found two faults in the canonical: a
        field named `constructor` or `__proto__` reads JavaScript's own
        object as the secret, and the error for a token with a line break
        in it shows the token.
   2. A checkpoint tag that holds all four, cut by the maintainer, and the
      routes to them in the pack's `vendor/routes.json`.
   3. The target in the language pack, stages A to D of the plan.
      **Written by 2027-01-02**, on the pack's branch. It has the structure
      of ts and answers .NET's questions as `csharp` does, in about 47,300
      lines of its own code, where `csharp` has 63,392 at 5.14.0. What it
      provides is what `csharp` provides: the vault chain, `validate`,
      `hmac` with sha256 and sha512, the codec tier `resumable`, and the
      option records of 5.0. It carries every feature but `station`, whose
      library has no F# port. Its suite runs the whole shared corpus, and
      runs the examples of its documents as well.

      Left for its pull request: the vendored copies still come from the
      ports' branches, without a provenance header, so step 2 comes first,
      then `make vendor` in the pack, then the pack's 0.24.0. Once that is
      released, the pages of this repository that list the pack's targets
      name `fsharp` too: `AGENTS.md`, `README.md` and `docs/`.

   The C# ports pin .NET 8, whose support ended on 2026-11-10. The F# ports
   follow them, so moving both is one decision for the maintainer. They also
   differ from their canonicals: omni's is measured, as said before, and the
   other three were only read, beside the F# ports.

## How #834 was verified, and how to verify the next change

- **The pull-request suite.** `cd ts && npm run build && npm test` runs the
  gates, then every unit of the four shards, one test file at a time. It
  took about 40 minutes where it last ran, so run it in the background with
  a limit to match. On #834's head it ran 4,823 tests: none failed, 5
  skipped and 1 to do. The skips need `dotnet`, `erl` or `elixir`, which
  that environment lacked. Check yours with the loop in `AGENTS.md`.
- **Generated output against main.** The appendix's `baseline.js` generates
  every bundled target under 89 model variants through the test harness.
  Run it on a build of the branch and on a build of main in a second
  worktree, and compare the trees. #834 changed 266 of 178,336 files, every
  one in five lines of generated documents it meant to change, and no
  generated code. With `BASELINE_LEGACY=1` the generator loads no language
  module, so the run shows whether the modules and the frozen tables agree.
  `outtree.js` generates each target out of tree in turn, beside the rest.
- **Toolchain lanes.** Dispatch `lanes.yml` on the branch with every shard
  forced:
  `gh api -X POST repos/voxgig/sdkgen/actions/workflows/lanes.yml/dispatches -f ref=<branch> -F 'inputs[force]=true'`.
  A run is 88 jobs: one plan job and 87 lanes across the 23 targets. A
  dispatched run's concurrency group is its own run id, so a newer dispatch
  does not cancel an older one; cancel a superseded run by its id. One java
  lane failed once when Maven Central answered 429 Too Many Requests, and
  passed when the job ran again.
- **Review.** Codex reviews a pull request when it opens, not after later
  pushes. Its two findings on #834 were both real.
- **Code scanning.** On a pull request as large as #834, CodeQL reports
  alerts on lines the pull request touches, whoever wrote them. It flagged
  four helper expressions there, three of which could backtrack; they are
  now plain scans.

## What to know before changing the binding

- `generate()` reloads the Root, then loads and binds every target's
  modules (`bindTargets`), then runs the fact pass. Binding before the reload
  left a rebuild holding the modules of the previous load.
- The binding is a lookup function on the model, under
  `Symbol.for('@voxgig/sdkgen/targets')`. Three readers must reach it:
  - a spread copy of the model, which the Root of a project with a target
    out of tree runs on, and which `ExternalTarget` makes;
  - a fresh load of the binding module, after a Root reload evicts it;
  - a reader that wraps every object the model holds, as one test of the
    suite does, which passes a function through unchanged.

  A `WeakMap` keyed by the model lost the first two, and a `Map` on the model
  broke under the third. `test/languagemodule.test.ts` covers all three.
- Test a language's helper through its target's module: `bundledModule(t)`,
  `bundledLanguage(t)` and `bindBundled(model)` in `test/generateharness.ts`.
  The same helper imported from `dist/sdkgen.js` reads the frozen tables.
- A function that two targets' modules share by name must match in text:
  `jvmStringChunks` in `clojure`, `java`, `kotlin` and `scala`; `goModule` in
  `go`, `go-cli` and `go-mcp`. `test/languagemodule.test.ts` fails otherwise.
- `npm run targetneutral-update` rewrites the pins' counts and keeps their
  reasons. `SDKGEN_GOLDEN_UPDATE=1 node --test dist-test/characterize.test.js`
  rewrites the golden of what an add writes.
- Run locally, the `py` lane's eight `mypy --strict` checks failed with
  mypy 2.3.1 on main and on the branch alike. CI's runners install no mypy,
  so the checks skip there.
