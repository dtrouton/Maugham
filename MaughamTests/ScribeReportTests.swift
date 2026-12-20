import XCTest
import MaughamCore
@testable import Maugham

/// Handwritten pages plan 2 Task 2 (D10, S2): Scribe's replies, parsed
/// all-or-nothing, and exactly one report object per reply.
final class ScribeReportTests: XCTestCase {

    private let clean = #"""
        {"text": "INT. SUPERMARKET - DAY\nIVAN is [illegible] whistling.",
         "doubts": [{"quote": "whistling", "reason": "the ending runs together",
                     "region": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.04}}],
         "left_out": [{"region": {"x": 0.18, "y": 0.39, "width": 0.08, "height": 0.022}}, {}],
         "continues_from_previous": false}
        """#

    func test_aCleanReadParses() throws {
        let read = try XCTUnwrap(ScribeReport.parseRead(clean))
        XCTAssertEqual(read.text, "INT. SUPERMARKET - DAY\nIVAN is [illegible] whistling.",
                       "[illegible] is kept as written")
        XCTAssertEqual(read.doubts, [NotebookRecord.Doubt(
            quote: "whistling", reason: "the ending runs together",
            region: NotebookRecord.Region(x: 0.1, y: 0.2, width: 0.3, height: 0.04))])
        XCTAssertEqual(read.leftOut, [
            NotebookRecord.LeftOut(region: NotebookRecord.Region(x: 0.18, y: 0.39, width: 0.08, height: 0.022)),
            NotebookRecord.LeftOut(region: nil)])
        XCTAssertEqual(read.continuesFromPrevious, false)
    }

    func test_proseAroundTheOneObjectIsTolerated() throws {
        let read = try XCTUnwrap(ScribeReport.parseRead("Here is the page:\n```json\n" + clean + "\n```\nDone."))
        XCTAssertEqual(read.doubts.count, 1)
    }

    /// S2: two report objects in one reply are refused, never resolved.
    func test_aReplyHoldingTwoReportsIsRefused() {
        let two = #"{"text": "Page one.", "doubts": []}"# + "\n" + #"{"text": "Page two.", "doubts": []}"#
        XCTAssertNil(ScribeReport.parseRead(two))
        XCTAssertNil(ScribeReport.parseCheck(#"{"doubts": []} {"doubts": []}"#))
    }

    func test_aMissingOrEmptyTextIsAFailedParse() {
        XCTAssertNil(ScribeReport.parseRead(#"{"doubts": [], "left_out": []}"#))
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "  ", "doubts": []}"#))
        XCTAssertNil(ScribeReport.parseRead("I could not read the page."))
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "", "blank": false}"#),
                     "an empty text is a failed parse unless the page is said to be blank")
    }

    /// **A blank page is a read, not a failure** (plan 2, found while
    /// building Tasks 1–2): `"blank": true` with an empty or absent text
    /// parses as a read with no words. A page said to be blank that carries
    /// words, or a `blank` that is not a Bool, refuses the whole report.
    /// Disable experiment: ignore `blank` and the first assertion fails.
    func test_aBlankPageParsesAsAReadWithNoWords() throws {
        let blank = try XCTUnwrap(ScribeReport.parseRead(#"{"text": "", "blank": true, "doubts": []}"#))
        XCTAssertTrue(blank.blank)
        XCTAssertEqual(blank.text, "")
        XCTAssertNotNil(ScribeReport.parseRead(#"{"blank": true}"#), "the text may be left out")
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "Words.", "blank": true}"#),
                     "a blank page holds no words")
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "", "blank": "yes"}"#))
        XCTAssertFalse(try XCTUnwrap(ScribeReport.parseRead(clean)).blank)
    }

    func test_unknownKeysAreIgnored() throws {
        let read = try XCTUnwrap(ScribeReport.parseRead(
            #"{"text": "One.", "mood": "calm", "doubts": [{"quote": "One", "reason": "r", "extra": 1}]}"#))
        XCTAssertEqual(read.text, "One.")
        XCTAssertEqual(read.doubts.map(\.quote), ["One"])
        XCTAssertEqual(read.leftOut, [], "an absent list is empty")
        XCTAssertNil(read.continuesFromPrevious, "an absent answer is no answer")
    }

    /// A region off the page loses its place, not its doubt.
    func test_aRegionOutsideThePageIsDroppedNotFatal() throws {
        let read = try XCTUnwrap(ScribeReport.parseRead(#"""
            {"text": "One.", "doubts": [{"quote": "One", "reason": "r",
              "region": {"x": 0.9, "y": 0.2, "width": 0.3, "height": 0.1}}],
             "left_out": [{"region": {"x": -1, "y": 0, "width": 0.1, "height": 0.1}},
                          {"region": "top left"}]}
            """#))
        XCTAssertEqual(read.doubts, [NotebookRecord.Doubt(quote: "One", reason: "r", region: nil)])
        XCTAssertEqual(read.leftOut, [NotebookRecord.LeftOut(region: nil), NotebookRecord.LeftOut(region: nil)])
    }

    /// All-or-nothing: a doubt with no quote or no reason, or a list of the
    /// wrong shape, refuses the whole report.
    func test_aMalformedDoubtOrListRefusesTheWholeReport() {
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "One.", "doubts": [{"reason": "r"}]}"#))
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "One.", "doubts": [{"quote": "One"}]}"#))
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "One.", "doubts": "none"}"#))
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "One.", "left_out": [3]}"#))
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "One.", "continues_from_previous": "no"}"#))
        XCTAssertNil(ScribeReport.parseRead(#"{"text": "One.", "continues_from_previous": 0}"#))
    }

    func test_aCheckThatFindsNothingIsAnEmptyListNotAFailure() throws {
        XCTAssertEqual(ScribeReport.parseCheck(#"{"doubts": []}"#), [])
        let doubts = try XCTUnwrap(ScribeReport.parseCheck(
            #"{"doubts": [{"quote": "God's coming", "reason": "the page reads Gods coming"}]}"#))
        XCTAssertEqual(doubts.map(\.quote), ["God's coming"])
    }

    func test_aCheckWithNoDoubtsListIsAFailedParse() {
        XCTAssertNil(ScribeReport.parseCheck("Looks fine to me."))
        XCTAssertNil(ScribeReport.parseCheck(#"{"text": "One."}"#))
        XCTAssertNil(ScribeReport.parseCheck(#"{"doubts": [{"reason": "r"}]}"#))
    }

    /// **A page the reader could not see is said as that** (review wave
    /// F3): `"unseen": true` parses as unseen whatever else is there, never
    /// as a blank read; an `unseen` that is not a Bool refuses the report.
    func test_anUnseenPageParsesAsUnseen() throws {
        let unseen = try XCTUnwrap(ScribeReport.parseRead(#"{"unseen": true}"#))
        XCTAssertTrue(unseen.unseen)
        XCTAssertFalse(unseen.blank)
        XCTAssertTrue(try XCTUnwrap(ScribeReport.parseRead(#"{"unseen": true, "blank": true, "text": ""}"#)).unseen)
        XCTAssertNil(ScribeReport.parseRead(#"{"unseen": "yes", "text": "One."}"#))
        XCTAssertFalse(try XCTUnwrap(ScribeReport.parseRead(clean)).unseen)
    }

    /// The blank check answers whether the page holds writing; an unseen
    /// page or anything else is no answer.
    func test_theBlankCheckParsesHasWriting() {
        XCTAssertEqual(ScribeReport.parseBlankCheck(#"{"has_writing": false}"#), false)
        XCTAssertEqual(ScribeReport.parseBlankCheck(#"{"has_writing": true}"#), true)
        XCTAssertNil(ScribeReport.parseBlankCheck(#"{"unseen": true}"#))
        XCTAssertNil(ScribeReport.parseBlankCheck(#"{"has_writing": false, "unseen": true}"#))
        XCTAssertNil(ScribeReport.parseBlankCheck(#"{"has_writing": "no"}"#))
        XCTAssertNil(ScribeReport.parseBlankCheck("There is nothing on it."))
        XCTAssertEqual(ScribeReport.parseBlankCheck(ScribeReport.blankCheckSchemaDescription), false,
                       "the worked example parses")
        XCTAssertTrue(ScribeReport.blankCheckSchemaDescription.contains("\"\(ScribeReport.WireField.unseen)\""))
        XCTAssertTrue(ScribeReport.readSchemaDescription.contains("\"\(ScribeReport.WireField.unseen)\""))
    }

    /// The briefing prints the reply shape from here: every wire name the
    /// parser reads is in it, so a rewording cannot drift from the parser.
    func test_theSchemaDescriptionsNameEveryWireField() {
        for field in [ScribeReport.WireField.text, ScribeReport.WireField.doubts, ScribeReport.WireField.leftOut,
                      ScribeReport.WireField.continuesFromPrevious, ScribeReport.WireField.quote,
                      ScribeReport.WireField.reason, ScribeReport.WireField.region,
                      ScribeReport.WireField.blank] {
            XCTAssertTrue(ScribeReport.readSchemaDescription.contains("\"\(field)\""), field)
        }
        for field in [ScribeReport.WireField.doubts, ScribeReport.WireField.quote,
                      ScribeReport.WireField.reason, ScribeReport.WireField.region] {
            XCTAssertTrue(ScribeReport.checkSchemaDescription.contains("\"\(field)\""), field)
        }
        XCTAssertFalse(ScribeReport.checkSchemaDescription.contains("\"text\""),
                       "the check never answers with a text")
    }

    /// The worked example in each description parses as its own report.
    func test_theSchemaExamplesParse() {
        XCTAssertNotNil(ScribeReport.parseRead(ScribeReport.readSchemaDescription))
        XCTAssertNotNil(ScribeReport.parseCheck(ScribeReport.checkSchemaDescription))
    }
}
