# shapes-b STATE
targets: php, perl, lua (in order). worktree /home/user/wt/c6
Shapes now: W R P S X F1 F2 (+L). matrix wrapper with suite-output dump: $B/mx.sh (+ dump.py); outputs <cell>.out
done: php BEFORE W..X (before.php.txt; logs in $B/before)
doing: waiting php BEFORE X; next run `bash $B/mx.sh /home/user/wt/c6 php $B/before "L F1 F2"` (L counts, F BEFORE)
drafts (NOT yet in worktree) in $B/work/{php,perl,lua}:
  php: BinaryTest found() via entity BINARY_SLOTS (reflection), params()+exist, store guard on read slot, missing() lines;
       CodecTest isSlot()/plain kind/origins provider sentinel/skip lines; TestClean_php.ts given()+table slots
  perl: binary entity_slots()+slots(), params+exist, NOSLOT w/ sessions; codec is_slot(), plain raw, origins skip lines
  lua: binary entity_slots()+slots(), params+exist, NO_SLOT prints, session block independent; codec is_slot(), plain raw, origins lines
  perl/lua TestClean NOT yet looked at
next: copy php drafts in, build, iterate php cells
UPDATE: php BEFORE complete: before.php.txt (L W R P S X), before2.php.txt (L F1 F2 with dumps), before3.php.txt (FF1 FF2 L flow); L counts in counts.before.php.txt (python3 $B/counts.py <dir> php)
ADDENDUM-2: test feature mock slotKind rule 1 (php TestFeature.php drafted; perl test_feature.pm, lua test_feature.lua drafted in work/) + a plain-body case in binary suite store block (php test_plain drafted)
NOW: php drafts copied into worktree; building; then run php matrix after (mx2.sh supports flow)
UPDATE: php fixes VERIFIED on X codec/binary/clean, FF2 flow (PASS). failing-first for mock: F2 binary with HEAD TestFeature -> test_plain 404. php AFTER full matrix running -> after.php.txt (MATRIX-DONE marker), dumps in $B/after
perl/lua: plain-body store cases added to drafts in work/ (plain_bodies/plain_cases)
PHP DONE (VERIFIED): after.php.txt no SUITE-FAIL; L counts same (counts.before/after.php.txt); phpunitspan 3/3; php binary trim pass.
NOW: perl BEFORE matrix -> before.perl.txt (mx3.sh, all shapes + L, then flow FF1 FF2 L) dumps in $B/pb
perl BEFORE done: before.perl.txt, counts.before.perl.txt. perl drafts copied into worktree; iterating perl cells (X codec/binary/clean, P binary, F1/F2, FF2 flow)
perl: failing cells pass (X codec/binary/clean, P/S binary, FF2 flow); failing-first F2 binary with HEAD mock -> 404. full AFTER running -> after.perl.txt dumps in pa
PERL DONE (VERIFIED): after.perl.txt no SUITE-FAIL, counts same, trim see trim.perl.log. NOW lua BEFORE -> before.lua.txt dumps lb
lua BEFORE done (before.lua.txt, counts.before.lua.txt); lua edits applied; iterating
WORDING.md applied (coordinator): binary suite skip lines per reference (lacking), plain-body case MOVED from binary suite to codec store cases (as reference), origins + clean capability wordings. Edited directly in worktree for php/perl/lua (work/ copies now stale).
NEXT: build; re-run codec/binary/clean for php, perl (all shapes+L) and full lua matrix; check skip lines absent in L; counts same.
FINAL RUNS: after.lua.txt (la), after2.php.txt (pa2), after2.perl.txt (pea2); FINAL-DONE marker in final.txt
