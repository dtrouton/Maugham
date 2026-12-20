import Foundation
import MaughamCore

/// **What one Scribe session must return, and how Maugham reads it back**
/// (handwritten pages plan 2, D10). A read answers with the page's text, what
/// it doubted, what it left out and whether the page continues from the one
/// before; a check answers with doubts alone.
///
/// **All-or-nothing**, `TranslatorReport`'s discipline: a doubt with no quote
/// or a list of the wrong shape refuses the whole report, because a model that
/// lost the contract once gives no reason to trust the rest of its turn. A
/// region that is not on the page is dropped, not fatal: the doubt still
/// stands, only without a place.
///
/// **Exactly one report object** (S2): two lines written to one session
/// before its result arrive as one turn holding two objects, and taking the
/// last would file one page's words under another. A reply holding more than
/// one is refused, never resolved.
enum ScribeReport {

    /// One page's read.
    struct Read: Equatable {
        /// Empty only on a blank page.
        let text: String
        /// The page holds no writing: a read with no words, never a failure.
        var blank: Bool = false
        /// The reader could not see the page image: never a read.
        var unseen: Bool = false
        let doubts: [NotebookRecord.Doubt]
        let leftOut: [NotebookRecord.LeftOut]
        /// Nil when the reply did not say (the first page has nothing before it).
        let continuesFromPrevious: Bool?
    }

    /// The wire names, in one place; `ScribeReportTests` asserts each is in
    /// the schema descriptions the briefing prints.
    enum WireField {
        static let text = "text"
        static let doubts = "doubts"
        static let leftOut = "left_out"
        static let continuesFromPrevious = "continues_from_previous"
        static let blank = "blank"
        static let unseen = "unseen"
        static let hasWriting = "has_writing"
        static let quote = "quote"
        static let reason = "reason"
        static let region = "region"
    }

    /// The read's reply shape, which `ScribeBriefing.read` prints last.
    static let readSchemaDescription: String = """
        Reply with exactly one JSON object and nothing else: no words and no \
        code fence before or after it, and never a second object.
        {"text": "<the page's transcription>", "doubts": [{"quote": "<words \
        exactly as they stand in text>", "reason": "<why you are unsure>", \
        "region": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.04}}], \
        "left_out": [{"region": {"x": 0.1, "y": 0.5, "width": 0.2, "height": \
        0.03}}], "continues_from_previous": true}
        "text" is never empty, except on a page with no writing on it, which \
        answers "text": "" and "blank": true. If you cannot see the page image, \
        answer "unseen": true and nothing else. Each doubt quotes words exactly as they stand in \
        "text" and says why. Each "left_out" entry is one crossed-out passage. \
        A region is where on the page, normalised to the page image: 0 to 1, \
        top-left origin; leave "region" out when you cannot place it. \
        "continues_from_previous" is false when this page does not continue \
        from the one before; leave it out on a notebook's first page. Empty \
        lists are complete answers.
        """

    /// The check's reply shape, which `ScribeBriefing.check` prints last.
    static let checkSchemaDescription: String = """
        Reply with exactly one JSON object and nothing else: no words and no \
        code fence before or after it, and never a second object.
        {"doubts": [{"quote": "<words exactly as they stand in the \
        transcription>", "reason": "<what the page actually shows>", "region": \
        {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.04}}]}
        For writing missing from the transcription, "quote" is the words \
        either side of the gap. A region is where on the page, normalised to \
        the page image: 0 to 1, top-left origin; leave "region" out when you \
        cannot place it. If nothing differs, "doubts" is an empty list.
        """

    /// The blank check's reply shape, which `ScribeBriefing.blankCheck`
    /// prints last.
    static let blankCheckSchemaDescription: String = """
        Reply with exactly one JSON object and nothing else: no words and no \
        code fence before or after it, and never a second object.
        {"has_writing": false}
        "has_writing" is true if there is any handwriting on the page, even one \
        word or a crossed-out line, and false if there is none. If you cannot \
        see the page image, answer "unseen": true instead.
        """

    // MARK: - Parsing

