# scala hand-off from shapes-c (worktree /home/user/wt/c7, base a9454d4e6)

## 1. Drafts (NOT applied to any worktree; never compiled yet)

Full files: `$SCRATCH/shapes-c/draft/ts/project/.sdk/...`; the same as one patch against a9454d4e6:
`$SCRATCH/shapes-c/scala-drafts.patch` (apply in your worktree with `git apply` from the repo root).

- `tm/scala/feature/TestFeature.scala` (SDK source, addendum 2): `slotKind(config, entityName, point, opname)`
  answers "write" for a raw binary body only when it is named by `$action` or the entity's load points have an
  unnamed raw binary read (`unnamedRead`); otherwise null, so the point falls to the plain create/update record
  answer. Caller in `serve` passes `ctx.config, op.entity`. The 2-arg form is gone; CodecTest's two callers updated.
- `tm/scala/sdktest/CodecTest.scala`: `params(point)` (now public, used by CodecJoins' G4 bare-stream case too) adds
  `select.exist` fields; `rawBinary`, `pointsOf`, `slots(ops)` (rule 1, entitySlots), `writesSlot(ops, opname, point)`.
  "sends a raw ... body": a slot write goes through the handle; a plain raw binary body goes through the operation with
  `$body` = `BinarySource.bytes(..., media)` (rule 4); text case now also sends params. New case
  "<e>.<op>: a plain raw binary body answers a record offline" (testSDK, checks record id, no bytes in record, test
  feature slots() has nothing for the entity; excludes session entities) — the addendum-2 case, as the reference has it.
  Scala's origins block is NOT model-driven (fixed fetches), so it needs no WORDING lines.
- `tm/scala/sdktest/feature/binary/BinaryTest.scala`: `params` adds exist fields; `slots()` applies rule 1
  (session filter dropped: the rule excludes session appends; write op chosen update>patch>create);
  `main`: no slot and no session -> `binary: skipped, this SDK declares no binary slot` + six zero counted lines
  (WORDING.md order); otherwise a local `lacking(block, why)` prints `binary: <block> skipped, <why>` before the
  block's counted line (store/resume: "...no binary slot to read"; main/hardening/transport: "...no binary slot, only
  upload sessions"; session: "...no upload session", with `binary: session ran 0 case(s), 0 failed`). The "FAILED this
  SDK has ..." guards and the exit condition are relaxed only where the SDK lacks the thing.
- `src/cmp/scala/TestClean_scala.ts` (component: `npm run build` after): `filled` adds select.exist fields (used by
  binaryOp, usableOp and binarySlots); `binarySlots` applies rule 1 (unnamed write only beside unnamed read, first writer);
  no slot -> once: `clean: capability skipped, this SDK declares no binary slot` + `clean: capability swept 0 surface(s), 0 leak(s)`.

NOT drafted: nothing else found needing it by reading, but nothing has been compiled. Read once more for:
Scala 3 typing of `case v => "__UNDEFINED__" != v` in TestFeature.named; `listOf(prop(...))` in BinaryTest.slots;
the codec plain case uses `c.features` and `SCALAPACKAGE.feature.TestFeature` fully qualified.

## 2. Running one cell

- Shim: `$SCRATCH/shapes-c/bin/scala-cli` (`compile <dir>` / `run <dir> --main-class X`). It compiles every .scala AND .java under the
  dir with dotty 3.7.3 from ~/.m2 (compiler cp includes scala-library + scala3-library), then javac's the .java files
  into the same out dir `<dir>/.shim-classes` (cached by mtime, `.ok` marker), and runs `java -cp out:libs Main`
  from the dir. Needs only java/javac on PATH. Compile ~1.5 min, a cell ~3 min.
- Whole lane through the matrix: `PATH=$SCRATCH/shapes-c/bin:$PATH bash $SCRATCH/shape/matrix.sh <wt> scala <out> "<shapes>" "<lanes>"`
  (the lanes find scala-cli on PATH and use the shim).
- Just the suite with its counted lines: `bash $SCRATCH/shapes-c/run.sh scala <L|W|R|P|S|X|F1|F2> <codec|binary|clean>` —
  BUT run.sh hardcodes WT=/home/user/wt/c7 (line 5): copy it and change WT to your worktree. It generates with
  `$SCRATCH/gen-model-sdk.js` into `$SCRATCH/shapes-c/proj/scala.<shape>.<lane>/scala` and logs to `$SCRATCH/shapes-c/runs/scala.<shape>.<lane>.log`,
  printing the codec/binary/clean lines. Shape texts come from `$SCRATCH/shapes-c/shapes.js` (copied from mkvariants.py).

## 3. Evidence

- BEFORE table (base a9454d4e6, via the shim): `$SCRATCH/shapes-c/before-scala.txt`; logs `$SCRATCH/shapes-c/before/m/scala.*.log`.
  Summary: L all PASS + L flow PASS; SUITE-FAIL W binary, P binary (memo has no binary()), X codec/binary/clean
  (doc unnamed write taken for a slot), F1 codec/binary, F2 codec/binary, FF2 flow; NONE P/S codec (codec suite not
  generated: codecExcludes counts raw only for rs.kind); LANE-ONLY R binary (session line), S binary.
- L baselines (counted lines): `$SCRATCH/shapes-c/runs-before-scala-L-{codec,binary,clean}.txt` (being written by chain4.sh when
  this was handed off; logs then in `$SCRATCH/shapes-c/before/runs/scala.L.*.log`). If missing, regenerate them at a9454d4e6.

## 4. Notes

- 'Cannot find module' in a lane log means the staged scaffold was being rebuilt (`npm run build`) while the lane
  generated: rerun the cell. I ran one build during the scala BEFORE matrix (around P/S); those cells looked normal.
- Scala lanes never use a test framework: each suite is a main that prints `ok <case>`/`FAILED <case>` and exits 1.
  The counted lines are printed by the mains themselves.
- The shim is not scala-cli: no `//> using` handling (the generated project has no deps beyond scala 3.7.3).
