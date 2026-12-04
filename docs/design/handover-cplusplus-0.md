# Handover: delivery cplusplus-0, the PayConex SDK review

Written on 2026-12-03 at about 17:15 UTC, when the session doing this work
was stopped so that a new one can continue it. Every state below is a fact
about that moment: check each against GitHub before acting on it. The
companion file `handover-cplusplus-0-appendix.md` holds the briefs for the
unfinished agent work and the drafted replies to the SDK's issues.

## Read first

- `docs/design/payconex-review-plan.md` (on main): rulings Q1 to Q12, work
  packages WP1 to WP6, releases R1 to R5, and section 7, the SDK itself,
  with the entity-name table its changelog carries.
- `docs/design/payconex-hmac.md`: the HMAC design and rulings H1 to H5. It
  is on the `claude/cplusplus-0-r4-base` branch, not yet on main.
- `AGENTS.md`, and ADR-007 in `ADR.md`: the ts target is the archetype of
  every target's structure.

## Standing instructions from the maintainer

- Execute the plan in full, delegating to subagents, with permission to open
  and merge pull requests. Stop only to ask for a ruling that is needed.
- Filing and answering issues on voxgig-sdk/bluefin-payconex-sdk and
  voxgig/apidef is allowed.
- Releases go through the publish workflow's dispatch only, as AGENTS.md
  "Releasing" describes, never from a workstation.
- The session's own instructions also say where progress is recorded and
  which branches may be pushed. Follow them.

## Rulings given after the plan was merged

| Subject | Ruling |
| --- | --- |
| HMAC, H1 to H4 | An `hmac` feature in an innermost `sign` transport role; the scheme declared in the project's apidef guide; `auth.scheme` with a per-server default; a plain-data time and nonce seam in test mode. |
| SHA-512, H5 | rust, c, cpp, swift, ocaml and lua, whose vendored sekreto crypto has only SHA-256: generation warns about a `sha512` scheme, and the client refuses it at construction with a clear error, until sekreto adds SHA-512 upstream. |
| The language pack | The SDK is regenerated with `@voxgig/sdkgen-langpack` 0.3.0 unchanged. Each SDK issue reply says the dart, haskell and lean SDKs do not carry the change yet. |
| `ParamDef` | Recorded as D21 and D22 in the plan: every target has a named type for the parameter record, and the `param` utility accepts only it. That is R5's work. |
| pino | Removed entirely from the ts and js templates. Done in R1. |

## Where everything is

| Work | Where | State |
| --- | --- | --- |
| R1 and R2, released together as 4.58.0 | PR #579, branch `claude/gracious-cori-x9ju1y` at `0ddd61b3` | Checks running; nightly run 47146104713 dispatched on the branch |
| apidef flow-file cleanup | voxgig/apidef#270 | Merged and published: npm 8.37.1, Go `go/v0.33.1` |
| The dry-run fix round, three of five parts | `claude/cplusplus-0-fix-int` | Merged on top of `0ddd61b3`; builds; whole suite not run |
| The other two dry-run fixes | `claude/cplusplus-0-wip-fixes` | One finished commit, then one unverified work-in-progress commit |
| R3, the cpp static library | `claude/cplusplus-0-r3-cpp` | Finished and verified on its own; not merged |
| R4, HMAC | `claude/cplusplus-0-r4-base` | ts and js finished; 18 targets to port |
| R5, utility parity | nowhere yet | Not started |
| The SDK regenerated | voxgig-sdk/bluefin-payconex-sdk | A dry run only; the real one waits for the fix release |

## Next steps, in order

1. **Release 4.58.0.** When every check on #579's head and the nightly have
   passed, merge it pinned to the head (`gh api -X PUT
   repos/voxgig/sdkgen/pulls/579/merge -f merge_method=merge -f sha=<head>`).
   Poll `git ls-remote https://github.com/voxgig/sdkgen.git refs/heads/main`
   until it shows the merge commit, then dispatch
   `gh api -X POST repos/voxgig/sdkgen/actions/workflows/publish.yml/dispatches
   -f ref=main -f "inputs[expect_sha]=<merge sha>"`. The run takes about 110
   minutes; its limit is 210. Confirm with `npm view @voxgig/sdkgen version`.
   The merge closes #564, #565, #566, #568, #570 and #365. If #580, another
   pull request titled 4.59.0, merges first, merge main into the branch and
   bump the version past whatever main then holds.
