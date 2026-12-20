import XCTest
@testable import MaughamCore

/// Handwritten pages plan 2 Task 1 (D5): a transcription note's body as a
/// preamble and one section per page, each opened by a `[[<page title>]]`
/// marker line. Replacing one section leaves every other byte where it was.
final class TranscriptionSectionsTests: XCTestCase {

    private let order = ["Page 1", "Page 2", "Page 3"]

    func test_anEmptyBodyHasNoPreambleAndNoSections() {
        let s = TranscriptionSections(parsing: "")
        XCTAssertEqual(s.preamble, "")
        XCTAssertEqual(s.sections, [])
        XCTAssertEqual(s.composed, "")
    }

    func test_aBodyWithNoMarkerIsAllPreamble() {
        let body = "My own notes about these pages.\n\nMore of them.\n"
        let s = TranscriptionSections(parsing: body)
        XCTAssertEqual(s.preamble, body)
        XCTAssertEqual(s.sections, [])
        XCTAssertEqual(s.composed, body)
    }

    func test_sectionsAreReadByTheirMarkersAndTheBodyRoundTripsExactly() {
        let body = "Preamble line.\n\n[[Page 1]]\n\nFirst page.\nStill first.\n\n[[Page 2]]\n\nSecond page.\n"
        let s = TranscriptionSections(parsing: body)
        XCTAssertEqual(s.preamble, "Preamble line.\n\n")
        XCTAssertEqual(s.sections.map(\.title), ["Page 1", "Page 2"])
        XCTAssertEqual(s.section(forPage: "Page 1")?.text, "First page.\nStill first.")
        XCTAssertEqual(s.section(forPage: "Page 2")?.text, "Second page.")
        XCTAssertNil(s.section(forPage: "Page 3"))
        XCTAssertEqual(s.composed, body)
    }

    func test_pagesThatLandOutOfOrderAreComposedInPageOrder() {
        var body = ""
        body = TranscriptionSections(parsing: body)
            .replacingSection(forPage: "Page 3", with: "Three.", pageOrder: order)
        body = TranscriptionSections(parsing: body)
            .replacingSection(forPage: "Page 1", with: "One.", pageOrder: order)
        body = TranscriptionSections(parsing: body)
            .replacingSection(forPage: "Page 2", with: "Two.", pageOrder: order)
        XCTAssertEqual(body, "[[Page 1]]\n\nOne.\n\n[[Page 2]]\n\nTwo.\n\n[[Page 3]]\n\nThree.\n")
    }

    /// A body already out of order (the writer moved a section) is kept as
    /// the writer left it: nothing is re-sorted that was not written.
    func test_aBodyTheWriterReorderedIsNotReSorted() {
        let body = "[[Page 2]]\n\nTwo.\n\n[[Page 1]]\n\nOne.\n"
        XCTAssertEqual(TranscriptionSections(parsing: body).composed, body)
    }

    func test_replacingOneSectionLeavesEveryOtherByteWhereItWas() {
        let head = "Notes  \nwith odd   spacing\n\n[[Page 1]]\n\nOne,  as the writer edited it.\n\n\n"
        let tail = "\n[[Page 3]]\n\nThree.\nNo final newline"
        let body = head + "[[Page 2]]\n\nTwo, old.\n" + tail
        let out = TranscriptionSections(parsing: body)
            .replacingSection(forPage: "Page 2", with: "Two, new.", pageOrder: order)
        XCTAssertEqual(out, head + "[[Page 2]]\n\nTwo, new.\n" + tail)
    }

    func test_aSectionWhoseMarkerMatchesNoPageIsKeptVerbatim() {
        let body = "[[Page 1]]\n\nOne.\n\n[[Page 9]]\n\nFrom a page since deleted.\n\n[[Page 3]]\n\nThree.\n"
        let s = TranscriptionSections(parsing: body)
        XCTAssertEqual(s.sections.map(\.title), ["Page 1", "Page 9", "Page 3"])
        let out = s.replacingSection(forPage: "Page 2", with: "Two.", pageOrder: order)
        XCTAssertEqual(out,
            "[[Page 1]]\n\nOne.\n\n[[Page 9]]\n\nFrom a page since deleted.\n\n[[Page 2]]\n\nTwo.\n\n[[Page 3]]\n\nThree.\n")
        let replaced = s.replacingSection(forPage: "Page 1", with: "Uno.", pageOrder: order)
        XCTAssertTrue(replaced.contains("[[Page 9]]\n\nFrom a page since deleted.\n\n"))
    }

    func test_aPageTitleContainingABracketIsItsOwnMarker() {
        let titles = ["Page ]1", "Page 2"]
        let body = TranscriptionSections(parsing: "")
            .replacingSection(forPage: "Page ]1", with: "Bracketed.", pageOrder: titles)
        XCTAssertEqual(body, "[[Page ]1]]\n\nBracketed.\n")
        let s = TranscriptionSections(parsing: body)
        XCTAssertEqual(s.section(forPage: "Page ]1")?.text, "Bracketed.")
    }

    /// The writer deleted page 2's marker line: page 2's words now belong to
    /// page 1's section, and page 2 reads as having no section at all.
    func test_aDeletedMarkerLineJoinsThatPageToTheSectionAbove() {
        let body = "[[Page 1]]\n\nOne.\n\nTwo.\n\n[[Page 3]]\n\nThree.\n"
        let s = TranscriptionSections(parsing: body)
        XCTAssertNil(s.section(forPage: "Page 2"))
        XCTAssertEqual(s.section(forPage: "Page 1")?.text, "One.\n\nTwo.")
        XCTAssertEqual(s.composed, body)
    }

