import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A move or a return never puts old words over a change its Mac had not
/// seen** (recorded, not guessed, plan 1; `test_doorActs` seeds 11002 and
/// 11007, reduced). Mac A merges B's typing into Two, then takes Two back
/// to its earlier words by a checkpoint revert or a rewind. B, not having
/// A's restore, moves Two (cut and paste) or returns it (⌘Z of a deletion,
/// the safety net's Restore, Recovered History's Restore). B's line
/// restates the words B last saw beside a `restored` mark. The paragraph
/// comes back or moves; A's restore's words stand on both Macs and cold,
/// and nobody is told, because only A changed the words: as when A's
/// unseen change is typing (Task 5, C1), the control kept here.
///
/// Before the fix the fold read B's restatement as a second edit: B's old
/// words stood on both Macs and A's restored words waited in a "changed on
/// two devices" note.
@MainActor
final class ReturnOverAnUnseenRevertTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private static let book = "One.\n\nTwo.\n\nThree."
    private static let restored = ["One.", "Two.", "Three."]

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    enum Restore { case checkpointRevert, rewind }

    /// B types " [b]" in Two; A merges it, then takes Two back to "Two." by
    /// `restore`. B has not heard of the restore.
    private func restoredOnA(_ restore: Restore, prefix: String) async throws -> (SyncMac, SyncMac) {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: prefix)
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        try await a.flush()
        let pointer = try XCTUnwrap(a.doc.opLogSnapshot.map(\.opId).max())
        let at = "One.\n\nTwo.".utf16.count
        b.edit([CommittedEdit(range: at..<at, replacement: " [b]", act: .typing)], to: "One.\n\nTwo. [b]\n\nThree.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.page().map(\.text), ["One.", "Two. [b]", "Three."], "premise: A has B's typing")
        switch restore {
        case .checkpointRevert:
            _ = try await a.doc.revertToCheckpointUndoable(pointer: pointer, checkpointId: "ckpt-unseen",
                                                           undoManager: UndoManager())
        case .rewind:
            _ = try await a.doc.restoreToOp(opId: pointer)
        }
        try await a.flush()
        XCTAssertEqual(a.page().map(\.text), Self.restored, "premise: A's \(restore) took Two back")
        XCTAssertEqual(b.page().map(\.text), ["One.", "Two. [b]", "Three."], "premise: B has not seen it")
        return (a, b)
    }

    /// B cuts Two and pastes it back before Three, through the door.
    private func cutAndPasteTwo(_ b: SyncMac, words: String = "Two. [b]") {
        let marker = "cut-unseen"
        let start = "One.\n\n".utf16.count
        let two = words + "\n\n"
        let rest = "One.\n\nThree."
        b.edit([CommittedEdit(range: start..<(start + two.utf16.count), replacement: "", act: .cut(token: marker))],
               to: rest)
        b.edit([CommittedEdit(range: start..<start, replacement: two, act: .paste(token: marker))],
               to: "One.\n\n\(words)\n\nThree.")
    }

    /// B deletes Two through the door and flushes the deletion.
    private func deleteTwo(_ b: SyncMac, words: String = "Two. [b]") async throws {
        let start = "One.".utf16.count
        b.edit([CommittedEdit(range: start..<(start + "\n\n\(words)".utf16.count), replacement: "", act: .typing)],
               to: "One.\n\nThree.")
        try await b.flush()
        XCTAssertEqual(b.page().map(\.text), ["One.", "Three."], "premise: B deleted Two")
    }

    /// B's ⌘Z of its flushed deletion.
    private func undoTheDeletion(_ b: SyncMac, words: String = "Two. [b]") {
        let start = "One.".utf16.count
        b.edit([CommittedEdit(range: start..<start, replacement: "\n\n\(words)", act: .undo)],
               to: "One.\n\n\(words)\n\nThree.")
    }

    /// The Macs exchange both ways; then each page, each Mac's cold reopen
    /// and a cold derive of each log read `want`, Two keeps its id, and no
    /// note from Maugham is raised on either Mac.
    private func settleAndAssert(_ a: SyncMac, _ b: SyncMac, twoId: String, want: [String] = restored,
                                 file: StaticString = #filePath, line: UInt = #line) async throws {
        try await b.flush()
        try a.send(to: b); try b.send(to: a)
        try await a.merge(); try await b.merge()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), want, "\(mac.device): the page", file: file, line: line)
            XCTAssertEqual(mac.page().first { $0.text.hasPrefix("Two") }?.id, twoId, "\(mac.device): Two keeps its id",
                           file: file, line: line)
            XCTAssertEqual(mac.doc.maughamNotes().map(\.paragraphId), [], "\(mac.device): nobody is told",
                           file: file, line: line)
            let ops = try await mac.doc.opLog()
            let cold = Deriver.deriveWithSequenceFallback(ops: ops)
            XCTAssertEqual(cold.sequence.map { Deriver.visibleText(cold.paragraphs[$0] ?? "") }, want,
                           "\(mac.device): a cold derive", file: file, line: line)
            XCTAssertEqual(cold.replaced, [], "\(mac.device): no replaced version", file: file, line: line)
            try await mac.crash()
            XCTAssertEqual(mac.page().map(\.text), want, "\(mac.device): a cold reopen", file: file, line: line)
            XCTAssertEqual(mac.doc.maughamNotes().map(\.paragraphId), [], "\(mac.device): nobody is told, cold",
                           file: file, line: line)
        }
    }

    // MARK: - A move

    func test_aCutAndPasteOverAnUnseenRevertLeavesTheRevertsWords() async throws {
        let (a, b) = try await restoredOnA(.checkpointRevert, prefix: "unseen-revert-cut")
        let twoId = b.page()[1].id
        cutAndPasteTwo(b)
        try await settleAndAssert(a, b, twoId: twoId)
    }

    func test_aCutAndPasteOverAnUnseenRewindLeavesTheRewindsWords() async throws {
        let (a, b) = try await restoredOnA(.rewind, prefix: "unseen-rewind-cut")
        let twoId = b.page()[1].id
        cutAndPasteTwo(b)
        try await settleAndAssert(a, b, twoId: twoId)
    }

    /// A drag within the chapter is a delivery the editor cannot describe:
    /// the words decide (a counted fallback), and nothing is restated. Kept
    /// beside the cut and paste; it was right before the fix.
    func test_aDragMoveOverAnUnseenRevertLeavesTheRevertsWords() async throws {
        let (a, b) = try await restoredOnA(.checkpointRevert, prefix: "unseen-revert-drag")
        let twoId = b.page()[1].id
        b.doc.noteEditIdentity(.unreportableEdit, from: b.reporter)
        b.doc.setFullText("One.\n\nThree.\n\nTwo. [b]")
        XCTAssertEqual(b.page().map(\.id).last, twoId, "premise: the drag kept Two's id")
        try await settleAndAssert(a, b, twoId: twoId, want: ["One.", "Three.", "Two."])
    }

    /// Review M3: B's cut and paste is autosaved, not flushed, and B dies;
    /// the reopen's recovered line is the same restatement, held off alike.
    func test_aCutAndPasteRecoveredAfterACrashLeavesTheRevertsWords() async throws {
        let (a, b) = try await restoredOnA(.checkpointRevert, prefix: "unseen-revert-cut-crash")
        let twoId = b.page()[1].id
        cutAndPasteTwo(b)
        try await b.doc.performAutosave()
        try await b.crash()
        XCTAssertEqual(b.page().map(\.text), ["One.", "Two. [b]", "Three."], "premise: B's move survived the crash")
        try await settleAndAssert(a, b, twoId: twoId)
    }

    // MARK: - A return

    func test_anUndoneDeletionOverAnUnseenRevertLeavesTheRevertsWords() async throws {
        let (a, b) = try await restoredOnA(.checkpointRevert, prefix: "unseen-revert-undo")
        let twoId = b.page()[1].id
        try await deleteTwo(b)
        undoTheDeletion(b)
        try await settleAndAssert(a, b, twoId: twoId)
    }

    func test_anUndoneDeletionOverAnUnseenRewindLeavesTheRewindsWords() async throws {
        let (a, b) = try await restoredOnA(.rewind, prefix: "unseen-rewind-undo")
        let twoId = b.page()[1].id
        try await deleteTwo(b)
        undoTheDeletion(b)
        try await settleAndAssert(a, b, twoId: twoId)
    }

    func test_theSafetyNetsRestoreOverAnUnseenRevertLeavesTheRevertsWords() async throws {
        let (a, b) = try await restoredOnA(.checkpointRevert, prefix: "unseen-revert-net")
        let (oneId, twoId) = (b.page()[0].id, b.page()[1].id)
        try await deleteTwo(b)
        let back = try await b.doc.restoreLostWords("Two. [b]", at: .after(oneId), asParagraph: twoId,
                                                    undoManager: nil)
        XCTAssertEqual(back, twoId, "premise: Restore brought Two back as itself")
        try await settleAndAssert(a, b, twoId: twoId)
    }

    func test_recoveredHistorysRestoreOverAnUnseenRevertLeavesTheRevertsWords() async throws {
        let (a, b) = try await restoredOnA(.checkpointRevert, prefix: "unseen-revert-recovered")
        let (oneId, twoId) = (b.page()[0].id, b.page()[1].id)
        try await deleteTwo(b)
        let orphan = RecoveredHistoryReport.Orphan(paragraphId: twoId, text: "Two. [b]",
                                                   recordedPredecessors: [oneId])
        let back = try await RecoveredHistorySheet.append(orphan, to: b.doc, postureNow: { nil })
        XCTAssertEqual(back, twoId, "premise: Recovered History brought Two back as itself")
        try await settleAndAssert(a, b, twoId: twoId)
    }

    // MARK: - Controls

    /// B saw the revert before moving Two: its move restates what it saw.
    func test_control_aCutAndPasteAfterSeeingTheRevertKeepsItsWords() async throws {
        let (a, b) = try await restoredOnA(.checkpointRevert, prefix: "unseen-revert-seen")
        try a.send(to: b)
        try await b.merge()
        XCTAssertEqual(b.page().map(\.text), Self.restored, "premise: B saw the revert")
        let twoId = b.page()[1].id
        cutAndPasteTwo(b, words: "Two.")
        try await settleAndAssert(a, b, twoId: twoId)
    }

    /// The typed precedent (Task 5 C1): A types over Two instead of
    /// restoring; B's ⌘Z return of Two, and B's move of it, unseen of that
    /// typing, leave A's words, untold.
    func test_control_aReturnOrAMoveOverAnUnseenTypedRevisionLeavesIt() async throws {
        for move in [false, true] {
            let rig = try await SyncRig.book(Self.book, macs: 2, prefix: "unseen-typed-\(move)")
            self.rig = rig
            let (a, b) = (rig.macs[0], rig.macs[1])
            let at = "One.\n\nTwo.".utf16.count
            a.edit([CommittedEdit(range: at..<at, replacement: " [a]", act: .typing)], to: "One.\n\nTwo. [a]\n\nThree.")
            try await a.flush()
            let twoId = b.page()[1].id
            if move {
                cutAndPasteTwo(b, words: "Two.")
            } else {
                try await deleteTwo(b, words: "Two.")
                undoTheDeletion(b, words: "Two.")
            }
            try await settleAndAssert(a, b, twoId: twoId, want: ["One.", "Two. [a]", "Three."])
            await rig.closeAll()
            self.rig = nil
        }
    }
}
