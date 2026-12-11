import XCTest
@testable import Maugham
@testable import MaughamCore

/// **What the editor's pane draws for a chapter that waits** (RULING-71), as a
/// value: the one load-outcome slot (tripwire 6) carries the locked chapter's
/// text and whether Edit Anyway is offered, and nothing else decides either.
/// No window, no press (tripwire 33): the load and its retry are pinned at the
/// `Document` level in `DocumentWaitingTests`.
@MainActor
final class LockedChapterOutcomeTests: XCTestCase {

    private let sentence = "This chapter's history hasn't arrived from Sam yet."

    func test_aLockedChapterCarriesItsTextAndOffersEditAnyway() {
        let error = DocumentLoadError.waitingForPiece(
            docId: "ch-1", from: "Sam",
            locked: LockedChapter(
                paragraphs: ["One.", "Two."],
                starter: .somebodyElse(name: "Sam"), mayEditAnyway: true))
        let outcome = EditorHost.LoadOutcome.waiting(error, docId: "ch-1", sentence: sentence)
        XCTAssertEqual(outcome, .waitingForPiece(
            docId: "ch-1", sentence: sentence, preview: ["One.", "Two."], mayEditAnyway: true))
        XCTAssertEqual(outcome.lockedPreview, ["One.", "Two."])
        XCTAssertTrue(outcome.offersEditAnyway)
        XCTAssertEqual(outcome.sentence, sentence)
    }

    /// A narrowed book's wait: the sentence alone, no text, no button.
    func test_aNarrowedWaitShowsTheSentenceAloneAndNoButton() {
        let error = DocumentLoadError.waitingForPiece(docId: "ch-1", from: "Sam")
        let outcome = EditorHost.LoadOutcome.waiting(
            error, docId: "ch-1", sentence: "Waiting for this chapter to arrive from Sam.")
        XCTAssertEqual(outcome.lockedPreview, [])
        XCTAssertFalse(outcome.offersEditAnyway)
        XCTAssertEqual(outcome.sentence, "Waiting for this chapter to arrive from Sam.")
    }

    /// A locked chapter whose starter is not the one obstacle shows its text
    /// but offers no way past it.
    func test_noEditAnywayWhereThePermitDoesNotOfferIt() {
        let error = DocumentLoadError.waitingForPiece(
            docId: "ch-1", from: nil,
            locked: LockedChapter(
                paragraphs: ["One."], starter: .cannotBePlaced, mayEditAnyway: false))
        let outcome = EditorHost.LoadOutcome.waiting(error, docId: "ch-1", sentence: sentence)
        XCTAssertEqual(outcome.lockedPreview, ["One."])
        XCTAssertFalse(outcome.offersEditAnyway)
    }

    /// A refusal is never a locked chapter.
    func test_aRefusalHasNoPreviewAndNoButton() {
        let outcome = EditorHost.LoadOutcome.refused("Couldn't read it.")
        XCTAssertEqual(outcome.lockedPreview, [])
        XCTAssertFalse(outcome.offersEditAnyway)
    }
}
