import Foundation

/// Final Draft's title page is lines set on a page, and says of none what it is:
/// the title is above the "by", whoever wrote it is under that, and what is not
/// centred is at the foot. It starts as a form to fill in; what is left of the
/// form is not the writer's. Both of Final Draft's formats are sorted here.
struct FinalDraftTitlePage {
    private struct Line {
        let runs: [ImportedRun]
        let text: String
        /// Set at a side.
        let isAside: Bool
        /// Blank lines over it.
        let gap: Int
        /// The field another app says it is.
        let field: String?
    }

    private static let keys = ["Title", "Credit", "Author", "Source", "Draft date", "Contact", "Copyright", "Notes"]
    private static let form: Set<String> = [
        "script title", "name of first writer", "based on, if any", "based on,", "address", "phone number", "email address",
        // The older one's.
        "(name of project)", "(name of first writer)", "(based on, if any)", "(names of subsequent writers,", "in order of work performed)",
        "(current writer, date)",
    ]
    /// The older form's at its foot, which are ordinary words anywhere else.
    private static let formsFoot: Set<String> = ["name", "phone"]
    /// The older form's, over who came later. With nobody under one it is the form's.
    private static let revised: Set<String> = ["revisions by", "current revisions by"]

    /// Lines past this many are notes: no title page has them, and judging one is slow.
    private static let mostJudged = 200
    private static let formsBy: Set<String> = ["by", "written by"]

    private var lines: [Line] = []
    private var gap = 0
    /// Notes on lines of the form.
    private var left: [String] = []
    private(set) var hadLooks = false
    /// A line is in its field only for where it stood, which `written` finds.
    private(set) var isGuessed = false