    /// A read's reply, or nil when it is unusable as a whole: no report
    /// object, more than one, no `text` (unless `blank` is true, when the
    /// text must be empty or absent), or any malformed list or doubt.
    static func parseRead(_ raw: String) -> Read? {
        guard let object = ReportJSON.onlyObject(
                in: raw, shapedBy: [WireField.text, WireField.doubts, WireField.leftOut,
                                    WireField.continuesFromPrevious, WireField.blank, WireField.unseen])
        else { return nil }
        // The reader could not see the page: nothing else in it is a read.
        guard let unseen = boolField(object, WireField.unseen) else { return nil }
        if unseen {
            return Read(text: "", unseen: true, doubts: [], leftOut: [], continuesFromPrevious: nil)
        }
        guard let blank = blankField(object),
              let text = blank ? blankText(object) : ReportJSON.nonEmptyString(object[WireField.text]),
              let doubts = ReportJSON.parseList(object, key: WireField.doubts, parseItem: parseDoubt),
              let leftOut = ReportJSON.parseList(object, key: WireField.leftOut, parseItem: parseLeftOut),
              let continues = continuesField(object)
        else { return nil }
        return Read(text: text, blank: blank, doubts: doubts, leftOut: leftOut,
                    continuesFromPrevious: continues)
    }

    private static func blankField(_ object: [String: Any]) -> Bool? {
        boolField(object, WireField.blank)
    }

    /// Absent or null is false; a Bool is itself; anything else is a
    /// malformed report (`nil`).
    private static func boolField(_ object: [String: Any], _ key: String) -> Bool? {
        guard let raw = object[key], !(raw is NSNull) else { return false }
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// A blank check's answer: true when the page holds writing, false when
    /// it holds none; nil when the reply is unusable, or the checker could
    /// not see the page (it cannot vouch for a blank page it did not see).
    static func parseBlankCheck(_ raw: String) -> Bool? {
        guard let object = ReportJSON.onlyObject(in: raw, shapedBy: [WireField.hasWriting, WireField.unseen]),
              boolField(object, WireField.unseen) == false,
              let value = object[WireField.hasWriting] as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID()
        else { return nil }
        return value.boolValue
    }

    /// A blank page's text: "" when absent, null or only whitespace; nil
    /// (a malformed report) when it carries words.
    private static func blankText(_ object: [String: Any]) -> String? {
        guard let raw = object[WireField.text], !(raw is NSNull) else { return "" }
        guard let text = raw as? String,
              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ""
    }

    /// A check's doubts (an empty list is a check that found nothing), or nil
    /// when the reply is unusable as a whole.
    static func parseCheck(_ raw: String) -> [NotebookRecord.Doubt]? {
        guard let object = ReportJSON.onlyObject(in: raw, shapedBy: [WireField.doubts]),
              object[WireField.doubts] != nil
        else { return nil }
        return ReportJSON.parseList(object, key: WireField.doubts, parseItem: parseDoubt)
    }

    private static func parseDoubt(_ item: [String: Any]) -> NotebookRecord.Doubt? {
        guard let quote = ReportJSON.nonEmptyString(item[WireField.quote]),
              let reason = ReportJSON.nonEmptyString(item[WireField.reason]) else { return nil }
        return NotebookRecord.Doubt(quote: quote, reason: reason, region: region(item[WireField.region]))
    }

    private static func parseLeftOut(_ item: [String: Any]) -> NotebookRecord.LeftOut? {
        NotebookRecord.LeftOut(region: region(item[WireField.region]))
    }

    /// A region on the page, or nil: absent, the wrong shape and off the page
    /// all read as "no place".
    private static func region(_ value: Any?) -> NotebookRecord.Region? {
        guard let box = value as? [String: Any],
              let x = (box["x"] as? NSNumber)?.doubleValue,
              let y = (box["y"] as? NSNumber)?.doubleValue,
              let width = (box["width"] as? NSNumber)?.doubleValue,
              let height = (box["height"] as? NSNumber)?.doubleValue
        else { return nil }
        return NotebookRecord.Region(validX: x, y: y, width: width, height: height)
    }

    /// Absent or null is `.some(nil)`; a Bool is itself; anything else is a
    /// malformed report (`nil`).
    private static func continuesField(_ object: [String: Any]) -> Bool?? {
        guard let raw = object[WireField.continuesFromPrevious], !(raw is NSNull) else { return .some(nil) }
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return .some(number.boolValue)
    }
}
