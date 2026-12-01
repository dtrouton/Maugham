import XCTest
import SwiftUI
import MaughamCore
@testable import Maugham

/// #153 Task 1: the refusal of a suggestion that was applied once and whose
/// paragraph has changed since. Its own error, one Core sentence, nothing
/// appended, the note left open, and Archive there for the writer to press.
@MainActor
final class AcceptChangedSinceAppliedTests: XCTestCase {

    private var temp: TempDirectory!
    override func setUp() async throws { temp = TempDirectory() }
    override func tearDown() async throws { temp = nil }

    private struct Note { let doc: Document; let pid: String; let id: String
        let store: ProjectStore; let documentStore: DocumentStore }

    /// Accept → a peer's archive → Reopen → the paragraph now reads `now`.
    private func appliedOnce(
        _ original: String, quote: String, _ suggestion: String, now: String
    ) async throws -> Note {
        let url = temp.url.appendingPathComponent("ACSA-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        let path = "manuscript/c1.md"
        try Data(original.utf8).write(to: url.appendingPathComponent(path))
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-test", title: "C1", type: .document, path: path)],
            research: [])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: url.appendingPathComponent("project.maugham.json"))
        let doc = try await Document.load(
            url: url.appendingPathComponent(path), device: "m", session: "s", presenter: nil)
        let store = try await ProjectStore.load(from: url)
        let documentStore = try await DocumentStore.open(url: url)
        store.documentStore = documentStore
        documentStore.register(document: doc, for: path)

