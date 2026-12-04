# shapes-ref STATE (worker shapes-ref, worktree /home/user/wt/c4, targets ts js)
BEFORE: ts W..X from $S/shape/try-ts; ts F1/F2 from coordinator; js W..X in before-js.txt; js F in before-js-F.txt;
  flow+corpus both targets in before-{ts,js}-{flow,corpus}.txt; L counted lines in beforeL/*.run (ts=js: codec 20, origins 2/2/0;
  binary 85, store 18, resume 14, session 62, hardening 43, transport 8; clean swept 1747, content 4356, response 567, capability 1299;
  corpus feature.binary 14 of 14; flow 14 pass 2 skipped)
mx.sh = matrix.sh + RUNLOG (<log>.run) + KEEP + TMPDIR=$R/tmp
All edits (ts+js) now in worktree: codec.test, Binary.test, TestClean_<t>, TestFeature (mock slotKind rule 1), codec plain-body offline case.
Doing: build + iterate ts cells
Next: ts matrix all lanes; js matrix; README check; P question; make comments
DONE ts clean Tue Dec  1 13:35:34 UTC 2026
  Slot function: binarySlots() in ts/project/.sdk/src/cmp/ts/TestClean_ts.ts (rule 1: read = load raw binary; write = raw binary by $action, or unnamed only beside an unnamed read; no 'has binary()' check). pointMatch(point) = args.params + select.exist ('p1'), the one helper for match/data.
  Nothing to drive: prints 'clean: capability skipped, this SDK declares no binary slot' and 'clean: capability swept 0 surface(s), 0 leak(s)'. Error keys carry the accessor.
DONE ts mock Tue Dec  1 13:35:34 UTC 2026
  tm/ts/src/feature/test/TestFeature.ts slotKind(point, opname, loads): 'write' only when the raw binary body is named by $action or the entity's load points have an unnamed raw binary read; else the point falls through to the plain create/update/patch record answer (recordOf drops $body, so bytes are not kept). Caller passes struct.getpath(ctx.config, ['entity', op.entity, 'op', 'load', 'points']) || [].
  Case of its own: codec.test.ts storeCases '<entity>.<op>: a plain raw binary body answers a record offline' (FAILS before: F2 'create: request: 404: Not found'; X update writes the unnamed slot).
DONE ts codec Tue Dec  1 13:35:34 UTC 2026
  tm/ts/test/codec.test.ts: slotsOf(ename) (rule 1), isSlotWrite(ename, point), needs(point) -> {match, data} (parts + args.params + select.exist, data adds $action). Plain raw binary body: '<label> sends a raw binary body through its operation' = ent[op]({...data, $body: client.binary.bytes(...)}), checks arrived bytes and content-type.
  Origins: ORIGINS/ORIGINS_LACK at module level: prints 'binary: origins has no read slot to follow' / 'no write slot to refuse', or 'binary: origins skipped, this SDK declares no binary slot' + zero counted line.
DONE ts binary Tue Dec  1 13:39:23 UTC 2026
  tm/ts/test/feature/binary/Binary.test.ts: slots() applies rule 1 (unnamed write only beside unnamed read; write op chosen update>patch>create like entitySlots); needs(point) -> {match,data} replaces params()/select everywhere; handle() primes data+match from needs.
  lacking(block, why) prints 'binary: <block> skipped, <why>' and 'binary: <block> ran 0 case(s), 0 failed' and returns the skip reason; describes use skip: SKIP || lacking(...). READ / ANY / sessions() decide. NO_SLOT also prints zero counted lines for every block.
  H22 B10's scripted 200 answers the record (needs(write.point).match), so the second put still has the selector's fields.
DONE js clean/mock/codec/binary Tue Dec  1 14:11:22 UTC 2026: same shapes as ts (files tm/js/test/codec.test.js, tm/js/test/feature/binary/Binary.test.js, src/cmp/js/TestClean_js.ts, tm/js/src/feature/test/TestFeature.js); js matrix no SUITE-FAIL, L counts unchanged
Verified: ts+js full matrix no SUITE-FAIL (after-ts.txt, after-js.txt), L counts identical, ts+js trim PASS, ts README lane (zz-tsreadme via mkts-readme.py) PASS for W R X F1, P send evidence ($R/pq/send.js -> PUT /memo/m1 application/pdf bytes arrive).
Remaining: generate.test/cleancoverage unit run, then report.
FINISHED Tue Dec  1 14:40:29 UTC 2026: all verified; unit tests feature/media/ownidfield/testfeature/readme/cleancoverage pass; generate 'every target generates' (+file points) pass; make comments clean.

## FILEVAR task (W-FILEVAR-TASK.md), on top of snapshot 28e3df91a
Doing: applied filevar-helper.patch; read fileexample_ts/js
DONE ts filevar Tue Dec  1 14:49:36 UTC 2026
  Constant LOCALS = ['client', 'content', 'err', 'handle', 'head', 'info', 'token'] at the top of ts/project/.sdk/src/cmp/ts/fileexample_ts.ts (comment: the names the file examples declare beside the entity's own variable).
  The entity's variable is taken once, in fileLang(): const eVar = fileExampleVarName(ent.name, target.name, LOCALS); every block (read, write, resume, the handle prose, sessionExample via its eVar argument) uses eVar.
  Proof: ts README lane variant zz-tsfv.js (mkts-fv.py, exprs in fv/exprs.sh): E1 artwork->content, episode->handle; E2 upload session ->token. BEFORE fail (TS2451 'handle' redeclared; TS2448 'token' used before its declaration), AFTER pass. Lanes' models: whole generated ts/js trees byte-identical before/after.
DONE js filevar Tue Dec  1 14:49:36 UTC 2026: same constant and call in src/cmp/js/fileexample_js.ts; blocks run by hand (fv/runjs.js).
