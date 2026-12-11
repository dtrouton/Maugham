import XCTest
@testable import MaughamCore
@testable import Maugham

/// Plan 5 Task 4: "This paragraph may appear twice." as each Mac surface
/// draws it, as values — the row's words and verbs, the quiet line's
/// sentence by the kinds it stands for, History's label, and the MCP wire.
@MainActor
final class PossibleDuplicateNoteSurfaceTests: XCTestCase {

    private let t = Date(timeIntervalSince1970: 1_700_000_000)

    private func duplicate(_ id: String, status: MaughamNote.Status = .open, age: TimeInterval = 0) -> MaughamNote {
        MaughamNote(id: id, kind: .possibleDuplicate(.init(text: "Beta, typed on A.", reMintOpId: "01RM\(id)")),
                    paragraphId: "bb22", createdAt: t.addingTimeInterval(-age),
                    status: status, answeredAt: status == .settled ? t : nil)
    }

    private func replaced(_ id: String, age: TimeInterval = 0) -> MaughamNote {
        MaughamNote(id: id, kind: .replacedVersion, paragraphId: "aa11",
                    replacedText: "The other version.", standingText: "The version on the page.",
                    replacedBy: "01OP\(id)", createdAt: t.addingTimeInterval(-age),
                    status: .open, answeredAt: nil, canUseTheOther: true)
    }

    // MARK: - The row

    func test_theRowsWords() {
        XCTAssertEqual(MaughamNoteRow.duplicateBodyLine, "This paragraph may appear twice.")
        XCTAssertEqual(MaughamNoteRow.keepBothTitle, "Keep Both")
        XCTAssertEqual(MaughamNoteRow.removeThisOneTitle, "Remove This One")
        XCTAssertEqual(MaughamNoteRow.keptBothLine, "Kept both.")
        XCTAssertEqual(MaughamNoteRow.reopenTitle, "Reopen")
        let copy = MaughamNoteRow.copy(for: duplicate("mn-d"))
        XCTAssertEqual(copy.body, "This paragraph may appear twice.")
        XCTAssertEqual(copy.words, "Beta, typed on A.", "the paragraph's words")
        XCTAssertEqual(copy.kept, "Kept both.")
        let other = MaughamNoteRow.copy(for: replaced("mn-r"))
        XCTAssertEqual(other.body, "A later edit replaced this version.")
        XCTAssertEqual(other.words, "The other version.")
        XCTAssertEqual(other.kept, "Kept the version on the page.")
    }

    private func posture(_ permit: Permit) -> Posture {
        Posture(LocalWritePermit(permit: permit, actor: .author, documentClass: .piece("doc-a")))
    }

    func test_removeThisOneIsOfferedOnAnOpenDuplicateWhereTheTextMayBeWritten() {
        let author = MaughamNoteRowVerbs.decide(posture: .author, mayAct: true)
        XCTAssertTrue(author.keepBoth)
        XCTAssertTrue(author.offersRemoval(for: duplicate("mn-d")))
        XCTAssertFalse(author.offersRemoval(for: duplicate("mn-d", status: .settled)),
                       "never on a settled note: it offers Reopen")
        XCTAssertFalse(author.offersRemoval(for: replaced("mn-r")), "a replaced version has Use The Other")
        XCTAssertEqual(author.otherVersion(for: duplicate("mn-d")), .hidden, "no Use The Other on a duplicate")

        let reviewer = MaughamNoteRowVerbs.decide(posture: posture(.reviewer), mayAct: true)
        XCTAssertFalse(reviewer.offersRemoval(for: duplicate("mn-d")))
        XCTAssertFalse(reviewer.keepBoth)
        let yielding = MaughamNoteRowVerbs.decide(posture: Posture(.unrestricted, yieldingTo: "Sam"), mayAct: true)
        XCTAssertFalse(yielding.offersRemoval(for: duplicate("mn-d")), "the yield hides it")
        XCTAssertFalse(MaughamNoteRowVerbs.decide(posture: .author, mayAct: false).offersRemoval(for: duplicate("mn-d")),
                       "off the open piece the row offers nothing")
    }

    // MARK: - The quiet line

    private func line(_ notes: [MaughamNote]) -> String? {
        let opened = MaughamNoteLine.reading(MaughamNoteLine.State(), docId: "doc-a", notes: [], readThrough: false)
        let read = MaughamNoteLine.reading(opened, docId: "doc-a", notes: notes, readThrough: false)
        return MaughamNoteLine.line(read)?.message
    }

    func test_theQuietLineSaysWhatKindsItStandsFor() {
        XCTAssertEqual(line([duplicate("mn-d")]), "A paragraph here may appear twice.")
        XCTAssertEqual(line([duplicate("mn-d"), duplicate("mn-e", age: 5)]), "Paragraphs here may appear twice.")
        XCTAssertEqual(line([replaced("mn-r")]),
                       "A paragraph here was changed on two devices. One version is waiting.")
        XCTAssertEqual(line([replaced("mn-r"), replaced("mn-s", age: 5)]),
                       "Paragraphs here were changed on two devices. A version of each is waiting.")
        XCTAssertEqual(line([duplicate("mn-d"), replaced("mn-r", age: 5)]), "Maugham has notes on this chapter.")
        XCTAssertEqual(MaughamNoteLine.message(for: [duplicate("mn-d"), replaced("mn-r")], noun: .story),
                       "Maugham has notes on this story.", "the project's own word for the piece")
        XCTAssertEqual(MaughamNoteLine.showTitle, "Show")
        XCTAssertTrue(MaughamNoteLine.namesThePiece([duplicate("mn-d"), replaced("mn-r")]))
        XCTAssertFalse(MaughamNoteLine.namesThePiece([duplicate("mn-d"), duplicate("mn-e")]),
                       "the noun is looked up only for the mixed sentence")
        XCTAssertFalse(MaughamNoteLine.namesThePiece([replaced("mn-r")]))
    }

