import XCTest
@testable import MaughamCore

/// Handwritten pages plan 3 Task 1 (D3, D5, D7): the writer's check as pure
/// rules — a page's state, a doubt's standing, and the text checked pages place.
final class NotebookReviewTests: XCTestCase {

    private let pages = [NotebookReview.Page(id: "p1", title: "Page 1"),
                         NotebookReview.Page(id: "p2", title: "Page 2"),
                         NotebookReview.Page(id: "p3", title: "Page 3")]

    private static func body(_ sections: [(String, String)]) -> String {
        sections.map { "[[\($0.0)]]\n\n\($0.1)\n" }.joined(separator: "\n")
    }

    private static func hash(_ text: String) -> String { TranscriptionSections.contentHash(ofText: text) }

    /// A record confirming each named page at its text's hash.
    private static func confirming(_ confirmed: [String: String]) -> NotebookRecord {
        var record = NotebookRecord()
        for (id, text) in confirmed {
            record.pages[id] = NotebookRecord.Page(state: .read, confirmedHash: hash(text),
                                                   confirmedAt: Date(timeIntervalSince1970: 1))
        }
        return record
    }

    // MARK: - State

    func test_eachState() {
        let sections = TranscriptionSections(parsing: Self.body([("Page 1", "One."), ("Page 2", "Two, edited.")]))
        let record = Self.confirming(["p1": "One.", "p2": "Two."])
        XCTAssertEqual(NotebookReview.state(of: pages[0], sections: sections, record: record), .checked)
        XCTAssertEqual(NotebookReview.state(of: pages[1], sections: sections, record: record), .changedSinceChecked)
        XCTAssertEqual(NotebookReview.state(of: pages[2], sections: sections, record: record), .unchecked)
    }

    /// A confirmed page whose section the writer deleted changed: the check
    /// never survives a change it did not see. Disable experiment: answer
    /// `.unchecked` for a missing section and this fails with
    /// `("unchecked") is not equal to ("changedSinceChecked")`.
    func test_aConfirmedPageWhoseSectionIsGoneChanged() {
        let sections = TranscriptionSections(parsing: Self.body([("Page 2", "Two.")]))
        let record = Self.confirming(["p1": "One."])
        XCTAssertEqual(NotebookReview.state(of: pages[0], sections: sections, record: record), .changedSinceChecked)
    }

    /// The blank lines and line endings around a section's text are not the
    /// text: a CRLF body still reads as checked.
    func test_lineEndingsDoNotUncheckAPage() {
        let sections = TranscriptionSections(parsing: "[[Page 1]]\r\n\r\nOne line.\r\nTwo line.\r\n\r\n")
        let record = Self.confirming(["p1": "One line.\nTwo line."])
        XCTAssertEqual(NotebookReview.state(of: pages[0], sections: sections, record: record), .checked)
    }

    func test_anOlderRecordDecodesWithNoCheckAndNoSettledFlag() throws {
        let json = #"{"pages": {"p1": {"state": "read", "scribe_hash": "h", "doubts": [{"quote": "q", "reason": "r"}]}}}"#
        let record = try JSONDecoder().decode(NotebookRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.page("p1").confirmedHash)
        XCTAssertNil(record.page("p1").confirmedAt)
        XCTAssertEqual(record.page("p1").doubts.map(\.settled), [false])
    }

    func test_theCheckAndTheSettledFlagRoundTrip() throws {
        let root = TestTemp.root
        var record = Self.confirming(["p1": "One."])
        record.pages["p1"]?.doubts = [NotebookRecord.Doubt(quote: "One", reason: "r", region: nil, settled: true)]
        try NotebookRecord.write(record, forNotebook: "res-0b0c0d0e", in: root)
        XCTAssertEqual(try NotebookRecord.read(forNotebook: "res-0b0c0d0e", in: root), record)
    }

    // MARK: - Doubts

