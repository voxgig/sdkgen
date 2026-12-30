# Handover: delivery file-handling-0, files in the generated SDKs

Written on 2026-12-17 at about 18:30 UTC, so that a new session can
continue this delivery's December follow-ups. Every state below is a fact
about that moment: check each against GitHub before acting on it. The
companion file `handover-file-handling-0-appendix.md` holds the rules the
open work follows, what each worker did per target, and the questions each
left.

## Read first

- **Why the work stopped.** The subagents doing the per-target work all
  stopped at about 04:25 UTC on 17 December on the account's weekly usage
  limit, which resets on 23 December at 00:00 UTC. The container then
  restarted at about 18:00 UTC, which ended every lane still running. No
  commit was lost: every branch below is on GitHub.
- **Five branches have no pull request.** They hold work that is unfinished
  or unproven on its current head, and were pushed at about 18:10 UTC only
  so that it survives. Open a pull request for one only when its lanes pass
  on its head with main merged in.
- **The workers' last commits are unreviewed.** The origin-rule workers
  stopped before writing their reports, so nobody but the worker has read
  the commits on `claude/file-handling-bare-jvm` and
  `claude/file-handling-bare-dyn` past #865's head. The last commit on
  `claude/file-handling-bare-dyn`, `bbb8f309e`, is perl's origin rule as
  its worker left it: written, never generated, built or run.
