# shapes-swift STATE (worktree /home/user/wt/c12, branch swift-blind, no toolchain: by reading)
DONE (uncommitted):
- mock: tm/swift/Sources/ProjectNameSDK/feature/TestFeature.swift testUnnamedRead + testSlotKind(point, opname, loads) (rule 1); caller passes config entity.<e>.op.load.points
- codec: CodecTest.swift needs/needsData/rawBinary/slotReads/isSlotWrite; plain raw binary body sent through its op; offline plain-body case in storeCases; origins skip lines + XCTSkip; core read zero line
- binary: BinaryTest.swift needs (rule 3), slots() rule 1 (update>patch>create), skipWithoutSlot(block) + lacking + noRead + noSlotAtAll, B10 answers the record, session block via lacking
- clean: TestClean_swift.ts pointMatch, rawBinary, binarySlots rule 1 (+ handle check kept), capability skip lines
- swift has NO file-flow lane; TestEntity_swift emits no file steps
VERIFIED: npm run build ok; generated L (gen), P S X W R (g*) -> balance.py 0 problems; names.py only system names; make comments clean
Next: report (done when handed back)
