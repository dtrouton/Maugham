import XCTest
import MaughamCore
@testable import Maugham

/// #173 R3: a Revert of an accepted suggestion whose paragraph was since
/// joined into another writes nothing and is told, through every Mac path
/// that reverts (the pane's press, accept's ⌘Z), and the row draws it
/// disabled with the same sentence. Where it writes is Core's one answer
/// (`SuggestionSplice.revertTarget`), the phone's too; so is the drift
/// confirm (`SuggestionSplice.acceptedTextDrifted`).
@MainActor
final class RevertReshapedTests: XCTestCase {

    private var temp: TempDirectory!
    override func setUp() async throws { temp = TempDirectory() }
    override func tearDown() async throws { temp = nil }

    private struct Accepted { let doc: Document; let late: String; let rain: String; let note: String; let um: UndoManager }

    /// "It was late." | "Rain." with a suggestion on "Rain." accepted
    /// ("Rain fell."), its ⌘Z registered on `um`.
    private func accepted(_ md: String = "It was late.\n\nRain.\n") async throws -> Accepted {
        let url = temp.url.appendingPathComponent("RRS-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        let path = "manuscript/c1.md"
        try Data(md.utf8).write(to: url.appendingPathComponent(path))
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-test", title: "C1", type: .document, path: path)],
            research: [])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: url.appendingPathComponent("project.maugham.json"))
        let doc = try await Document.load(
            url: url.appendingPathComponent(path), device: "m", session: "s", presenter: nil)
        let late = try XCTUnwrap(doc.sequence.first)
        let rain = doc.sequence[1]
        let note = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: rain, body: "b", suggestedText: "Rain fell.")
        let um = UndoManager()
        try await doc.acceptAnnotation(id: note, undoManager: um)
        XCTAssertEqual(doc.paragraph(id: rain), "Rain fell.", "premise: accepted")
        return Accepted(doc: doc, late: late, rain: rain, note: note, um: um)
    }

    /// Another Mac joins "Rain fell." into "It was late.", having seen the
    /// accept's words (a rule-5 line with its record).
    private func joinFromAnotherMac(_ a: Accepted) async throws {
        let accept = try XCTUnwrap(a.doc.opLogSnapshot.last { $0.kind == .claudeAccept }?.opId)
        try await OpLogStore(projectURL: a.doc.opStore.projectURL).append(Op(
            opId: ULID.generate(), docId: a.doc.docId, at: Date(), device: "other", session: "s2",
            kind: .typingBurst,
            changes: [Op.ParagraphChange(paragraphId: a.late, prior: "It was late.", next: "It was late. Rain fell.")],
            sequence: [a.late], removed: [Op.Removal(paragraphId: a.rain, witness: accept, into: a.late)],
            orderRule: Op.currentOrderRule))
        try await a.doc.handleExternalLogChange()
        XCTAssertEqual(a.doc.sequence, [a.late], "premise: the join holds")
        XCTAssertEqual(a.doc.paragraph(id: a.late), "It was late. Rain fell.")
    }

    private func notices(during body: () async throws -> Void) async rethrows -> [String] {
        var seen: [String] = []
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let m = note.userInfo?[MaughamEvent.noticeMessageKey] as? String { seen.append(m) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try await body()
        return seen
    }

    private func status(_ doc: Document, _ id: String) -> AnnotationStatus? {
        doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == id }?.status
    }

    private let sentence = "This change can't be reverted because its paragraph has been joined with another since."

    /// The pane's Revert: refused, nothing written, said; the row draws it
    /// disabled saying the same.
    func test_aJoinedAcceptsRevertWritesNothingAndIsTold() async throws {
        let a = try await accepted()
        try await joinFromAnotherMac(a)
        let lines = a.doc.opLogSnapshot.count

        do {
            try await a.doc.revertAcceptedAnnotation(id: a.note)
            XCTFail("refused")
        } catch let refusal as AnnotationRevertError {
            XCTAssertEqual(refusal, .paragraphReshaped(.joined))
        }
        var said: [ResolveNoteVerbs.RevertPress] = []
        let posted = await notices {
            said.append(await ResolveNoteVerbs.revert(a.note, in: a.doc, undoManager: nil, mayWrite: nil))
        }
        XCTAssertEqual(said, [.refused(sentence)])
        XCTAssertEqual(posted, [sentence], "the press is told, never swallowed")
        XCTAssertEqual(a.doc.opLogSnapshot.count, lines, "nothing appended")
        XCTAssertEqual(a.doc.paragraph(id: a.late), "It was late. Rain fell.", "the survivor keeps its words")
        XCTAssertEqual(status(a.doc, a.note), .accepted)

        let ann = try XCTUnwrap(a.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == a.note })
        let refused = a.doc.revertRefusals()
        XCTAssertEqual(refused, [a.note: .joined])
        XCTAssertFalse(AnnotationRowPolicy.revertEnabled(ann, livePids: Set(a.doc.sequence), refused: refused),
                       "the row draws Revert disabled")
        XCTAssertTrue(AnnotationRowPolicy.revertEnabled(ann, livePids: Set(a.doc.sequence)),
                      "premise of the defect: the survivor is live, so its paragraph alone enables it")
        XCTAssertEqual(AnnotationRowPolicy.revertDisabledHelp(ann, refused: refused), sentence)
        await a.doc.close()
    }

    /// **Review I1: the other direction of a join.** The writer joins the
    /// next paragraph up into the accepted one (Backspace at its start):
    /// the accepted paragraph is the survivor, and its words now hold
    /// "Morning came." too. Revert would set it back to "Rain." and take
    /// them off the page, and its ⌘Z (a re-accept) would not bring them
    /// back: refused and told, unsaved and saved, nothing written.
    func test_anAcceptWhoseParagraphAbsorbedTheNextIsRefusedAndTold() async throws {
        let a = try await accepted(Self.withMorning)
        joinMorningIntoRain(a)
        XCTAssertEqual(a.doc.revertRefusals(), [a.note: .joined], "unsaved: the row already draws it disabled")

        try await a.doc.flushBurstNow()
        XCTAssertEqual(a.doc.revertRefusals(), [a.note: .joined], "saved")
        XCTAssertFalse(a.doc.acceptedTextDrifted(annotationId: a.note), "refused: no confirm")
        let lines = a.doc.opLogSnapshot.count
        var said: [ResolveNoteVerbs.RevertPress] = []
        let posted = await notices {
            said.append(await ResolveNoteVerbs.revert(a.note, in: a.doc, undoManager: nil, mayWrite: nil))
        }
        XCTAssertEqual(said, [.refused(sentence)])
        XCTAssertEqual(posted, [sentence])
        XCTAssertEqual(a.doc.opLogSnapshot.count, lines, "nothing appended")
        XCTAssertEqual(a.doc.paragraph(id: a.rain), "Rain fell.Morning came.", "the absorbed words stay")
        XCTAssertEqual(status(a.doc, a.note), .accepted)
        await a.doc.close()
    }

    private static let withMorning = "It was late.\n\nRain.\n\nMorning came.\n"

    /// Backspace at the start of "Morning came.", through the editor's door
    /// (unsaved).
    private func joinMorningIntoRain(_ a: Accepted, file: StaticString = #filePath, line: UInt = #line) {
        let text = a.doc.displayText
        let seam = (text as NSString).range(of: "\n\nMorning").location
        XCTAssertNotEqual(seam, NSNotFound, "premise: \(text)", file: file, line: line)
        let reporter = EditIdentityReporter()
        a.doc.noteEditIdentity(.undoGroupBoundary, from: reporter)
        a.doc.recordCommittedEdit(CommittedEdit(range: seam..<(seam + 2), replacement: "", act: .typing), from: reporter)
        a.doc.setFullText(text.replacingOccurrences(of: "\n\nMorning", with: "Morning"))
        XCTAssertNotNil(a.doc.lastIdentityOutcome, "premise: the door chose, no fallback", file: file, line: line)
        XCTAssertEqual(a.doc.sequence, [a.late, a.rain], "premise: joined into the accepted paragraph",
                       file: file, line: line)
    }

    /// The control: a join the writer saved BEFORE the accept is part of
    /// what the accept wrote over (its `prior` holds those words), so its
    /// Revert writes, read from this Document's own unsaved-since-take-in
    /// record of the join's line.
    func test_anAcceptMadeAfterTheJoinStillReverts() async throws {
        let a = try await accepted(Self.withMorning)
        let press = await ResolveNoteVerbs.revert(a.note, in: a.doc, undoManager: nil, mayWrite: nil)
        XCTAssertEqual(press, .done, "premise: back to \"Rain.\"")
        joinMorningIntoRain(a)
        try await a.doc.flushBurstNow()
        XCTAssertEqual(a.doc.paragraph(id: a.rain), "Rain.Morning came.")
        let note = try await a.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: a.rain, body: "b", suggestedText: "Rain fell. Morning came.")
        try await a.doc.acceptAnnotation(id: note, undoManager: nil)
        XCTAssertEqual(a.doc.revertRefusals()[note], nil, "the join is older than this accept")
        let again = await ResolveNoteVerbs.revert(note, in: a.doc, undoManager: nil, mayWrite: nil)
        XCTAssertEqual(again, .done)
        XCTAssertEqual(a.doc.paragraph(id: a.rain), "Rain.Morning came.", "back to what the accept wrote over")
        await a.doc.close()
    }

    /// **Review M5a: the Settled section's refusals are walked once per
    /// change** (tripwire 4: it asks in `body`). Two asks with nothing
    /// changed walk the log once; a join typed (unsaved) is a change, and so
    /// is the line that saves it.
    func test_theRefusalsAreWalkedOncePerChange() async throws {
        let a = try await accepted(Self.withMorning)
        let walks = a.doc.revertRefusalsWalksForTesting
        XCTAssertEqual(a.doc.revertRefusals(), [:])
        XCTAssertEqual(a.doc.revertRefusals(), [:])
        XCTAssertEqual(a.doc.revertRefusalsWalksForTesting, walks + 1, "two renders, nothing changed: one walk")

        joinMorningIntoRain(a)
        XCTAssertEqual(a.doc.revertRefusals(), [a.note: .joined], "a typed join is seen at once")
        XCTAssertEqual(a.doc.revertRefusalsWalksForTesting, walks + 2)
        try await a.doc.flushBurstNow()
        XCTAssertEqual(a.doc.revertRefusals(), [a.note: .joined])
        XCTAssertEqual(a.doc.revertRefusals(), [a.note: .joined])
        XCTAssertEqual(a.doc.revertRefusalsWalksForTesting, walks + 3, "the saving line is one change")
        await a.doc.close()
    }

    /// Accept's ⌘Z is the same revert: declined, nothing written, said.
    func test_aJoinedAcceptsUndoIsDeclinedAndTold() async throws {
        let a = try await accepted()
        try await joinFromAnotherMac(a)
        let lines = a.doc.opLogSnapshot.count
        XCTAssertTrue(a.um.canUndo, "premise: the accept's ⌘Z is on the stack")

        let posted = await notices {
            a.um.undo()
            await a.doc.awaitPendingUndoWork()
        }
        XCTAssertEqual(posted, [sentence])
        XCTAssertEqual(a.doc.opLogSnapshot.count, lines, "nothing appended")
        XCTAssertEqual(a.doc.paragraph(id: a.late), "It was late. Rain fell.")
        XCTAssertEqual(Document.UndoDecline.revertJoined.sentence(count: 2),
                       "These 2 changes can't be reverted because their paragraphs have been joined with others since.")
        await a.doc.close()
    }

    /// The control: a plain accepted paragraph still reverts, and is offered.
    func test_anUnjoinedAcceptStillReverts() async throws {
        let a = try await accepted()
        XCTAssertEqual(a.doc.revertRefusals(), [:])
        let press = await ResolveNoteVerbs.revert(a.note, in: a.doc, undoManager: nil, mayWrite: nil)
        XCTAssertEqual(press, .done)
        XCTAssertEqual(a.doc.paragraph(id: a.rain), "Rain.")
        XCTAssertEqual(status(a.doc, a.note), .open)
        await a.doc.close()
    }

    /// **The twin**: the Mac's drift confirm is the answer the phone gets
    /// from Core over the same log (`SuggestionSplice.acceptedTextDrifted`
    /// over a cold derive, as `AnnotationWriter.acceptedTextDrifted` asks):
    /// as accepted, typed over, and joined.
    func test_theMacsDriftConfirmIsThePhones() async throws {
        let a = try await accepted()
        func phone() -> Bool {
            let ops = a.doc.opLogSnapshot
            return SuggestionSplice.acceptedTextDrifted(
                annotationId: a.note, ops: ops, in: Deriver.deriveWithSequenceFallback(ops: ops))
        }
        XCTAssertFalse(a.doc.acceptedTextDrifted(annotationId: a.note))
        XCTAssertEqual(a.doc.acceptedTextDrifted(annotationId: a.note), phone(), "as accepted")

        a.doc.setParagraph(id: a.rain, text: "Rain fell hard.")
        try await a.doc.flushBurstNow()
        XCTAssertTrue(a.doc.acceptedTextDrifted(annotationId: a.note))
        XCTAssertEqual(a.doc.acceptedTextDrifted(annotationId: a.note), phone(), "typed over")
        await a.doc.close()

        let b = try await accepted()
        try await joinFromAnotherMac(b)
        let ops = b.doc.opLogSnapshot
        XCTAssertFalse(b.doc.acceptedTextDrifted(annotationId: b.note), "joined: the press refuses, no confirm")
        XCTAssertEqual(b.doc.acceptedTextDrifted(annotationId: b.note),
                       SuggestionSplice.acceptedTextDrifted(
                        annotationId: b.note, ops: ops, in: Deriver.deriveWithSequenceFallback(ops: ops)), "joined")
        await b.doc.close()
    }
}