    /// Show goes to the newest note's row, whichever its kind.
    func test_showGoesToTheNewestNote() throws {
        let opened = MaughamNoteLine.reading(MaughamNoteLine.State(), docId: "doc-a", notes: [], readThrough: false)
        let read = MaughamNoteLine.reading(opened, docId: "doc-a",
                                           notes: [duplicate("mn-d"), replaced("mn-r", age: 60)], readThrough: false)
        let shown = try XCTUnwrap(MaughamNoteLine.line(read))
        XCTAssertEqual(MaughamNoteLine.show(shown).request, .showMaughamNote(docId: "doc-a", noteId: "mn-d"))
    }

    // MARK: - History

    func test_historyLabelsKeepBoth() {
        func stet(_ response: String?) -> Op {
            Op(opId: "01OP", docId: "d", at: t, device: "mac-a", session: "s", kind: .annotationStet,
               changes: [], provenance: Op.Provenance(sourceAnnotationId: "mn-0123", userResponse: response))
        }
        XCTAssertEqual(HistoryRow.maughamNoteKeptBothLabel, "Kept both paragraphs")
        XCTAssertEqual(HistoryRow.maughamNoteKeptLabel(for: stet(MaughamNotes.keptBothResponse)), "Kept both paragraphs")
        XCTAssertEqual(HistoryRow.maughamNoteKeptLabel(for: stet(MaughamNotes.keptResponse)), "Kept this version")
    }

    // MARK: - The undo sentences

    func test_theUndoSentencesAreTheFamilys() {
        XCTAssertEqual(Document.UndoDecline.keepBoth.sentence(count: 1),
                       "Couldn't undo Keep Both — the note changed on another device.")
        XCTAssertEqual(Document.UndoDecline.removeThisOne.sentence(count: 1),
                       "Couldn't undo Remove This One — the paragraph has changed since.")
        XCTAssertEqual(Document.UndoDecline.removeThisOne.sentence(count: 2),
                       "Couldn't undo Remove This One in 2 paragraphs — they have changed since.")
        XCTAssertEqual(Document.UndoDecline.removeThisOneMerged.sentence(count: 1),
                       "Couldn't undo Remove This One — the paragraph's history arrived, and it stands once.")
        XCTAssertEqual(Document.UndoDecline.redoRemoveThisOneText.sentence(count: 1),
                       "Couldn't redo Remove This One — this Mac can't change this text right now.")
        XCTAssertEqual(Document.redoDecline(.removeThisOne, .alreadySettled), .redoRemoveThisOneAnswered)
        XCTAssertEqual(Document.redoDecline(.removeThisOne, .pageMovedOn), .redoRemoveThisOneMoved)
        XCTAssertEqual(Document.redoDecline(.keepBoth, .unknownNote), .redoKeepBoth)
        XCTAssertEqual(Document.redoTextDecline(.removeThisOne), .redoRemoveThisOneText)
        XCTAssertEqual(Document.redoTextDecline(.useTheOther), .redoUseTheOtherText)
    }

    // MARK: - MCP

    func test_theWireCarriesTheDuplicatesKindAndWords() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(MaughamNoteWire(duplicate("mn-0123456789abcdef0123456789")))
        let row = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(row["kind"] as? String, "possible_duplicate")
        XCTAssertEqual(row["source"] as? String, "maugham")
        XCTAssertEqual(row["paragraph_id"] as? String, "bb22")
        XCTAssertEqual(row["text"] as? String, "Beta, typed on A.")
        XCTAssertEqual(row["status"] as? String, "open")
        for key in ["standing_text", "replaced_text", "can_use_the_other"] {
            XCTAssertNil(row[key], "\(key) is a replaced version's")
        }
        let other = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: encoder.encode(MaughamNoteWire(replaced("mn-r")))) as? [String: Any])
        XCTAssertNil(other["text"], "a replaced version's shape is as it was")
        XCTAssertEqual(other["kind"] as? String, "replaced_version")

        XCTAssertTrue(MaughamNoteWire.selects(duplicate("mn-d"), kinds: []))
        XCTAssertTrue(MaughamNoteWire.selects(duplicate("mn-d"), kinds: ["possible_duplicate"]))
        XCTAssertFalse(MaughamNoteWire.selects(duplicate("mn-d"), kinds: ["replaced_version"]))
        XCTAssertFalse(MaughamNoteWire.selects(replaced("mn-r"), kinds: ["possible_duplicate"]))
        XCTAssertTrue(ListAnnotationsTool.description.contains("possible_duplicate"))
        XCTAssertTrue(ListAnnotationsTool.inputSchemaJSON.contains("possible_duplicate"))
    }
}
