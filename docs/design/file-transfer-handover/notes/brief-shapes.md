# Task: your targets' generated test suites pass for any API, not only the lanes' model

Delivery `file-handling-0`. A generated SDK ships its own tests: the codec
suite and the clean sweep in EVERY SDK whose API has a body point, the
binary suite where the project adds the `binary` feature, README example
tests in several targets. Every lane in `ts/test/generatedcompile.test.ts`
generates them from ONE model (an `artwork` that is a file both ways, an
`episode` with named slots, two upload-session entities). Run against other
plausible APIs, the suites fail. Measured on the reference (`ts`):

- an API whose only slot is written and never read: the binary suite fails
  (`this SDK has a slot to store`: "no binary slot was found"; a hardening
  case that puts without the fields its point's selector requires);
- an API with upload sessions and no slot: every block's guard fails
  (`this SDK has a binary slot to drive`);
- an API where `PUT /memo/{id}` takes raw bytes and `GET /memo/{id}` answers
  JSON: the binary suite calls `ent.binary` on an entity that has none, and
  the codec suite and the clean sweep ask for a slot `''` that does not
  exist (`Entity "doc" has no binary slot ""`).

A consumer who regenerates an SDK for such an API gets a red test suite for
an SDK that works. That blocks the merge. Your job is to make your targets'
suites right for any API, and to prove it with the shape matrix below.

`S=$SCRATCH`

Your launch message names your targets, your worktree (clean, at the commit
it names, already built) and your scratch directory.

## Read

1. `$S/WORKER-RULES.md` and `$S/AFTER-MAIN.md` (binding, short).
2. `ts/src/helpers/opShape.ts` lines 88-126: `entitySlots`. THIS is what a
   slot is; the generator emits an entity's `binary()` accessor and its slot
   table from it.
3. `$S/shape/mkvariants.py` (its header says what each shape is) and
   `$S/shape/matrix.sh` (its header says what each verdict means).
4. In your targets: the codec suite, the binary suite (every file of it),
   and the capability part of the clean sweep
   (`ts/project/.sdk/src/cmp/<t>/TestClean_<t>.ts`: its slot discovery and
   the two capability tests). Where your target is in `README_LANES`
   (`rb`, `go`, `lua`, `py`, `perl`, `php`), also the file examples
   (`fileexample_<t>.ts`) and how the README example test runs them.

Nothing else from the scratch directory.

## The rules

**1. One definition of a slot, the generator's.** A suite that finds slots
by reading the SDK's config applies exactly `entitySlots`:

- a READ slot is a `load` point whose response is raw and binary; its name
  is the point's `$action`, or `''`;
- a WRITE slot is a `create`, `update` or `patch` point whose body is raw
  and binary; its name is the point's `$action`, or `''`; **an unnamed
  write is a slot only where the entity also has an unnamed read**;
- an unnamed raw binary write beside no unnamed read is NOT a slot: on an
  entity with an upload session it is the session's append (its driver's);
  anywhere else it is a plain operation's body, sent as `$body` through the
  operation itself, exactly as your target already sends a raw text body.

Put this in ONE function per suite and make every block and case use it.
Where a suite already asks the SDK instead (a generated table, a handle
that answers "no such slot"), that is fine if it gives the same answer for
every shape below; the matrix decides.

**2. A suite never fails for what an API lacks.** A block or a case that
needs a kind of thing this SDK does not have (a read slot, a write slot, a
slot written and read back, a multipart point, a session) is left out and
says so in ONE printed line naming what is missing, as
`binary: skipped, this SDK declares no binary slot` does for the whole
suite today. The in-suite guards (`this SDK has a slot to store`, `... to
harden`, `... to drive`, `... to send over the wire` and their like) must
hold in every shape: they exist to stop a suite passing vacuously on the
LANES' model, and the lanes check that themselves by the counted lines. A
counted line (`binary: store ran N case(s), F failed`) still prints, with
zero where nothing could run. For the lanes' own model every counted line
keeps EXACTLY the count it has now: you are adding robustness, not removing
cases.

