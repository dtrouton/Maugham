import XCTest
@testable import MaughamCore
@testable import MaughamPhone

/// **The phone writes under the told rule** (told-not-silent plan 3, Task 5;
/// design Part 2 and "Older builds and the phone"). A phone Accept is a
/// `claudeAccept` whose `prior` is the paragraph the phone's fresh judged read
/// held (#153 S4); marked through `Op.markedStepTwo` like every Mac writer's
/// line, the fold can see when it replaced words the phone never saw, and both
/// devices raise one of Maugham's notes holding them instead of losing them.
///
/// Every line is a real chained, sealed file; the accept is the production
/// writer's own. The Mac side reads the same files through the Mac's own Core
/// calls (`loadDiagnosed`, `Deriver`, `MaughamNotes.derive`); the Mac's open
/// `Document` reading a line of exactly this shape is pinned in
/// `PhoneToldAcceptSyncTests` (Mac target), held to this shape by
/// `test_theAcceptIsTheShapeTheMacPinReads`.
@MainActor
final class PhoneToldAcceptTests: XCTestCase {
    private var book: PhoneNarrowedBook!
    private var docId: String { PhoneNarrowedBook.docId }
    private let suggestionId = "01B000000000000000000000A2"

    override func setUp() async throws {
        book = try PhoneNarrowedBook()
        try book.writeRegister()
    }

    override func tearDown() async throws {
        book?.remove()
        book = nil
    }

    // MARK: - Builders

    private func writer() -> AnnotationWriter {
        AnnotationWriter(
            projectRoot: book.projectURL, docId: docId, identity: book.denverPhone,
            appVersion: "0.17.0", osVersion: "iOS 17.4")
    }

    /// A line from the root Mac; `told` false is an older build's line.
    private func mac(
        _ opId: String, _ kind: OpKind, at seconds: TimeInterval,
        _ changes: [(String, String?, String)], seq: [String]? = nil,
        created: [String]? = nil, told: Bool = true
    ) -> Op {
        let op = book.typing(opId, kind, by: book.root.author, at: seconds, changes,
                             seq: seq, created: created)
        return told ? op : unmarked(op)
    }

    /// Claude's suggestion on `qqqq` ("Two." → "Two B."), as the Mac stores it.
    private func suggestion() -> Op {
        Op(opId: suggestionId, docId: docId, at: Date(timeIntervalSince1970: 2),
           device: book.root.author.deviceId, session: "s", kind: .claudeSuggestion,
           changes: [.init(paragraphId: "qqqq", prior: "Two.", next: "Two B.")],
           provenance: .init(sessionId: "s", annotationBody: "stronger"))
    }

    /// The same line with no order rule: what the writer wrote before this
    /// task, and what an older build writes. Every other field kept.
    private func unmarked(_ op: Op) -> Op {
        Op(opId: op.opId, docId: op.docId, at: op.at, device: op.device, session: op.session,
           kind: op.kind, changes: op.changes, sequence: op.sequence,
           provenance: op.provenance, figure: op.figure, removed: op.removed,
           orderRule: nil, created: op.created, restored: op.restored)
    }

