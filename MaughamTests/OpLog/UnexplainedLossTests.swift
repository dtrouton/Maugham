import XCTest
@testable import Maugham
@testable import MaughamCore

/// **The safety net's judge** (told-not-silent plan 5 Task 7, design Part 5,
/// RULING-69): a paragraph whose words leave the open page at a merge is
/// lost unless something explains it. One test per explanation, and one for
/// none.
final class UnexplainedLossTests: XCTestCase {

    private typealias P = UnexplainedLoss.Paragraph
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, kind: OpKind = .typingBurst, changes: [(String, String?, String)] = [], seq: [String]? = nil,
        removed: [Op.Removal]? = nil, rule: Int? = Op.currentOrderRule
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: at, device: "mac-b", session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, removed: removed, orderRule: rule)
    }

    private let before = [P(id: "aaaa", text: "Alpha."), P(id: "bbbb", text: "Bravo."),
                          P(id: "cccc", text: "Charlie.")]
    private let afterWithoutBravo = [P(id: "aaaa", text: "Alpha."), P(id: "cccc", text: "Charlie.")]

    /// The changes that showed each paragraph its words, as a log holds
    /// them: what a removal's witness names.
    private lazy var shown: [Op] = [
        line(1, changes: [("aaaa", nil, "Alpha."), ("bbbb", nil, "Bravo."), ("cccc", nil, "Charlie.")]),
        line(2, changes: [("qqqq", nil, "Bravo.")]),
        line(3, changes: [("bbbb", "Bravo.", "Bravo, as the remover saw it.")]),
    ]

    private func judge(
        before: [P]? = nil, after: [P]? = nil, arrived: [Op] = [], departed: [Op] = [],
        aliases: [String: String] = [:], notes: [MaughamNote] = [], absences: Set<String> = []
    ) -> [UnexplainedLoss.Lost] {
        let log = shown
        return UnexplainedLoss.judge(
            docId: "d_test", before: before ?? self.before, after: after ?? afterWithoutBravo,
            arrived: arrived, departedLines: departed, aliases: aliases,
            witnessLine: { id in log.first { $0.opId == id } },
            notes: { notes }, absences: { absences }, at: at)
    }

    // MARK: - None

    func test_wordsThatLeaveWithNothingToExplainThemAreLost() {
        let lost = judge()
        XCTAssertEqual(lost.count, 1)
        XCTAssertEqual(lost.first?.docId, "d_test")
        XCTAssertEqual(lost.first?.paragraphId, "bbbb")
        XCTAssertEqual(lost.first?.text, "Bravo.")
        XCTAssertEqual(lost.first?.afterParagraphId, "aaaa", "where Restore puts it back")
        XCTAssertEqual(lost.first?.at, at)
    }

    func test_aLostFirstParagraphHasNoneBeforeIt() {
        let lost = judge(after: [P(id: "bbbb", text: "Bravo."), P(id: "cccc", text: "Charlie.")])
        XCTAssertEqual(lost.map(\.paragraphId), ["aaaa"])
        XCTAssertNil(lost.first?.afterParagraphId)
    }

    func test_anEmptyParagraphLeavingIsNoLoss() {
        XCTAssertEqual(judge(before: before + [P(id: "dddd", text: "  ")]).count, 1)
    }

    /// A twin that leaves is lost even though its words stand once.
    func test_oneOfTwoTwinsLeavingIsALoss() {
        let lost = judge(before: [P(id: "aaaa", text: "CUT TO:"), P(id: "bbbb", text: "CUT TO:")],
                         after: [P(id: "aaaa", text: "CUT TO:")])
        XCTAssertEqual(lost.map(\.paragraphId), ["bbbb"])
        // Fix wave M2: the entry remembers the twin still standing, so
        // Restore counts the words back by instance.
        XCTAssertEqual(lost.first?.othersShowingTheWords, 1)
        let entry = try! XCTUnwrap(lost.first)
        XCTAssertFalse(UnexplainedLoss.wordsStand(entry, paragraphs: ["aaaa": "CUT TO:"], sequence: ["aaaa"]),
                       "the twin that stayed is not the lost one back")
        XCTAssertTrue(UnexplainedLoss.wordsStand(entry, paragraphs: ["aaaa": "CUT TO:", "zzzz": "CUT TO:"],
                                                 sequence: ["aaaa", "zzzz"]), "a second instance is")
    }

    /// An entry written before the field decodes it as nil: nobody else
    /// showed the words.
    func test_anEntryFromBeforeTheCountDecodesAsNoOtherInstance() throws {
        let json = #"{"id":"l1","docId":"d","paragraphId":"bbbb","text":"Bravo.","at":0}"#
        let entry = try JSONDecoder().decode(UnexplainedLoss.Lost.self, from: Data(json.utf8))
        XCTAssertNil(entry.othersShowingTheWords)
        XCTAssertTrue(UnexplainedLoss.wordsStand(entry, paragraphs: ["aaaa": "Bravo."], sequence: ["aaaa"]))
    }

    // MARK: - Each explanation

    func test_wordsStandingUnderAnotherIdAreNoLoss() {
        XCTAssertEqual(judge(after: afterWithoutBravo + [P(id: "xxxx", text: "Bravo.")]), [])
    }

    func test_aMaughamNoteOfEitherKindHoldingTheWordsExplainsThem() {
        let replaced = MaughamNote(
            id: "mn-1", kind: .replacedVersion(.init(
                replacedText: "Bravo.", standingText: "Bravo!", replacedBy: u(9), canUseTheOther: true)),
            paragraphId: "bbbb", createdAt: at, status: .open, answeredAt: nil)
        XCTAssertEqual(judge(notes: [replaced]), [])
        let duplicate = MaughamNote(
            id: "mn-2", kind: .possibleDuplicate(.init(text: "Bravo.", reMintOpId: u(3))),
            paragraphId: "xxxx", createdAt: at, status: .settled, answeredAt: at)
        XCTAssertEqual(judge(notes: [duplicate]), [])
    }

    func test_anArrivedRemovalByAWriterWhoSawTheWordsExplainsTheParagraphsAbsence() {
        let removal = line(5, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(1))])
        XCTAssertEqual(judge(arrived: [removal]), [])
    }

    /// The witness may be the removing line itself.
    func test_aRemovalWitnessedByItsOwnLineExplainsIt() {
        let removal = line(5, changes: [("bbbb", "Bravo.", "Bravo.")], seq: ["aaaa", "cccc"],
                           removed: [Op.Removal(paragraphId: "bbbb", witness: u(5))])
        XCTAssertEqual(judge(arrived: [removal]), [])
    }

    /// The remover saw other words (another device's version, which
    /// replaced these unseen): these words left with nothing to show them.
    func test_aRemovalByAWriterWhoSawOtherWordsExplainsNothing() {
        let removal = line(5, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(3))])
        XCTAssertEqual(judge(arrived: [removal]).map(\.paragraphId), ["bbbb"])
        let unknown = line(6, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(99))])
        XCTAssertEqual(judge(arrived: [unknown]).map(\.paragraphId), ["bbbb"])
    }

    /// The page holds a copy's id; the removal names the original it aliases.
    func test_aRemovalOfTheOriginalExplainsTheCopyThroughTheAliases() {
        let removal = line(5, removed: [Op.Removal(paragraphId: "qqqq", witness: u(2))])
        XCTAssertEqual(judge(arrived: [removal], aliases: ["bbbb": "qqqq"]), [])
    }

    /// An exact removal (Remove This One) means that id only, never read
    /// through the aliases.
    func test_anExactRemovalOfAnotherIdExplainsNothing() {
        let exact = line(5, removed: [Op.Removal(paragraphId: "qqqq", witness: u(2), exact: true)])
        XCTAssertEqual(judge(arrived: [exact], aliases: ["bbbb": "qqqq"]).map(\.paragraphId), ["bbbb"])
        let own = line(6, removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), exact: true)])
        XCTAssertEqual(judge(arrived: [own], aliases: ["bbbb": "qqqq"]), [])
    }

    /// The other writer changed the paragraph having those words on screen.
    func test_anArrivedChangeWhosePriorIsTheWordsExplainsThem() {
        let after = [P(id: "aaaa", text: "Alpha."), P(id: "bbbb", text: "Bravo, rewritten."),
                     P(id: "cccc", text: "Charlie.")]
        let seen = line(5, changes: [("bbbb", "Bravo.", "Bravo, rewritten.")])
        XCTAssertEqual(judge(after: after, arrived: [seen]), [])
        let unseen = line(6, changes: [("bbbb", "Bravo earlier.", "Bravo, rewritten.")])
        XCTAssertEqual(judge(after: after, arrived: [unseen]).map(\.paragraphId), ["bbbb"])
    }

    /// Fix round 1 (I1): a revocation, a retirement or a registry Restore
    /// takes a collaborator's line out, and the paragraph it typed in goes
    /// back to the earlier words. The words that left came from a departed
    /// line (RULING-67): no loss. Words no departed line gave are still lost.
    func test_wordsADepartedLineGaveExplainTheirLeaving() {
        let after = [P(id: "aaaa", text: "Alpha."), P(id: "bbbb", text: "Bravo, earlier."),
                     P(id: "cccc", text: "Charlie.")]
        let theirs = line(7, changes: [("bbbb", "Bravo, earlier.", "Bravo.")])
        XCTAssertEqual(judge(after: after, departed: [theirs]), [])
        let throughAlias = line(8, changes: [("qqqq", nil, "Bravo.")])
        XCTAssertEqual(judge(after: after, departed: [throughAlias], aliases: ["bbbb": "qqqq"]), [])
        let other = line(9, changes: [("bbbb", nil, "Bravo, some other version.")])
        XCTAssertEqual(judge(after: after, departed: [other]).map(\.paragraphId), ["bbbb"])
    }

    /// Fix round 1: a change written under a rule older than
    /// `Op.toldOrderRule` (an older build's) says nothing of what its writer
    /// saw, and Core raises no note for it: later wins, as that build wrote it.
    /// Its replacing the words is no fault of the working-out.
    func test_anOlderBuildsChangeToTheParagraphExplainsIt() {
        let after = [P(id: "aaaa", text: "Alpha."), P(id: "bbbb", text: "Bravo again."),
                     P(id: "cccc", text: "Charlie.")]
        let old = line(7, changes: [("bbbb", nil, "Bravo again.")], rule: nil)
        XCTAssertEqual(judge(after: after, arrived: [old]), [])
        let ruleTwo = line(8, changes: [("bbbb", nil, "Bravo again.")], rule: 2)
        XCTAssertEqual(judge(after: after, arrived: [ruleTwo]), [])
        let told = line(9, changes: [("bbbb", nil, "Bravo again.")])
        XCTAssertEqual(judge(after: after, arrived: [told]).map(\.paragraphId), ["bbbb"],
                       "a told line that did not see the words explains nothing")
        let elsewhere = line(10, changes: [("cccc", nil, "Charlie.")], rule: nil)
        XCTAssertEqual(judge(after: after, arrived: [elsewhere]).map(\.paragraphId), ["bbbb"],
                       "an older build's change to another paragraph explains nothing")
    }

    /// #170 N1: only a line that moves the prose explains anything. A note
    /// line carries `{pid, prior, next}` too, and is never order-marked
    /// (`Op.markedStepTwo`), so read as a change it both "saw" the words
    /// (its `prior`) and "changed untold" (no rule). A comment on the
    /// paragraph arriving in the same merge as a fault that drops it must not
    /// silence the net; nor a departed suggestion whose bare text is the words.
    func test_aNoteLineOnTheParagraphExplainsNothing() {
        let fault = line(5, seq: ["aaaa", "cccc"])
        for kind in [OpKind.claudeComment, .claudeQuery, .claudeSuggestion, .annotationEdit] {
            let note = line(6, kind: kind, changes: [("bbbb", "Bravo.", "")], rule: nil)
            XCTAssertEqual(judge(arrived: [note, fault]).map(\.paragraphId), ["bbbb"],
                           "a \(kind) line arriving with the fault explains nothing")
        }
        let suggestion = line(7, kind: .claudeSuggestion, changes: [("bbbb", "Bravo earlier.", "Bravo.")])
        XCTAssertEqual(judge(departed: [suggestion]).map(\.paragraphId), ["bbbb"],
                       "a departed suggestion's bare text gave the paragraph nothing")
        // The control: the same shapes as manuscript lines do explain it.
        let seen = line(8, changes: [("bbbb", "Bravo.", "Bravo.")])
        XCTAssertEqual(judge(arrived: [seen, fault]), [])
        let gave = line(9, kind: .claudeAccept, changes: [("bbbb", "Bravo earlier.", "Bravo.")])
        XCTAssertEqual(judge(departed: [gave]), [])
    }

    /// Core says it departed for trust (RULING-67) or is out of play.
    func test_coresAbsenceExplainsIt() {
        XCTAssertEqual(judge(absences: ["bbbb"]), [])
        XCTAssertEqual(judge(aliases: ["bbbb": "qqqq"], absences: ["qqqq"]), [])
    }

    /// The costly explanations are asked only when a paragraph is otherwise lost.
    func test_notesAndAbsencesAreAskedOnlyForACandidate() {
        var asked = 0
        _ = UnexplainedLoss.judge(
            docId: "d_test", before: before, after: before, arrived: [], departedLines: [], aliases: [:],
            witnessLine: { _ in nil }, notes: { asked += 1; return [] }, absences: { asked += 1; return [] }, at: at)
        XCTAssertEqual(asked, 0)
    }

    // MARK: - A copy and its original are one instance (plan 5 Task 5 fix round 2)

    /// A copy beside the original it aliases onto, both with the same
    /// words: the log reads them as one paragraph, and the adoption that
    /// shows it once loses nothing.
    func test_aCopyAndItsOriginalWithTheSameWordsAreOneInstance() {
        let before = [P(id: "aaaa", text: "Alpha."), P(id: "xxxx", text: "Bravo."), P(id: "bbbb", text: "Bravo.")]
        let after = [P(id: "aaaa", text: "Alpha."), P(id: "bbbb", text: "Bravo.")]
        XCTAssertEqual(judge(before: before, after: after, aliases: ["xxxx": "bbbb"]), [])
        // The control: two paragraphs of the same words the log keeps apart.
        XCTAssertEqual(judge(before: before, after: after).map(\.text), ["Bravo."],
                       "one of two identical paragraphs leaving is still lost")
    }

    /// The same paragraph still holds the words, typed on.
    func test_wordsTypedOnInTheSameParagraphAreNotLost() {
        let after = [P(id: "aaaa", text: "Alpha."), P(id: "bbbb", text: "Bravo. Typed on."),
                     P(id: "cccc", text: "Charlie.")]
        XCTAssertEqual(judge(after: after), [])
        // The control: the words inside another paragraph explain nothing.
        let elsewhere = [P(id: "aaaa", text: "Alpha. Bravo."), P(id: "cccc", text: "Charlie.")]
        XCTAssertEqual(judge(after: elsewhere).map(\.text), ["Bravo."])
    }
}
