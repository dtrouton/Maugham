import XCTest
@testable import MaughamPhone
import MaughamCore

final class MaughamNotePresentationTests: XCTestCase {

    private func loaded(_ status: MaughamNote.Status, canUseTheOther: Bool = true) -> LoadedMaughamNote {
        LoadedMaughamNote(
            note: MaughamNote(
                id: "mn-0123456789abcdef0123456789", kind: .replacedVersion,
                paragraphId: "ab12", replacedText: "The old line.",
                standingText: "The new line.", replacedBy: "op-1",
                createdAt: Date(timeIntervalSince1970: 0), status: status,
                answeredAt: status == .open ? nil : Date(timeIntervalSince1970: 5),
                canUseTheOther: canUseTheOther),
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

    /// **The page has moved on** (final re-review): `standingText` is no
    /// longer on the page, so it is not drawn as "On the page"; the row and
    /// VoiceOver read the other version; the Mac's own sentence replaces the
    /// pointer to the Mac (it offers no Use The Other there); Keep This stays.
    func test_aNoteWhoseParagraphChangedSinceShowsNoStandingSectionAndSaysSo() {
        let p = MaughamNotePresentation.make(loaded(.open, canUseTheOther: false), disposeOffered: true)
        XCTAssertNil(p.standingLabel)
        XCTAssertNil(p.standingText)
        XCTAssertEqual(p.otherText, "The old line.")
        XCTAssertEqual(p.rowSubtitle, "The old line.")
        XCTAssertEqual(p.rowAccessibilityLabel, "Changed on two devices. The old line.")
        XCTAssertEqual(p.changedSinceSentence, "This paragraph has changed since.")
        XCTAssertEqual(p.changedSinceSentence, MaughamNotes.changedSinceLine, "one spelling, Core's")
        XCTAssertNil(p.macOnlySentence)
        XCTAssertTrue(p.showsKeepThis)
        XCTAssertTrue(MaughamNotePresentation.showsAnswerSection(
            .make(loaded(.open, canUseTheOther: false), disposeOffered: false), message: nil),
            "the line outlives a refused Keep This")
        let settled = MaughamNotePresentation.make(loaded(.settled, canUseTheOther: false), disposeOffered: true)
        XCTAssertNil(settled.standingText)
        XCTAssertNil(settled.changedSinceSentence)
        XCTAssertTrue(settled.showsReopen)
    }

    /// Close-out piece B: the writer deleted the paragraph since. The other
    /// version is drawn to read and copy, Keep This stays, and the sentence
    /// says the paragraph was deleted.
    func test_aNoteWhoseParagraphWasDeletedSaysSo() {
        let gone = LoadedMaughamNote(
            note: MaughamNote(
                id: "mn-0123456789abcdef0123456789", kind: .replacedVersion(MaughamNote.Replaced(
                    replacedText: "The old line.", standingText: "The new line.", replacedBy: "op-1",
                    canUseTheOther: false, paragraphDeleted: true)),
                paragraphId: "ab12", createdAt: Date(timeIntervalSince1970: 0), status: .open, answeredAt: nil),
            docId: "doc-0f677d7e", chapterTitle: "One")
        let p = MaughamNotePresentation.make(gone, disposeOffered: true)
        XCTAssertNil(p.standingText)
        XCTAssertEqual(p.otherText, "The old line.")
        XCTAssertTrue(p.showsKeepThis)
        XCTAssertNil(p.macOnlySentence)
        XCTAssertEqual(p.changedSinceSentence, "This paragraph was deleted since.")
        XCTAssertEqual(p.changedSinceSentence, MaughamNotes.deletedSinceLine, "one spelling, Core's")
    }

    func test_whileTheOtherCanBeUsedNothingChanges() {
        let p = MaughamNotePresentation.make(loaded(.open), disposeOffered: true)
        XCTAssertEqual(p.rowSubtitle, "The new line.")
        XCTAssertNil(p.changedSinceSentence)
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

    func test_settledNote_drawsReopenAndHowItWasAnswered() {
        let p = MaughamNotePresentation.make(loaded(.settled), disposeOffered: true)
        XCTAssertTrue(p.showsReopen)
        XCTAssertEqual(p.answeredSentence, "Kept the version on the page.")
        XCTAssertEqual(MaughamNotePresentation.reopenTitle, "Reopen")
    }

    func test_reopenIsHiddenWhenRefusedAndNeverOnAnOpenNote() {
        XCTAssertFalse(MaughamNotePresentation.make(loaded(.settled), disposeOffered: false).showsReopen)
        let open = MaughamNotePresentation.make(loaded(.open), disposeOffered: true)
        XCTAssertFalse(open.showsReopen)
        XCTAssertNil(open.answeredSentence)
    }

    /// The seam the view feeds `disposeOffered` through: the value comes from
    /// the `.keepNote` offer for an open note and the `.reopenNote` offer for a
    /// settled one, so a reviewer's phone draws neither.
    func test_theValueTheViewFeedsComesFromTheKeepAndReopenOffers() {
        let author = Posture(LocalWritePermit(
            permit: .bookAuthor, actor: .author, documentClass: .piece("doc-0f677d7e")))
        let reviewer = Posture(LocalWritePermit(
            permit: .reviewer, actor: .author, documentClass: .piece("doc-0f677d7e")))
        for posture in [author, reviewer, PhonePosture.unanswered] {
            XCTAssertEqual(
                MaughamNotePresentation.answerOffered(for: loaded(.open), under: posture),
                PhonePosture.offers(.keepNote, under: posture))
            XCTAssertEqual(
                MaughamNotePresentation.answerOffered(for: loaded(.settled), under: posture),
                PhonePosture.offers(.reopenNote, under: posture))
        }
        XCTAssertTrue(MaughamNotePresentation.answerOffered(for: loaded(.open), under: author))
        XCTAssertFalse(MaughamNotePresentation.answerOffered(for: loaded(.open), under: reviewer))
        XCTAssertFalse(MaughamNotePresentation.answerOffered(for: loaded(.settled), under: reviewer))
    }

    /// A chapter whose only open items are Maugham's notes does not say
    /// "No open notes", and draws no empty Open section.
    func test_aChapterWithOnlyMaughamNotesOpenSaysNoneNowhere() {
        let onlyNotes = ChapterAnnotations(
            docId: "doc-0f677d7e", chapterTitle: "One", groupTitle: nil, open: [], resolved: [],
            maughamOpen: [loaded(.open)])
        XCTAssertFalse(onlyNotes.showsOpenSection)
        XCTAssertFalse(onlyNotes.openSectionSaysNone)
        let empty = ChapterAnnotations(
            docId: "doc-0f677d7e", chapterTitle: "One", groupTitle: nil, open: [], resolved: [])
        XCTAssertTrue(empty.showsOpenSection)
        XCTAssertTrue(empty.openSectionSaysNone)
    }

    /// A refused Reopen turns `disposeOffered` off and takes the button with
    /// it; the refusal sentence must still have a section to be drawn in.
    func test_aRefusedReopenStillShowsItsSentence() {
        let refused = MaughamNotePresentation.make(loaded(.settled), disposeOffered: false)
        XCTAssertFalse(refused.showsReopen)
        XCTAssertNil(refused.macOnlySentence)
        XCTAssertFalse(MaughamNotePresentation.showsAnswerSection(refused, message: nil))
        XCTAssertTrue(MaughamNotePresentation.showsAnswerSection(
            refused, message: "In this book you leave notes rather than settle them, so nothing was written."))
        XCTAssertTrue(MaughamNotePresentation.showsAnswerSection(
            MaughamNotePresentation.make(loaded(.open), disposeOffered: true), message: nil))
    }

    private func duplicate(_ status: MaughamNote.Status) -> LoadedMaughamNote {
        LoadedMaughamNote(
            note: MaughamNote(
                id: "mn-0123456789abcdef0123456789",
                kind: .possibleDuplicate(.init(text: "Beta, typed on A.", reMintOpId: "01RM")),
                paragraphId: "bb22", createdAt: Date(timeIntervalSince1970: 0), status: status,
                answeredAt: status == .open ? nil : Date(timeIntervalSince1970: 5)),
            docId: "doc-0f677d7e", chapterTitle: "One")
    }

    /// Plan 5 Task 6: a possible duplicate is listed, says it may appear
    /// twice, shows the words, offers Keep Both and points at the Mac to remove.
    func test_anOpenPossibleDuplicateIsShownWithKeepBothAndTheMacPointer() {
        let p = MaughamNotePresentation.make(duplicate(.open), disposeOffered: true)
        XCTAssertEqual(p.rowTitle, "May appear twice")
        XCTAssertEqual(p.bodySentence, "This paragraph may appear twice.")
        XCTAssertEqual(p.otherText, "Beta, typed on A.")
        XCTAssertEqual(p.rowSubtitle, "Beta, typed on A.")
        XCTAssertTrue(p.showsKeepBoth)
        XCTAssertFalse(p.showsKeepThis)
        XCTAssertEqual(p.macOnlySentence, "To remove this one, open this on a Mac.")
        XCTAssertFalse(MaughamNotePresentation.make(duplicate(.open), disposeOffered: false).showsKeepBoth)
    }

    func test_aSettledPossibleDuplicateSaysKeptBothAndOffersReopen() {
        let p = MaughamNotePresentation.make(duplicate(.settled), disposeOffered: true)
        XCTAssertEqual(p.answeredSentence, "Kept both.")
        XCTAssertTrue(p.showsReopen)
        XCTAssertFalse(p.showsKeepBoth)
        XCTAssertNil(p.macOnlySentence)
    }
}