    /// The phone accepts the suggestion through the production writer, against
    /// a fresh judged read, as `AnnotationDetailView.performAccept` does.
    private func phoneAccepts() async throws -> Op {
        let fresh = try await book.phoneRead(as: book.denverPhone)
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(fresh, docId: docId).annotations.first { $0.id == suggestionId })
        return try await writer().accept(annotation, verifyingAgainst: fresh)
    }

    private func page(_ ops: [Op]) -> [String] {
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        return state.sequence.compactMap { state.paragraphs[$0].map(Deriver.visibleText) }
    }

    /// The Mac's read of every file in the book, as `Document+Load` reads it.
    private func macOps() async throws -> [Op] {
        try await book.store(for: book.root, "mac")
            .loadDiagnosed(docId: docId, amendmentPermits: AmendmentPermits()).ops
    }

    private func macNotes() async throws -> [MaughamNote] {
        let ops = try await macOps()
        return MaughamNotes.derive(
            ops: ops, state: Deriver.deriveWithSequenceFallback(ops: ops), docId: docId)
    }

    // MARK: - The told collision

    /// **The design's stated gap (spec "Older builds and the phone").** The
    /// Mac changes `Two.` to `Two A.` and has not synced; the phone accepts
    /// Claude's `Two B.` from the older text. Once the logs meet, both devices
    /// show one page, `Two B.` standing, and one open note holding the Mac's
    /// words.
    func test_aPhoneAcceptOverAnUnsyncedMacEditIsToldOnBothDevices() async throws {
        let opening = mac("01B000000000000000000000A1", .bootstrap, at: 1,
                          [("pppp", nil, "One."), ("qqqq", nil, "Two."), ("rrrr", nil, "Three.")],
                          seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"])
        try book.writeFile(by: book.root.author, ops: [opening, suggestion()])
        let accept = try await phoneAccepts()
        XCTAssertEqual(accept.changes, [.init(paragraphId: "qqqq", prior: "Two.", next: "Two B.")],
                       "premise: the phone held the older text")

        // The Mac's edit, made before the accept, reaches the folder after it.
        let macEdit = mac("01B000000000000000000000A3", .typingBurst, at: 3, [("qqqq", "Two.", "Two A.")])
        try book.writeFile(by: book.root.author, ops: [opening, suggestion(), macEdit])

        let phoneRead = try await book.phoneRead(as: book.denverPhone)
        let onPhone = AnnotationLoading.read(phoneRead, docId: docId).notes
        XCTAssertEqual(page(phoneRead.ops), ["One.", "Two B.", "Three."])
        XCTAssertEqual(onPhone.count, 1, "one note, not silence")
        let note = try XCTUnwrap(onPhone.first)
        XCTAssertEqual(note.status, .open)
        XCTAssertEqual(note.replacedText, "Two A.", "the Mac's words are held")
        XCTAssertEqual(note.standingText, "Two B.")
        XCTAssertEqual(note.paragraphId, "qqqq")
        XCTAssertEqual(note.replacedBy, accept.opId)

        let ops = try await macOps()
        XCTAssertEqual(page(ops), page(phoneRead.ops), "one page on both devices")
        let onMac = try await macNotes()
        XCTAssertEqual(onMac.map(\.id), onPhone.map(\.id), "the same note on both devices")
        XCTAssertEqual(onMac.map(\.replacedText), ["Two A."])
    }

    /// **Shape pin.** The accept the production writer appends is, field for
    /// field, the line `PhoneToldAcceptSyncTests.phoneAccept` builds on the Mac
    /// target: the Mac-side pin reads exactly what the phone writes.
    func test_theAcceptIsTheShapeTheMacPinReads() async throws {
        try book.writeFile(by: book.root.author, ops: [
            mac("01B000000000000000000000A1", .bootstrap, at: 1, [("qqqq", nil, "Two.")],
                seq: ["qqqq"], created: ["qqqq"]),
            suggestion(),
        ])
        let accept = try await phoneAccepts()
        let expected = Op(
            opId: accept.opId, docId: docId, at: accept.at,
            device: accept.device, session: accept.session, kind: .claudeAccept,
            changes: [.init(paragraphId: "qqqq", prior: "Two.", next: "Two B.")], sequence: nil,
            provenance: Op.Provenance(
                sessionId: accept.session, sourceAnnotationId: suggestionId,
                appVersion: "0.17.0", osVersion: "iOS 17.4")
        ).markedStepTwo()
        XCTAssertEqual(accept, expected)
        XCTAssertEqual(accept.orderRule, Op.currentOrderRule)
        XCTAssertNil(accept.created, "the phone writes into a paragraph it read; it mints none")
        XCTAssertNil(accept.removed)
        XCTAssertNil(accept.restored)
    }

    /// **Reopen & Revert's words are written under the rule too**, as the
    /// Mac's `revertAcceptedAnnotation` is: the line that puts the words back.
    /// No marks. (Marked, a revert raises a note where its `prior` is not the
    /// words that stand, plan 4 Task 4, and ends one only where its `prior` is
    /// the chosen words, ruling R9 as corrected.)
    func test_theRevertThatPutsTheWordsBackIsMarkedWithNoMarks() async throws {
        let opening = mac("01B000000000000000000000A1", .bootstrap, at: 1, [("qqqq", nil, "Two.")],
                          seq: ["qqqq"], created: ["qqqq"])
        try book.writeFile(by: book.root.author, ops: [opening, suggestion()])
        _ = try await phoneAccepts()
        let accepted = try await book.phoneRead(as: book.denverPhone)
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(accepted, docId: docId).annotations.first { $0.id == suggestionId })
        let restore = try writer().makeRevert(for: annotation, verifyingAgainst: accepted)
        XCTAssertEqual(restore.changes, [.init(paragraphId: "qqqq", prior: "Two B.", next: "Two.")],
                       "premise: the arm that puts the words back")
        XCTAssertEqual(restore.orderRule, Op.currentOrderRule)
        XCTAssertNil(restore.created)
        XCTAssertNil(restore.removed)
        XCTAssertNil(restore.restored)
    }

    /// **The phone marks a line only when it carries words** (whole-branch
    /// review, T5 M1; the controller's ruling). A wordless line (a status-only
    /// accept, a comment's Mark answered, a reopen-only revert, a reject) moves
    /// no words, so the told rule has nothing to judge in it, and marking it
    /// would turn a log no newer build has written into a step-2 log. A text
    /// accept is marked.
    func test_aLineIsMarkedOnlyWhenItCarriesWords() async throws {
        // The writer typed Claude's words in already, and Claude left a comment.
        let opening = mac("01B000000000000000000000A1", .bootstrap, at: 1, [("qqqq", nil, "Two B.")],
                          seq: ["qqqq"], created: ["qqqq"])
        let commentId = "01B000000000000000000000A4"
        let comment = Op(
            opId: commentId, docId: docId, at: Date(timeIntervalSince1970: 4),
            device: book.root.author.deviceId, session: "s", kind: .claudeComment,
            changes: [.init(paragraphId: "qqqq", prior: "Two B.", next: "")],
            provenance: .init(sessionId: "s", annotationBody: "a thought"))
        try book.writeFile(by: book.root.author, ops: [opening, suggestion(), comment])
        let read = try await book.phoneRead(as: book.denverPhone)
        let annotations = AnnotationLoading.read(read, docId: docId).annotations
        let typed = try XCTUnwrap(annotations.first { $0.id == suggestionId })
        let note = try XCTUnwrap(annotations.first { $0.id == commentId })

        let statusOnly = try writer().makeAccept(for: typed, verifyingAgainst: read)
        let answered = try writer().makeAccept(for: note, verifyingAgainst: read)
        let reopenOnly = try writer().makeRevert(for: typed, verifyingAgainst: read)
        let reject = writer().makeReject(for: typed, reason: nil)
        XCTAssertEqual(statusOnly.changes, [], "premise: the suggestion is already in the text")
        XCTAssertEqual(reopenOnly.kind, .claudeAcceptRevert)
        XCTAssertEqual(reopenOnly.changes, [], "premise: no accept carried text")
        for (name, op) in [("status-only accept", statusOnly), ("Mark answered", answered),
                           ("reopen-only revert", reopenOnly), ("reject", reject)] {
            XCTAssertEqual(op.changes, [], "premise: \(name) is wordless")
            XCTAssertNil(op.orderRule, "\(name) carries no order_rule")
        }

        try book.writeFile(by: book.root.author, ops: [
            mac("01B000000000000000000000A1", .bootstrap, at: 1, [("qqqq", nil, "Two.")],
                seq: ["qqqq"], created: ["qqqq"]),
            suggestion(),
        ])
        let text = try await phoneAccepts()
        XCTAssertFalse(text.changes.isEmpty, "premise: a text accept")
        XCTAssertEqual(text.orderRule, Op.currentOrderRule)
    }

    /// **The revert reads the paragraph at press time** (whole-branch review
    /// I2; #153 S4, as the Accept does). The detail view loaded the accepted
    /// `Two B.`; a Mac edit to it then synced in. Reopen & Revert, given a
    /// fresh judged read, records the Mac's words as its `prior`, the text it
    /// is putting `Two.` over, not the view's stale snapshot.
    func test_theRevertsPriorIsWhatIsOnDiskAtPressTime() async throws {
        let opening = mac("01B000000000000000000000A1", .bootstrap, at: 1, [("qqqq", nil, "Two.")],
                          seq: ["qqqq"], created: ["qqqq"])
        try book.writeFile(by: book.root.author, ops: [opening, suggestion()])
        let accept = try await phoneAccepts()
        let snapshot = try await book.phoneRead(as: book.denverPhone)
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(snapshot, docId: docId).annotations.first { $0.id == suggestionId })
        XCTAssertEqual(Deriver.derive(ops: snapshot.ops).paragraphs["qqqq"], "Two B.", "premise: the view's snapshot")

        let macEdit = mac(ULID.generate(), .typingBurst, at: 5, [("qqqq", "Two B.", "Two B, edited.")])
        XCTAssertLessThan(accept.opId, macEdit.opId, "premise: the edit is on top of the accept")
        try book.writeFile(by: book.root.author, ops: [opening, suggestion(), macEdit])

        let fresh = try await book.phoneRead(as: book.denverPhone)
        let revert = try await writer().revert(annotation, verifyingAgainst: fresh)
        XCTAssertEqual(revert.kind, .claudeAcceptRevert)
        XCTAssertEqual(revert.changes, [.init(paragraphId: "qqqq", prior: "Two B, edited.", next: "Two.")])
    }

    /// **A stale phone revert leaves the note** (whole-branch review C1; R9
    /// as corrected 2026-12-09). The Mac types `Two A.` unsynced; the phone
    /// accepts `Two B.` and a note holding `Two A.` is raised; on the Mac the
    /// writer presses Use The Other (`Two A.` is back on the page). The phone,
    /// not having that line, presses Reopen & Revert: its revert writes `Two.`
    /// from `Two B.`, and sorts after Use The Other. Its writer never saw
    /// `Two A.` chosen, so the revert does not end the record: once every
    /// line has met, both devices show `Two.` and one open note holding
    /// `Two A.`, and the suggestion is open again holding `Two B.`. No words
    /// are only in History. Since plan 4 Task 4 fix round 1 the note is the
    /// revert's own (it replaced `Two A.` unseen), replacing the collision's:
    /// it names the revert, the page shows its `Two.`, and Use The Other is
    /// offered.
    func test_aStalePhoneRevertAfterUseTheOtherLeavesTheNoteOnBothDevices() async throws {
        let opening = mac("01B000000000000000000000A1", .bootstrap, at: 1,
                          [("pppp", nil, "One."), ("qqqq", nil, "Two."), ("rrrr", nil, "Three.")],
                          seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"])
        try book.writeFile(by: book.root.author, ops: [opening, suggestion()])
        let accept = try await phoneAccepts()
        let macEdit = mac("01B000000000000000000000A3", .typingBurst, at: 3, [("qqqq", "Two.", "Two A.")])
        try book.writeFile(by: book.root.author, ops: [opening, suggestion(), macEdit])

        // The phone, holding the collision, presses Reopen & Revert.
        let seen = try await book.phoneRead(as: book.denverPhone)
        XCTAssertEqual(AnnotationLoading.read(seen, docId: docId).notes.map(\.replacedText), ["Two A."],
                       "premise: the note is raised")
        // The Mac's Use The Other, which the phone has not received: issued
        // after the accept and before the revert, so it sorts between them.
        let useTheOther = mac(ULID.generate(), .typingBurst, at: 5, [("qqqq", "Two B.", "Two A.")])
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(seen, docId: docId).annotations.first { $0.id == suggestionId })
        XCTAssertEqual(annotation.status, .accepted, "premise")
        let revert = try await writer().revert(annotation, verifyingAgainst: seen)
        XCTAssertEqual(revert.changes, [.init(paragraphId: "qqqq", prior: "Two B.", next: "Two.")],
                       "premise: the revert saw the phone's own words, not the choice")
        XCTAssertLessThan(accept.opId, useTheOther.opId, "premise")
        XCTAssertLessThan(useTheOther.opId, revert.opId, "premise: the revert sorts last")

        // Every line meets.
        try book.writeFile(by: book.root.author, ops: [opening, suggestion(), macEdit, useTheOther])
        let phoneRead = try await book.phoneRead(as: book.denverPhone)
        let ops = try await macOps()
        XCTAssertEqual(page(phoneRead.ops), ["One.", "Two.", "Three."])
        XCTAssertEqual(page(ops), page(phoneRead.ops), "one page on both devices")

        let onPhone = AnnotationLoading.read(phoneRead, docId: docId)
        XCTAssertEqual(onPhone.notes.count, 1, "the note stands, not silence")
        let note = try XCTUnwrap(onPhone.notes.first)
        XCTAssertEqual(note.status, .open)
        XCTAssertEqual(note.replacedText, "Two A.", "the writer's chosen words are held")
        // The revert's own note: it names the revert, which stands, so Use
        // The Other is offered.
        XCTAssertEqual(note.standingText, "Two.")
        XCTAssertTrue(note.canUseTheOther)
        XCTAssertEqual(note.replacedBy, revert.opId, "the revert's note, not the collision's")
        XCTAssertNotEqual(note.replacedBy, accept.opId)
        let onMac = try await macNotes()
        XCTAssertEqual(onMac.map(\.id), onPhone.notes.map(\.id), "the same note on both devices")
        XCTAssertEqual(onMac.map(\.replacedText), ["Two A."])

        let reopened = try XCTUnwrap(onPhone.annotations.first { $0.id == suggestionId })
        XCTAssertEqual(reopened.status, .open, "the reverted suggestion still holds Two B.")
        XCTAssertEqual(reopened.suggestedText, "Two B.")
    }

    // MARK: - A revert over words the phone never saw (plan 4, Task 4)

    /// The phone accepts `Two B.`; the Mac, having it, types `Two A.` on top;
    /// the phone, not having `Two A.`, presses Reopen & Revert, writing `Two.`
    /// from `Two B.`. Once the lines meet, both devices show `Two.` and one
    /// open note holding `Two A.`, raised by the revert: the Mac's words are
    /// told, not lost. `seenMacEdit` is the control (Review Focus 4): the
    /// phone had `Two A.` on screen, its revert's `prior` is them, and no
    /// note is raised.
    private func phoneRevertsOverAMacEdit(seenMacEdit: Bool) async throws -> (revert: Op, phone: [MaughamNote]) {
        let opening = mac("01B000000000000000000000A1", .bootstrap, at: 1,
                          [("pppp", nil, "One."), ("qqqq", nil, "Two."), ("rrrr", nil, "Three.")],
                          seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"])
        try book.writeFile(by: book.root.author, ops: [opening, suggestion()])
        let accept = try await phoneAccepts()
        let accepted = try await book.phoneRead(as: book.denverPhone)
        let macEdit = mac(ULID.generate(), .typingBurst, at: 5, [("qqqq", "Two B.", "Two A.")])
        XCTAssertLessThan(accept.opId, macEdit.opId, "premise: the Mac typed on the accept")
        var atPress = accepted
        if seenMacEdit {
            try book.writeFile(by: book.root.author, ops: [opening, suggestion(), macEdit])
            atPress = try await book.phoneRead(as: book.denverPhone)
        }
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(atPress, docId: docId).annotations.first { $0.id == suggestionId })
        let revert = try await writer().revert(annotation, verifyingAgainst: atPress)
        XCTAssertEqual(revert.changes,
                       [.init(paragraphId: "qqqq", prior: seenMacEdit ? "Two A." : "Two B.", next: "Two.")],
                       "premise: the revert's prior is what the phone held")
        XCTAssertEqual(revert.orderRule, Op.currentOrderRule, "premise: written under the rule")
        XCTAssertLessThan(macEdit.opId, revert.opId, "premise: the revert sorts last")

        try book.writeFile(by: book.root.author, ops: [opening, suggestion(), macEdit])
        let phoneRead = try await book.phoneRead(as: book.denverPhone)
        let ops = try await macOps()
        XCTAssertEqual(page(phoneRead.ops), ["One.", "Two.", "Three."], "the revert stands")
        XCTAssertEqual(page(ops), page(phoneRead.ops), "one page on both devices")
        let onPhone = AnnotationLoading.read(phoneRead, docId: docId).notes
        let onMac = try await macNotes()
        XCTAssertEqual(onMac.map(\.id), onPhone.map(\.id), "the same notes on both devices")
        return (revert, onPhone)
    }

    func test_aPhoneRevertOverAMacEditItNeverSawRaisesANote() async throws {
        let (revert, notes) = try await phoneRevertsOverAMacEdit(seenMacEdit: false)
        XCTAssertEqual(notes.count, 1, "told, not silent")
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(note.status, .open)
        XCTAssertEqual(note.replacedText, "Two A.", "the Mac's words are held")
        XCTAssertEqual(note.standingText, "Two.")
        XCTAssertEqual(note.replacedBy, revert.opId)
    }

    func test_aPhoneRevertThatSawTheMacEditRaisesNoNote() async throws {
        let (_, notes) = try await phoneRevertsOverAMacEdit(seenMacEdit: true)
        XCTAssertEqual(notes.map(\.replacedText), [], "the phone had the Mac's words on screen")
    }

    // MARK: - The book's number (told-not-silent plan 4, Task 3)

    private func openingAndSuggestion() -> [Op] {
        [mac("01B000000000000000000000A1", .bootstrap, at: 1, [("qqqq", nil, "Two.")],
             seq: ["qqqq"], created: ["qqqq"]),
         suggestion()]
    }

    /// **In a book at 10 the phone's Accept is plain**: no order rule, so a Mac
    /// deriving the log sees no note from it.
    func test_inABookAtTenAnAcceptThatCarriesWordsIsPlain() async throws {
        try book.setSchemaVersion(10)
        try book.writeFile(by: book.root.author, ops: openingAndSuggestion())
        let accept = try await phoneAccepts()
        XCTAssertFalse(accept.changes.isEmpty, "premise: it carries words")
        XCTAssertNil(accept.orderRule)
        let macEdit = mac("01B000000000000000000000A3", .typingBurst, at: 3, [("qqqq", "Two.", "Two A.")])
        try book.writeFile(by: book.root.author, ops: openingAndSuggestion() + [macEdit])
        let notes = try await macNotes()
        XCTAssertEqual(notes, [], "no note: nothing was marked")
    }

    /// A book at 11 marks, as before.
    func test_inABookAtElevenTheAcceptIsMarked() async throws {
        try book.setSchemaVersion(11)
        try book.writeFile(by: book.root.author, ops: openingAndSuggestion())
        let accept = try await phoneAccepts()
        XCTAssertEqual(accept.orderRule, Op.currentOrderRule)
    }

    /// And at a number above 11: 12, where a words-only build raised it
    /// (plan 5, R-A); the told rule still holds there.
    func test_inABookAboveElevenTheAcceptIsMarked() async throws {
        try book.setSchemaVersion(12)
        try book.writeFile(by: book.root.author, ops: openingAndSuggestion())
        let accept = try await phoneAccepts()
        XCTAssertEqual(accept.orderRule, Op.currentOrderRule)
    }

    /// **Review Focus 3.** A book an old Mac's save lowered to 10, whose log
    /// already holds a told-rule Mac line and an open note: the phone still
    /// lists the note, and its own Accept is plain.
    func test_aLoweredBookStillShowsItsNoteAndTheAcceptIsPlain() async throws {
        let opening = openingAndSuggestion()
        let other = Op(opId: "01B000000000000000000000A5", docId: docId,
                       at: Date(timeIntervalSince1970: 2.5),
                       device: book.root.author.deviceId, session: "s", kind: .claudeSuggestion,
                       changes: [.init(paragraphId: "qqqq", prior: "Two.", next: "Two C.")],
                       provenance: .init(sessionId: "s", annotationBody: "another"))
        // A told-rule Mac line replaced words: a note is open in this log.
        let macAccept = Op(
            opId: "01B000000000000000000000A6", docId: docId, at: Date(timeIntervalSince1970: 3),
            device: book.root.author.deviceId, session: "s", kind: .claudeAccept,
            changes: [.init(paragraphId: "qqqq", prior: "Two.", next: "Two C.")],
            provenance: .init(sessionId: "s", sourceAnnotationId: other.opId)).markedStepTwo()
        let macEdit = mac("01B000000000000000000000A4", .typingBurst, at: 2.8, [("qqqq", "Two.", "Two A.")])
        try book.writeFile(by: book.root.author, ops: opening + [other, macEdit, macAccept])
        let before = try await book.phoneRead(as: book.denverPhone)
        let noteCount = AnnotationLoading.read(before, docId: docId).notes.count
        XCTAssertEqual(noteCount, 1, "premise: a note is open in the log")

        try book.setSchemaVersion(10)
        let after = try await book.phoneRead(as: book.denverPhone)
        XCTAssertEqual(AnnotationLoading.read(after, docId: docId).notes.count, noteCount,
                       "the phone still lists the note")
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(after, docId: docId).annotations.first { $0.id == suggestionId })
        let accept = try await writer().accept(annotation, verifyingAgainst: after)
        XCTAssertFalse(accept.changes.isEmpty, "premise: words")
        XCTAssertNil(accept.orderRule, "the number is what the phone asks, not the log")
    }

    /// **Review Focus 5.** No readable number is "not at 11": a torn manifest
    /// and no manifest both write plain, each on a fresh book and log so the
    /// accept carries words (the premise, asserted).
    func test_noReadableNumberWritesPlain() async throws {
        try book.writeFile(by: book.root.author, ops: openingAndSuggestion())
        try book.setSchemaVersion(nil)
        let torn = try await phoneAccepts()
        XCTAssertFalse(torn.changes.isEmpty, "premise: it carries words")
        XCTAssertNil(torn.orderRule, "torn manifest")

        book.remove()
        book = try PhoneNarrowedBook()
        try book.writeRegister()
        try book.writeFile(by: book.root.author, ops: openingAndSuggestion())
        try FileManager.default.removeItem(
            at: book.projectURL.appendingPathComponent(ProjectManifest.fileName))
        let missing = try await phoneAccepts()
        XCTAssertFalse(missing.changes.isEmpty, "premise: it carries words")
        XCTAssertNil(missing.orderRule, "no manifest")
    }

    /// **The manifest is faulted in before its number is read**: an evicted
    /// file reads empty with no error, which would write plain in a book at
    /// 11. The fake filesystem reports a placeholder; the press asks for the
    /// download, and the book (at 11, real file) is marked.
    func test_theManifestIsDownloadedBeforeItsNumberIsRead() async throws {
        let fs = FakeUbiquitousFileSystem(snapshots: [
            UbiquitousDownloadSnapshot(status: .notDownloaded), UbiquitousDownloadSnapshot(status: .current),
        ])
        try book.writeFile(by: book.root.author, ops: openingAndSuggestion())
        var w = writer()
        w.io = CoordinatedFileIO(fileSystem: fs)
        let fresh = try await book.phoneRead(as: book.denverPhone)
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(fresh, docId: docId).annotations.first { $0.id == suggestionId })
        let accept = try await w.accept(annotation, verifyingAgainst: fresh)
        XCTAssertEqual(fs.observedStartCalls, 1, "the manifest was asked for before the read")
        XCTAssertEqual(accept.orderRule, Op.currentOrderRule)
    }

    func test_theRevertThatPutsWordsBackIsPlainInABookAtTen() async throws {
        try book.writeFile(by: book.root.author, ops: openingAndSuggestion())
        _ = try await phoneAccepts()
        try book.setSchemaVersion(10)
        let read = try await book.phoneRead(as: book.denverPhone)
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(read, docId: docId).annotations.first { $0.id == suggestionId })
        let restore = try writer().makeRevert(for: annotation, verifyingAgainst: read)
        XCTAssertFalse(restore.changes.isEmpty, "premise")
        XCTAssertNil(restore.orderRule)
    }

    // MARK: - An accept that split or emptied its paragraph

    /// "One." / "Two." / "Three.", a suggestion of `next` on "Two." accepted
    /// on the Mac, and the Mac's next burst: the pieces paragraphs of their
    /// own, or the emptied one gone.
    private func reshapedByAccept(_ next: String, burst: Op) -> [Op] {
        [mac("01B000000000000000000000A1", .bootstrap, at: 1,
             [("pppp", nil, "One."), ("qqqq", nil, "Two."), ("rrrr", nil, "Three.")],
             seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"]),
         Op(opId: suggestionId, docId: docId, at: Date(timeIntervalSince1970: 2),
            device: book.root.author.deviceId, session: "s", kind: .claudeSuggestion,
            changes: [.init(paragraphId: "qqqq", prior: "Two.", next: next)],
            provenance: .init(sessionId: "s", annotationBody: "b")),
         Op(opId: "01B000000000000000000000A3", docId: docId, at: Date(timeIntervalSince1970: 3),
            device: book.root.author.deviceId, session: "s", kind: .claudeAccept,
            changes: [.init(paragraphId: "qqqq", prior: "Two.", next: next)],
            provenance: .init(sessionId: "s", sourceAnnotationId: suggestionId), orderRule: Op.currentOrderRule),
         burst]
    }

    private func splitBurst(second: String = "Two C.") -> Op {
        mac("01B000000000000000000000A4", .typingBurst, at: 4,
            [("qqqq", "Two B.\n\nTwo C.", "Two B."), ("ssss", nil, second)],
            seq: ["pppp", "qqqq", "ssss", "rrrr"], created: ["ssss"])
    }

    private var emptiedBurst: Op {
        Op(opId: "01B000000000000000000000A4", docId: docId, at: Date(timeIntervalSince1970: 4),
           device: book.root.author.deviceId, session: "s", kind: .typingBurst, changes: [],
           sequence: ["pppp", "rrrr"],
           removed: [Op.Removal(paragraphId: "qqqq", witness: "01B000000000000000000000A3")],
           orderRule: Op.currentOrderRule)
    }

    private func reopenAndRevert(asksFirst: Bool = false) async throws -> Op {
        let read = try await book.phoneRead(as: book.denverPhone)
        let annotation = try XCTUnwrap(
            AnnotationLoading.read(read, docId: docId).annotations.first { $0.id == suggestionId })
        XCTAssertEqual(annotation.status, .accepted, "premise")
        XCTAssertEqual(AnnotationWriter.acceptedTextDrifted(annotationId: suggestionId, in: read), asksFirst, "the drift confirm")
        return try await writer().revert(annotation, verifyingAgainst: read)
    }

    func test_reopenAndRevertPutsBackWhatStoodBeforeASplitOrEmptyingAccept() async throws {
        for (next, burst) in [("Two B.\n\nTwo C.", splitBurst()), ("", emptiedBurst)] {
            book.remove()
            book = try PhoneNarrowedBook()
            try book.writeRegister()
            try book.writeFile(by: book.root.author, ops: reshapedByAccept(next, burst: burst))
            _ = try await reopenAndRevert()
            let ops = try await macOps()
            XCTAssertEqual(page(ops), ["One.", "Two.", "Three."], "the Mac's page, suggested \(next)")
            let notes = try await macNotes()
            XCTAssertEqual(notes, [], "nothing lost, so nothing told")
            let after = try await book.phoneRead(as: book.denverPhone)
            XCTAssertEqual(
                AnnotationLoading.read(after, docId: docId).annotations.first { $0.id == suggestionId }?.status, .open)
        }
    }

    func test_reopenAndRevertOfAChangedPieceIsRefusedAndTold() async throws {
        try book.writeFile(by: book.root.author,
                           ops: reshapedByAccept("Two B.\n\nTwo C.", burst: splitBurst(second: "Two C more.")))
        let before = try await macOps().count
        do {
            _ = try await reopenAndRevert()
            XCTFail("refused")
        } catch let error as AnnotationWriter.WriteError {
            XCTAssertEqual(error.localizedDescription,
                           "This change can't be reverted because the paragraphs it made have been changed since.")
        }
        let after = try await macOps().count
        XCTAssertEqual(after, before, "nothing appended")
    }

    /// The writer retyped the emptied paragraph in its place on the Mac: the
    /// phone reopens the note and writes no words, as the Mac does.
    func test_reopenAndRevertOverWordsPutBackByHandWritesNone() async throws {
        let burst = Op(
            opId: "01B000000000000000000000A4", docId: docId, at: Date(timeIntervalSince1970: 4),
            device: book.root.author.deviceId, session: "s", kind: .typingBurst,
            changes: [.init(paragraphId: "ssss", prior: nil, next: "Two.")], sequence: ["pppp", "ssss", "rrrr"],
            removed: [Op.Removal(paragraphId: "qqqq", witness: "01B000000000000000000000A3")],
            orderRule: Op.currentOrderRule, created: ["ssss"])
        try book.writeFile(by: book.root.author, ops: reshapedByAccept("", burst: burst))
        let line = try await reopenAndRevert(asksFirst: true)
        XCTAssertTrue(line.changes.isEmpty && line.sequence == nil)
        let ops = try await macOps()
        XCTAssertEqual(page(ops), ["One.", "Two.", "Three."])
    }

    /// A new paragraph typed on the Mac where the emptied one stood: the
    /// Mac reads the phone's Revert in the order the phone gave it.
    func test_reopenAndRevertBesideANewParagraphKeepsItsPlace() async throws {
        let burst = Op(
            opId: "01B000000000000000000000A4", docId: docId, at: Date(timeIntervalSince1970: 4),
            device: book.root.author.deviceId, session: "s", kind: .typingBurst,
            changes: [.init(paragraphId: "ssss", prior: nil, next: "Mine.")], sequence: ["pppp", "ssss", "rrrr"],
            removed: [Op.Removal(paragraphId: "qqqq", witness: "01B000000000000000000000A3")],
            orderRule: Op.currentOrderRule, created: ["ssss"], arrangedFrom: ["pppp", "qqqq", "rrrr"])
        try book.writeFile(by: book.root.author, ops: reshapedByAccept("", burst: burst))
        let line = try await reopenAndRevert()
        XCTAssertEqual(line.sequence, ["pppp", "qqqq", "ssss", "rrrr"])
        let ops = try await macOps()
        XCTAssertEqual(page(ops), ["One.", "Two.", "Mine.", "Three."])
    }

    /// A book below 11 takes no marked line, and this revert is one: refused.
    func test_inABookAtTenTheReshapedRevertIsRefused() async throws {
        for (next, burst, sentence) in [
            ("Two B.\n\nTwo C.", splitBurst(), SuggestionSplice.revertRefusedSentence(.split)),
            ("", emptiedBurst, SuggestionSplice.revertGoneSentence()),
        ] {
            try book.writeFile(by: book.root.author, ops: reshapedByAccept(next, burst: burst))
            try book.setSchemaVersion(10)
            do {
                _ = try await reopenAndRevert()
                XCTFail("refused")
            } catch let error as AnnotationWriter.WriteError {
                XCTAssertEqual(error.localizedDescription, sentence)
            }
        }
    }

    // MARK: - A log with no step-2 line (Review Focus 3)

    /// The lines of a book only older builds have written: no order rule
    /// anywhere. `ssss` was deleted (an old order that leaves it out), then a
    /// stale old Mac typed into it; `rrrr` was edited.
    private func oldBook() -> [Op] {
        [mac("01B000000000000000000000A1", .bootstrap, at: 1,
             [("pppp", nil, "One."), ("qqqq", nil, "Two."), ("rrrr", nil, "Three."),
              ("ssss", nil, "Four.")],
             seq: ["pppp", "qqqq", "rrrr", "ssss"], told: false),
         suggestion(),
         mac("01B000000000000000000000A3", .typingBurst, at: 3,
             [("rrrr", "Three.", "Three, later.")], seq: ["pppp", "qqqq", "rrrr"], told: false),
         mac("01B000000000000000000000A4", .typingBurst, at: 4,
             [("ssss", "Four.", "Four, stale.")], told: false)]
    }

    /// **Marking changes nothing the Accept does not touch.** The same phone
    /// Accept, marked and unmarked, in a log that has no other step-2 line:
    /// the page derives the same, paragraph for paragraph and in order, on the
    /// phone and as the Mac reads the files.
    func test_inALogWithNoStepTwoLineMarkingChangesNoOtherParagraph() async throws {
        try book.writeFile(by: book.root.author, ops: oldBook())
        let accept = try await phoneAccepts()
        XCTAssertEqual(accept.orderRule, Op.currentOrderRule, "premise: the accept is marked")

        for (surface, ops) in [("phone", try await book.phoneRead(as: book.denverPhone).ops),
                               ("mac", try await macOps())] {
            XCTAssertEqual(ops.filter { $0.orderRule != nil }.map(\.opId), [accept.opId],
                           "premise (\(surface)): the accept is the log's one step-2 line")
            let before = Deriver.deriveWithSequenceFallback(
                ops: ops.map { $0.opId == accept.opId ? unmarked($0) : $0 })
            let after = Deriver.deriveWithSequenceFallback(ops: ops)
            XCTAssertEqual(before.sequence, ["pppp", "qqqq", "rrrr"], "premise (\(surface))")
            XCTAssertEqual(after.sequence, before.sequence, "\(surface): the same paragraphs, in order")
            for id in before.sequence where id != "qqqq" {
                XCTAssertEqual(after.paragraphs[id], before.paragraphs[id], "\(surface): \(id)")
            }
            XCTAssertEqual(after.paragraphs["qqqq"], "Two B.", surface)
            XCTAssertEqual(before.paragraphs["qqqq"], "Two B.", surface)
            XCTAssertTrue(after.replaced.isEmpty, "\(surface): nothing replaced unseen")
        }
    }

    /// **What marking does change, on the paragraph it touches.** An older
    /// Mac deleted `Two.` (an order line that leaves it out) without the phone
    /// having seen it, and the phone accepted into it. Unmarked, the newest
    /// order wins and the accepted words leave the page silently; marked, a
    /// step-2 text change puts its paragraph back in play (the fold's T-2,
    /// RULING-68: a delete that had not seen the latest words brings the
    /// paragraph back). The other paragraphs are unmoved.
    func test_anOlderMacsUnseenDeleteOfTheAcceptedParagraphBringsItBack() async throws {
        let opening = mac("01B000000000000000000000A1", .bootstrap, at: 1,
                          [("pppp", nil, "One."), ("qqqq", nil, "Two."), ("rrrr", nil, "Three.")],
                          seq: ["pppp", "qqqq", "rrrr"], told: false)
        try book.writeFile(by: book.root.author, ops: [opening, suggestion()])
        let accept = try await phoneAccepts()
        try book.writeFile(by: book.root.author, ops: [
            opening, suggestion(),
            mac("01B000000000000000000000A3", .typingBurst, at: 3, [], seq: ["pppp", "rrrr"],
                told: false),
        ])
        let ops = try await book.phoneRead(as: book.denverPhone).ops
        XCTAssertEqual(page(ops.map { $0.opId == accept.opId ? unmarked($0) : $0 }),
                       ["One.", "Three."], "premise: unmarked, the accepted words left silently")
        XCTAssertEqual(page(ops), ["One.", "Two B.", "Three."])
        let onMac = try await macOps()
        XCTAssertEqual(page(onMac), ["One.", "Two B.", "Three."])
    }
}