    /// `isAside` is nil where it is not known, and they are taken as centred, as
    /// most are. `named` is what the file calls them, if anything. Answers how
    /// many lines that was.
    @discardableResult
    mutating func add(_ runs: [ImportedRun], isAside: Bool?, named: [String] = []) -> Int {
        var own: [[ImportedRun]] = [[]]
        let hasLooks = runs.contains { !$0.traits.isEmpty || $0.underlined }
        for var run in runs {
            (run.traits, run.underlined) = ([], false)
            for (n, text) in run.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                if n > 0 { own.append([]) }
                var piece = run
                piece.text = String(text)
                if !text.isEmpty { own[own.count - 1].append(piece) }
            }
        }
        let named = named.map { $0.lowercased() }
        for runs in own {
            let text = runs.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { gap += 1; continue }
            if Self.form.contains(text.lowercased()) || (isAside != false && Self.formsFoot.contains(text.lowercased())) {
                left += runs.flatMap(\.comments)
            } else {
                lines.append(Line(runs: runs, text: text, isAside: isAside ?? false, gap: gap,
                                  field: Self.keys.first { named.contains($0.lowercased()) }))
                if hasLooks { hadLooks = true }
            }
            gap = 0
        }
        return own.count
    }

    /// The page as Fountain's fields, one to a line, and one of several lines
    /// with each of them indented under it. And the notes that have no line.
    mutating func written() -> (runs: [ImportedRun], left: [String]) {
        dropUnusedRevisions()
        var fields: [String: [Line]] = [:]
        // A page's first line is its title, whatever it says, unless only the
        // form's own is left.
        let credit = lines.indices.prefix(Self.mostJudged).first {
            lines[$0].field == nil && (Self.formsBy.contains(lines[$0].text.lowercased()) || ($0 > 0 && Self.isCredit(lines[$0].text)))
        }
        let namesNobody = credit.map { Self.endsInBy(lines[$0].text) } ?? false
        let foot = centredFoot(after: credit)
        var isAtFoot = false, isPast = false, isRevised = false
        for (n, line) in lines.enumerated() {
            let isUnder = credit.map { n > $0 } ?? (n > 0)
            isRevised = Self.revised.contains(line.text.lowercased()) || (isRevised && line.gap == 0 && !line.isAside)
            let key: String
            if let field = line.field {
                key = field
            } else if n == credit {
                key = "Credit"
            } else if isRevised, n > 0 {
                key = "Notes"
            } else if !isUnder {
                key = line.isAside ? "Notes" : "Title"
                if line.isAside { isGuessed = true }
            } else if line.isAside || n >= foot, n < Self.mostJudged {
                isAtFoot = true
                key = isPast ? "Notes" : Self.footField(line.text)
                if isPast || !line.isAside { isGuessed = true }
            } else if isAtFoot || credit == nil || n >= Self.mostJudged {
                // Another page, or a line about the title.
                isPast = isAtFoot
                key = "Notes"
                isGuessed = true
            } else if fields["Author"] != nil || !namesNobody, ["Draft date", "Copyright"].contains(Self.footField(line.text)) {
                key = Self.footField(line.text)
            } else if namesNobody, fields["Source"] == nil, !Self.isSource(line.text), fields["Author"] == nil || line.gap < 2 {
                if fields["Author"] != nil, line.gap > 0 { isGuessed = true }
                key = "Author"
            } else {
                if fields["Source"] == nil, !Self.isSource(line.text) { isGuessed = true }
                key = "Source"
            }
            fields[key, default: []].append(line)
        }
        // The form's own, with nobody after it.
        if fields["Author"] == nil, let line = fields["Credit"]?.first, Self.formsBy.contains(line.text.lowercased()) {
            left += line.runs.flatMap(\.comments)
            fields["Credit"] = nil
        }
        var out: [ImportedRun] = []
        for key in Self.keys {
            guard let lines = fields[key] else { continue }
            let start = (out.isEmpty ? "" : "\n") + key + ":"
            for (n, line) in lines.enumerated() {
                out.append(ImportedRun(text: (n == 0 ? start : "") + (lines.count == 1 ? " " : "\n    ")))
                out += line.runs
            }
        }
        return (out, left)
    }

    /// The older form's words over a name, where nobody put one.
    private mutating func dropUnusedRevisions() {
        for n in lines.indices.dropFirst().prefix(Self.mostJudged).reversed() where Self.revised.contains(lines[n].text.lowercased()) {
            if n + 1 < lines.count, lines[n + 1].gap == 0, !lines[n + 1].isAside { continue }
            left += lines[n].runs.flatMap(\.comments)
            lines.remove(at: n)
        }
    }

    /// Where a page with nothing at a side has its address all the same: its
    /// last lines together, under who wrote it and with a number in them.
    private func centredFoot(after credit: Int?) -> Int {
        guard let credit, !lines.contains(where: \.isAside), let start = lines.lastIndex(where: { $0.gap > 0 }), start > credit + 1,
              start < Self.mostJudged, !Self.isSource(lines[start].text), !Self.revised.contains(lines[start].text.lowercased()),
              lines[start...].contains(where: { $0.text.contains { $0.isNumber || $0 == "@" } }) else { return lines.count }
        return start
    }

    private static func endsInBy(_ text: String) -> Bool {
        let words = text.lowercased().trimmingCharacters(in: .init(charactersIn: ": ")).split(separator: " ")
        return words.last == "by" && words.count <= 6
    }

    private static func isCredit(_ text: String) -> Bool {
        let text = text.lowercased()
        if revised.contains(text) { return false }
        return endsInBy(text) || ["by ", "written by ", "screenplay by ", "teleplay by ", "story by "].contains(where: text.hasPrefix)
    }

    private static func isSource(_ text: String) -> Bool {
        ["based on", "inspired by", "adapted from", "from the"].contains(where: text.lowercased().hasPrefix)
    }

    private static func footField(_ text: String) -> String {
        let text = text.lowercased()
        if ["copyright", "©", "(c)"].contains(where: text.hasPrefix) { return "Copyright" }
        if text.count > 200 { return "Notes" }
        if text.contains(/\b(draft|revised|revisions?)\b/) || text.wholeMatch(of: /\d{1,4}[-.\/]\d{1,2}[-.\/]\d{1,4}/) != nil
            || text.wholeMatch(of: /(\d{1,2}\s+)?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2},?\s+)?\d{4}/) != nil {
            return "Draft date"
        }
        return "Contact"
    }
}
