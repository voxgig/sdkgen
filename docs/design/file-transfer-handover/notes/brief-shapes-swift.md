# Task: swift's generated suites and test mock take any API shape (written by reading)

Delivery `file-handling-0`. Read `W-SHAPES-TASK.md` and
`shape/ADDENDUM-2.md` in the scratch directory first: they are the
specification (what a slot is, what a suite does for what an API lacks, what
every call gives its point, how a plain raw binary body is tested, and the
rule for the `test` feature's mock). The other nineteen targets are being
done by seven workers who can compile and run. **You cannot**: this machine
has no Swift toolchain, and you must not install one or send code to an
online compiler. Swift's first compile of your work is a CI round that costs
two hours, so your job is a careful port by reading, in constructs the tree
already uses.

`S=$SCRATCH`

Tree: `/home/user/wt/c12` (branch `swift-blind`). Scratch: `$S/shapes-swift`
(create it). Yours: `ts/project/.sdk/tm/swift/**` and
`ts/project/.sdk/src/cmp/swift/**`, tests and test components, plus the
`test` feature's mock as the addendum says. No commit, no `git add`.

## What is compiled and what is not

- The swift state at commit `c4a70d53b` compiles and passes on CI.
- Everything swift on this branch since then
  (`git -C /home/user/wt/c12 diff c4a70d53b HEAD -- ts/project/.sdk/tm/swift ts/project/.sdk/src/cmp/swift`)
  was written by reading and has never been compiled; seven readers went
  through it. Treat a construct that exists only in that diff as unproven,
  and prefer a form that also exists at `c4a70d53b`
  (`git -C /home/user/wt/c12 show c4a70d53b:<path>` shows a file as it
  compiled).

## The reference

The reference worker has finished `ts`. Its changes are the model for
yours:

```
git -C /home/user/wt/c4 diff -- ts/project/.sdk/tm/ts ts/project/.sdk/src/cmp/ts
```

and `$S/shapes-ref/STATE.md` says, per suite, what the one slot function
is, how a block says what it left out, and what the mock does. Read the
whole diff before you write anything. Then read swift's counterparts whole:

- the codec suite: `tm/swift/Tests/ProjectNameSDKTests/CodecTest.swift`,
  and `src/cmp/swift/CodecEntities_swift.ts`, which generates the table of
  entities, handles and sessions the swift suites use (it is built from the
  generator's own `entitySlots`, so swift already has rule 1 wherever a
  suite asks that table rather than the config: find every place a suite
  reads raw binary points from the config instead);
- the binary suite: every file under
  `tm/swift/Tests/ProjectNameSDKTests/feature/binary/`;
- the clean sweep: `src/cmp/swift/TestClean_swift.ts` (its `binarySlots()`
  was changed on this branch to keep a slot only where the table answers a
  handle; check that against rule 1 for an entity with a named slot and an
  unnamed raw write);
- the mock: swift's `test` feature source (find `slotKind` or its
  equivalent under `tm/swift/Sources/ProjectNameSDK/feature/`);
- the generated entity test's file steps: `src/cmp/swift/TestEntity_swift.ts`
  (a step whose file is `via: "body"` goes through the operation with
  `$body`; check it does).

## Method

1. For each rule of the brief and the addendum, list where swift breaks it
   today, by file and line, with the shape that would fail (W, R, P, S, X,
   F1, F2, FF1, FF2: `shape/mkvariants.py`'s header describes them). You
   cannot run them, so reason from the reference's failures: the same
   assumption in swift is the same defect.
2. Port the reference's change for each, in swift. Rules of blind swift:
   - Use only constructs the file, or a neighbouring file of the same
     kind, already uses in code that compiled at `c4a70d53b`. Copy the form
     of an existing line of the same shape.
   - Give the type checker nothing hard: no long `+` chains (interpolate),
     no mixed-literal ternaries without an annotation, an explicit type on
     every new closure and every empty literal.
   - Every new name resolves: check each identifier you write against its
     declaration (file and line) and keep that list in your report.
   - `XCTSkip` for a test that has nothing to drive, with the same wording
     as the reference's printed line; a counted line still prints.
   - Text that the generator substitutes (`ProjectName`, `${Name}` in a
     component) stays as the file already writes it.
3. Check structure: `python3 $S/swiftcheck/balance.py <dir>` over a
   generated SDK's `Sources` and `Tests`
   (`node $S/gen-binary-sdk.js /home/user/wt/c12/ts swift $S/shapes-swift/gen test,log,binary digest,fs,stream,resume,session-tus,session-rufh`
   after `cd /home/user/wt/c12/ts && PATH=/opt/node24/bin:$PATH npm run build`);
   `python3 $S/swiftcheck/names.py` if its header says it applies. Generate
   also for one other shape with
   `node $S/gen-model-sdk.js` (its header says how; the shapes' text is in
   `mkvariants.py`) and read the generated `CodecEntities.swift` and
   `CleanTest.swift` for that shape: the generated text must be valid
   swift when an SDK has no slot, no session, or only one of them (an empty
   table literal needs its type).
4. `make comments` from `/home/user/wt/c12` passes.

## Report

RESULT; per rule, where swift broke it and what you changed (file, line);
COMPILE-RISKS (every construct you could not find compiled elsewhere, with
the fallback you would use if it fails); RUN-RISKS (what may behave
differently when it first runs, with the case that would show it); the
identifier list; anything you left alone and why; QUESTIONS. Keep
`$S/shapes-swift/STATE.md` and `PROGRESS.txt` as the main brief says.