**3. Every call gives its point what the point requires.** A point may
need path parameters (`args.params`) and may be chosen by a selector that
names fields which must be present (`select.exist`, with `select.$action`).
One helper per suite builds the match and the data a call on a point needs;
no case builds its own. (The lanes hide this: there the first write slot
has no selector.)

**4. A plain raw binary body is tested as what it is.** The codec suite
sends it through its operation with `$body` and a bytes source, and checks
what arrived and its content type. No handle, no origins case, no canary
transfer for it.

**5. Parity.** `ts` and `js` are the reference and are being done at the
same time as you by another worker in `/home/user/wt/c4`; its
`$S/shapes-ref/STATE.md` says when each of its suites is done, and its
diff is then worth reading (`git -C /home/user/wt/c4 diff`). Do not wait
for it: these rules are the specification. Where your target genuinely
cannot do what a rule says, say so in a comment at the place and in your
report.

## The matrix

```
bash $S/shape/matrix.sh <your worktree> <target> $S/<your scratch>/m "<shapes>" "<lanes>"
```

Shapes `W R P S X`, and `L` for the lanes' own model; lanes `codec binary
clean readme readmeF`. Run `PATH=/opt/node24/bin:$PATH npm run build` in
`ts/` after changing a COMPONENT (`src/cmp/**`); a template (`tm/**`) is
read live. One line per cell: `PASS`, `SUITE-FAIL` (a defect),
`LANE-ONLY` (the suite passed and the lane then asked for a counted line
this shape has nothing to count for: acceptable ONLY when the suite printed
a line saying what it left out and why; read the log and check), `NONE`
(no such suite for this shape or target), `SKIP` (no toolchain here).

Done means, for each of your targets:

- no `SUITE-FAIL` in any cell of `W R P S X`;
- every `LANE-ONLY` cell checked by reading its log, and listed in your
  report with the suite's own line that explains it;
- `L` is `PASS` in every lane, and the lane model's counted lines are the
  same numbers as before your change (take them from an `L` run BEFORE you
  change anything, and compare at the end);
- `--test-name-pattern="^<t>: binary trim"` on
  `dist-test/generatedcompile.test.js` still passes.

Start by running the whole matrix once per target BEFORE changing anything
and keep that table: it is your FAILING-FIRST evidence and your work list.

## Rules of the work

- Yours: `ts/project/.sdk/tm/<t>/**` and `ts/project/.sdk/src/cmp/<t>/**`
  for your targets, tests and test components only unless a suite's
  failure is a defect of the SDK itself (then fix it, say so first in your
  report, and show the case that fails without the fix).
- NOT yours: `ts/test/generatedcompile.test.ts` or any lane; another
  target's tree; `ts/src/**`. If you think the generator is wrong, report
  it as a QUESTION with the evidence.
- No `git commit`, no `git add`. Comments follow `COMMENT-POLICY.md`
  (sparse, terse, no counts); `make comments` from the repository root
  passes when you finish.
- Four cores and seven workers: ONE compile or test command at a time,
  never the whole `generatedcompile.test.js`, never `pkill` by pattern.
  Iterate on the one failing cell, and run the whole matrix only at the
  start and at the end. rust: one `CARGO_TARGET_DIR` under your scratch,
  deleted before you report. go: one `GOCACHE` under your scratch, deleted
  before you report. Gradle: `--no-daemon`. Stop any build server you
  started.
- A toolchain this machine lacks (`command -v`): make the change by
  reading, say UNVERIFIED for that target, and list what you would run.
- Keep `$S/<your scratch>/STATE.md` current (done and verified, doing now,
  next, files touched) and append a line with `date -u` and a percentage to
  `$S/<your scratch>/PROGRESS.txt` every few minutes. Your context may be
  compacted: the STATE file is how you carry on. Finish the task.

## Report

RESULT; the BEFORE table and the AFTER table per target; each defect by
suite and rule, with what a consumer saw before; every `LANE-ONLY` cell
with the line that explains it; the lane model's counted lines before and
after; anything you changed outside the tests, and why; what is
UNVERIFIED and why; QUESTIONS.
