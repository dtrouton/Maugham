import XCTest
@testable import MaughamCore

/// Plan 5 Task 4 (RULING-72, Part 4): a paragraph a words-only re-mint
/// copied from the `.md` and could not match to an original stays on the
/// page under its own id, and Maugham works out a note for it: "This
/// paragraph may appear twice." Only for the re-mint's own paragraphs (R-G),
/// only under `Op.wordsOnlyReMintRule` (R-B), only while it is on the page.
final class PossibleDuplicateNotesTests: XCTestCase {

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String)] = [], seq: [String]? = nil,
        removed: [(String, Int)]? = nil, created: [String]? = nil,
        rule: Int = Op.currentOrderRule, provenance: Op.Provenance? = nil
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: nil, next: $0.1) },
           sequence: seq, provenance: provenance,
           removed: removed.map { $0.map { Op.Removal(paragraphId: $0.0, witness: u($0.1)) } },
           orderRule: kind == .typingBurst || kind == .bootstrap ? rule : nil,
           created: created)
    }

    /// A's bootstrap: Alpha | Bravo under aaaa, bbbb.
    private func original() -> Op {
        line(1, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo.")],
             seq: ["aaaa", "bbbb"], created: ["aaaa", "bbbb"])
    }

    /// B's re-mint: Alpha matches; Bravo was being typed on A and never
    /// flushed, so the copy holds words no original ever showed.
    private func reMint(rule: Int = Op.wordsOnlyReMintRule) -> Op {
        line(2, .bootstrap, device: "mac-b",
             changes: [("wwww", "Alpha."), ("xxxx", "Bravo, being typ")],
             seq: ["wwww", "xxxx"], created: ["wwww", "xxxx"], rule: rule)
    }

    private func notes(_ ops: [Op]) -> [MaughamNote] {
        MaughamNotes.derive(ops: ops, state: Deriver.deriveWithSequenceFallback(ops: ops), docId: "d_test")
    }

    private func duplicate(_ note: MaughamNote) -> MaughamNote.PossibleDuplicate? {
        switch note.kind {
        case .possibleDuplicate(let d): return d
        case .replacedVersion: return nil
        }
    }

    private func answer(_ n: Int, _ kind: OpKind, naming id: String, _ response: String? = nil) -> Op {
        line(n, kind, provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: id, userResponse: response))
    }

    // MARK: - Worked out

    func test_anUnmatchedCopyIsRecordedAndNoted() throws {
        let ops = [original(), reMint()]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            XCTAssertEqual(derive(ops).unmatchedCopies,
                           [UnmatchedCopy(paragraphId: "xxxx", reMintOpId: u(2))])
        }
        let found = notes(ops)
        XCTAssertEqual(found.count, 1, "the matched copy (wwww) raises nothing")
        let note = try XCTUnwrap(found.first)
        XCTAssertEqual(note.paragraphId, "xxxx")
        XCTAssertEqual(duplicate(note), MaughamNote.PossibleDuplicate(text: "Bravo, being typ", reMintOpId: u(2)))
        XCTAssertEqual(note.status, .open)
        XCTAssertEqual(note.createdAt, Date(timeIntervalSince1970: 2), "the re-mint's `at`")
        XCTAssertEqual(note.id, MaughamNotes.duplicateId(docId: "d_test", paragraphId: "xxxx", reMint: u(2)))
        XCTAssertNotNil(note.id.range(of: "^mn-[0-9a-f]{26}$", options: .regularExpression), note.id)
    }

    /// Its text is the copy's standing words: typing in it moves the text,
    /// never the id.
    func test_theTextFollowsTheStandingWords() throws {
        let typed = line(3, device: "mac-b", changes: [("xxxx", "Bravo, being typed on B.")])
        let before = try XCTUnwrap(notes([original(), reMint()]).first)
        let after = try XCTUnwrap(notes([original(), reMint(), typed]).first)
        XCTAssertEqual(after.id, before.id)
        XCTAssertEqual(duplicate(after)?.text, "Bravo, being typed on B.")
    }

    /// R-G: a paragraph typed after the re-mint is new writing, not a copy.
    func test_aParagraphTypedAfterTheReMintRaisesNone() {
        let ops = [original(), reMint(),
                   line(3, device: "mac-b", changes: [("zzzz", "Something new.")],
                        seq: ["wwww", "xxxx", "zzzz"], created: ["zzzz"])]
        XCTAssertEqual(notes(ops).map(\.paragraphId), ["xxxx"])
    }

    /// R-B: a re-mint under an older rule keeps its alignment and raises
    /// nothing, even for a copy it could not match.
    func test_anOldRuleReMintRaisesNone() {
        let copy = line(2, .bootstrap, device: "mac-b",
                        changes: [("wwww", "Alpha."), ("xxxx", "Nothing like it."), ("yyyy", "Nor this.")],
                        seq: ["wwww", "xxxx", "yyyy"], created: ["wwww", "xxxx", "yyyy"],
                        rule: Op.wordsOnlyReMintRule - 1)
        let s = Deriver.derive(ops: [original(), copy])
        XCTAssertTrue(s.paragraphs.count > 2, "precondition: some copy stayed unmatched: \(s.aliases)")
        XCTAssertEqual(s.unmatchedCopies, [])
        XCTAssertEqual(notes([original(), copy]), [])
    }

    /// A log with no re-mint has none, and still works out its replaced
    /// versions (the early return on an empty `replaced` is gone).
    func test_noReMintNoNote() {
        XCTAssertEqual(notes([original(), line(3, changes: [("bbbb", "Bravo, again.")])]), [])
    }

    // MARK: - Gone with the paragraph

    func test_theNoteLeavesWithTheParagraph() {
        let removal = line(3, device: "mac-a", seq: ["wwww"], removed: [("xxxx", 2)])
        let s = Deriver.derive(ops: [original(), reMint(), removal])
        XCTAssertNil(s.paragraphs["xxxx"], "precondition: removed")
        XCTAssertEqual(s.paragraphs["bbbb"], "Bravo.", "the original stays")
        XCTAssertEqual(s.unmatchedCopies, [])
        XCTAssertEqual(notes([original(), reMint(), removal]), [])
    }

    /// The paragraph back (its text again, as ⌘Z writes it): the same note.
    func test_theParagraphBackBringsTheSameNoteBack() throws {
        let removal = line(3, changes: [("xxxx", "")], seq: ["wwww"], removed: [("xxxx", 3)])
        let back = line(4, changes: [("xxxx", "Bravo, being typ")], seq: ["wwww", "xxxx"])
        let before = try XCTUnwrap(notes([original(), reMint()]).first)
        XCTAssertEqual(notes([original(), reMint(), removal]), [])
        XCTAssertEqual(notes([original(), reMint(), removal, back]), [before])
    }

    // MARK: - Answered

    func test_keepBothSettlesItOnEveryDevice() throws {
        let id = try XCTUnwrap(notes([original(), reMint()]).first).id
        let kept = answer(3, .annotationStet, naming: id, MaughamNotes.keptBothResponse)
        let note = try XCTUnwrap(notes([kept, reMint(), original()]).first)
        XCTAssertEqual(note.status, .settled)
        XCTAssertEqual(note.answeredAt, Date(timeIntervalSince1970: 3))
        let reopened = try XCTUnwrap(notes([original(), reMint(), kept, answer(4, .annotationReopen, naming: id)]).first)
        XCTAssertEqual(reopened.status, .open)
    }

    func test_theWordsAreCores() {
        XCTAssertEqual(MaughamNotes.keptBothResponse, "Kept both.")
        XCTAssertEqual(MaughamNotes.mayAppearTwiceLine, "This paragraph may appear twice.")
        XCTAssertEqual(MaughamNote.Kind.possibleDuplicateName, "possible_duplicate")
        XCTAssertEqual(MaughamNote.Kind.replacedVersionName, "replaced_version")
    }

    /// The two kinds' ids never meet, even over the same strings.
    func test_theTwoKindsIdsDiffer() {
        XCTAssertNotEqual(
            MaughamNotes.duplicateId(docId: "d", paragraphId: "p", reMint: "r"),
            MaughamNotes.id(docId: "d", paragraphId: "p", replaced: "r", replacedBy: ""))
    }

    /// Both kinds in one log, newest first.
    func test_bothKindsInOneLog() {
        let ops = [original(), reMint(),
                   Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                      session: "s", kind: .typingBurst,
                      changes: [.init(paragraphId: "aaaa", prior: "Alpha.", next: "Alpha A.")],
                      sequence: nil, orderRule: Op.currentOrderRule),
                   Op(opId: u(4), docId: "d_test", at: Date(timeIntervalSince1970: 4), device: "mac-b",
                      session: "s", kind: .typingBurst,
                      changes: [.init(paragraphId: "aaaa", prior: "Alpha.", next: "Alpha B.")],
                      sequence: nil, orderRule: Op.currentOrderRule)]
        let found = notes(ops)
        XCTAssertEqual(found.map(\.paragraphId), ["aaaa", "xxxx"])
        XCTAssertEqual(found.map(\.kind.name), ["replaced_version", "possible_duplicate"])
    }
}