- **Main is at `e7fd0158a`** (voxgig/sdkgen#851, merged at 17:53 UTC). Its
  lanes run, 50119142860, was still queued when this was written: read it
  before trusting any lane result below, since #851 changed the generator's
  option check (`ts/src/helpers/option.ts`, `facts.ts`), which every target
  reads. npm serves `@voxgig/sdkgen` 4.79.0 and `@voxgig/apidef` 10.1.0.
  Main's upgrade guide has an open "Upgrade to 4.79.1" section, which #865
  and #862 add to.
- **Nothing local carries over.** A new session runs on another machine:
  the lane scripts, the worker reports and the toolchains installed here do
  not come with it. What mattered of the reports is in the appendix. Check
  every toolchain with the `command -v` loop in AGENTS.md before saying a
  lane cannot run.

## The delivery

Delivery `file-handling-0`: a generated SDK uploads, downloads and resumes
files in every target, as part of the entity model and safe by default.
That is released in all twenty bundled targets. What remains are the
maintainer's December follow-ups, approved on 16 December, as these tasks:

| Task | State | What is left |
| --- | --- | --- |
| `p3-dropped-answers` | in progress | ts, js and go are merged (voxgig/sdkgen#850). The other seventeen targets, and two more cases in ts, js and go, are written on three branches, one per family, and wait for their lanes and pull requests |
| `p4-bare-legs` | awaiting merge | ts and js in voxgig/sdkgen#865. java, kotlin, scala, csharp, swift and clojure written; go, py, php, rb and lua written, perl unfinished; c, cpp, rust, zig, ocaml and elixir not started |
| `p2-rust-bytes` | awaiting merge | voxgig/sdkgen#862; then struct's rust 0.3.0 on crates.io, a vendoring checkpoint and a resync, each on the maintainer's word |
| `p4-indirect` | in progress | Design settled on 16 December. apidef records an operation's own servers (voxgig/apidef#289, merged); 10.2.0, which carries it, is not published |
| `p4-parts` | in progress | Design drafted with `p4-indirect`; the maintainer answered its questions |
| `p4-packs` | in progress | The packs' catch-up for files (voxgig/sdkgen-langpack#117) and dart's credential fix (#115, #116) are released in `@voxgig/sdkgen-langpack` 0.11.0, and the infrastructure pack is green. The shared sdkgen change that opens the rest of the plan (appendix, section 9) is not started; the lean `-q` fix waits on approval |
| `p1-corpus-primary`, `p2-corpus-feature` | in progress | Cases drafted and run by the runner targets; landing them in create-sdkgen waits on an sdkgen release that carries what they drive |
| `p1-demo-sdk` | to do | Waits on voxgig/voxgig-podcastdemo-sdk, which the maintainer chose and which does not exist yet |

## Standing instructions from the maintainer

- The session opens pull requests for this delivery's finished work, as the
  maintainer asked, and merges its own once all thirteen checks are green,
  with a merge commit pinned to the head (`merge_method=merge`,
  `sha=<head>`), unless a question to the maintainer is open on it. Both
  #865 and #862 have one.
- Branches are named `claude/file-handling-*`.
- Ask first before any release or publish (npm, crates.io), a dispatch of
  the vendoring checkpoint in voxgig/admin, creating a repository, and
  dispatching the lanes workflow on a pull request's branch.
- A change a caller can see gets a section in the upgrade guide headed with
  the version it ships in, and its pull request says so in its first lines.
- A default that refuses carries the count `make auth-shapes` gives, or the
  maintainer's ruling for every SDK (AGENTS.md, "A default that refuses,
  throws or exits carries its count").
- Comment on GitHub only to answer a review thread or where a rule asks
  for it.

## Where everything is

| Branch | Head | Pull request | Holds | State |
| --- | --- | --- | --- | --- |
| `claude/file-handling-bare-legs` | `2bf5c8b3f` | voxgig/sdkgen#865, open | The origin rule in ts and js | CI 13 of 13 green on the head. Conflicts with main `e7fd0158a` in `ts/dist/helpers/facts.js.map` alone, which a rebuild settles. The lanes passed on `146787c12`: ts 117 of 119, js 116 of 118, none failing, the rest skipped by name. Main's voxgig/sdkgen#866 has since changed js's `src/Context.js` and the generated ts and js test suites, so both lanes run again on the next head |
| `claude/file-handling-rust-rawlist` | `d01fdf038` | voxgig/sdkgen#862, open | rust refuses a raw body list that is not bytes; `hmac` hashes the body the transport sends | CI 13 of 13 green; merges cleanly with main `e7fd0158a`. The rust lane, 114 of 115 passing and 1 skipped on `e5b99d406`, stands: main has changed no rust file since. A Codex finding is answered on its thread and unresolved |
| `claude/file-handling-dropped-answers-dyn` | `162bbfb9e` | none | Let-go in py, php, rb, lua and perl; ts and js for a failed call's unread answer and `direct()`; go's `direct()` | Main `412e36436` merged; merges cleanly with `e7fd0158a`. Lanes: ts passed on `8a4856c38` (115 of 119, 4 skipped), js on the head (116 of 118, 2 skipped); go, py, php, rb, lua and perl still to run on the head |
| `claude/file-handling-dropped-answers-jvm` | `67272a752` | none | Let-go in java, kotlin, scala, csharp, swift and clojure | Main `412e36436` merged; merges cleanly with `e7fd0158a`. Lanes on the head: java passed (104 of 105, 1 skipped); kotlin, scala, csharp, swift and clojure still to run |
| `claude/file-handling-dropped-answers-native` | `1a903a4e4` | none | Let-go in c, cpp, zig, rust, ocaml and elixir | Main merged only as far as `239a5892f`. Conflicts with `e7fd0158a` in seven files: the `secrets` feature of c, rust, zig, ocaml and elixir, which main's voxgig/sdkgen#858 and #860 changed, zig's Main fragment and the golden. Lanes: c passed on the head (115 of 117, 2 skipped); cpp had 90 results, none failing, when the restart ended it; zig, rust, ocaml and elixir not run |
| `claude/file-handling-bare-jvm` | `26c5ec212` | none | The origin rule in java, kotlin, scala, csharp, swift and clojure | Built on the jvm dropped-answers branch at `7247930ea`, with #865 at `d5d0b7aff` merged in; neither is that branch's head now. One commit per target, each tested in generated SDKs with the change and reverted; `utilitytree`, `generate`, the golden and the lanes not run. Conflicts with main in the upgrade guide, `facts.js.map` and the golden |
| `claude/file-handling-bare-dyn` | `bbb8f309e` | none | The origin rule in go, py, php, rb and lua; perl unfinished | Built on the dyn dropped-answers branch at `0754d3423`, with #865 at `d5d0b7aff` merged in. One commit per target, each tested with the change and reverted but perl's, which was never run; the golden and the lanes not run. The same conflicts as the jvm branch |

The origin rule in c, cpp, rust, zig, ocaml and elixir is not started. Its
branch, `claude/file-handling-bare-native`, does not exist yet: it starts
from the native dropped-answers branch once that has main merged in, with
#865's head merged on top, as the other two did.

## Questions waiting on the maintainer

None was answered when this was written.

1. **#865:** merge ts and js first (recommended), or wait until every
   target has the rule? Its review thread asking for the port to every
   target is left open for the maintainer.
2. **#862:** merge without the count of APIs the refusal stops?
   Recommended: yes. `make auth-shapes` has no rule for a raw body, and the
   corpus it scans was not available where this was built (see D3). The
   maintainer ruled on this refusal for every rust SDK before it was built.
3. **D1, an operation's own declared server.** Recommended: send the
   operation to its first declared server, its variables at their defaults,
   with a caller's `base` still overriding. Today every operation goes to
   the client's base.
4. **D2, dart's direct `httpFetch` on a redirect to another origin.**
   Recommended: drop every caller header but `Accept` and `Content-Type`,
   with one timeout for the whole chain.
5. **D3:** where does the 794-API corpus that `make auth-shapes` scans live?
6. **A scalar `$body` on a raw point that is not JSON.** Recommended: send
   its text, in every target.
7. **Five approvals, asked on 17 December:** dispatching the lanes workflow
   on this delivery's pull request branches; opening the lean `-q` fix as
   its own pull request in voxgig/sdkgen-langpack, with no release; offering
   the form to create voxgig/voxgig-podcastdemo-sdk; dispatching struct's
   publish workflow for the rust crate 0.3.0; dispatching apidef's publish
   workflow for 10.2.0, so an operation's servers reach generated SDKs.
8. **From the dropped-answers workers:** should the result-body class (a
   failed call's answer that no step reads) be the next stage for the
   native six? And in the JVM family `direct()` hands on no reader, so it
   lets go of the answer it ends with, which each `secrets` case counts as
   let go where ts and go count it as kept: is that difference wanted?
9. **The origin rule's ten open questions**, in the appendix. ts and js
   answer each by keeping today's behaviour, and every port mirrors that.

## Next steps, in order

1. **Read the answers first.** On "ts and js first" for #865: merge main
   into its branch, rebuild, regenerate the golden, run `characterize`,
   `otherorigin` and `utilitytree`, `make comments comments-test deps` and
   `make scan-prose`, push, run the ts and js lanes on the new head, and
   merge once they and CI pass. On a yes for #862, merge main the same way
   and merge it.
2. **Finish the dropped answers, one family at a time.** Merge main into
   the family's branch. For the native branch, resolve each `secrets`
   conflict as the jvm branch did in `7247930ea`: keep both sides, so the
   answer is let go and the retry then goes to the URL main rebuilds with
   the refreshed token. Regenerate the golden in a commit of its own, build,
   pass `characterize` 2 of 2 and the gates, then run every lane of the
   family on that head and open one pull request per family. None needs an
   upgrade-guide section: nothing a caller does changes.
3. **Finish the origin rule.** Each origin-rule branch holds older heads of
   #865 and of its dropped-answers branch: merge in their current heads, or
   main once both have merged. Complete perl on the dyn branch in a new
   commit, with its cases failing against the reverted change and passing
   with it. Run `utilitytree` and `generate` and every lane for the jvm and
   dyn branches. Then start the native family from the file map in the
   appendix. Each family's pull request opens after #865 and that family's
   dropped-answers pull request have merged, because the origin-rule branch
   holds both.
4. **Then the shared pages.** Correct every sentence in
   `docs/reference/features.md`, `docs/reference/model.md` and the upgrade
   guide that names ts and js alone for the origin rule.

## How to run a lane

From `ts/` in a built checkout of the branch:

```bash
PATH=/path/to/node24/bin:$PATH TMPDIR=$SCRATCH/tmp SDKGEN_LANE_LEAN=0 \
  SDKGEN_SHAPES=1 SDKGEN_WHOLE_SUITES=1 \
  SDKGEN_CORPUS=$CSG/project/standard/.sdk/test/test.json \
  SDKGEN_PROJECT_CORPUS=$CSG/project/standard/.sdk/test/test.json \
  node build/lanes.js run <target> 1/1 $SCRATCH/<label>.report.json
```

`$CSG` is a checkout of create-sdkgen's main and `$SCRATCH` a directory of
your own outside every checkout. `SDKGEN_LANE_LEAN=0` runs the lane as CI
does; leave it out on a machine short of memory. Run one target per lane, and
on a machine with 4 CPUs at most two lanes at once: a lane takes from about
20 minutes (ts) to over 3 hours (cpp, whose whole suites print nothing until
each ends). Never leave a tool configuration (`mypy.ini`, `tsconfig.json`,
`pyproject.toml`) in the scratch directory or above the lane trees: a stray
`mypy.ini` once failed 26 README tests. Run a lane again when main changed a
file the branch changes in that target, when the merge conflicted there, or
when main changed code the branch's files call.
