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
            // Let the press run to its first real suspension: the flush's
            // wait for this merge.
            await Task.yield()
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
}
