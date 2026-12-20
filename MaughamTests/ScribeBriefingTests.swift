import XCTest
@testable import Maugham

/// Handwritten pages plan 2 Task 2 (D9, S3, S4, S5): what a Scribe session is
/// told, and the census that keeps the skill's rules and the button's the same.
final class ScribeBriefingTests: XCTestCase {

    private func readInputs(pageNumber: Int = 2, ending: String? = "MURPHY bounds off.\nCUT TO.",
                            crossedOut: CrossedOutWriting = .leaveOut) -> ScribeBriefing.ReadInputs {
        ScribeBriefing.ReadInputs(
            projectId: "proj_abc", documentId: "res-1a2b3c4d", pageTitle: "Page \(pageNumber)",
            pageNumber: pageNumber, pageCount: 6, previousPageEnding: ending,
            crossedOut: crossedOut)
    }

    private func checkInputs(crossedOut: CrossedOutWriting = .leaveOut) -> ScribeBriefing.CheckInputs {
        ScribeBriefing.CheckInputs(projectId: "proj_abc", documentId: "res-1a2b3c4d", pageTitle: "Page 2",
                                   text: "IVAN\nGood boy.", crossedOut: crossedOut)
    }

    // MARK: - The read

    func test_theReadNamesThePageAndPrintsEveryRule() {
        let read = ScribeBriefing.read(inputs: readInputs())
        XCTAssertTrue(read.contains(#"project_id "proj_abc", document_id "res-1a2b3c4d""#), read)
        XCTAssertTrue(read.contains("page 2 of 6"), read)
        for rule in ScribeBriefing.rules {
            XCTAssertTrue(read.contains(rule.key), rule.key)
            if let detail = rule.detail { XCTAssertTrue(read.contains(detail), detail) }
        }
    }

    /// S3: one whole-page look at the default size; never 4096, no crops.
    func test_theReadAndTheCheckAskForOneWholePageLook() {
        for message in [ScribeBriefing.read(inputs: readInputs()), ScribeBriefing.check(inputs: checkInputs())] {
            XCTAssertTrue(message.contains(ScribeBriefing.oneLookSentence))
            XCTAssertTrue(message.contains("exactly once"))
            XCTAssertFalse(message.contains("4096"))
        }
    }

    /// S4: the rules here are the whole rules.
    func test_theReadAndTheCheckSayNotToCallGetHelp() {
        for message in [ScribeBriefing.read(inputs: readInputs()), ScribeBriefing.check(inputs: checkInputs())] {
            XCTAssertTrue(message.contains(ScribeBriefing.wholeRulesSentence))
            XCTAssertTrue(message.contains("do not call get_help"))
        }
    }

    /// S2: the reply shape is the read's own, and it is last.
    func test_theReplyShapeIsLast() {
        XCTAssertTrue(ScribeBriefing.read(inputs: readInputs()).hasSuffix(ScribeReport.readSchemaDescription))
        XCTAssertTrue(ScribeBriefing.check(inputs: checkInputs()).hasSuffix(ScribeReport.checkSchemaDescription))
        XCTAssertTrue(ScribeReport.readSchemaDescription.contains("exactly one JSON object and nothing else"))
    }

    func test_thePreviousPagesEndingIsShownAndTheFirstPageSaysSo() {
        let second = ScribeBriefing.read(inputs: readInputs())
        XCTAssertTrue(second.contains("<<<\nMURPHY bounds off.\nCUT TO.\n>>>"), second)
        let first = ScribeBriefing.read(inputs: readInputs(pageNumber: 1, ending: nil))
        XCTAssertTrue(first.contains("first page"), first)
        XCTAssertFalse(first.contains("<<<"))
        let gap = ScribeBriefing.read(inputs: readInputs(pageNumber: 3, ending: nil))
        XCTAssertTrue(gap.contains("has not been transcribed"), gap)
    }

    /// **A page that cannot be seen is said, never read as blank** (review
    /// wave F3): the rule is printed with how the reply carries it.
    func test_theReadSaysWhatToDoWhenThePageCannotBeSeen() {
        let read = ScribeBriefing.read(inputs: readInputs())
        XCTAssertTrue(read.contains("If you cannot see the page image, say so: never report the page blank"), read)
        XCTAssertTrue(read.contains(#"Answer "unseen": true."#), read)
    }

    /// **The blank check asks only whether the page holds writing** (F3): one
    /// whole-page look, the page named, never told the read found none.
    func test_theBlankCheckAsksOnlyWhetherThereIsWriting() {
        let check = ScribeBriefing.blankCheck(inputs: .init(projectId: "proj_abc", documentId: "res-1a2b3c4d",
                                                            pageTitle: "Page 2"))
        XCTAssertTrue(check.contains(#"document_id "res-1a2b3c4d""#), check)
        XCTAssertTrue(check.contains(ScribeBriefing.oneLookSentence))
        XCTAssertTrue(check.contains(ScribeBriefing.wholeRulesSentence))
        XCTAssertTrue(check.hasSuffix(ScribeReport.blankCheckSchemaDescription))
        XCTAssertFalse(check.lowercased().contains("blank"), "never told what the read found")
    }

    func test_theCrossOutSettingIsSaidByTheBooksChoice() {
        let leave = ScribeBriefing.read(inputs: readInputs(crossedOut: .leaveOut))
        XCTAssertTrue(leave.contains(ScribeBriefing.crossedOutSentence(.leaveOut)))
        XCTAssertFalse(leave.contains("~~"))
        let keep = ScribeBriefing.read(inputs: readInputs(crossedOut: .keepStruckThrough))
        XCTAssertTrue(keep.contains(ScribeBriefing.crossedOutSentence(.keepStruckThrough)))
        XCTAssertTrue(keep.contains("~~"))
        XCTAssertTrue(ScribeBriefing.check(inputs: checkInputs(crossedOut: .keepStruckThrough))
            .contains(ScribeBriefing.crossedOutSentence(.keepStruckThrough)))
    }

    // MARK: - The check

    /// The check sees the page and the text, and is asked where they differ;
    /// it is never asked for a text of its own.
    func test_theCheckCarriesTheTextAndAsksOnlyForDifferences() {
        let check = ScribeBriefing.check(inputs: checkInputs())
        XCTAssertTrue(check.contains("<<<\nIVAN\nGood boy.\n>>>"), check)
        XCTAssertTrue(check.contains("Do not rewrite the transcription"))
        for rule in ScribeBriefing.rules { XCTAssertTrue(check.contains(rule.key), rule.key) }
        XCTAssertFalse(check.contains("continues_from_previous"))
        XCTAssertFalse(check.contains("\"text\""))
    }

    func test_thePreambleNamesTheProject() {
        let preamble = ScribeBriefing.sessionPreamble(projectId: "proj_abc")
        XCTAssertTrue(preamble.contains("Project: proj_abc"))
        XCTAssertTrue(preamble.contains("read_document"))
    }

    func test_thePreviousPagesEndingIsItsLastLines() {
        XCTAssertEqual(ScribeBriefing.ending(of: "a\n\nb\r\nc\nd\n  e  \n\n", lines: 3), "c\nd\ne")
        XCTAssertEqual(ScribeBriefing.ending(of: "", lines: 3), "")
    }

    // MARK: - The skill states the same rules (census)

    /// Whitespace runs read as one space and backticks are dropped, so the
    /// skill may wrap its lines and set `[illegible]` as code.
    static func normalised(_ text: String) -> String {
        text.replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The rules whose key sentence `skill` does not state.
    static func rulesMissing(from skill: String, rules: [ScribeBriefing.Rule] = ScribeBriefing.rules) -> [String] {
        let text = normalised(skill)
        return rules.map(\.key).filter { !text.contains(normalised($0)) }
    }

    static let skillPath = "docs/skills/transcribing-notebooks/SKILL.md"

    /// **The button and the conversation read by the same rules**: the skill
    /// Claude Desktop loads states each of Scribe's rules word for word.
    func test_theSkillStatesEveryRule() throws {
        let skill = try String(contentsOf: SourceTree.repoRoot.appendingPathComponent(Self.skillPath),
                               encoding: .utf8)
        XCTAssertEqual(Self.rulesMissing(from: skill), [],
            "\(Self.skillPath) must state each of `ScribeBriefing.rules`' key sentences word for word. "
            + "Change the rule and the skill together.")
    }

    /// The census fires: a skill missing one rule names it; one stating
    /// every rule, wrapped and with code spans, names none.
    func test_theRuleCensusFiresOnAPlantedOffender() {
        let keys = ScribeBriefing.rules.map(\.key)
        XCTAssertGreaterThan(keys.count, 1)
        let wrapped = keys.map { $0.replacingOccurrences(of: " ", with: "\n  ")
            .replacingOccurrences(of: "[illegible]", with: "`[illegible]`") }
        XCTAssertEqual(Self.rulesMissing(from: wrapped.joined(separator: "\n- ")), [], "the control")
        let planted = keys.dropFirst().joined(separator: "\n")
        XCTAssertEqual(Self.rulesMissing(from: planted), [keys[0]], "the planted offender")
        let reworded = keys.joined(separator: "\n").replacingOccurrences(of: "verbatim", with: "faithfully")
        XCTAssertEqual(Self.rulesMissing(from: reworded), [keys[0]], "a reworded rule is a missing rule")
    }
}
