# shapes-a STATE
targets go, py, rb (in order). worktree /home/user/wt/c5. env: source $A/env.sh
Coordinator added shapes F1 F2 (matrix runs them by default) - include in before/after.
## done (drafted, NOT yet verified)
- go: tm/go/test/feature/binary/{binary,hardening,session}_test.go, tm/go/test/codec_test.go, src/cmp/go/TestClean_go.ts
- py: tm/py/test/feature/binary/test_binary.py, tm/py/test/test_codec.py, src/cmp/py/TestClean_py.ts
- rb: tm/rb/test/feature/binary/binary_test.rb, tm/rb/test/codec_test.rb, src/cmp/rb/TestClean_rb.ts
  (slot rule = entitySlots; params incl args.params + select.exist; arm()/callArgs helpers;
   store skip line when no read slot; session skip+count lines; codec plain raw binary via $body; origins skip line)
- ADDENDUM-2 (flow lane FF1 FF2; test-feature mock rule 1): slotKind fixed in tm/go/feature/test_feature.go,
  tm/py/pkg/feature/test_feature.py, tm/rb/feature/test_feature.rb; store-block case for plain raw bodies
  (plainWrites/_plains/plains) in each binary suite
- counts: $SCRATCH/shapes-a/matrix-counts.sh (= matrix.sh + patchcounts.py -> <log>.counts)
- GO DONE+VERIFIED: after matrix $A/after.go.txt + after.go.flow.txt (no SUITE-FAIL; L counts == before2 counts;
  trim pass; W re-run $A/after2). Extra go fix: src/cmp/go/TestEntity_go.ts file-flow test unused at/context (build fail F1 F2 FF1 FF2).
  Mock-fix evidence: $A/nofix/go.FF2.flow.log (404 on create without fix).
## doing
- py BEFORE in base: $A/beforepy.txt (+flow) then py AFTER
- queued: before2 (L F1 F2 all lanes, counts) then before3 (L FF1 FF2 flow) in base
## next
- BEFORE F1 F2 for each target (in base copy)
- npm run build in c5 (components changed), then AFTER matrix per target
## files touched: above
- PY DONE+VERIFIED: $A/afterpy.txt, afterpy.flow.txt; R binary re-run $A/afterpy2 (H30 idle-timing flake seen in
  base L before too); L counts == $A/beforepyL; trim pass. Mock evidence: $A/beforepy/py.FF2.flow.log (404).
- rb: BEFORE in base -> $A/beforerb.txt, then AFTER
- RB DONE+VERIFIED: $A/afterrb.txt, afterrb.flow.txt; L counts == before; trim pass; codec W/R lines $A/codec3.
- origins "left out slot reads/writes" lines added to go/py/rb codec, verified $A/codec2 $A/codec3.
- GOCACHE and base copy deleted. ALL DONE; report sent.
## FOLLOW-UP (after snapshot commit 083cc6790)
- Task1 wording (WORDING.md): go/py/rb binary lacking()/NO_SLOT set, origins lines, clean capability lines; plain-body
  case MOVED from binary store block to codec suite (as reference). Verifying: $A/t1.<t>.txt, t1.<t>.L.txt
- Task2 filevar: LOCALS + fileExampleVarName in fileexample_{go,py,rb}.ts; helper patch applied.
  BEFORE $A/fv/before.txt (+py.D getattr), AFTER $A/fv/after.txt; docs identical ($A/fv/docs-before vs docs-after)
