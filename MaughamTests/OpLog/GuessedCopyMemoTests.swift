import XCTest
@testable import MaughamCore
@testable import Maugham

/// **The crossing duplicate's note, kept and cold, agree** (recorded, not
/// guessed, plan 2a Task 3; the lead's ruling). A guessed copy's note is
/// judged on the copy's words as the guessing line minted them, so the writer
/// typing on in either copy does not end it, and the Mac's note memo, kept
/// across that local line (`MaughamNoteMemo.advanced`), equals a cold derive.
/// Nothing writes the marks yet (Task 7): the two peers' lines are built by
/// hand, as the fold's `GuessFoldTests` builds them.
@MainActor
final class GuessedCopyMemoTests: XCTestCase {

    private var rig: SyncRig?

    override func setUp() async throws {
        Document.checksKeptNoteMemoForTesting = true
        Document.keptNoteMemoChecksForTesting = 0
        Document.keptNoteMemoMismatchesForTesting = []
    }

    override func tearDown() async throws {
        XCTAssertEqual(Document.keptNoteMemoMismatchesForTesting, [], "every kept note memo equals a cold derive")
        Document.checksKeptNoteMemoForTesting = false
        await rig?.closeAll()
        rig = nil
    }

    private static let copy = "bq2z"

    /// One Mac open on "Alpha. | Beta. | Gamma. | Delta."; a peer changes
    /// "Beta." to "Beta, again." and another's fallback, unseen, takes "Beta."
    /// out (a guess) and mints the copy with the same words. Merged.
    /// `peerWords`: what peer A typed (the copy's words, or others: then
    /// nothing is a copy yet). `more`: paragraphs after "Delta.".
    private func crossed(peerWords: String = "Beta, again.", more: [String] = []) async throws -> SyncMac {
        let book = (["Alpha.", "Beta.", "Gamma.", "Delta."] + more).joined(separator: "\n\n")
        let rig = try await SyncRig.book(book, macs: 1, prefix: "GuessedCopyMemo")
        self.rig = rig
        let mac = rig.macs[0]
        let ids = mac.page().map(\.id)
        let beta = ids[1]
        let witness = try XCTUnwrap(mac.doc.latestChange[beta], "premise: Beta's latest line")
        let store = OpLogStore(projectURL: mac.dir)
        try await store.append(Op(
            opId: ULID.generate(), docId: mac.doc.docId, at: Date(), device: "peer-a", session: "pa",
            kind: .typingBurst, changes: [.init(paragraphId: beta, prior: "Beta.", next: peerWords)],
            orderRule: Op.currentOrderRule))
        try await store.append(Op(
            opId: ULID.generate(), docId: mac.doc.docId, at: Date(), device: "peer-c", session: "pc",
            kind: .typingBurst, changes: [.init(paragraphId: Self.copy, prior: nil, next: "Beta, again.")],
            sequence: [ids[0], Self.copy] + ids[2...],
            removed: [Op.Removal(paragraphId: beta, witness: witness, guess: true)],
            orderRule: Op.currentOrderRule, created: [Self.copy], guessed: [Self.copy]))
        try await mac.merge()
        XCTAssertEqual(mac.page().map(\.text), ["Alpha.", peerWords, "Beta, again.", "Gamma.", "Delta."] + more,
                       "premise: both stand")
        let notes = mac.doc.maughamNotes()
        XCTAssertEqual(notes.map(\.paragraphId), peerWords == "Beta, again." ? [Self.copy] : [],
                       "premise: the copy says it may appear twice, if its words came back")
        return mac
    }

    /// The writer types `words` before the full stop of the paragraph `id`,
    /// through the door, and the line is written.
    private func typeBeforeTheStop(_ mac: SyncMac, in id: String, _ words: String) async throws {
        var offset = 0
        for (pid, text) in mac.page() {
            if pid == id { break }
            offset += text.utf16.count + 2
        }
        let text = try XCTUnwrap(mac.page().first { $0.id == id }?.text)
        let stop = offset + text.utf16.count - 1
        let after = (mac.doc.displayText as NSString).replacingCharacters(
            in: NSRange(location: stop, length: 0), with: words)
        mac.edit([CommittedEdit(range: stop..<stop, replacement: words, act: .typing)], to: after)
        XCTAssertNotNil(mac.doc.lastIdentityOutcome, "the door chose the identities")
        try await mac.flush()
    }

