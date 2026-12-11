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
        removed: [(String, Int)]? = nil, exact: Bool = false, created: [String]? = nil,
        rule: Int = Op.currentOrderRule, provenance: Op.Provenance? = nil
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: nil, next: $0.1) },
           sequence: seq, provenance: provenance,
           removed: removed.map { $0.map { Op.Removal(paragraphId: $0.0, witness: u($0.1), exact: exact) } },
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

    // MARK: - Remove This One's removal means that id only (fix round 1, I1)

    /// A's line, written before B's press and arriving after it: it gives
    /// the original the copy's words, so the copy now aliases onto it.
    private func lateA() -> Op {
        line(3, changes: [("bbbb", "Bravo, being typ")])
    }

    /// B's press: the copy's text emptied, its id taken out of the order.
    private func press(exact: Bool) -> Op {
        line(4, device: "mac-b", changes: [("xxxx", "")], seq: ["wwww", "bbbb"],
             removed: [("xxxx", 4)], exact: exact)
    }

    /// While the copy is unmatched, an exact removal is a plain one.
    func test_anExactRemovalOfAnIdThatNeverAliasesIsAPlainOne() {
        let exact = Deriver.derive(ops: [original(), reMint(), press(exact: true)])
        let plain = Deriver.derive(ops: [original(), reMint(), press(exact: false)])
        XCTAssertEqual(exact, plain)
        XCTAssertNil(exact.paragraphs["xxxx"], "the copy is gone")
        XCTAssertEqual(exact.paragraphs["bbbb"], "Bravo.", "the original stands")
        XCTAssertEqual(notes([original(), reMint(), press(exact: true)]), [])
    }

    /// Late history aliases the copy onto the original: the exact removal
    /// removes nothing, its emptying of the copy is not read onto the
    /// original, and the original stands once with its words.
    func test_anExactRemovalOfACopyThatSinceAliasedRemovesNothing() {
        let ops = [original(), reMint(), lateA(), press(exact: true)]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive(ops)
            XCTAssertEqual(s.aliases["xxxx"], "bbbb", "premise: the late line aliases the copy")
            XCTAssertEqual(s.paragraphs["bbbb"], "Bravo, being typ", "the original stands, with its words")
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb"])
            XCTAssertEqual(s.unmatchedCopies, [])
        }
        XCTAssertEqual(notes(ops), [], "no question left to ask")
        XCTAssertEqual(ParagraphMembership.absences(
            sortedOps: ops, appliesToManuscript: ops.map { _ in true },
            isReMint: [false, true, false, false], step2Log: true), [])
    }

    /// The contrast, unchanged: an ordinary removal of an aliased copy id
    /// is a removal of its original.
    func test_aPlainRemovalOfAnAliasedCopyStillRemovesTheOriginal() {
        let s = Deriver.derive(ops: [original(), reMint(), lateA(), press(exact: false)])
        XCTAssertEqual(s.aliases["xxxx"], "bbbb")
        XCTAssertNil(s.paragraphs["bbbb"])
        XCTAssertEqual(s.sequence, ["aaaa"])
    }

    /// An exact removal of a copy that since aliased does not count as its
    /// original removed for a later re-mint's words-only pairing (R-I): a
    /// repeated line pairs only with originals still standing.
    func test_aLaterReMintStillPairsWithTheOriginal() {
        let ops = [
            original(),
            line(2, .bootstrap, device: "mac-b", changes: [("wwww", "Alpha."), ("xxxx", "Same.")],
                 seq: ["wwww", "xxxx"], created: ["wwww", "xxxx"], rule: Op.wordsOnlyReMintRule),
            line(3, changes: [("bbbb", "Same.")]),
            line(4, device: "mac-b", changes: [("xxxx", "")], seq: ["wwww", "bbbb"],
                 removed: [("xxxx", 4)], exact: true),
            line(5, changes: [("dddd", "Same.")], seq: ["aaaa", "bbbb", "dddd"], created: ["dddd"]),
            line(6, .bootstrap, device: "mac-c",
                 changes: [("yyyy", "Alpha."), ("zzzz", "Same."), ("vvvv", "Same.")],
                 seq: ["yyyy", "zzzz", "vvvv"], created: ["yyyy", "zzzz", "vvvv"], rule: Op.wordsOnlyReMintRule),
        ]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.aliases["xxxx"], "bbbb", "premise: the late line aliases the first copy")
        XCTAssertEqual(s.aliases["zzzz"], "bbbb", "the original was never removed: the repeat pairs with it")
        XCTAssertEqual(s.aliases["vvvv"], "dddd")
        XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "dddd"])
        XCTAssertEqual(s.unmatchedCopies, [])
    }

    /// On the wire: written only when true, so every other line's bytes
    /// (and what its chain and signature cover) are as they were.
    func test_theExactMarkIsWrittenOnlyWhenTrue() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let plain = try encoder.encode(Op.Removal(paragraphId: "xxxx", witness: "w"))
        XCTAssertEqual(String(decoding: plain, as: UTF8.self), #"{"paragraph_id":"xxxx","witness":"w"}"#)
        XCTAssertEqual(try encoder.encode(Op.Removal(paragraphId: "xxxx", witness: "w", exact: false)), plain)
        let exact = try encoder.encode(Op.Removal(paragraphId: "xxxx", witness: "w", exact: true))
        XCTAssertEqual(String(decoding: exact, as: UTF8.self),
                       #"{"exact":true,"paragraph_id":"xxxx","witness":"w"}"#)
        XCTAssertEqual(try JSONDecoder().decode(Op.Removal.self, from: exact).isExact, true)
        XCTAssertEqual(try JSONDecoder().decode(Op.Removal.self, from: plain).isExact, false)
    }

    // MARK: - A later removal of the original after a duplicate's exact one (Task 5 fix round 2, I-1)

    /// In the window B typed in the original and in the copy, then took the
    /// copy out: its line carries both changes (sorted by id, as a burst
    /// writes them) and the copy's exact removal. B's next line removes the
    /// original, witnessed by that line. The original is gone, whichever way
    /// the copy's id sorts against the original's: the copy's change in the
    /// witness line is not the original's.
    private func laterRemovalOfTheOriginal(copy: String) -> Deriver.DerivedState {
        let changes = [("bbbb", "Bravo, being typ. B."), (copy, "Bravo, being typ, on the copy.")]
            .sorted { $0.0 < $1.0 }
        let ops = [
            original(),
            line(2, .bootstrap, device: "mac-b",
                 changes: [("wwww", "Alpha."), (copy, "Bravo, being typ")],
                 seq: ["wwww", copy], created: ["wwww", copy], rule: Op.wordsOnlyReMintRule),
            lateA(),
            line(4, device: "mac-b", changes: changes, seq: ["wwww", "bbbb"],
                 removed: [(copy, 4)], exact: true),
            line(5, device: "mac-b", seq: ["wwww"], removed: [("bbbb", 4)]),
        ]
        return Deriver.derive(ops: ops)
    }

    func test_aLaterRemovalOfTheOriginalSticks_copyIdSortingAfter() {
        let s = laterRemovalOfTheOriginal(copy: "xxxx")
        XCTAssertEqual(s.aliases["xxxx"], "bbbb", "premise")
        XCTAssertNil(s.paragraphs["bbbb"], "the original is gone: \(s.paragraphs)")
        XCTAssertEqual(s.sequence, ["aaaa"])
    }

    func test_aLaterRemovalOfTheOriginalSticks_copyIdSortingBefore() {
        let s = laterRemovalOfTheOriginal(copy: "abcd")
        XCTAssertEqual(s.aliases["abcd"], "bbbb", "premise")
        XCTAssertNil(s.paragraphs["bbbb"], "the original is gone: \(s.paragraphs)")
        XCTAssertEqual(s.sequence, ["aaaa"])
    }
}

