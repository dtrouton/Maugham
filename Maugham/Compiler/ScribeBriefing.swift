import Foundation
import MaughamCore

/// **What one Scribe session is told** (handwritten pages plan 2, D9): the
/// session preamble, a page's read and a page's check. Pure, as
/// `TranslatorBriefing` is: no I/O, no clock, no store; the orchestrator
/// gathers the inputs.
///
/// **The rules are one list** (`rules`), which the read and the check both
/// print and `docs/skills/transcribing-notebooks/SKILL.md` states word for
/// word (`ScribeBriefingTests`' census), so the button and a conversation read
/// a page by the same rules. They are the whole of the rules: the spike's
/// model fetched the skill on its own and read by two rule sets (S4).
///
/// **One look at the page** (S3): one whole-page `read_document` at the
/// default size; crops cost three times as much and read worse, and a model
/// left free asks for 4096 and tiles.
enum ScribeBriefing {

    /// One transcription rule. `key` is the sentence the skill states word
    /// for word; `detail` is the briefing's own addition (how the reply
    /// carries it), printed after it in the read.
    struct Rule: Equatable {
        let key: String
        let detail: String?

        init(_ key: String, detail: String? = nil) {
            self.key = key
            self.detail = detail
        }
    }

    /// The transcription rules, in the order the briefing prints them.
    static let rules: [Rule] = [
        Rule("Transcribe verbatim: the writer's spelling, capitals, punctuation and paragraphing, exactly as written.",
             detail: "Do not correct, complete, tidy or improve anything."),
        Rule("Keep the writer's misspellings exactly as written, never corrected to the dictionary word, and add a doubt for each."),
        Rule("Every line of writing on the page is transcribed or marked [illegible].",
             detail: "[illegible] may stand for one word or a run of words."),
        Rule("Nothing is reconstructed: never fill in a word you cannot read from context, from memory or from what would make sense."),
        Rule("Crossed-out writing is left out unless the book keeps it struck through, and every crossed-out passage is counted.",
             detail: "Record each crossed-out passage in left_out, with its region, either way."),
        Rule("A page number written on the page is left out, and is not counted as crossed-out writing."),
        Rule("A margin insert goes where its caret or arrow points; one whose place is unclear goes at the end of the page's text, with a doubt."),
        Rule("Join the wrapped lines of a sentence with a space; keep a line break only where the writer began a new paragraph or a new speaker's line."),
        Rule("Anything that is not on this page, such as the edge of a facing page in the photograph, is ignored."),
        Rule("When a page does not continue from the one before it, say so rather than smoothing it over.",
             detail: "Set continues_from_previous to false."),
        Rule("If you cannot see the page image, say so: never report the page blank and never guess at it.",
             detail: "Answer \"unseen\": true."),
    ]

    /// The book's setting (D11), said after the rules.
    static func crossedOutSentence(_ setting: CrossedOutWriting) -> String {
        switch setting {
        case .leaveOut:
            return "This book leaves crossed-out writing out of the text."
        case .keepStruckThrough:
            return "This book keeps crossed-out writing in the text, struck through as ~~like this~~, where it stands on the page."
        }
    }

    /// The one look at the page, for the read and the check alike.
    static let oneLookSentence =
        "Call read_document on it exactly once, with project_id and document_id only: no "
        + "max_dimension, quality or region, so the page comes back whole at its default size. "
        + "Work from that one view. Do not call read_document again, do not crop, and do not "
        + "ask for a larger size."

    /// S4: these rules and no others.
    static let wholeRulesSentence =
        "These are the whole of the rules: do not call get_help or look for other instructions."

    // MARK: - The session

    /// What governs the session: who Scribe is, how it sees a page, and the
    /// project its reads are scoped to. Each session reads or checks one
    /// page (S1), so the message carries everything else.
    static func sessionPreamble(projectId: String) -> String {
        """
        You are Scribe, Maugham's transcriber. You read photographs of a \
        writer's handwritten notebook pages and write down exactly what is on \
        them. You see a page only by calling read_document on its research \
        item. You never rewrite, improve, complete or guess the writer's words. \
        Each session reads or checks one page and answers with one JSON object.

        Project: \(projectId)
        """
    }

    // MARK: - The read

