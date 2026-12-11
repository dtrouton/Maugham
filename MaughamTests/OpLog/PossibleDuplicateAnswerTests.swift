import XCTest
@testable import MaughamCore
@testable import Maugham

/// Plan 5 Task 4 (RULING-72, Part 4): "This paragraph may appear twice." on
/// two devices, both at the words-only rule, and its two answers — Keep Both
/// (a stet naming the note) and Remove This One (an ordinary delete of the
/// copy, never its original) — with their ⌘Z, ⇧⌘Z and refusals.
@MainActor
final class PossibleDuplicateAnswerTests: XCTestCase {

    private var rig: SyncRig?

    override func setUp() async throws {
        Document.checksKeptNoteMemoForTesting = true
        Document.keptNoteMemoMismatchesForTesting = []
    }

    override func tearDown() async throws {
        XCTAssertEqual(Document.keptNoteMemoMismatchesForTesting, [],
                       "every kept note memo equals a cold derive")
        Document.checksKeptNoteMemoForTesting = false
        await rig?.closeAll()
        rig = nil
    }

    private static let copied = "Beta, typed on A."
    private static let original = "Beta, typed on A, and on."

    /// A types in Beta and autosaves without flushing, so the `.md` is ahead
    /// of its log; B gets that `.md` without the history and re-mints it. A
    /// types on and flushes: its Beta never showed the copied words, so the
    /// copy cannot be matched by its words and stays beside it, noted.
    private func duplicate() async throws -> (SyncRig, SyncMac, SyncMac, MaughamNote) {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "PossibleDuplicate")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        await b.doc.close()
        a.type("Beta.", Self.copied)
        try await a.doc.performAutosave()
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        try await b.open()
        a.type(Self.copied, Self.original)
        try await a.flush()
        try await rig.settle()
        let notes = a.doc.maughamNotes()
        XCTAssertEqual(notes.count, 1, "premise: one unmatched copy, one note: \(a.page())")
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(text(note), Self.copied)
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text).sorted(), ["Alpha.", Self.copied, Self.original].sorted(),
                           "premise: \(mac.device) shows both versions")
        }
        return (rig, a, b, note)
    }

    private func text(_ note: MaughamNote?) -> String? {
        guard let note else { return nil }
        switch note.kind {
        case .possibleDuplicate(let facts): return facts.text
        case .replacedVersion: return nil
        }
    }

    private func note(_ mac: SyncMac, _ id: String) -> MaughamNote? {
        mac.doc.maughamNotes().first { $0.id == id }
    }

    private func assertThrows(
        _ expected: MaughamNoteError, _ act: () async throws -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await act()
            XCTFail("not refused", file: file, line: line)
        } catch let error as MaughamNoteError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("threw \(error), not \(expected)", file: file, line: line)
        }
    }

    // MARK: - Worked out

    func test_bothDevicesShowTheSameNoteOnTheCopy() async throws {
        let (_, a, b, n) = try await duplicate()
        XCTAssertEqual(a.doc.maughamNotes(), b.doc.maughamNotes())
        XCTAssertEqual(n.status, .open)
        XCTAssertEqual(a.page().first { $0.id == n.paragraphId }?.text, Self.copied, "the note is on the copy")
        XCTAssertEqual(a.doc.annotations(filter: AnnotationFilter(statuses: nil)), [],
                       "a Maugham note is not an annotation")
    }

    // MARK: - Keep Both

    func test_keepBothSettlesItOnEveryDeviceAndUndoReopensIt() async throws {
        let (rig, a, b, n) = try await duplicate()
        let um = UndoManager()
        let page = b.page().map(\.text)
        try await b.doc.keepBoth(noteId: n.id, undoManager: um)
        let stet = try XCTUnwrap(b.doc._opLogMirror.last)
        XCTAssertEqual(stet.kind, .annotationStet)
        XCTAssertEqual(stet.changes, [])
        XCTAssertEqual(stet.provenance?.sourceAnnotationId, n.id)
        XCTAssertEqual(stet.provenance?.userResponse, "Kept both.")
        XCTAssertEqual(b.page().map(\.text), page, "Keep Both moves no words")
        XCTAssertEqual(note(b, n.id)?.status, .settled)
        try await rig.settle()
        XCTAssertEqual(note(a, n.id)?.status, .settled, "settled on the other device from the line alone")
        await assertThrows(.alreadySettled) { try await b.doc.keepBoth(noteId: n.id, undoManager: nil) }
        await assertThrows(.alreadySettled) { try await b.doc.removeThisOne(noteId: n.id, undoManager: nil) }

        um.undo()
        await b.doc.awaitPendingUndoWork()
        XCTAssertEqual(note(b, n.id)?.status, .open)
        XCTAssertEqual(b.doc._opLogMirror.last?.kind, .annotationReopen)
        um.redo()
        await b.doc.awaitPendingUndoWork()
        XCTAssertEqual(note(b, n.id)?.status, .settled)
    }

    func test_theOtherKindsVerbsRefuseIt() async throws {
        let (_, a, _, n) = try await duplicate()
        await assertThrows(.unknownNote) { try await a.doc.keepThis(noteId: n.id, undoManager: nil) }
        await assertThrows(.unknownNote) { try await a.doc.useTheOther(noteId: n.id, undoManager: nil) }
        XCTAssertEqual(note(a, n.id)?.status, .open)
    }

    // MARK: - Remove This One

    /// Pressed on either device, it removes the copy and never its original,
    /// on both devices; the note goes with the paragraph.
    func test_removeThisOneRemovesTheCopyAndNeverTheOriginal() async throws {
        for presser in [0, 1] {
            let (rig, a, b, n) = try await duplicate()
            let mac = [a, b][presser]
            let originalId = try XCTUnwrap(mac.page().first { $0.text == Self.original }?.id)
            try await mac.doc.removeThisOne(noteId: n.id, undoManager: nil)
            let line = try XCTUnwrap(mac.doc._opLogMirror.last)
            XCTAssertEqual(line.kind, .typingBurst, "an ordinary delete")
            XCTAssertEqual(line.removed?.map(\.paragraphId), [n.paragraphId],
                           "the removal names the copy (presser \(mac.device))")
            XCTAssertFalse(line.removed?.contains { $0.paragraphId == originalId } ?? false)
            try await rig.settle()
            for m in [a, b] {
                XCTAssertEqual(m.page().map(\.text), ["Alpha.", Self.original],
                               "\(m.device) after \(mac.device) pressed")
                XCTAssertEqual(m.doc.maughamNotes(), [], "the note left with the paragraph on \(m.device)")
                let logged = try await m.logged()
                XCTAssertEqual(logged, "Alpha.\n\n\(Self.original)", "\(m.device)'s log, read cold")
            }
            await rig.closeAll()
            self.rig = nil
        }
    }

    func test_undoBringsTheParagraphAndTheNoteBackAndRedoRemovesItAgain() async throws {
        let (rig, a, b, n) = try await duplicate()
        let before = b.page()
        let um = UndoManager()
        try await b.doc.removeThisOne(noteId: n.id, undoManager: um)
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", Self.original])

        um.undo()
        await b.doc.awaitPendingUndoWork()
        XCTAssertEqual(b.page().map(\.id), before.map(\.id), "back under its own id, in its place")
        XCTAssertEqual(b.page().map(\.text), before.map(\.text))
        XCTAssertTrue(b.doc.pending.isEmpty(), "the ⌘Z is flushed")
        XCTAssertEqual(b.doc.maughamNotes(), [n], "the same note, open again")
        try await rig.settle()
        XCTAssertEqual(a.doc.maughamNotes(), [n], "back on the other device too")
        XCTAssertEqual(a.page().map(\.text).sorted(), before.map(\.text).sorted())

        um.redo()
        await b.doc.awaitPendingUndoWork()
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", Self.original])
        XCTAssertEqual(b.doc.maughamNotes(), [])
        try await rig.settle()
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", Self.original])
    }

    /// The text's doors: the window's yield-aware door refuses, in the
    /// restore door's sentence, and nothing moves.
    func test_removeThisOneAsksTheTextsDoor() async throws {
        let (_, a, _, n) = try await duplicate()
        let page = a.page()
        do {
            try await a.doc.removeThisOne(noteId: n.id, undoManager: nil, mayWrite: { false })
            XCTFail("not refused")
        } catch let refusal as Document.PostureRefusal {
            XCTAssertEqual(refusal.cause, .textNotPermitted)
        }
        XCTAssertEqual(a.page().map(\.text), page.map(\.text))
        XCTAssertEqual(note(a, n.id)?.status, .open)
    }

    /// Another device's words reach the copy while the press saves the
    /// writer's unsaved typing first: refused, the words on the page, the
    /// note still there; a second press, with them on the screen, removes it.
    func test_aCopyChangedDuringThePressIsNotRemoved() async throws {
        let (_, a, b, n) = try await duplicate()
        let theirs = Self.copied + " Bee."
        b.type(Self.copied, theirs)
        try await b.flush()
        try b.send(to: a)
        a.type("Alpha.", "Alpha, typed.")   // not saved

        // B's words land after the press has saved A's typing and before it
        // looks at the copy again: the seam, not a race.
        let screenAtPress = a.page().map(\.text)
        a.doc.removeThisOneDidSaveTypingForTesting = { try await a.merge() }
        var refused = false
        do {
            try await a.doc.removeThisOne(noteId: n.id, undoManager: nil)
        } catch AnnotationAcceptError.paragraphChangedDuringThePress {
            refused = true
        }
        XCTAssertNil(a.doc.removeThisOneDidSaveTypingForTesting, "the seam fired, once")

        XCTAssertFalse(screenAtPress.contains(theirs), "premise: B's words were not on the screen at the press")
        XCTAssertTrue(refused, "the copy changed while the typing was saved: refused")
        XCTAssertTrue(a.page().map(\.text).contains(theirs), "B's words on the page: \(a.page())")
        XCTAssertEqual(text(note(a, n.id)), theirs, "the same note, on B's words")
        XCTAssertEqual(ResolveNoteVerbs.maughamNoteRefusal(AnnotationAcceptError.paragraphChangedDuringThePress),
                       "This paragraph has changed since.", "said in the row's refusal style")

        try await a.doc.removeThisOne(noteId: n.id, undoManager: nil)
        XCTAssertEqual(a.page().map(\.text), ["Alpha, typed.", Self.original])
    }

    // MARK: - Late history aliases the copy (fix round 1)

    /// A's line gives the original the copy's words; it is written before B
    /// presses and reaches B after. B's press removed the copy, and the copy
    /// now aliases onto the original on every device.
    private func pressThenLateHistory(
        undoManager: UndoManager? = nil
    ) async throws -> (SyncRig, SyncMac, SyncMac, MaughamNote, String) {
        let (rig, a, b, n) = try await duplicate()
        let originalId = try XCTUnwrap(a.page().first { $0.text == Self.original }?.id)
        a.type(Self.original, Self.copied)
        try await a.flush()                   // not yet sent
        try await b.doc.removeThisOne(noteId: n.id, undoManager: undoManager)
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", Self.original], "premise: B removed its copy")
        try await rig.settle()
        XCTAssertEqual(a.doc.aliases[n.paragraphId], originalId, "premise: the copy now aliases the original")
        return (rig, a, b, n, originalId)
    }

    private func assertTheOriginalStandsOnce(
        _ a: SyncMac, _ b: SyncMac, _ originalId: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for m in [a, b] {
            XCTAssertEqual(m.page().map(\.text), ["Alpha.", Self.copied],
                           "\(m.device): the original stands once, nothing else left", file: file, line: line)
            XCTAssertEqual(m.page().last?.id, originalId, "under its own id on \(m.device)", file: file, line: line)
            XCTAssertEqual(m.doc.maughamNotes(), [], "no question left on \(m.device)", file: file, line: line)
            let logged = try await m.logged()
            XCTAssertEqual(logged, "Alpha.\n\n\(Self.copied)", "\(m.device)'s log, read cold", file: file, line: line)
        }
    }

    /// I1: Remove This One's removal means the copy only. Once late history
    /// makes the copy an alias of the original, it removes nothing.
    func test_lateHistoryAliasingTheRemovedCopyLeavesTheOriginalStanding() async throws {
        let (_, a, b, n, originalId) = try await pressThenLateHistory()
        let press = try XCTUnwrap(b.doc._opLogMirror.last { $0.removed?.isEmpty == false })
        XCTAssertEqual(press.removed, [Op.Removal(paragraphId: n.paragraphId, witness: press.opId, exact: true)],
                       "the press's removal names the copy, exactly")
        try await assertTheOriginalStandsOnce(a, b, originalId)
    }

    /// ⌘Z in that state is a no-op on the page: the id it would bring back
    /// is now the original's alias. It writes nothing.
    func test_undoAfterLateHistoryAliasedTheCopyChangesNothing() async throws {
        let um = UndoManager()
        let (rig, a, b, _, originalId) = try await pressThenLateHistory(undoManager: um)
        let lines = b.doc._opLogMirror.count
        XCTAssertTrue(um.canUndo)
        um.undo()
        await b.doc.awaitPendingUndoWork()
        XCTAssertEqual(b.doc._opLogMirror.count, lines, "nothing written")
        try await rig.settle()
        try await assertTheOriginalStandsOnce(a, b, originalId)
    }

    /// I2: Keep Both answered a question that late history took away. The
    /// paragraph stands once, the note is gone, and its stet harms nothing:
    /// not in Settled, and History still names it.
    func test_lateHistoryAliasingAKeptCopyLeavesOneParagraphAndNoNote() async throws {
        let (rig, a, b, n) = try await duplicate()
        let originalId = try XCTUnwrap(a.page().first { $0.text == Self.original }?.id)
        try await b.doc.keepBoth(noteId: n.id, undoManager: nil)
        a.type(Self.original, Self.copied)
        try await a.flush()
        try await rig.settle()
        XCTAssertEqual(a.doc.aliases[n.paragraphId], originalId, "premise: the copy now aliases the original")
        try await assertTheOriginalStandsOnce(a, b, originalId)
        for m in [a, b] {
            XCTAssertNil(m.doc.maughamNotes().first { $0.status == .settled }, "nothing in Settled on \(m.device)")
            let stet = try XCTUnwrap(m.doc._opLogMirror.last { $0.kind == .annotationStet })
            XCTAssertEqual(stet.provenance?.sourceAnnotationId, n.id, "the stet stays in the log")
            XCTAssertEqual(HistoryRow.maughamNoteKeptLabel(for: stet), "Kept both paragraphs")
        }
    }
}
