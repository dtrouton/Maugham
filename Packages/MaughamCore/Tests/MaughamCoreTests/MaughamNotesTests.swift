import XCTest
@testable import MaughamCore

/// Told-not-silent plan 2, Task 4: Maugham's notes are worked out from the
/// history (`DerivedState.replaced`) and never written; the writer's answer
/// is the only line, a stet (or a reopen) naming the note's id.
final class MaughamNotesTests: XCTestCase {

    // MARK: - Builders (the Task 1 collision, by hand)

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String?, String)] = [], seq: [String]? = nil,
        created: [String]? = nil, provenance: Op.Provenance? = nil
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, provenance: provenance,
           orderRule: kind == .typingBurst || kind == .bootstrap ? Op.toldOrderRule : nil,
           created: created)
    }

    private func collision() -> [Op] {
        [line(1, .bootstrap, changes: [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
         line(2, changes: [("pppp", "One.", "One A.")]),
         line(3, device: "mac-b", changes: [("pppp", "One.", "One B.")])]
    }

    private func answer(_ n: Int, _ kind: OpKind, naming id: String, _ response: String? = nil) -> Op {
        line(n, kind, provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: id, userResponse: response))
    }

    private func notes(_ ops: [Op]) -> [MaughamNote] {
        MaughamNotes.derive(ops: ops, state: Deriver.deriveWithSequenceFallback(ops: ops), docId: "d_test")
    }

    // MARK: - Which answer a note takes (#170 N6)

    /// **One predicate for both apps** (tripwire 19): a note is answered
    /// with Keep This or Keep Both only where it exists, is open and is of
    /// that answer's kind. The Mac's verbs refused all three; the phone's
    /// builders asked none.
    func test_aNoteIsAnsweredOnlyWhereItExistsIsOpenAndIsOfTheAnswersKind() throws {
        let replaced = try XCTUnwrap(notes(collision()).first)
        let duplicate = MaughamNote(
            id: "mn-0000000000000000000000000d", kind: .possibleDuplicate(.init(text: "One.", reMintOpId: u(4))),
            paragraphId: "qqqq", createdAt: Date(timeIntervalSince1970: 4), status: .open, answeredAt: nil)
        XCTAssertNil(MaughamNotes.refusal(answering: replaced, with: .keepThis))
        XCTAssertNil(MaughamNotes.refusal(answering: duplicate, with: .keepBoth))
        XCTAssertEqual(MaughamNotes.refusal(answering: nil, with: .keepThis), .unknownNote, "no such note")
        XCTAssertEqual(MaughamNotes.refusal(answering: replaced, with: .keepBoth), .unknownNote, "the other kind")
        XCTAssertEqual(MaughamNotes.refusal(answering: duplicate, with: .keepThis), .unknownNote, "the other kind")
        let kept = try XCTUnwrap(notes(collision() + [
            answer(5, .annotationStet, naming: replaced.id, MaughamNotes.keptResponse)]).first)
        XCTAssertEqual(kept.status, .settled, "premise")
        XCTAssertEqual(MaughamNotes.refusal(answering: kept, with: .keepThis), .alreadySettled)
    }

    // MARK: - Worked out

    func test_aReplacedVersionBecomesOneOpenNote() throws {
        let found = notes(collision())
        XCTAssertEqual(found.count, 1)
        let note = try XCTUnwrap(found.first)
        XCTAssertEqual(note.kind.name, MaughamNote.Kind.replacedVersionName)
        XCTAssertEqual(note.paragraphId, "pppp")
        XCTAssertEqual(note.replacedText, "One A.")
        XCTAssertEqual(note.standingText, "One B.")
        XCTAssertEqual(note.replacedBy, u(3))
        XCTAssertEqual(note.createdAt, Date(timeIntervalSince1970: 3), "B's `at`")
        XCTAssertEqual(note.status, .open)
        XCTAssertNil(note.answeredAt)
        XCTAssertTrue(note.canUseTheOther, "B's version is what stands")
        XCTAssertEqual(note.id, MaughamNotes.id(docId: "d_test", paragraphId: "pppp", replaced: u(2), replacedBy: u(3)))
    }

    func test_theTextsAreVisibleText() throws {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
                   line(2, changes: [("pppp", "One.", "One A. <!--t-abcdef-->")]),
                   line(3, device: "mac-b", changes: [("pppp", "One.", "One B. <!--t-bcdefg-->")])]
        let note = try XCTUnwrap(notes(ops).first)
        XCTAssertEqual(note.replacedText, "One A.")
        XCTAssertEqual(note.standingText, "One B.")
        XCTAssertTrue(note.canUseTheOther)
    }

    func test_theIdIsTheSameOnEveryDevice() throws {
        let ops = collision()
        let unrelated = line(4, device: "mac-c", changes: [("qqqq", nil, "Two.")])
        let here = try XCTUnwrap(notes(ops).first)
        let there = try XCTUnwrap(notes([unrelated] + ops.reversed()).first)
        XCTAssertEqual(here.id, there.id)
        let id = MaughamNotes.id(docId: "d_test", paragraphId: "pppp", replaced: u(2), replacedBy: u(3))
        XCTAssertNotNil(id.range(of: "^mn-[0-9a-f]{26}$", options: .regularExpression), id)
        XCTAssertNotEqual(id, MaughamNotes.id(docId: "d_other", paragraphId: "pppp", replaced: u(2), replacedBy: u(3)))
    }

    /// Denver, 2026-12-06 (final review I2): B types on top of its own
    /// version after the collision. The note follows it: Use The Other stays
    /// offered, and the note keeps its id.
    func test_whenTheWriterTypesOnTheNoteFollowsAndCanStillUseTheOther() throws {
        let before = try XCTUnwrap(notes(collision()).first)
        let ops = collision() + [line(4, device: "mac-b", changes: [("pppp", "One B.", "One B, again.")])]
        let note = try XCTUnwrap(notes(ops).first)
        XCTAssertEqual(note.id, before.id, "the id does not move")
        XCTAssertEqual(note.replacedBy, u(3), "still the change that replaced it")
        XCTAssertEqual(note.createdAt, before.createdAt)
        XCTAssertEqual(note.standingText, "One B, again.")
        XCTAssertTrue(note.canUseTheOther)
        XCTAssertEqual(note.status, .open)
    }

    /// A change the writer had not seen comes between: the note stays on the
    /// version it followed and cannot put the other back.
    func test_whenAnUnseenChangeComesBetweenTheNoteCannotUseTheOther() throws {
        let ops = collision() + [line(4, device: "mac-b", changes: [("pppp", "One B.", "One B, again.")]),
                                 line(5, device: "mac-c", changes: [("pppp", "One B.", "One C.")])]
        let first = try XCTUnwrap(notes(ops).first { $0.replacedBy == u(3) })
        XCTAssertEqual(first.standingText, "One B, again.")
        XCTAssertFalse(first.canUseTheOther)
        XCTAssertEqual(first.status, .open)
    }

    /// Keep This written before the advance still settles the note after it.
    func test_keepThisBeforeTheAdvanceStillSettlesAfterIt() throws {
        let id = try XCTUnwrap(notes(collision()).first?.id)
        let ops = collision() + [answer(4, .annotationStet, naming: id, "Kept the version on the page."),
                                 line(5, device: "mac-b", changes: [("pppp", "One B.", "One B, again.")])]
        let note = try XCTUnwrap(notes(ops).first)
        XCTAssertEqual(note.id, id)
        XCTAssertEqual(note.status, .settled)
        XCTAssertEqual(note.standingText, "One B, again.")
    }

    // MARK: - Answered

    /// The kept sentence lives in Core (the phone writes the same answer as
    /// the Mac). A stet built with it settles the note, and a reopen opens it.
    func test_theKeptSentenceIsCores() throws {
        XCTAssertEqual(MaughamNotes.keptResponse, "Kept the version on the page.")
        let id = try XCTUnwrap(notes(collision()).first?.id)
        let settled = try XCTUnwrap(notes(collision() + [answer(5, .annotationStet, naming: id, MaughamNotes.keptResponse)]).first)
        XCTAssertEqual(settled.status, .settled)
        let reopened = try XCTUnwrap(notes(collision() + [answer(5, .annotationStet, naming: id, MaughamNotes.keptResponse),
                                                          answer(6, .annotationReopen, naming: id)]).first)
        XCTAssertEqual(reopened.status, .open)
    }

    func test_aStetNamingTheIdSettlesIt() throws {
        let id = try XCTUnwrap(notes(collision()).first?.id)
        let note = try XCTUnwrap(notes(collision() + [answer(5, .annotationStet, naming: id, "Kept the version on the page.")]).first)
        XCTAssertEqual(note.status, .settled)
        XCTAssertEqual(note.answeredAt, Date(timeIntervalSince1970: 5))
    }

    func test_aReopenAfterTheStetOpensItAgain() throws {
        let id = try XCTUnwrap(notes(collision()).first?.id)
        let ops = collision() + [answer(5, .annotationStet, naming: id), answer(6, .annotationReopen, naming: id)]
        let note = try XCTUnwrap(notes(ops).first)
        XCTAssertEqual(note.status, .open)
        XCTAssertNil(note.answeredAt)
        // And a stet after the reopen settles it again: the latest decides,
        // whatever order the lines arrive in.
        let again = try XCTUnwrap(notes((ops + [answer(7, .annotationStet, naming: id)]).reversed()).first)
        XCTAssertEqual(again.status, .settled)
    }

    /// **A stale revert over words already answered makes a new, open note**
    /// (plan 4, Task 4 fix round 1, the controller's ruling). Mac A types
    /// "One A."; the phone accepts "One B." over it unseen (note R); the
    /// phone keeps R (Keep This); Mac A presses Use The Other ("One A." is
    /// back); the phone, having seen neither, reverts "One B." to "One.". The
    /// revert replaced "One A." unseen: one open note holds it, with Use The
    /// Other offered. Its id is not R's (its replacing line is the revert, and
    /// the line that wrote "One A." is now Use The Other), so R's stet does
    /// not settle it, and R itself is gone.
    func test_aStaleRevertOverAnsweredWordsIsANewOpenNote() throws {
        let accept = line(3, .claudeAccept, device: "phone", changes: [("pppp", "One.", "One B.")]).markedStepTwo()
        let base = [line(1, .bootstrap, changes: [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
                    line(2, changes: [("pppp", "One.", "One A.")]),
                    accept]
        let r = try XCTUnwrap(notes(base).first)
        XCTAssertEqual(r.replacedText, "One A.", "premise: R")
        let ops = base + [
            answer(4, .annotationStet, naming: r.id, MaughamNotes.keptResponse),
            line(5, changes: [("pppp", "One B.", "One A.")]),
            line(6, .claudeAcceptRevert, device: "phone", changes: [("pppp", "One B.", "One.")]).markedStepTwo(),
        ]
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        XCTAssertEqual(state.paragraphs, ["pppp": "One."])
        for order in [ops, ops.reversed()] {
            let found = notes(order)
            XCTAssertEqual(found.count, 1, "one note")
            let note = try XCTUnwrap(found.first)
            XCTAssertEqual(note.status, .open, "R's Keep This does not settle it")
            XCTAssertEqual(note.replacedText, "One A.")
            XCTAssertEqual(note.standingText, "One.")
            XCTAssertTrue(note.canUseTheOther)
            XCTAssertEqual(note.replacedBy, u(6))
            XCTAssertNotEqual(note.id, r.id)
            XCTAssertEqual(note.id, MaughamNotes.id(docId: "d_test", paragraphId: "pppp", replaced: u(5), replacedBy: u(6)))
        }
    }

    func test_aStetNamingAnotherIdDoesNothing() throws {
        let note = try XCTUnwrap(notes(collision() + [answer(5, .annotationStet, naming: "mn-00000000000000000000000000")]).first)
        XCTAssertEqual(note.status, .open)
    }

    func test_aReopenTheAmendmentsDoNotHonourDoesNotOpenIt() throws {
        let id = try XCTUnwrap(notes(collision()).first?.id)
        let ops = collision() + [answer(5, .annotationStet, naming: id), answer(6, .annotationReopen, naming: id)]
        let refusing = AnnotationAmendments(
            honours: { _, _ in true }, disposing: { _ in false })
        let note = try XCTUnwrap(MaughamNotes.derive(
            ops: ops, state: Deriver.deriveWithSequenceFallback(ops: ops), docId: "d_test",
            amendments: refusing).first)
        XCTAssertEqual(note.status, .settled)
    }

    func test_aLogWithNoCollisionHasNoNotes() {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
                   line(2, changes: [("pppp", "One.", "One A.")]),
                   line(3, device: "mac-b", changes: [("pppp", "One A.", "One B.")])]
        XCTAssertEqual(notes(ops), [])
    }

    func test_choosingTheOtherVersionLeavesNoNote() {
        // The writer's explicit choice: typed over what stood, so it replaces
        // nothing unseen, and the replaced words stand again (ruling R5).
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")])]
        XCTAssertEqual(notes(ops), [])
    }

    func test_newestFirst() throws {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "One."), ("qqqq", nil, "Two.")],
                        seq: ["pppp", "qqqq"], created: ["pppp", "qqqq"]),
                   line(2, changes: [("pppp", "One.", "One A.")]),
                   line(3, device: "mac-b", changes: [("pppp", "One.", "One B.")]),
                   line(4, changes: [("qqqq", "Two.", "Two A.")]),
                   line(5, device: "mac-b", changes: [("qqqq", "Two.", "Two B.")])]
        XCTAssertEqual(notes(ops).map(\.paragraphId), ["qqqq", "pppp"])
    }

    // MARK: - Never written

    func test_derivingWritesNothing() throws {
        // The input is a value (a `let` array): only the source can write.
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/MaughamCore/MaughamNotes.swift"),
            encoding: .utf8)
        for word in ["opStore", "append", "OpLogStore", "write("] {
            XCTAssertFalse(source.contains(word), "MaughamNotes.swift spells `\(word)`: a note is worked out, never written")
        }
    }
}