    struct ReadInputs: Equatable {
        let projectId: String
        /// The page's research item.
        let documentId: String
        let pageTitle: String
        /// 1-based, and the notebook's page count.
        let pageNumber: Int
        let pageCount: Int
        /// The previous page's last lines, from the note (never from a
        /// model's memory); nil on the first page or when none landed.
        let previousPageEnding: String?
        let crossedOut: CrossedOutWriting
    }

    static func read(inputs: ReadInputs) -> String {
        var sections: [String] = []
        sections.append("Transcribe one handwritten notebook page.")
        sections.append(
            "The page: “\(inputs.pageTitle)”, page \(inputs.pageNumber) of \(inputs.pageCount) in the notebook; "
            + "project_id \"\(inputs.projectId)\", document_id \"\(inputs.documentId)\". "
            + oneLookSentence)
        if let ending = inputs.previousPageEnding?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ending.isEmpty {
            sections.append(
                "The previous page ends with these words. Use them only to judge whether this page "
                + "continues from it; never copy them into this page's text.\n<<<\n\(ending)\n>>>")
        } else if inputs.pageNumber <= 1 {
            sections.append("This is the notebook's first page: there is no page before it.")
        } else {
            sections.append("The previous page has not been transcribed, so there is nothing to continue from.")
        }
        let ruleLines = rules.map { rule in
            "- " + rule.key + (rule.detail.map { " " + $0 } ?? "")
        }
        sections.append(
            "The rules:\n" + ruleLines.joined(separator: "\n") + "\n"
            + crossedOutSentence(inputs.crossedOut) + " " + wholeRulesSentence)
        sections.append(ScribeReport.readSchemaDescription)
        return sections.joined(separator: "\n\n")
    }

    // MARK: - The check

    struct CheckInputs: Equatable {
        let projectId: String
        let documentId: String
        let pageTitle: String
        /// The transcription the read wrote for this page.
        let text: String
        let crossedOut: CrossedOutWriting
    }

    /// The check: a fresh session given the page and the text, asked only
    /// where they differ (D2). It is never told what the read doubted, and
    /// never asked for a better text.
    static func check(inputs: CheckInputs) -> String {
        var sections: [String] = []
        sections.append("Check a transcription of one handwritten notebook page against the page itself.")
        sections.append(
            "The page: “\(inputs.pageTitle)”; project_id \"\(inputs.projectId)\", document_id "
            + "\"\(inputs.documentId)\". " + oneLookSentence)
        sections.append(
            "The transcription was made by these rules, so what they ask for is not a difference:\n"
            + rules.map { "- " + $0.key }.joined(separator: "\n") + "\n"
            + crossedOutSentence(inputs.crossedOut) + " " + wholeRulesSentence)
        sections.append(
            "List every place where the transcription differs from what is written on the page: a "
            + "word read wrongly, words in the transcription that are not on the page, and writing on "
            + "the page that is missing from the transcription. Do not rewrite the transcription, and "
            + "do not list punctuation or line breaks.")
        sections.append("The transcription:\n<<<\n\(inputs.text)\n>>>")
        sections.append(ScribeReport.checkSchemaDescription)
        return sections.joined(separator: "\n\n")
    }

    // MARK: - The blank check

    struct BlankCheckInputs: Equatable {
        let projectId: String
        let documentId: String
        let pageTitle: String
    }

    /// **A page read as blank, checked** (review wave F3): a fresh session
    /// asked only whether the page holds any writing. It is never told the
    /// read found none.
    static func blankCheck(inputs: BlankCheckInputs) -> String {
        [
            "Check whether one handwritten notebook page holds any writing.",
            "The page: \u{201C}\(inputs.pageTitle)\u{201D}; project_id \"\(inputs.projectId)\", document_id "
                + "\"\(inputs.documentId)\". " + oneLookSentence,
            "Look for any handwriting at all, however faint, small or crossed out. Do not transcribe it. "
                + wholeRulesSentence,
            ScribeReport.blankCheckSchemaDescription,
        ].joined(separator: "\n\n")
    }

    // MARK: - The previous page

    /// The last `lines` non-blank lines of a page's text: what the next
    /// page's read is shown of the page before it.
    static func ending(of text: String, lines: Int = 4) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(lines)
            .joined(separator: "\n")
    }
}
