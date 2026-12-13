import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A checkpoint revert or a rewind that replaces words its Mac had not
/// seen tells** (the lead's ruling, 2026-12-13, on review I2 of the fold
/// guard). B types " [b]" in Two; A merges it; B types " [c]", which A has
/// not got; A reverts Two to the checkpoint's "Two.". The revert stands on
/// both Macs (RULING-74), and the words it replaced unseen, "Two. [b] [c]",
/// wait in a "changed on two devices" note (RULING-69, -70), as under a
/// Reopen & Revert: the restore line's `prior` is what A saw, and the fold
/// judges it as it judges a revert (`ParagraphMembership`'s told revert).
///
/// Before the fix the restore recorded nothing: " [c]" was overwritten and
/// nobody was told.
@MainActor
final class RestoreOverUnseenWordsTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private static let book = "One.\n\nTwo.\n\nThree."
    private static let restored = ["One.", "Two.", "Three."]

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    enum Restore { case checkpointRevert, rewind, wholeProject }

    private func book(_ prefix: String) async throws -> (SyncMac, SyncMac, pointer: String) {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: prefix)
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        try await a.flush()
        return (a, b, try XCTUnwrap(a.doc.opLogSnapshot.map(\.opId).max()))
    }

    /// B types `words` at the end of Two (whose text on B is `on`), through
    /// the door, and flushes.
    private func type(_ b: SyncMac, _ words: String, on: String) async throws {
        let at = "One.\n\n\(on)".utf16.count
        b.edit([CommittedEdit(range: at..<at, replacement: words, act: .typing)],
               to: "One.\n\n\(on)\(words)\n\nThree.")
        try await b.flush()
    }

    private func restore(_ restore: Restore, on a: SyncMac, to pointer: String) async throws {
        switch restore {
        case .checkpointRevert:
            _ = try await a.doc.revertToCheckpointUndoable(pointer: pointer, checkpointId: "ckpt-unseen",
                                                           undoManager: UndoManager())
        case .rewind:
            _ = try await a.doc.restoreToOp(opId: pointer)
        case .wholeProject:
            let store = try await DocumentStore.open(url: a.dir)
            let projectStore = try await ProjectStore.load(from: a.dir)
            projectStore.documentStore = store
            store.projectStore = projectStore
            store.register(document: a.doc, for: a.docPath)
            let picker = PartialRestorePicker(
                checkpoint: Checkpoint(
                    checkpointId: "ckpt-whole", label: "Then", labelSource: .user,
                    at: Date(), device: a.device, activeDoc: a.doc.docId,
                    docPointers: [a.doc.docId: pointer], manuscriptWordCount: 3),
                projectURL: a.dir, activeDocId: a.doc.docId, allDocIds: [a.doc.docId], figures: [],
                device: a.device, session: "s", docPaths: [a.doc.docId: a.docPath],
                documentStore: store, undoManager: nil, onComplete: {}, onCancel: {})
            let outcome = await picker.revert(.wholeProject)
            XCTAssertNotNil(outcome.result, "premise: the whole project reverted: \(outcome)")
        }
        try await a.flush()
    }

    /// The lead's case, up to A's restore: B has " [c]" that A has not seen.
    private func revertedOverUnseenTyping(_ how: Restore, prefix: String) async throws -> (SyncMac, SyncMac) {
        let (a, b, pointer) = try await book(prefix)
        try await type(b, " [b]", on: "Two.")
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.page()[1].text, "Two. [b]", "premise: A has B's first typing")
        try await type(b, " [c]", on: "Two. [b]")
        try await restore(how, on: a, to: pointer)
        XCTAssertEqual(a.page().map(\.text), Self.restored, "premise: A's \(how) took Two back")
        return (a, b)
    }

    /// The Macs exchange both ways; then each page, each Mac's cold reopen
    /// and a cold derive of each log read `want`, and each Mac's notes from
    /// Maugham are exactly `told` (a replaced version's offered words on
    /// Two, beside the standing words `want[1]`).
    private func settleAndAssert(_ a: SyncMac, _ b: SyncMac, want: [String] = restored, told: [String],
                                 file: StaticString = #filePath, line: UInt = #line) async throws {
        try await rig?.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), want, "\(mac.device): the page", file: file, line: line)
            assertNotes(mac, want: want, told: told, "", file: file, line: line)
            let ops = try await mac.doc.opLog()
            let cold = Deriver.deriveWithSequenceFallback(ops: ops)
            XCTAssertEqual(cold.sequence.map { Deriver.visibleText(cold.paragraphs[$0] ?? "") }, want,
                           "\(mac.device): a cold derive", file: file, line: line)
            XCTAssertEqual(cold.replaced.map { Deriver.visibleText($0.replacedText) }, told,
                           "\(mac.device): the cold derive's replaced versions", file: file, line: line)
            try await mac.crash()
            XCTAssertEqual(mac.page().map(\.text), want, "\(mac.device): a cold reopen", file: file, line: line)
            assertNotes(mac, want: want, told: told, ", cold", file: file, line: line)
        }
    }

    private func assertNotes(_ mac: SyncMac, want: [String], told: [String], _ when: String,
                             file: StaticString, line: UInt) {
        let notes = mac.doc.maughamNotes()
        XCTAssertEqual(notes.map(\.replacedText), told, "\(mac.device): the note's offered words\(when)",
                       file: file, line: line)
        let two = mac.page().first { $0.text.hasPrefix("Two") }?.id
        for note in notes {
            XCTAssertEqual(note.paragraphId, two, "\(mac.device): on Two\(when)", file: file, line: line)
            XCTAssertEqual(note.standingText, want[1], "\(mac.device): beside the revert's words\(when)",
                           file: file, line: line)
            XCTAssertTrue(note.canUseTheOther, "\(mac.device): Use The Other is offered\(when)",
                          file: file, line: line)
        }
    }

    // MARK: - Typed unseen

    func test_aCheckpointRevertOverUnseenTypingStandsAndTells() async throws {
        let (a, b) = try await revertedOverUnseenTyping(.checkpointRevert, prefix: "unseen-typing-revert")
        try await settleAndAssert(a, b, told: ["Two. [b] [c]"])
    }

    func test_aRewindOverUnseenTypingStandsAndTells() async throws {
        let (a, b) = try await revertedOverUnseenTyping(.rewind, prefix: "unseen-typing-rewind")
        try await settleAndAssert(a, b, told: ["Two. [b] [c]"])
    }

    func test_aWholeProjectRevertOverUnseenTypingStandsAndTells() async throws {
        let (a, b) = try await revertedOverUnseenTyping(.wholeProject, prefix: "unseen-typing-whole")
        try await settleAndAssert(a, b, told: ["Two. [b] [c]"])
    }

    /// Use The Other puts B's words back over the revert, having seen them:
    /// the note goes on both Macs and nothing loops (the settle's two quiet
    /// passes write nothing more).
    func test_useTheOtherOnTheRevertsNotePutsBsWordsBackAndEndsIt() async throws {
        let (a, b) = try await revertedOverUnseenTyping(.checkpointRevert, prefix: "unseen-typing-other")
        try await rig?.settle()
        let note = try XCTUnwrap(a.doc.maughamNotes().first, "premise: A is told")
        try await a.doc.useTheOther(noteId: note.id, undoManager: nil)
        try await settleAndAssert(a, b, want: ["One.", "Two. [b] [c]", "Three."], told: [])
        let lines = try await a.doc.opLog().count
        try await rig?.settle()
        let after = try await a.doc.opLog().count
        XCTAssertEqual(after, lines, "settled: nothing loops")
    }

    // MARK: - A paragraph the revert brings back

    /// A deletes Two after the checkpoint; B, unseen, types in Two (RULING-68
    /// keeps it, with B's words); A's revert brings Two back with the
    /// checkpoint's words, its `prior` the words A last saw. The revert
    /// stands and B's words wait in the note.
    func test_aRevertBringingBackAParagraphTypedInUnseenStandsAndTells() async throws {
        let (a, b, pointer) = try await book("unseen-departed-typed")
        let start = "One.".utf16.count
        a.edit([CommittedEdit(range: start..<(start + "\n\nTwo.".utf16.count), replacement: "", act: .typing)],
               to: "One.\n\nThree.")
        try await a.flush()
        try await type(b, " [c]", on: "Two.")
        try await restore(.checkpointRevert, on: a, to: pointer)
        XCTAssertEqual(a.page().map(\.text), Self.restored, "premise: Two came back on A")
        let line = try XCTUnwrap(a.doc.opLogSnapshot.last { $0.kind == .checkpointRestore })
        XCTAssertEqual(line.changes.first?.prior, "Two.", "the return's prior is what A last saw")
        try await settleAndAssert(a, b, told: ["Two. [c]"])
    }

    // MARK: - An unseen deletion: no words were replaced, nothing is told

    /// B deletes Two, unseen by A, which then reverts Two from the words B
    /// deleted to the checkpoint's: the deletion saw other words, so Two
    /// stands with the revert's (RULING-68), untold.
    func test_aRevertRewritingAParagraphDeletedUnseenBringsItBackUntold() async throws {
        let (a, b, pointer) = try await book("unseen-deletion-rewrites")
        try await type(b, " [b]", on: "Two.")
        try b.send(to: a)
        try await a.merge()
        let start = "One.".utf16.count
        b.edit([CommittedEdit(range: start..<(start + "\n\nTwo. [b]".utf16.count), replacement: "", act: .typing)],
               to: "One.\n\nThree.")
        try await b.flush()
        try await restore(.checkpointRevert, on: a, to: pointer)
        try await settleAndAssert(a, b, told: [])
    }

    /// Both Macs delete Two; A's revert brings it back: untold.
    func test_aRevertBringingBackAParagraphBothDeletedIsUntold() async throws {
        let (a, b, pointer) = try await book("unseen-deletion-both")
        let start = "One.".utf16.count
        for mac in [a, b] {
            mac.edit([CommittedEdit(range: start..<(start + "\n\nTwo.".utf16.count), replacement: "", act: .typing)],
                     to: "One.\n\nThree.")
            try await mac.flush()
        }
        try await restore(.checkpointRevert, on: a, to: pointer)
        try await settleAndAssert(a, b, told: [])
    }

    // MARK: - Controls

    /// A had seen every word it reverted: untold, as every ordinary revert.
    func test_control_aRevertOverSeenWordsIsUntold() async throws {
        for how in [Restore.checkpointRevert, .rewind] {
            let (a, b, pointer) = try await book("seen-words-\(how)")
            try await type(b, " [b]", on: "Two.")
            try await type(b, " [c]", on: "Two. [b]")
            try b.send(to: a)
            try await a.merge()
            try await restore(how, on: a, to: pointer)
            try await settleAndAssert(a, b, told: [])
            await rig?.closeAll()
            rig = nil
        }
    }

    /// **The opposite direction, TO BE RULED BY DENVER.** A's view already
    /// equals the checkpoint, so the revert writes nothing, and B's unseen
    /// typing stands on both Macs, untold. Today's behaviour, pinned
    /// unchanged by this round.
    func test_toBeRuledByDenver_aRevertThatWritesNothingLeavesBsUnseenTyping() async throws {
        let (a, b, pointer) = try await book("unseen-opposite")
        try await type(b, " [b]", on: "Two.")
        let before = a.doc.opLogSnapshot.filter { $0.kind == .checkpointRestore }.count
        try await restore(.checkpointRevert, on: a, to: pointer)
        XCTAssertEqual(a.doc.opLogSnapshot.filter { $0.kind == .checkpointRestore && !$0.changes.isEmpty }.count,
                       before, "premise: A's revert wrote no words")
        try await settleAndAssert(a, b, want: ["One.", "Two. [b]", "Three."], told: [])
    }
}