2. **Answer the SDK's issues** once 4.58.0 is on npm, from the appendix's
   drafts: SDK#6, SDK#11 and SDK#12 for R1, SDK#8, SDK#9, SDK#10 and
   SDK#13 for R2, and SDK#7 for #365, which the same merge closes.
3. **Finish the fix round** (below), merge R3 into it, and release it: a
   minor release, since R3 is a feature.
4. **Regenerate the SDK** on that release (below).
5. **Port HMAC** to the other 18 targets and release R4.
6. **R5**: the plan's WP6, with D21 and D22.

## The fix round

The dry-run regeneration of the SDK on R2's head found defects filed as
#581 to #590 and voxgig/apidef#269. apidef's is released (8.37.1). For
sdkgen, `claude/cplusplus-0-fix-int` starts at `0ddd61b3` and has merged:

- `explain-581` (`d450ba94`), #581: the explain record's fetch definition no
  longer carries the serialised body.
- `fix-corpus-direct` (`9781ab1a`, `eb2ffd50`, `351009cd`), #584 and #586: a
  corpus section whose every case needs a missing feature reports itself
  inert in all eight runners. `direct()` fills a placeholder the API names
  from `params` under the model's name, in all 20 targets. A direct-route test is
  generated beside each create-route test in 12 targets. For review: an
  option holding both names now fills a `direct()` placeholder from the
  model name, as declared operation parameters already did. Of several model
  names for one placeholder, the first in sorted order wins.
- `fix-core-docs` (`ea66d992` to `2000c93b`), #582, #585, #588 and #590 and
  the Client options row for `auth`. A stale file whose name differs only in
  case is deleted where the file system tells the two names apart, and kept
  with a warning where it does not. `package update` raises the peers a
  release needs in the same install. Doctor's closing line counts every
  kind of drift, and the six retired `SdkError` fragments are reported as
  stale. An upgrade section is added to `docs/how-to/upgrade-the-generator.md`.

The integrated branch builds and leaves `ts/dist` unchanged. Only targeted
suites have run on it. Before it becomes a pull request:

