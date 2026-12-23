import XCTest
@testable import MaughamCore
@testable import Maugham

/// Several suggestions accepted in one paragraph, as a tracked-changes import
/// makes: a Revert puts the paragraph back as it was before its accept, so
/// those accepted since go too, and the question says how many. Newest first,
/// each Revert takes out only its own.
@MainActor
final class RevertTakesOthersTests: XCTestCase {
    private static let before = "The night was dark and cold and long."
    private static let edits = "Edits made since the accept will be lost."

    /// "dark", "cold" and "long" each with a suggestion, accepted in turn.
    private func accepted() async throws -> (a: SyncMac, notes: [String]) {
        let a = try await SyncRig.book("One.\n\n\(Self.before)\n\nThree.", macs: 1, prefix: "revert-others").macs[0]
        let pid = a.doc.sequence[1]
        var notes: [String] = []
        for (old, new, at) in [("dark", "black", 14), ("cold", "wet", 23), ("long", "slow", 32)] {
            notes.append(try await a.doc.addAnnotation(
                kind: .suggestedChange, paragraphId: pid, body: "b", suggestedText: new,
                span: SpanAnchor(quote: old, prefix: "", suffix: "", posHint: at)))
        }
        for note in notes { try await a.doc.acceptAnnotation(id: note) }
        XCTAssertEqual(text(a), "The night was black and wet and slow.", "premise")
        return (a, notes)
    }

    private func text(_ a: SyncMac) -> String { a.page()[1].text }

    private func asked(_ a: SyncMac, _ note: String) throws -> String? {
        guard a.doc.acceptedTextDrifted(annotationId: note) else { return nil }
        let ann = try XCTUnwrap(a.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == note })
        return ResolveDialogs.revertConfirmMessage(for: ResolveNoteTarget(document: a.doc, annotation: ann))
    }

    func test_theQuestionSaysHowManyGoWithIt() async throws {
        let (a, notes) = try await accepted()
        XCTAssertEqual(try asked(a, notes[0]),
            "Reverting will replace the current paragraph text with what it was before the accept. \(Self.edits) "
            + "2 other suggestions accepted in this paragraph since go with it: to take out one change at a time, revert the newest first.")
        XCTAssertEqual(try asked(a, notes[1]),
            "Reverting will replace the current paragraph text with what it was before the accept. \(Self.edits) "
            + "Another suggestion accepted in this paragraph since goes with it: to take out one change at a time, revert the newest first.")
        XCTAssertNil(try asked(a, notes[2]), "the newest: nothing to ask")

        try await a.doc.revertAcceptedAnnotation(id: notes[0])
        XCTAssertEqual(text(a), Self.before, "as it said")
        XCTAssertEqual(a.doc.othersARevertTakesOut(annotationId: notes[1]), 0, "the third is out already")
        XCTAssertFalse(try XCTUnwrap(asked(a, notes[1])).contains("suggestion"))
    }

    func test_newestFirstTakesOutOneAtATimeAndAsksNothing() async throws {
        let (a, notes) = try await accepted()
        for (note, want) in zip(notes.reversed(), [
            "The night was black and wet and long.", "The night was black and cold and long.", Self.before,
        ]) {
            XCTAssertNil(try asked(a, note))
            try await a.doc.revertAcceptedAnnotation(id: note)
            XCTAssertEqual(text(a), want)
        }
    }

    /// Not counted: one accepted elsewhere, one reverted already, and any
    /// where the writer has put the old words back; counted again once
    /// accepted again.
    func test_onlySuggestionsStillInTheParagraphAreCounted() async throws {
        let (a, notes) = try await accepted()
        let elsewhere = try await a.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: a.doc.sequence[0], body: "b", suggestedText: "Won.")
        try await a.doc.acceptAnnotation(id: elsewhere)
        XCTAssertEqual(a.doc.othersARevertTakesOut(annotationId: notes[0]), 2)
        try await a.doc.revertAcceptedAnnotation(id: notes[2])
        XCTAssertEqual(a.doc.othersARevertTakesOut(annotationId: notes[0]), 1)
        try await a.doc.acceptAnnotation(id: notes[2])
        XCTAssertEqual(a.doc.othersARevertTakesOut(annotationId: notes[0]), 2)

        a.type(text(a), Self.before)
        XCTAssertEqual(text(a), Self.before, "premise")
        XCTAssertEqual(try asked(a, notes[0]),
                       "The text already reads as it did before the accept, so nothing in it will change. The suggestion will be open again.")
        XCTAssertEqual(a.doc.othersARevertTakesOut(annotationId: notes[0]), 0)
    }
}