    func test_aCRLFBodyRoundTripsAndAReplacementKeepsItsLineEndings() {
        let body = "Pre.\r\n\r\n[[Page 1]]\r\n\r\nOne.\r\nMore.\r\n\r\n[[Page 2]]\r\n\r\nTwo.\r\n"
        let s = TranscriptionSections(parsing: body)
        XCTAssertEqual(s.sections.map(\.title), ["Page 1", "Page 2"])
        XCTAssertEqual(s.section(forPage: "Page 1")?.text, "One.\nMore.",
                       "a section's text reads with plain newlines")
        XCTAssertEqual(s.composed, body)
        let out = s.replacingSection(forPage: "Page 2", with: "Two,\nnew.", pageOrder: ["Page 1", "Page 2"])
        XCTAssertEqual(out, "Pre.\r\n\r\n[[Page 1]]\r\n\r\nOne.\r\nMore.\r\n\r\n[[Page 2]]\r\n\r\nTwo,\r\nnew.\r\n")
    }

    /// The hash is of the section's text, so it does not move with the
    /// body's line endings or the blank lines around the text.
    func test_aSectionsContentHashIsOfItsTextAlone() {
        let lf = TranscriptionSections(parsing: "[[Page 1]]\n\nOne.\nMore.\n")
        let crlf = TranscriptionSections(parsing: "[[Page 1]]\r\n\r\nOne.\r\nMore.\r\n\r\n\r\n")
        XCTAssertEqual(lf.sections.first?.contentHash, crlf.sections.first?.contentHash)
        XCTAssertEqual(lf.sections.first?.contentHash,
                       TranscriptionSections.contentHash(ofText: "One.\nMore."))
        XCTAssertEqual(TranscriptionSections.contentHash(ofText: "One."),
                       ContentHash.of(Data("One.".utf8)), "the note record's own hash function")
        XCTAssertNotEqual(lf.sections.first?.contentHash,
                          TranscriptionSections.contentHash(ofText: "One.\nMore!"))
    }

    func test_aReplacedSectionReadsBackAsTheTextWritten() {
        let text = "Line one.\n\nA [illegible] word."
        let body = TranscriptionSections(parsing: "Pre.")
            .replacingSection(forPage: "Page 1", with: text, pageOrder: order)
        XCTAssertEqual(body, "Pre.\n\n[[Page 1]]\n\nLine one.\n\nA [illegible] word.\n")
        let section = TranscriptionSections(parsing: body).section(forPage: "Page 1")
        XCTAssertEqual(section?.text, text)
        XCTAssertEqual(section?.contentHash, TranscriptionSections.contentHash(ofText: text))
    }

    /// A wiki-link sharing a line with other words is the writer's text, not
    /// a marker.
    func test_aWikiLinkInsideALineIsNotAMarker() {
        let body = "[[Page 1]]\n\nSee [[Page 2]] later.\n"
        let s = TranscriptionSections(parsing: body)
        XCTAssertEqual(s.sections.map(\.title), ["Page 1"])
    }

    // MARK: - A page renamed

    /// **A renamed page carries its marker** (review wave F4): only that
    /// marker line changes, its line ending kept; every other byte stays.
    func test_aRenamedPagesMarkerIsRewrittenAndNothingElse() {
        let body = "Pre.\r\n\r\n[[Page 1]]\r\n\r\nOne.\r\n\r\n[[Page 2]]\r\n\r\nTwo.\r\n"
        let renamed = TranscriptionSections(parsing: body).renamingSection(from: "Page 2", to: "The harbour")
        XCTAssertEqual(renamed, "Pre.\r\n\r\n[[Page 1]]\r\n\r\nOne.\r\n\r\n[[The harbour]]\r\n\r\nTwo.\r\n")
        let section = TranscriptionSections(parsing: renamed ?? "").section(forPage: "The harbour")
        XCTAssertEqual(section?.contentHash, TranscriptionSections.contentHash(ofText: "Two."),
                       "the text, and so its hash, is untouched")
        XCTAssertEqual(TranscriptionSections(parsing: "[[A]]\n\nx").renamingSection(from: "A", to: "B"),
                       "[[B]]\n\nx", "a body with no final newline")
    }

    /// Anything but one unambiguous change is refused: no section, two
    /// sections with the old title, a section already holding the new one,
    /// a title that cannot be a marker.
    func test_anAmbiguousRenameChangesNothing() {
        let body = "[[Page 1]]\n\nOne.\n\n[[Page 2]]\n\nTwo.\n\n[[Page 2]]\n\nAgain.\n"
        let sections = TranscriptionSections(parsing: body)
        XCTAssertNil(sections.renamingSection(from: "Page 3", to: "X"), "no section")
        XCTAssertNil(sections.renamingSection(from: "Page 2", to: "X"), "two sections with the old title")
        XCTAssertNil(sections.renamingSection(from: "Page 1", to: "Page 2"), "the new title is taken")
        XCTAssertNil(sections.renamingSection(from: "Page 1", to: "a ]] b"), "not a marker")
        // Control: the one unambiguous rename is made.
        XCTAssertNotNil(sections.renamingSection(from: "Page 1", to: "X"))
    }
}
