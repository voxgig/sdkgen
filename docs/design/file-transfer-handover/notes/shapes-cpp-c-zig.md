# shapes-e STATE
targets: cpp, c, zig (in order). worktree /home/user/wt/c9
NOTE: ts/node_modules relinked to /home/user/wt/codecs/ts/node_modules (was sdkgen's, jostraca 0.42 broke lanes); rebuilt.
NOTE: use $E/matrix-e.sh (matrix.sh + injects suite stdout into logs as "=====SUITE-OUT").
NOTE: do NOT edit tm/ or build while a BEFORE matrix runs; drafts live in $E/draft/.
done: CPP DONE (after-cpp.txt + it/ X: all PASS/LANE-ONLY explained, L counts identical, FF1/FF2/L flow PASS, trim PASS); codec_test.cpp draft (isSlot via binarySlots(), params+exist, plain raw binary via $body) in draft/
C DONE too (after-c.txt, it/c.X: PASS/LANE-ONLY; L same; flows PASS; trim PASS). doing: zig before matrix (pid 22718, orphan bg) -> before-zig.txt; next apply zig drafts
next: ALSO shapes F1 F2 (coordinator addition; regenerate matrix-e.sh from new matrix.sh) ; apply drafts, build, iterate per cell; then c, zig
files touched: none in worktree yet; ALL drafts in draft/: codec_test.cpp binary_test.cpp TestClean_cpp.ts test.hpp(cpp mock) | codec_test.c binary_test.c TestClean_c.ts test.c(c mock) | codec_test.zig test_binary.zig TestCodec_zig.ts TestClean_zig.ts store.zig test.zig
dest: tm/<t>/test/codec_test.cpp, tm/cpp/test/feature/binary/binary_test.cpp, src/cmp/cpp/TestClean_cpp.ts, tm/cpp/feature/test.hpp, tm/c/tests/codec_test.c, tm/c/tests/feature/binary/binary_test.c, src/cmp/c/TestClean_c.ts, tm/c/feature/test.c, tm/zig/test/codec_test.zig, tm/zig/test/feature/binary/test_binary.zig, src/cmp/zig/TestCodec_zig.ts, src/cmp/zig/TestClean_zig.ts, tm/zig/feature/test/store.zig, tm/zig/feature/test.zig
QUESTION: shape P has no codec suite at all (codecsUsed ignores a raw request body) -> codec P = NONE
BASELINE L cpp (before): codec ran 37; origins refused 4 followed 2 leaked 0; binary ran 89, store 23, hardening 39, transport 8, resume 14, session 62; clean swept 844, content 445, response 342, capability 817 (all 0 fail/leak)
ADDENDUM-2 (shape/ADDENDUM-2.md): flow lane FF1 FF2 L (cpp, c; not zig); fix test-feature mock slotKind (rule 1) in cpp test.hpp, c test.c, zig store.zig+test.zig -> drafts done; plus a store case "plain raw body answers a record in test mode" in each binary suite (TODO).
Use $E/matrix-e2.sh (new matrix.sh + inject) after before run ends.
BASELINE L c (before): codec ran 32; origins refused 2 followed 2 leaked 0; binary ran 89, store 22, hardening 39, transport 8, resume 14, session 62; clean swept 766, content 475, response 363, capability 871
BASELINE L zig (before): codec ran 15, core read ran 5; origins refused 4 followed 2 leaked 0; binary ran 101, store 20, hardening 39, transport 8, resume 14, session 62; clean swept 414, content 244, response 192, capability 444

ZIG: applied + session.zig split (SDK defect: session-only SDK imports trimmed handle.zig; S before = compile error). it/ X binary+codec PASS, S binary LANE-ONLY(session 62). after-zig running.
WORDING.md applied (d2/ drafts copied in): reference lines; plain raw-body test-mode case MOVED to codec suites (reference parity), store skipped when no read slot. Rerunning final matrices -> final/ (final-<t>.txt).
