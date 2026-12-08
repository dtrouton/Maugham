import XCTest
@testable import MaughamPhone
import MaughamCore

final class MaughamNotePresentationTests: XCTestCase {

    private func loaded(_ status: MaughamNote.Status) -> LoadedMaughamNote {
        LoadedMaughamNote(
            note: MaughamNote(
                id: "mn-0123456789abcdef0123456789", kind: .replacedVersion,
                paragraphId: "ab12", replacedText: "The old line.",
                standingText: "The new line.", replacedBy: "op-1",
                createdAt: Date(timeIntervalSince1970: 0), status: status,
                answeredAt: status == .open ? nil : Date(timeIntervalSince1970: 5),
                canUseTheOther: true),
            docId: "doc-0f677d7e", chapterTitle: "One")
    }

    func test_openNote_carriesBothTextsTheCopyAndTheMacSentence() {
        let p = MaughamNotePresentation.make(loaded(.open), disposeOffered: true)
        XCTAssertEqual(p.rowTitle, "Changed on two devices")
        XCTAssertEqual(p.standingLabel, "On the page")
        XCTAssertEqual(p.standingText, "The new line.")
        XCTAssertEqual(p.otherLabel, "The other version")
        XCTAssertEqual(p.otherText, "The old line.")
        XCTAssertTrue(p.showsKeepThis)
        XCTAssertEqual(p.macOnlySentence, "To use the other version, open this on a Mac.")
        XCTAssertEqual(p.rowAccessibilityLabel, "Changed on two devices. The new line.")
    }

    func test_settledNote_hasNoButtonAndNoMacSentence() {
        let p = MaughamNotePresentation.make(loaded(.settled), disposeOffered: true)
        XCTAssertFalse(p.showsKeepThis)
        XCTAssertNil(p.macOnlySentence)
        XCTAssertEqual(p.standingText, "The new line.")
        XCTAssertEqual(p.otherText, "The old line.")
    }

    func test_disposeRefused_hidesTheButtonButKeepsTheMacSentence() {
        let p = MaughamNotePresentation.make(loaded(.open), disposeOffered: false)
        XCTAssertFalse(p.showsKeepThis)
        XCTAssertEqual(p.macOnlySentence, MaughamNotePresentation.macOnlyText)
    }

    func test_groupHeadingAndButtonCopy() {
        XCTAssertEqual(MaughamNotePresentation.groupHeading, "From Maugham")
        XCTAssertEqual(MaughamNotePresentation.keepThisTitle, "Keep This")
    }
}
