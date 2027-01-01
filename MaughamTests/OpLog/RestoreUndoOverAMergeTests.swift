import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A restore's ⌘Z and ⇧⌘Z over a merge** (#174 R6, R7).
///
/// R6: `restoreToOpUndoable` takes the tip its ⌘Z returns to. Taken before
/// its first flush, a merge already in flight when the writer pressed
/// Restore landed inside that flush's wait, after the tip: the ⌘Z then
/// restored a prefix without the other device's lines, and took their words
/// off the page for every device (claim M4-RW-011). The tip is taken after
/// the flush now.
///
/// R7: the safety net's Restore, undone, and a merge brings the same words
/// back as a new paragraph at the end (the one merge that keeps the redo
/// stack). ⇧⌘Z then does nothing and says nothing: the words stand once.
@MainActor
final class RestoreUndoOverAMergeTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    /// The rewind is pressed while a merge of B's lines is in its derive.
    /// The press is a separate task, never awaited inside the seam (that
    /// would wait `mergeWaitBound` for the very merge awaiting it).
    func test_theUndoOfARestorePressedDuringAMergeKeepsTheMergedWords() async throws {
        try await pressDuringAMerge { doc, target, um in
            try await doc.restoreToOpUndoable(opId: target, undoManager: um)
        }
    }

    /// The checkpoint revert takes its tip after its flush already; pinned
    /// with the same press.
    func test_theUndoOfACheckpointRevertPressedDuringAMergeKeepsTheMergedWords() async throws {
        try await pressDuringAMerge { doc, target, um in
            try await doc.revertToCheckpointUndoable(pointer: target, checkpointId: "ckpt-1", undoManager: um)
        }
    }

    private func pressDuringAMerge(
        _ restore: @escaping @MainActor (Document, String, UndoManager) async throws -> RewindRestoreResult
    ) async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", macs: 2, prefix: "restore-undo-merge")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let target = try XCTUnwrap(a.doc.opLogSnapshot.last).opId
        a.type("Alpha.", "Alpha, typed on A.")
        try await a.flush()
        let tipBeforeTheMerge = try XCTUnwrap(a.doc.currentFoldBasis)
        b.type("Gamma.", "Gamma, from B.\n\nDelta, from B.")
        try await b.flush()
        try b.send(to: a)

        let um = UndoManager()
        var press: Task<RewindRestoreResult, Error>?
        var pressedDuringTheMerge = false
        a.doc.mergeDeriveDidReturnForTesting = {
            guard press == nil else { return }
            press = Task { @MainActor in
                pressedDuringTheMerge = a.doc.mergesInFlight > 0
                return try await restore(a.doc, target, um)
            }
            await self.parks(a.doc)   // in the flush's wait for this merge
        }
        try await a.merge()
        a.doc.mergeDeriveDidReturnForTesting = nil
        _ = try await XCTUnwrap(press).value

        XCTAssertTrue(pressedDuringTheMerge, "premise: Restore was pressed while the merge was in flight")
        let merged = a.doc.opLogSnapshot.filter { $0.device == b.device }.map(\.opId)
        XCTAssertFalse(merged.isEmpty, "premise: B's lines are in A's mirror")
        XCTAssertTrue(merged.allSatisfy { $0 > tipBeforeTheMerge },
                      "premise: B's lines sort after the tip A had before the merge")
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "premise: rewound")

        um.undo()
        await a.doc.awaitPendingUndoWork()

        let expected = ["Alpha, typed on A.", "Beta.", "Gamma, from B.", "Delta, from B."]
        XCTAssertEqual(a.page().map(\.text), expected,
                       "⌘Z returns to the page as it was at the press, B's merged words included")
        let cold = try await a.logged()
        XCTAssertEqual(cold, expected.joined(separator: "\n\n"), "and a cold derive agrees")
    }

    /// Returns once somebody waits on `doc`'s merge.
    private func parks(_ doc: Document, line: UInt = #line) async {
        for _ in 0..<1_000_000 {
            guard !doc.isWaitingOnAMerge else { return }
            await Task.yield()
        }
        XCTFail("premise: it waits for the merge", line: line)
    }

    /// **An editor pass while the press waits for a merge costs nothing**: the
    /// stack is cleared and the apply flagged in the turn that restores, never
    /// before the wait, where the pass spends the flag and the apply then wipes
    /// the ⌘Z just registered. Disable experiment: clear and flag before
    /// `restoreToOp` (or `revertToCheckpoint`) and both are gone.
    func test_anEditorPassWhileARestoreWaitsLeavesItsUndo() async throws {
        for restore in [historyRestore, checkpointRevert] {
            try await pressedDuringAMerge(restore) { a, um in
                XCTAssertTrue(um.canUndo, "the writer's own undo stands while nothing is restored")
                XCTAssertFalse(a.doc.consumeUndoCoherentApplyFlag(), "nothing is flagged while it waits")
            } after: { a, um in
                XCTAssertTrue(a.doc.consumeUndoCoherentApplyFlag(), "the restore's apply keeps the stack")
                um.undo()
                await a.doc.awaitPendingUndoWork()
                XCTAssertEqual(a.page().map(\.text), ["Alpha, typed on A.", "Beta.", "Gamma, from B.", "Delta, from B."])
                XCTAssertFalse(um.canUndo, "the undo before the restore is gone with the text it was for")
            }
        }
    }

    /// The wait gives up on a merge that then lands over the restore: ⌘Z finds
    /// words the restore did not leave, and takes none of them off the page.
    func test_theUndoOfARestoreThatGaveUpOnAMergeKeepsTheMergedWords() async throws {
        for restore in [historyRestore, checkpointRevert] {
            try await pressedDuringAMerge(restore, givingUp: .all) { _, _ in } after: { a, um in
                XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma, from B.", "Delta, from B."], "premise")
                let said = await self.notices {
                    um.undo()
                    await a.doc.awaitPendingUndoWork()
                }
                XCTAssertEqual(said, [self.drifted])
                XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma, from B.", "Delta, from B."])
            }
        }
    }

    /// The restore is written, its first wait given up, and the merge lands
    /// while the notes after it wait again: what the ⌘Z expects is the page the
    /// restore left, not the one the merge made of it. Disable experiment: take
    /// it in `registerRestoreUndo`, from the page then, and ⌘Z takes B's words
    /// off the page for every device.
    func test_theUndoOfARestoreWhoseNotesWaitedOutTheMergeKeepsTheMergedWords() async throws {
        for restore in [historyRestore, checkpointRevert] {
            try await pressedDuringAMerge(restore, givingUp: .theFirst) { _, _ in } after: { a, um in
                let merged = ["Alpha.", "Beta.", "Gamma, from B.", "Delta, from B."]
                XCTAssertEqual(a.page().map(\.text), merged, "premise")
                let lines = a.restoreLines
                let said = await self.notices {
                    um.undo()
                    await a.doc.awaitPendingUndoWork()
                }
                XCTAssertEqual(said, [self.drifted])
                XCTAssertEqual(a.restoreLines, lines, "the undo wrote no restore")
                XCTAssertEqual(a.page().map(\.text), merged)
                let cold = try await a.logged()
                XCTAssertEqual(cold, merged.joined(separator: "\n\n"), "and a cold derive agrees")
            }
        }
    }

    /// Which of a restore's waits for the merge give up on it.
    private enum GivingUp { case none, theFirst, all }

    private func pressedDuringAMerge(
        _ restore: @escaping Restore, givingUp: GivingUp = .none,
        whileItWaits: @escaping @MainActor (SyncMac, UndoManager) -> Void,
        after: @MainActor (SyncMac, UndoManager) async throws -> Void
    ) async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", macs: 2, prefix: "restore-undo-merge")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let target = try XCTUnwrap(a.doc.opLogSnapshot.last).opId
        a.type("Alpha.", "Alpha, typed on A.")
        try await a.flush()
        b.type("Gamma.", "Gamma, from B.\n\nDelta, from B.")
        try await b.flush()
        try b.send(to: a)

        let um = UndoManager()
        um.groupsByEvent = false
        um.beginUndoGrouping()
        um.registerUndo(withTarget: self) { _ in }
        um.endUndoGrouping()
        um.groupsByEvent = true
        if givingUp != .none { a.doc.mergeWaitBoundForTesting = .milliseconds(50) }
        let lines = a.restoreLines
        var press: Task<RewindRestoreResult, Error>?
        a.doc.mergeDeriveDidReturnForTesting = {
            guard press == nil else { return }
            press = Task { @MainActor in try await restore(a.doc, target, um) }
            await self.parks(a.doc)
            whileItWaits(a, um)
            switch givingUp {
            case .none: break
            case .all: _ = try? await press?.value
            case .theFirst:
                a.doc.mergeWaitBoundForTesting = nil   // read as each wait begins
                let waitsAgain = await RunLoopPump.until(deadline: 4) { a.restoreLines > lines && a.doc.isWaitingOnAMerge }
                XCTAssertTrue(waitsAgain, "premise: the restore is written, and waits again")
            }
        }
        try await a.merge()
        a.doc.mergeDeriveDidReturnForTesting = nil
        _ = try await XCTUnwrap(press).value
        try await after(a, um)
        await rig.closeAll()
        self.rig = nil
    }

    // MARK: - ⌘Z pressed while a merge is in flight (#177 U1)

    private typealias Restore = @MainActor (Document, String, UndoManager) async throws -> RewindRestoreResult

    private let historyRestore: Restore = { doc, target, um in
        try await doc.restoreToOpUndoable(opId: target, undoManager: um)
    }
    private let checkpointRevert: Restore = { doc, target, um in
        try await doc.revertToCheckpointUndoable(pointer: target, checkpointId: "ckpt-1", undoManager: um)
    }

    /// What a declined ⌘Z of either restore says.
    private let drifted = "Couldn't undo the restore — the document has changed since. History Rewind can take you back."

    private func notices(during body: () async throws -> Void) async rethrows -> [String] {
        var seen: [String] = []
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let m = note.userInfo?[MaughamEvent.noticeMessageKey] as? String { seen.append(m) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try await body()
        return seen
    }

    /// A restored on A, with B's lines sent to A's folder and not yet merged.
    private func restoredOnA_withBsLinesWaiting(
        _ restore: Restore, _ um: UndoManager
    ) async throws -> (a: SyncMac, b: SyncMac) {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", macs: 2, prefix: "restore-undo-merge")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let target = try XCTUnwrap(a.doc.opLogSnapshot.last).opId
        a.type("Alpha.", "Alpha, typed on A.")
        try await a.flush()
        _ = try await restore(a.doc, target, um)
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "premise: restored")
        _ = a.doc.consumeUndoCoherentApplyFlag()   // the editor's next pass takes the restore in
        b.type("Gamma.", "Gamma, from B.\n\nDelta, from B.")
        try await b.flush()
        try b.send(to: a)
        return (a, b)
    }

    func test_undoOfARestorePressedWhileAMergeIsInFlightKeepsTheMergedWords() async throws {
        try await pressUndoDuringAMerge(historyRestore)
    }

    func test_undoOfACheckpointRevertPressedWhileAMergeIsInFlightKeepsTheMergedWords() async throws {
        try await pressUndoDuringAMerge(checkpointRevert)
    }

    /// ⌘Z waits for the merge, and only then asks whether the page is still
    /// the one the restore left: it is not, so nothing is written and the
    /// writer is told.
    private func pressUndoDuringAMerge(_ restore: Restore) async throws {
        let um = UndoManager()
        let (a, _) = try await restoredOnA_withBsLinesWaiting(restore, um)
        var pressed = false
        var restoreLines = 0
        a.doc.mergeDeriveDidReturnForTesting = {
            guard !pressed else { return }
            pressed = a.doc.mergesInFlight > 0
            restoreLines = a.restoreLines
            um.undo()
            await self.parks(a.doc)   // the undo runs to its wait for this merge
        }
        let said = try await notices {
            try await a.merge()
            a.doc.mergeDeriveDidReturnForTesting = nil
            await a.doc.awaitPendingUndoWork()
        }

        XCTAssertTrue(pressed, "premise: ⌘Z was pressed while the merge was in flight")
        let expected = ["Alpha.", "Beta.", "Gamma, from B.", "Delta, from B."]
        XCTAssertEqual(a.page().map(\.text), expected, "the merged words stay on the page")
        let cold = try await a.logged()
        XCTAssertEqual(cold, expected.joined(separator: "\n\n"), "and a cold derive agrees")
        XCTAssertEqual(a.restoreLines, restoreLines, "the undo wrote no restore")
        XCTAssertEqual(said, [drifted], "and the writer is told why")
        XCTAssertFalse(a.doc.consumeUndoCoherentApplyFlag(),
                       "a declined undo leaves no apply flagged to keep the stack")
    }

    func test_undoOfARestoreOverAMergeThatOutlastsTheWaitWritesNothing() async throws {
        try await pressUndoOverAStuckMerge(historyRestore)
    }

    func test_undoOfACheckpointRevertOverAMergeThatOutlastsTheWaitWritesNothing() async throws {
        try await pressUndoOverAStuckMerge(checkpointRevert)
    }

    /// Every wait for a merge gives up in the end (`mergeWaitBound`). The page
    /// is then still the one the restore left, and the merge's lines are not
    /// in the mirror yet, so the undo declines on the merge itself.
    private func pressUndoOverAStuckMerge(_ restore: Restore) async throws {
        let um = UndoManager()
        let (a, _) = try await restoredOnA_withBsLinesWaiting(restore, um)
        a.doc.mergeWaitBoundForTesting = .zero
        var pressed = false
        var restoreLines = 0
        a.doc.mergeDeriveDidReturnForTesting = {
            guard !pressed else { return }
            restoreLines = a.restoreLines
            um.undo()
            await a.doc.awaitPendingUndoWork()   // gives up on this merge, which is waiting for it
            pressed = a.doc.mergesInFlight > 0
            XCTAssertEqual(a.restoreLines, restoreLines, "the undo wrote no restore under the merge")
        }
        let said = try await notices { try await a.merge() }
        a.doc.mergeDeriveDidReturnForTesting = nil

        XCTAssertTrue(pressed, "premise: the merge was still in flight when the undo ended")
        let expected = ["Alpha.", "Beta.", "Gamma, from B.", "Delta, from B."]
        XCTAssertEqual(a.page().map(\.text), expected, "the merge lands whole")
        let cold = try await a.logged()
        XCTAssertEqual(cold, expected.joined(separator: "\n\n"), "and a cold derive agrees")
        XCTAssertEqual(said, [drifted], "and the writer is told")
    }

    func test_redoOfARestorePressedWhileAMergeIsInFlight_itsUndoKeepsTheMergedWords() async throws {
        try await pressRedoDuringAMerge(historyRestore)
    }

    func test_redoOfACheckpointRevertPressedWhileAMergeIsInFlight_itsUndoKeepsTheMergedWords() async throws {
        try await pressRedoDuringAMerge(checkpointRevert)
    }

    /// ⇧⌘Z is the forward restore again, so it goes back to its moment
    /// whatever arrived; its own ⌘Z returns the merged words.
    private func pressRedoDuringAMerge(_ restore: Restore) async throws {
        let um = UndoManager()
        let (a, _) = try await restoredOnA_withBsLinesWaiting(restore, um)
        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.page().map(\.text), ["Alpha, typed on A.", "Beta.", "Gamma."], "premise: undone")
        var pressed = false
        a.doc.mergeDeriveDidReturnForTesting = {
            guard !pressed else { return }
            pressed = a.doc.mergesInFlight > 0
            um.redo()
            await self.parks(a.doc)
        }
        try await a.merge()
        a.doc.mergeDeriveDidReturnForTesting = nil
        await a.doc.awaitPendingUndoWork()
        XCTAssertTrue(pressed, "premise: ⇧⌘Z was pressed while the merge was in flight")
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "premise: restored again")

        um.undo()
        await a.doc.awaitPendingUndoWork()

        let expected = ["Alpha, typed on A.", "Beta.", "Gamma, from B.", "Delta, from B."]
        XCTAssertEqual(a.page().map(\.text), expected, "⌘Z returns the merged words")
        let cold = try await a.logged()
        XCTAssertEqual(cold, expected.joined(separator: "\n\n"), "and a cold derive agrees")
    }

    /// The compensating restore cannot be written: the page stays as the
    /// restore left it, and the writer, who pressed ⌘Z, is told.
    func test_undoOfARestoreThatCannotBeSavedIsTold() async throws {
        struct DiskFull: Error {}
        let um = UndoManager()
        let (a, _) = try await restoredOnA_withBsLinesWaiting(historyRestore, um)
        a.doc.opStore.appendFailureForTesting = DiskFull()
        let said = await notices {
            um.undo()
            await a.doc.awaitPendingUndoWork()
        }
        a.doc.opStore.appendFailureForTesting = nil
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma."])
        XCTAssertEqual(said, ["Couldn't undo the restore — the change couldn't be saved."])
        XCTAssertFalse(a.doc.consumeUndoCoherentApplyFlag(), "no apply is left flagged to keep the stack")
    }

    /// The safety net's Restore (`restoreLostWords`), ⌘Z, then B's Mac sets
    /// the same words down at the end and A merges; ⇧⌘Z writes nothing.
    func test_theRedoOfARestoreWhereAMergeBroughtTheWordsBackDoesNothing() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", macs: 2, prefix: "restore-redo-standing")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        a.type("\n\nBeta.", "")
        try await a.flush()
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Gamma."], "premise: Beta deleted on A")
        try await rig.exchange(a, b)
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Gamma."], "premise: and on B")

        let um = UndoManager()
        try await a.doc.restoreLostWords("Beta.", at: .after(ids[0]), asParagraph: ids[1], undoManager: um)
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "premise: restored")
        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Gamma."], "premise: ⌘Z took it out")

        b.type("Gamma.", "Gamma.\n\nBeta.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Gamma.", "Beta."], "premise: the merge brought the words back")
        XCTAssertTrue(um.canRedo, "premise: the redo survived the merge")
        let lines = a.doc.opLogSnapshot.count

        um.redo()
        await a.doc.awaitPendingUndoWork()

        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Gamma.", "Beta."], "⇧⌘Z sets the words down no second time")
        XCTAssertEqual(a.doc.opLogSnapshot.count, lines, "and writes nothing")
        let cold = try await a.logged()
        XCTAssertEqual(cold, "Alpha.\n\nGamma.\n\nBeta.", "a cold derive agrees")
    }

    /// The safety net's Restore, B's Mac sets the same words down at the end
    /// and A merges, then ⌘Z and ⇧⌘Z: the redo puts its own paragraph back.
    /// The words B wrote stood before the ⌘Z, so they are no return of the
    /// restored ones (#177 U4).
    func test_theRedoOfARestoreWritesWhereTheSameWordsStoodBeforeItsUndo() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", macs: 2, prefix: "restore-redo-standing-before")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        a.type("\n\nBeta.", "")
        try await a.flush()
        try await rig.exchange(a, b)

        let um = UndoManager()
        try await a.doc.restoreLostWords("Beta.", at: .after(ids[0]), asParagraph: ids[1], undoManager: um)
        b.type("Gamma.", "Gamma.\n\nBeta.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        let both = ["Alpha.", "Beta.", "Gamma.", "Beta."]
        XCTAssertEqual(a.page().map(\.text), both, "premise: the restored words, and B's own")

        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Gamma.", "Beta."], "premise: ⌘Z took the restored one out")
        um.redo()
        await a.doc.awaitPendingUndoWork()

        XCTAssertEqual(a.page().map(\.text), both, "⇧⌘Z puts it back")
        let cold = try await a.logged()
        XCTAssertEqual(cold, both.joined(separator: "\n\n"), "a cold derive agrees")
    }
}

private extension SyncMac {
    /// The restore lines in this Mac's log.
    @MainActor var restoreLines: Int { doc.opLogSnapshot.filter { $0.kind == .checkpointRestore }.count }
}
