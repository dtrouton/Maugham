import XCTest
import SwiftUI
import MaughamCore
@testable import Maugham

/// Recorded, not guessed, plan 2a Task 2, fix round 1 (C1): an Accept of a
/// suggestion left on a paragraph a join has since taken into another is
/// planned by Core's one rule (`SuggestionSplice.planAccept(…anchoredOn:…)`).
/// A whole-paragraph suggestion is refused with its own sentence and nothing
/// is written, so the survivor's own words stay; a span found exactly once in
/// the survivor is spliced there. Through `Document.acceptAnnotation`, the
/// path the pane, the card and the bulk bar all take.
@MainActor
final class AcceptReshapedTests: XCTestCase {

    private var temp: TempDirectory!
    override func setUp() async throws { temp = TempDirectory() }
    override func tearDown() async throws { temp = nil }

    private struct Joined { let doc: Document; let late: String; let rain: String; let note: String }

    /// "It was late." | "Rain." with a suggestion on "Rain." (`span` or the
    /// whole paragraph), then this Mac's join of "Rain." into "It was late."
    /// written as a rule-5 line with its record, as the join writer will.
    /// `guessed`: the same line written as the word matcher's guess (a
    /// guessed removal naming "It was late." its likely successor, Task 3).
    private func joined(suggesting suggestion: String, span: SpanAnchor? = nil,
                        guessed: Bool = false) async throws -> Joined {
        let url = temp.url.appendingPathComponent("ARS-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        let path = "manuscript/c1.md"
        try Data("It was late.\n\nRain.\n".utf8).write(to: url.appendingPathComponent(path))
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-test", title: "C1", type: .document, path: path)],
            research: [])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: url.appendingPathComponent("project.maugham.json"))
        let doc = try await Document.load(
            url: url.appendingPathComponent(path), device: "m", session: "s", presenter: nil)
        let late = try XCTUnwrap(doc.sequence.first)
        let rain = try XCTUnwrap(doc.sequence.last)
        let note = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: rain, body: "b", suggestedText: suggestion, span: span)
        let witness = try XCTUnwrap(doc.opLogSnapshot.last {
            !Document.isAnnotationOpKind($0.kind) && $0.changes.contains { $0.paragraphId == rain }
        }?.opId)
        try await OpLogStore(projectURL: url).append(Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(), device: "m", session: "s",
            kind: .typingBurst,
            changes: [Op.ParagraphChange(paragraphId: late, prior: "It was late.", next: "It was late. Rain.")],
            sequence: [late], removed: [Op.Removal(paragraphId: rain, witness: witness, into: late, guess: guessed)],
            orderRule: Op.currentOrderRule, guessed: guessed ? [late] : nil))
        try await doc.handleExternalLogChange()
        XCTAssertEqual(doc.sequence, [late], "premise: the join (or the guess) holds")
        XCTAssertEqual(doc.paragraph(id: late), "It was late. Rain.")
        return Joined(doc: doc, late: late, rain: rain, note: note)
    }

    func test_aWholeParagraphSuggestionOnAJoinedParagraphIsRefused_andTheSurvivorKeepsItsWords() async throws {
        let j = try await joined(suggesting: "Rain fell.")
        let lines = j.doc.opLogSnapshot.count
        do {
            try await j.doc.acceptAnnotation(id: j.note)
            XCTFail("refused")
        } catch AnnotationAcceptError.suggestionParagraphReshaped(let why) {
            XCTAssertEqual(why, .joined)
        }
        XCTAssertEqual(j.doc.opLogSnapshot.count, lines, "nothing appended")
        XCTAssertEqual(j.doc.paragraph(id: j.late), "It was late. Rain.", "the survivor's own words stay")
        XCTAssertEqual(j.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == j.note }?.status, .open)

        // The pane, the card and the bulk bar say why.
        XCTAssertEqual(EditorHost.cardRefusalText(.suggestionParagraphReshaped(.joined)),
                       SuggestionSplice.reshapedSentence(.joined))
        let annotation = try XCTUnwrap(j.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == j.note })
        XCTAssertEqual(ResolveDialogs.acceptRefusalMessage(
            for: ResolveNoteTarget(document: j.doc, annotation: annotation, acceptRefusal: .suggestionParagraphReshaped(.joined))),
            SuggestionSplice.reshapedSentence(.joined))
        let outcome = await AnnotationBulkActions.perform(.accept, on: [j.note], in: j.doc, undoManager: nil)
        XCTAssertEqual(outcome.reshaped, [j.note])
        XCTAssertEqual(outcome.notice,
                       "0 of 1 accepted. One suggestion wasn’t applied — its paragraph was joined, split or moved since it was made. Make that change by hand.")
        await j.doc.close()
    }

    /// Task 3's review, C1-G, through the Mac's real path: "Rain." pasted
    /// onto the end of "It was late." by an edit the editor could not
    /// describe; the matcher guesses "Rain." away into it. Accept refuses and
    /// "It was late. Rain." keeps its words.
    func test_aWholeParagraphSuggestionThroughAGuessedHomeIsRefused_andTheHomeKeepsItsWords() async throws {
        let j = try await joined(suggesting: "Rain fell.", guessed: true)
        let lines = j.doc.opLogSnapshot.count
        do {
            try await j.doc.acceptAnnotation(id: j.note)
            XCTFail("refused")
        } catch AnnotationAcceptError.suggestionParagraphReshaped(let why) {
            XCTAssertEqual(why, .guessed)
        }
        XCTAssertEqual(j.doc.opLogSnapshot.count, lines, "nothing appended")
        XCTAssertEqual(j.doc.paragraph(id: j.late), "It was late. Rain.", "the home keeps its words")
        await j.doc.close()
    }

    func test_aSpanFoundOnceInTheSurvivorIsSplicedThere() async throws {
        let j = try await joined(suggesting: "Snow", span: SpanAnchor(quote: "Rain", prefix: "", suffix: ".", posHint: 0))
        try await j.doc.acceptAnnotation(id: j.note)
        XCTAssertEqual(j.doc.paragraph(id: j.late), "It was late. Snow.")
        await j.doc.close()
    }
}