- Finish `claude/cplusplus-0-wip-fixes`, then merge it. It starts from
  `7a340bf8`. Its commit `db502fc9` keeps every operation's counters in the
  metrics sink record (#583). Commit `48ac691f` is unverified work in
  progress, saved when its agent was stopped. It covers the `feature_unknown`
  construction refusal (#587), the sweep of the other features' sinks for
  names that clean would mask, keyword fields in the typed models (#589,
  scala's `type` first), and generated-test noise in rust and php. It also
  adds a fixture entity whose basic flow has no step, and a C++ keyword fix
  in cpp's `EntityTypes`. The appendix holds the agent's brief. Review the
  WIP commit's diff against that brief, finish what is missing, and verify
  every target that has a toolchain.
- Merge `claude/cplusplus-0-r3-cpp` (below).
- The upgrade how-to's new section is titled "Upgrade to 4.58.0", but its
  cleanup items ship in this later release. Split it by version once the
  version is known. Its paragraph on leftover flow files should also say
  that apidef 8.37.1 deletes them itself.
- Run the whole suite once, open the pull request, dispatch the nightly on
  its branch, and merge only when both are green.

## R3: the cpp static library (#560, #558 for cpp)

`claude/cplusplus-0-r3-cpp` has three commits on `ca5e791b`, which is an
ancestor of `0ddd61b3`. `make lib` builds `libsdk.a` from one source per
utility, named as ts names them, and every test binary links it. The c
Makefile gains a `lib` target, and both READMEs give the compile and link
line. `ts/test/utilitytree.test.ts` states the utility list once and checks
every target's tree against it, with a pending list per target that has not
split yet. Every c and cpp lane passed, and so did each generator suite the
agent ran, after its own fixes. A ThreadSanitizer suppression was widened to
the libstdc++ regex scanner.

For review:

- **CI time.** Each cpp lane that builds its own SDK now compiles the
  library first. The agent estimates 35 to 45 more minutes per CI job, on a
  suite that already takes 80 to 107. Levers: a higher `-j` on CI, or sharing
  one built SDK between lanes that use the same model.
- The Makefile's default goal is now `lib`.
- Two cpp SDKs in one program now fail to link, where before they broke the
  one-definition rule silently.
- macOS's libc++, Windows' MinGW and GNU make 3.81 were not available to
  the agent; CI covers the first two.

## R4: HMAC (#567)

`claude/cplusplus-0-r4-base` is the fix round as it stood at `7e0a8942`,
with the ts and js work merged (`2bc8d91f`, `5c241d78`, `3f8b69b3` and
`7c7b7c64`, first on a branch named `r4-hmac`), and one test updated for the
merge (`a7affc3d`). The ts and js phase covers:

- the `sign` transport role and scheme facts;
- the `hmac` feature and its eleven-test suite in each;
- corpus grammar for the hmac cases;
- `auth.scheme` naming a declared scheme or a kind exactly one scheme has,
  with `scheme_unknown`, `scheme_ambiguous`, `scheme_placement` and
  `hmac_inactive`;
- the design note's ruling H5, and the docs.

Its ts and js corpus and hmac lanes pass on that base.

Remaining:

- Re-base it on the final fix round (merge the finished
  `claude/cplusplus-0-fix-int` into it) before porting, since the fixes edit
  the same `makeOptions` and corpus runners.
- Port in three groups, from the appendix's brief: go, py, rb, php, perl and
  java, which have corpus runners; kotlin, scala, clojure, csharp, elixir and
  zig; and rust, c, cpp, swift, ocaml and lua, which take sekreto's crypto by
  a vendor route and apply H5. The third group goes after R3 is merged,
  because R3 splits cpp's utilities.
- The hmac corpus cases belong in create-sdkgen's corpus, outside this
  repository.
- The language pack's targets do not get HMAC until the pack is updated.

## R5: utility parity (#558, #559)

Not started. The plan's WP6 has the design. R3's `utilitytree.test.ts` lists
what each target still has to split, which is the measure of #558's
progress.

## The SDK regenerated

The dry run regenerated voxgig-sdk/bluefin-payconex-sdk on `7a340bf8` and
apidef 8.37.0 in a scratch checkout, nothing pushed. Every target with a
compiler built. The real regeneration, on the fix release, repeats its
steps:

1. Raise the generator, apidef (8.37.1 or later) and docgen with
   `package update` and one `npm install`, as the new upgrade section
   describes. Keep `@voxgig/sdkgen-langpack` at 0.3.0.
2. In the SDK's guide, pin `i_frame` as `iframe` and route both
   iframe-instance routes to one `iframe_instance` entity (plan section 7).
   Name the servers `prod` and `cert`.
3. Refresh the test corpus from create-sdkgen, regenerate, run `doctor`,
   and remove what it reports as orphaned or stale.
4. Run `npm install` in each ts and js SDK, so the lockfile drops pino.
5. Build and test every target, and write the changelog with the plan's
   entity-name table. It is a breaking release for the integrator.
6. Open the pull request on the SDK repository and merge it. Then update
   SDK#1 to SDK#13 with what each now has.

## Mechanics observed on 2026-12-03

- sdkgen CI build jobs took 80 to 107 minutes, the nightly about 2 hours 20
  minutes, the publish about 110 minutes. apidef's checks took about half an
  hour, its publish two minutes.
- macOS runners were scarce: a macOS job twice sat queued until cancelled.
  Where the other operating systems and the other macOS job pass, that is
  a runner shortage, not a failure.
- `gh pr` was refused in that environment; `gh api` worked for merges,
  dispatches and issue comments.

## Outside this repository

- create-sdkgen: re-scaffolding with `--dryrun` reports nothing; the timeout
  corpus case needs netsim; the hmac corpus cases.
- `@voxgig/sdkgen-langpack` lacks R1 and R2.
- apidef-validate's goldens pin apidef, and 8.37.1 changes its output for a
  renamed entity's flow files.
