# shapes-c STATE
worktree /home/user/wt/c7 (a9454d4e6). targets java, kotlin, scala (scala: no scala-cli; scala3 3.7.3 jars in ~/.m2).
Tools: $D/run.sh <t> <shape L|W|R|P|S|X|F1|F2> <codec|binary|clean> generates+runs one suite (logs $D/runs/).
## done
- java BEFORE matrix complete: $D/before-java.txt ; L baselines: $D/runs-before-java-L-{codec,binary,clean}.txt
- java drafts COPIED into worktree + built (CodecTest, BinaryTest, TestFeature(mock fix), TestClean_java.ts)
- verified by run.sh: X codec/binary/clean PASS, P binary PASS (plain case), F2 binary PASS; failing-first F2 plain case: $D/failfirst-java-plain.log
## doing
- run.sh java W binary, S binary, F1 codec/binary, F2 codec (bg)
## next
- java AFTER matrix (all shapes, + flow FF1 FF2 L), compare L counts, trim lane
- kotlin: BEFORE matrix with original kotlin templates, then copy drafts from $D/draft (kotlin files) and build
- scala: compile by hand (scalac jars), drafts in $D/draft
## files touched (worktree): java 4 files (see git status)
## update
- java AFTER matrix complete ($D/after-java.txt): no SUITE-FAIL; L PASS; flow FF1 FF2 L PASS; trim PASS
- running: kotlin BEFORE (after-java.sh), then chain3 scala BEFORE (shim), then chain4: scala L baselines + java L after-counts + LANE-ONLY explanation runs ($D/runs-after-java-*.txt)
## update (WORDING.md + plain case moved)
- WORDING.md applied: java (worktree, built), kotlin+scala (drafts). Plain raw body case now in CODEC suite storeCases ('<e>.<op>: a plain raw binary body answers a record offline'), removed from binary suite (as reference p2).
- java AFTER matrix must be RE-RUN (codec+binary all shapes) after wording change: after-java.txt is pre-wording.
- NOTE: I ran npm run build during scala BEFORE matrix (~cell P/S); if a scala cell shows 'Cannot find module', rerun it.