    func test_typingOnInTheCopyKeepsTheNote_keptAndColdAgree() async throws {
        let mac = try await crossed()
        let checks = Document.keptNoteMemoChecksForTesting
        try await typeBeforeTheStop(mac, in: Self.copy, ", once more")
        // The note shows the copy's words now: the kept memo rewrites them
        // from the line (fix round 1, I3; it re-derived before, and a kept
        // memo had shown "Beta, again." beside a cold "Beta, again, once
        // more."). The check compares it with a cold derive.
        XCTAssertGreaterThan(Document.keptNoteMemoChecksForTesting, checks, "the memo was kept across the line")
        XCTAssertTrue(mac.page().contains { $0.id == Self.copy && $0.text == "Beta, again, once more." })
        XCTAssertEqual(mac.doc.maughamNotes().map(\.paragraphId), [Self.copy], "the note stays")
        XCTAssertEqual(mac.doc.maughamNotes(), mac.doc.coldNoteMemo().notes)
        guard case .possibleDuplicate(let duplicate) = mac.doc.maughamNotes().first?.kind else {
            return XCTFail("a possible duplicate")
        }
        XCTAssertEqual(duplicate.text, "Beta, again, once more.")
    }

    func test_deletingTheOriginalEndsTheNote_keptAndColdAgree() async throws {
        let mac = try await crossed()
        let page = mac.page()
        let at = try XCTUnwrap(page.firstIndex { $0.id != Self.copy && $0.text == "Beta, again." })
        // The paragraph and the break before it.
        let start = page[..<at].reduce(0) { $0 + $1.text.utf16.count + 2 } - 2
        let length = page[at].text.utf16.count + 2
        let after = (mac.doc.displayText as NSString).replacingCharacters(
            in: NSRange(location: start, length: length), with: "")
        mac.edit([CommittedEdit(range: start..<(start + length), replacement: "", act: .typing)], to: after)
        try await mac.flush()
        XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta, again.", "Gamma.", "Delta."])
        XCTAssertEqual(mac.doc.maughamNotes(), [], "once one of the two leaves, nothing may appear twice")
        XCTAssertEqual(mac.doc.maughamNotes(), mac.doc.coldNoteMemo().notes)
    }

    func test_typingOnInTheOriginalKeepsTheNote_keptAndColdAgree() async throws {
        let mac = try await crossed()
        let beta = try XCTUnwrap(mac.page().first { $0.id != Self.copy && $0.text == "Beta, again." }?.id)
        let checks = Document.keptNoteMemoChecksForTesting
        try await typeBeforeTheStop(mac, in: beta, ", once more")
        XCTAssertGreaterThan(Document.keptNoteMemoChecksForTesting, checks, "premise: the memo was kept across the line")
        XCTAssertTrue(mac.page().contains { $0.id == beta && $0.text == "Beta, again, once more." })
        XCTAssertEqual(mac.doc.maughamNotes().map(\.paragraphId), [Self.copy], "the note stays")
        XCTAssertEqual(mac.doc.maughamNotes(), mac.doc.coldNoteMemo().notes)
    }

    /// Follow-up round, R1 (the re-review's history), under the spent
    /// removal (the project owner's ruling, 2026-12-14): the writer takes the
    /// original back to "Beta.", the words C's guessed removal saw. That
    /// removal stood down for peer A's unseen edit, so it is spent: the
    /// original stays on the page and in the log, the copy stays told, and
    /// the kept memo agrees. (Before the ruling the guess covered again.)
    func test_typingTheOriginalBackToTheWitnessedWordsKeepsBothAndTheNote_keptAndColdAgree() async throws {
        let mac = try await crossed()
        let beta = try XCTUnwrap(mac.page().first { $0.id != Self.copy && $0.text == "Beta, again." }?.id)
        var offset = 0
        for (pid, text) in mac.page() {
            if pid == beta { break }
            offset += text.utf16.count + 2
        }
        let start = offset + "Beta".utf16.count
        let after = (mac.doc.displayText as NSString).replacingCharacters(
            in: NSRange(location: start, length: ", again".utf16.count), with: "")
        mac.edit([CommittedEdit(range: start..<(start + ", again".utf16.count), replacement: "", act: .typing)],
                 to: after)
        try await mac.flush()
        XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta.", "Beta, again.", "Gamma.", "Delta."])
        let cold = try await mac.logged()
        XCTAssertEqual(cold, "Alpha.\n\nBeta.\n\nBeta, again.\n\nGamma.\n\nDelta.", "the log read cold agrees")
        XCTAssertEqual(mac.doc.coldNoteMemo().notes.map(\.paragraphId), [Self.copy], "cold, the copy is still told")
        XCTAssertEqual(mac.doc.maughamNotes(), mac.doc.coldNoteMemo().notes, "the kept memo agrees")
    }

