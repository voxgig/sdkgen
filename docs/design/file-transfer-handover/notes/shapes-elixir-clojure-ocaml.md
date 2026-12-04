# shapes-f STATE
targets: elixir, clojure, ocaml (in order). worktree /home/user/wt/c10
done: -
doing: elixir. BEFORE matrix running into $F/before (before.elixir.txt). NOTE matrix reads templates live, so cells after my edit (started ~13:20) may reflect SDK fix; S cells evidence = $S/shape/S.elixir.log (BinaryHandle undefined in session-only SDK).
SDK defect fixed (elixir): session-only SDK (no slot) trims codec/handle.ex, but feature/binary.ex + BinarySession.ex call BinaryHandle.run/options -> UndefinedFunctionError. Moved options->Transfer.call_options, run->Transfer.run_op (transfer.ex), handle delegates.
plan: one slot fn per suite = entity module binary_slots/0 (generated from entitySlots) + point lookup; one call-args helper (args.params + select.exist + $action).
next: codec_test.exs (rawsend P -> $body via op; origins/coreread use slot fn), binary_test.exs (BinaryTestSlots at top, all modules use it), TestClean_elixir.ts binary_slots
files touched: tm/elixir/lib/projectname/{transfer.ex,codec/handle.ex,feature/binary.ex,feature/binary/BinarySession.ex}
SDK defect 2 (elixir): W shape (raw write only, no raw response) trims codec/raw.ex but utility.ex read_within calls Codec.Raw.max_buffer -> UndefinedFunctionError (log $F/before/elixir.W.codec.log). Moved max_buffer to Transfer; raw delegates.
COORDINATOR: shapes F1 F2 added to matrix, done includes them. Run BEFORE F1 F2 for each target too (test templates still original in worktree; edited copies in $F/work/).
Test edits drafted in $F/work/{codec_test.exs,binary_test.exs} — copy into tm/elixir/test after BEFORE finishes. TestClean_elixir.ts already edited in worktree (not built yet).
clojure drafts in $F/workclj: codec_test.clj, binary_test.clj (handle lazily resolved; run always runs blocks with skip lines), test_runner.clj (runs binary suite without handle.clj), TestClean_clojure.ts. Copy in only AFTER clojure BEFORE matrix.
ocaml drafts in $F/workml: codec_test.ml (slot_of, params+exist, plain bytes via run_op ~sources raw_body_key, store offline per point), binary_test.ml (entitySlots in slots(), params+exist, main rewritten with skip lines), TestClean_ocaml.ts (params+exist).
ADDENDUM-2 ($S/shape/ADDENDUM-2.md): flow lane, shapes FF1 FF2 L; fix test-feature mock slot rule per target + case "a create with a plain raw body answers a record in test mode".
 elixir mock fixed in worktree: tm/elixir/lib/projectname/feature/test.ex slot_kind(point, op, config, entname) + unnamed_read?. Case drafted in $F/work/binary_test.exs module BinaryPlainBodyTest.
BEFORE still owed per target: F1 F2 (codec binary clean) and FF1 FF2 L (flow). elixir mock fix already in, so elixir FF BEFORE will be post-fix: use reference evidence + run FF2 with git stash? NO stash. -> note in report.
elixir lib fixes PARKED in $F/worklib (restored originals in worktree at ~14:05 for true BEFORE of remaining cells + F1 F2 + flow). Copy back after chain b62joj1hk writes CHAIN-DONE to before.elixir.txt.
mock drafts: $F/workclj/features.clj, $F/workml/sdk_features.ml
[~13:55] elixir BEFORE complete: $F/before.elixir.table; L counts $F/counts/elixir.before.*.lines. All elixir changes now IN worktree + built. Iterating: cell.sh -> $F/it/
[~14:10] elixir AFTER chain running (btxtdynns): mx.sh (teeing matrix copy) -> $F/after.elixir.txt, logs+.out in $F/after; then flow, trim; CHAIN-DONE marker. DO NOT edit elixir tm while it runs.
 iterated: X binary/codec/clean PASS, S binary LANE-ONLY (session 58 ran), F2 binary LANE-ONLY, FF2 flow PASS.
next after: elixir warning lane `elixir: an entity with any set of operations compiles without a warning`; check lib warnings in after/*.out; make comments; then clojure BEFORE (mx.sh with original clojure tm, includes F1 F2 + flow) + L counts, then apply $F/workclj.
NOTE: rerun W codec after chain (origins explanation line added ~14:20)
NOTE: rerun S binary + X binary after chain (@puts inlined ~14:45)
[~15:00] elixir AFTER done: $F/after.elixir.txt (no SUITE-FAIL; LANE-ONLY W codec/binary, R binary, P binary, S binary, F2 codec/binary all explained), flow FF1 FF2 L PASS, trim PASS, L counts identical. make comments clean. Rerunning S/X binary + warning lane (bnbup4862) -> $F/it/.
NEXT: clojure BEFORE: mx.sh clojure $F/before "L W R P S X F1 F2" "codec binary clean" + "FF1 FF2 L" flow + L counts (cell.sh L codec/binary/clean -> counts/clojure.before.*). Then copy $F/workclj files in.
[~15:40] clojure BEFORE done: $F/before.clojure.txt; L counts counts/clojure.before.*. Defect found: gentest (Test_clojure.ts) requires sdk.codec.handle in an SDK with a file flow but no slot (FF2, F2 binary) -> fixed (require only with slots). All clojure drafts applied + built. Iterating cells (bm5gpysr1).
[~16:00] clojure AFTER chain running (baydyzce9) -> after.clojure.txt. Next: ocaml BEFORE then apply workml (codec_test.ml binary_test.ml TestClean_ocaml.ts sdk_features.ml)
[~16:30] COORDINATOR WORDING.md ($S/shape/WORDING.md): applied to elixir (binary/codec/TestClean) + clojure (binary/codec/TestClean) in worktree + ocaml drafts. Plain-body case MOVED to codec store cases ("<e>.<op>: a plain raw binary body answers a record offline", as reference), binary plain-body blocks removed.
Clojure AFTER run was stopped (obsolete). Next: build; elixir rerun codec+binary all shapes (after2); clojure full AFTER; ocaml.
[~16:45] chain bhr76o37l: elixir after2 (codec+binary all shapes, S clean) -> after2.elixir.txt; then clojure full AFTER -> after.clojure.txt (+flow, trim). 2h limit: restart remainder if killed.
[~17:45] elixir after2 done: no SUITE-FAIL, L counts same, no wording lines in L. TODO final: rerun elixir L clean (TestClean wording in no-slot path).
[~17:50] COORDINATOR: ocaml handed off (OCAML-HANDOFF.md). Only elixir + clojure remain.