    /// Open while its words stand; settled when they are edited away or the
    /// writer settles it as it stands. Disable experiment: ignore `settled`
    /// and the flagged doubt reads `.open`.
    func test_aDoubtsStanding() {
        let open = NotebookRecord.Doubt(quote: "emergeng", reason: "ending", region: nil)
        XCTAssertEqual(NotebookReview.standing(of: open, inText: "the emergeng light"), .open)
        XCTAssertEqual(NotebookReview.standing(of: open, inText: "the emerging light"), .settled)
        var flagged = open
        flagged.settled = true
        XCTAssertEqual(NotebookReview.standing(of: flagged, inText: "the emergeng light"), .settled)
        let spanning = NotebookRecord.Doubt(quote: "end\r\nof line", reason: "r", region: nil)
        XCTAssertEqual(NotebookReview.standing(of: spanning, inText: "the end\nof line"), .open)
        let wordless = NotebookRecord.Doubt(quote: "", reason: "r", region: nil)
        XCTAssertEqual(NotebookReview.standing(of: wordless, inText: "anything"), .open)
    }

    /// **One matcher for a doubt's words** (plan 3 review): the standing and
    /// the places the desk underlines agree on every text, combining marks
    /// included. A quote never matches a letter without its mark; the
    /// canonically equivalent spelling matches; overlapping places count;
    /// ranges are UTF-16. Disable experiment: match as the desk's old NSString
    /// literal search did (`(text as NSString).range(of:options:.literal…)`)
    /// and "cafe" is found inside "cafe\u{301}":
    /// `XCTAssertEqual failed: ("[{4, 4}]") is not equal to ("[]")`, the standing
    /// `("open") is not equal to ("settled")`, and the precomposed spelling is
    /// missed: `("[]") is not equal to ("[{4, 5}]")`.
    func test_theStandingAndThePlacesAreOneMatcher() {
        let decomposed = "the cafe\u{301} at night"
        XCTAssertEqual(NotebookReview.occurrences(of: "cafe", in: decomposed), [])
        XCTAssertEqual(NotebookReview.standing(of: .init(quote: "cafe", reason: "r", region: nil), inText: decomposed),
                       .settled)
        XCTAssertEqual(NotebookReview.occurrences(of: "caf\u{E9}", in: decomposed),
                       [NSRange(location: 4, length: 5)], "the precomposed spelling matches, over the decomposed units")
        XCTAssertEqual(NotebookReview.occurrences(of: "aa", in: "aaa").count, 2, "overlapping counts twice")
        XCTAssertEqual(NotebookReview.occurrences(of: "caf\u{E9}", in: "\u{1F4D6} caf\u{E9}"),
                       [NSRange(location: 3, length: 4)])
        XCTAssertEqual(NotebookReview.occurrences(of: "end\r\nof", in: "the end\nof"),
                       [NSRange(location: 4, length: 6)])
        for (quote, text) in [("cafe", decomposed), ("caf\u{E9}", decomposed), ("aa", "aaa"),
                              ("x", "abc"), ("light", "the light")] {
            XCTAssertEqual(NotebookReview.standing(of: .init(quote: quote, reason: "r", region: nil), inText: text) == .open,
                           !NotebookReview.occurrences(of: quote, in: text).isEmpty, quote)
        }
    }

    func test_openDoubtsAreThePagesOwnAgainstItsText() {
        let sections = TranscriptionSections(parsing: Self.body([("Page 1", "the emerging light of morning")]))
        var record = NotebookRecord()
        record.pages["p1"] = NotebookRecord.Page(state: .read, doubts: [
            NotebookRecord.Doubt(quote: "emergeng", reason: "fixed", region: nil),
            NotebookRecord.Doubt(quote: "morning", reason: "smudged", region: nil),
        ])
        XCTAssertEqual(NotebookReview.openDoubts(of: pages[0], sections: sections, record: record).map(\.quote),
                       ["morning"])
        XCTAssertEqual(NotebookReview.openDoubts(of: pages[1], sections: sections, record: record), [])
    }

