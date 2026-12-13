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
    private func crossed() async throws -> SyncMac {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.\n\nDelta.", macs: 1, prefix: "GuessedCopyMemo")
        self.rig = rig
        let mac = rig.macs[0]
        let ids = mac.page().map(\.id)
        let beta = ids[1]
        let witness = try XCTUnwrap(mac.doc.latestChange[beta], "premise: Beta's latest line")
        let store = OpLogStore(projectURL: mac.dir)
        try await store.append(Op(
            opId: ULID.generate(), docId: mac.doc.docId, at: Date(), device: "peer-a", session: "pa",
            kind: .typingBurst, changes: [.init(paragraphId: beta, prior: "Beta.", next: "Beta, again.")],
            orderRule: Op.currentOrderRule))
        try await store.append(Op(
            opId: ULID.generate(), docId: mac.doc.docId, at: Date(), device: "peer-c", session: "pc",
            kind: .typingBurst, changes: [.init(paragraphId: Self.copy, prior: nil, next: "Beta, again.")],
            sequence: [ids[0], Self.copy, ids[2], ids[3]],
            removed: [Op.Removal(paragraphId: beta, witness: witness, guess: true)],
            orderRule: Op.currentOrderRule, created: [Self.copy], guessed: [Self.copy]))
        try await mac.merge()
        XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta, again.", "Beta, again.", "Gamma.", "Delta."],
                       "premise: shown twice")
        let notes = mac.doc.maughamNotes()
        XCTAssertEqual(notes.map(\.paragraphId), [Self.copy], "premise: the copy says it may appear twice")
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
        // The note shows the copy's words now, so a line in a noted copy
        // re-derives rather than keeping the memo (a kept memo showed
        // "Beta, again." beside a cold "Beta, again, once more.").
        XCTAssertEqual(Document.keptNoteMemoChecksForTesting, checks, "a line in a noted copy re-derives")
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
}