    /// Fix round 1, I3: a settled duplicate note (Keep Both answered) costs
    /// no derive while the writer types on in the copy, nor while they join
    /// paragraphs with Backspace elsewhere in the chapter.
    func test_aSettledCopyCostsNoDeriveWhileTypingOrJoining() async throws {
        let more = (1...11).map { "Line \($0)." }
        let mac = try await crossed(more: more)
        let note = try XCTUnwrap(mac.doc.maughamNotes().first)
        try await mac.doc.keepBoth(noteId: note.id, undoManager: nil)
        XCTAssertEqual(mac.doc.maughamNotes().first?.status, .settled, "premise: Keep Both settled it")
        let derives = mac.doc.mainActorDerivesForTesting
        let checks = Document.keptNoteMemoChecksForTesting
        for round in 1...10 {
            try await typeBeforeTheStop(mac, in: Self.copy, " \(round)")
            _ = mac.doc.maughamNotes()
            XCTAssertEqual(mac.doc.mainActorDerivesForTesting, derives, "typing \(round) in the settled copy: no derive")
        }
        for round in 1...10 {
            // Backspace at the start of the last paragraph joins it to the one before.
            let page = mac.page()
            let start = page.dropLast().reduce(0) { $0 + $1.text.utf16.count + 2 }
            let after = (mac.doc.displayText as NSString).replacingCharacters(
                in: NSRange(location: start - 2, length: 2), with: "")
            mac.edit([CommittedEdit(range: (start - 2)..<start, replacement: "", act: .typing)], to: after)
            try await mac.flush()
            XCTAssertEqual(mac.page().count, page.count - 1, "premise: join \(round) took a break out")
            _ = mac.doc.maughamNotes()
            XCTAssertEqual(mac.doc.mainActorDerivesForTesting, derives, "join \(round) elsewhere: no derive")
        }
        XCTAssertEqual(Document.keptNoteMemoChecksForTesting, checks + 20, "every line kept the memo, checked cold")
        guard case .possibleDuplicate(let duplicate) = mac.doc.maughamNotes().first?.kind else {
            return XCTFail("a possible duplicate")
        }
        XCTAssertEqual(duplicate.text, "Beta, again 1 2 3 4 5 6 7 8 9 10.")
        XCTAssertEqual(mac.doc.maughamNotes(), mac.doc.coldNoteMemo().notes)
    }

    /// Fix round 1, I2 (the review's history): the guess crossed a change
    /// with other words, so nothing is a copy; the writer retypes the
    /// original to the copy's words and the note appears without a reload.
    func test_retypingTheOriginalToTheCopysWordsRaisesTheNote() async throws {
        let mac = try await crossed(peerWords: "Beta, yes.")
        let beta = try XCTUnwrap(mac.page().first { $0.text == "Beta, yes." }?.id)
        let page = mac.page()
        let at = try XCTUnwrap(page.firstIndex { $0.id == beta })
        let start = page[..<at].reduce(0) { $0 + $1.text.utf16.count + 2 } + "Beta, ".utf16.count
        let after = (mac.doc.displayText as NSString).replacingCharacters(
            in: NSRange(location: start, length: "yes".utf16.count), with: "again")
        mac.edit([CommittedEdit(range: start..<(start + 3), replacement: "again", act: .typing)], to: after)
        try await mac.flush()
        XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta, again.", "Beta, again.", "Gamma.", "Delta."])
        XCTAssertEqual(mac.doc.maughamNotes().map(\.paragraphId), [Self.copy], "the note appears, no reload")
        XCTAssertEqual(mac.doc.maughamNotes(), mac.doc.coldNoteMemo().notes)
    }
}