    // MARK: - Composing

    /// The note's sections in another order compose in the notebook's page
    /// order. Disable experiment: iterate `sections.sections` instead of
    /// `pages` and the text reads "Two.\n\nOne.".
    func test_aReorderedNoteComposesInPageOrder() {
        let sections = TranscriptionSections(parsing: Self.body([("Page 2", "Two."), ("Page 1", "One.")]))
        let record = Self.confirming(["p1": "One.", "p2": "Two."])
        let composed = NotebookReview.compose(pages: pages, sections: sections, record: record)
        XCTAssertEqual(composed.text, "One.\n\nTwo.")
        XCTAssertEqual(composed.placed, ["Page 1", "Page 2"])
        XCTAssertEqual(composed.leftOut, ["Page 3"])
    }

    /// Unchecked and changed-since-checked pages are left out, named, and
    /// none of their words are in the text. Disable experiment: let
    /// `.changedSinceChecked` through and "Two, edited." appears.
    func test_onlyCheckedPagesArePlaced() {
        let sections = TranscriptionSections(parsing: Self.body([
            ("Page 1", "One."), ("Page 2", "Two, edited."), ("Page 3", "Three.")]))
        let record = Self.confirming(["p1": "One.", "p2": "Two."])
        let composed = NotebookReview.compose(pages: pages, sections: sections, record: record)
        XCTAssertEqual(composed.text, "One.")
        XCTAssertFalse(composed.text.contains("Two"))
        XCTAssertFalse(composed.text.contains("Three"))
        XCTAssertEqual(composed.leftOut, ["Page 2", "Page 3"])
    }

    /// Only a marker LINE is stripped: a wiki-link inside the page's own
    /// text is the writer's and stays.
    func test_aMarkerInsideAPagesOwnTextIsNotStripped() {
        let sections = TranscriptionSections(parsing: Self.body([("Page 1", "As on [[Page 2]], the river.")]))
        let record = Self.confirming(["p1": "As on [[Page 2]], the river."])
        let composed = NotebookReview.compose(pages: pages, sections: sections, record: record)
        XCTAssertEqual(composed.text, "As on [[Page 2]], the river.")
        XCTAssertFalse(composed.text.contains("[[Page 1]]"))
    }

    /// A page continuing the one before mid-paragraph joins it with a space,
    /// but only when that page was placed; otherwise a blank line. Disable
    /// experiment: drop the `previousPlaced` condition and page 3 joins
    /// page 1 as "One. Three.".
    func test_joinsFollowTheRecord() {
        let sections = TranscriptionSections(parsing: Self.body([
            ("Page 1", "One"), ("Page 2", "two."), ("Page 3", "Three.")]))
        var record = Self.confirming(["p1": "One", "p2": "two.", "p3": "Three."])
        record.pages["p2"]?.continuesFromPrevious = true
        record.pages["p3"]?.continuesFromPrevious = false
        XCTAssertEqual(NotebookReview.compose(pages: pages, sections: sections, record: record).text,
                       "One two.\n\nThree.")

        var gap = Self.confirming(["p1": "One", "p3": "Three."])
        gap.pages["p3"]?.continuesFromPrevious = true
        XCTAssertEqual(NotebookReview.compose(pages: pages, sections: sections, record: gap).text,
                       "One\n\nThree.")
    }

    func test_aCheckedBlankPageIsPlacedWithNoText() {
        let sections = TranscriptionSections(parsing: "[[Page 1]]\n\nOne.\n\n[[Page 2]]\n\n[[Page 3]]\n\nThree.\n")
        let record = Self.confirming(["p1": "One.", "p2": "", "p3": "Three."])
        let composed = NotebookReview.compose(pages: pages, sections: sections, record: record)
        XCTAssertEqual(composed.text, "One.\n\nThree.")
        XCTAssertEqual(composed.placed, ["Page 1", "Page 2", "Page 3"])
    }
}