        let pid = try XCTUnwrap(doc.sequence.first)
        let lower = original.distance(
            from: original.startIndex, to: try XCTUnwrap(original.range(of: quote)).lowerBound)
        let id = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "b", suggestedText: suggestion,
            span: SpanAnchorResolver.capture(in: original, range: lower..<(lower + quote.count)))
        try await doc.acceptAnnotation(id: id)
        try await OpLogStore(projectURL: url).append(Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(), device: "peer", session: "p",
            kind: .claudeArchive, changes: [], sequence: nil,
            provenance: Op.Provenance(sessionId: "p", sourceAnnotationId: id)))
        try await doc.handleExternalLogChange()
        try await doc.reopenAnnotation(id: id)
        doc.setParagraph(id: pid, text: now)
        try await doc.flushBurstNow()
        return Note(doc: doc, pid: pid, id: id, store: store, documentStore: documentStore)
    }

    private func note(_ n: Note) throws -> Annotation {
        try XCTUnwrap(n.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == n.id })
    }

    private func assertUntouched(_ n: Note, _ text: String, _ lines: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(n.doc.opLogSnapshot.count, lines, "nothing appended", file: file, line: line)
        XCTAssertEqual(n.doc.paragraph(id: n.pid), text, file: file, line: line)
        XCTAssertEqual(try note(n).status, .open, file: file, line: line)
    }

    private let original = "The night was very dark and cold."

    func test_wordsBackAndDeletionWordsBack_areRefused_nothingAppended_noteOpen() async throws {
        let cases = [("very dark", "pitch black", original),
                     ("very ", "", original), (" very ", " ", original),
                     ("very dark", "pitch black", "Rain fell all evening.")]
        for (quote, suggestion, now) in cases {
            let n = try await appliedOnce(original, quote: quote, suggestion, now: now)
            let lines = n.doc.opLogSnapshot.count
            do { try await n.doc.acceptAnnotation(id: n.id); XCTFail("refused: \(suggestion)") }
            catch AnnotationAcceptError.suggestionChangedSinceApplied {}
            try assertUntouched(n, now, lines)
            await n.doc.close()
        }
    }

    /// Control: never applied, its quote gone → the old refusal, old sentence.
    func test_aNeverAppliedNoteWhoseQuoteIsGone_keepsTheOldRefusalAndSentence() async throws {
        let n = try await appliedOnce(original, quote: "very dark", "pitch black", now: original)
        let fresh = try await n.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: n.pid, body: "b", suggestedText: "warm",
            span: SpanAnchor(quote: "very dark and cold", prefix: "", suffix: "", posHint: 14))
        n.doc.setParagraph(id: n.pid, text: "Rain fell all evening.")
        try await n.doc.flushBurstNow()
        var target: ResolveNoteTarget?
        let annotation = try XCTUnwrap(n.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == fresh })
        await verbs(n, Binding(get: { target }, set: { target = $0 })).performAccept(n.doc, annotation)
        XCTAssertEqual(
            ResolveDialogs.acceptRefusalMessage(for: try XCTUnwrap(target)),
            "The passage it would replace (\u{201C}very dark and cold\u{201D}) is no longer in the paragraph, so applying it could put the replacement in the wrong place. The suggestion stays open — ask Claude for a fresh one against the current text.")
        XCTAssertEqual(EditorHost.cardRefusalText(.suggestionAnchorLost),
            "The passage it would replace is no longer in the paragraph, so applying it could put the replacement in the wrong place. The suggestion stays open — ask Claude for a fresh one against the current text.")
        await n.doc.close()
    }

    func test_thePaneAndTheCardSayTheCoreSentence() async throws {
        let n = try await appliedOnce(original, quote: "very dark", "pitch black", now: original)
        var target: ResolveNoteTarget?
        await verbs(n, Binding(get: { target }, set: { target = $0 })).performAccept(n.doc, try note(n))
        XCTAssertEqual(ResolveDialogs.acceptRefusalMessage(for: try XCTUnwrap(target)),
                       SuggestionSplice.changedSinceAppliedSentence)
        XCTAssertEqual(EditorHost.cardRefusalText(.suggestionChangedSinceApplied),
                       SuggestionSplice.changedSinceAppliedSentence)
        await n.doc.close()
    }

    func test_theBulkSummaryCountsThemApart_withoutTheAskForFreshAdvice() async throws {
        let n = try await appliedOnce(original, quote: "very dark", "pitch black", now: original)
        let outcome = await AnnotationBulkActions.perform(.accept, on: [n.id], in: n.doc, undoManager: nil)
        XCTAssertEqual(outcome.changedSinceApplied, [n.id])
        XCTAssertEqual(outcome.anchorLost, [])
        XCTAssertEqual(outcome.failed, [])
        XCTAssertEqual(outcome.notice,
            "0 of 1 accepted. One suggestion was applied once and its paragraph has changed since, so it wasn’t applied again.")
        var many = AnnotationBulkActions.Outcome(verb: .accept)
        many.succeeded = ["a"]; many.changedSinceApplied = ["b", "c"]
        XCTAssertEqual(many.notice,
            "1 of 3 accepted. 2 suggestions were applied once and their paragraphs have changed since, so they weren’t applied again.")
        many.anchorLost = ["d"]
        XCTAssertTrue(try XCTUnwrap(many.notice).contains("ask Claude for fresh suggestions"), "control: the old count keeps its advice")
        await n.doc.close()
    }

    /// The sentence says "archive the note": it is offered where Accept is,
    /// and following the sentence in full leaves the writer's words alone.
    func test_archiveIsOfferedOnTheRowAndTheCard_andFollowingTheSentenceKeepsTheTyping() async throws {
        let n = try await appliedOnce(original, quote: "very dark", "pitch black", now: original)
        let posture = n.documentStore.posture(forDocId: n.doc.docId)
        let row = AnnotationRowVerbs.decide(posture: posture, isOwn: false, rulingStatement: nil, lessons: posture)
        XCTAssertTrue(row.acceptOrReject); XCTAssertTrue(row.dispose, "the row draws Archive on this")
        let card = ReviewCardActions.actions(for: .suggestedChange, isOwn: false, posture: posture)
        XCTAssertTrue(card.contains(.accept)); XCTAssertTrue(card.contains(.archive))

        n.doc.setParagraph(id: n.pid, text: "The night was pitch black and cold.")
        try await n.doc.flushBurstNow()
        try await n.doc.archiveAnnotation(id: n.id)
        let lines = n.doc.opLogSnapshot.count
        // A real peer line, so the merge runs past its echo guard.
        try await OpLogStore(projectURL: n.store.url).append(Op(
            opId: ULID.generate(), docId: n.doc.docId, at: Date(), device: "peer", session: "p",
            kind: .claudeArchive, changes: [], sequence: nil,
            provenance: Op.Provenance(sessionId: "p", sourceAnnotationId: "01UNRELATED")))
        try await n.doc.handleExternalLogChange()
        XCTAssertEqual(n.doc.opLogSnapshot.count, lines + 1, "the merge added the peer's line and nothing else")
        XCTAssertEqual(n.doc.paragraph(id: n.pid), "The night was pitch black and cold.")
        XCTAssertEqual(try note(n).status, .archived)
        await n.doc.close()
    }

    /// The sentence has one home; both apps read it from Core.
    func test_theSentenceIsSpelledInOneFile() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var homes: [String] = []
        for dir in ["Maugham", "MaughamPhone", "Packages/MaughamCore/Sources"] {
            let walker = try XCTUnwrap(FileManager.default.enumerator(
                at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil))
            for case let file as URL in walker where file.pathExtension == "swift" {
                if try String(contentsOf: file, encoding: .utf8).contains("This suggestion was applied once") {
                    homes.append(file.lastPathComponent)
                }
            }
        }
        XCTAssertEqual(homes, ["SuggestionSplice.swift"])
    }

    private func verbs(_ n: Note, _ lost: Binding<ResolveNoteTarget?>) -> ResolveNoteVerbs {
        ResolveNoteVerbs(
            store: n.store, documentStore: n.documentStore, world: nil,
            userPreferences: UserPreferences(defaults: UserDefaults(suiteName: "acsa-\(UUID().uuidString)")!),
            undoManager: nil, onChoiceOfferChanged: { _ in },
            projectSnapshot: { n.store.listAnnotationsAcrossProject() },
            visibleAnnotations: { _ in [] }, effectiveSelection: { _ in [] },
            staleConfirm: .constant(nil), anchorLostNotice: lost,
            revertConfirm: .constant(nil), rulingNotice: .constant(nil),
            ledgerNotice: .constant(nil), choiceOffer: .constant(nil),
            stetFlourishIds: .constant([]), bulkInFlight: .constant(false),
            selectedIds: .constant([]), bulkNotice: .constant(nil),
            letterLedgerRevision: .constant(0), projectRefreshToken: .constant(0))
    }
}
