import Foundation
import MaughamCore

/// Where a file the reader found no parts in starts one, and what a piece is
/// called. Pure: a file is cut only between paragraphs or lines, and what is cut
/// is written together again as it was.
extension ImportedDocument {

    /// The document with its parts marked, and every line that may be a title
    /// standing on its own. The reader's own marks win. Then a Markdown file
    /// starts a part at each heading of its shallowest level that comes more than
    /// once, as `WordWalk` has it. Then lines that are only a chapter label start
    /// one, where there are two or more. A script is one piece, whatever its
    /// headings say: a Fountain file, or one whose lines have types (`isText`).
    func markingParts(fileName: String) -> ImportedDocument {
        if manuscriptFormat?.isScreenplay == true { return self }
        var cuts = Cuts()
        if paragraphs.allSatisfy({ $0.startsPart == nil }) {
            let headings = manuscriptFormat == nil ? [] : markdownHeadings()
            let levels = Dictionary(grouping: headings, by: \.level)
            if let top = levels.filter({ $0.value.count > 1 }).keys.min() {
                for heading in levels[top] ?? [] { cuts.start(heading.paragraph, line: heading.line, .heading) }
            } else {
                for start in labelStarts() { cuts.start(start, line: 0, .label) }
            }
            if let first = headings.first, first.paragraph == 0, first.line == 0 { cuts.alone.insert(.init(0, 0)) }
        }
        if let first = paragraphs.first, first.isText, ImportTitle.matches(first.firstLine, fileName: fileName) {
            cuts.alone.insert(.init(0, 0))
        }
        return cutting(cuts)
    }

    // MARK: Headings

    /// The headings of a Markdown file, by paragraph and line. The file is read
    /// whole: a fence hides what looks like one, over a blank line too.
    private func markdownHeadings() -> [(level: Int, paragraph: Int, line: Int)] {
        var text: [String] = [], places: [(paragraph: Int, line: Int)] = []
        for (n, paragraph) in paragraphs.enumerated() {
            if n > 0 { text.append(""); places.append((n, 0)) }
            for (k, line) in paragraph.rawLines.enumerated() { text.append(line); places.append((n, k)) }
        }
        return MarkdownBlockParser.parseWithLineRanges(text.joined(separator: "\n")).compactMap { block, lines in
            guard case .heading(let level, _) = block else { return nil }
            return (level, places[lines.lowerBound].paragraph, places[lines.lowerBound].line)
        }
    }

    // MARK: Labels

    /// The paragraphs whose first line is a chapter label that starts a part;
    /// none unless there are two. Labels with no text between them ("Part One",
    /// "Chapter 1") start one part, so a list of chapters is not a piece for each.
    private func labelStarts() -> [Int] {
        var found: [(paragraph: Int, label: ChapterLabel)] = []
        var before: ImportedParagraph?
        for (n, paragraph) in paragraphs.enumerated() {
            if paragraph.role == .possibleSceneBreak { continue }
            defer { before = paragraph }
            guard paragraph.isText, let label = ChapterLabel(paragraph.firstLine) else { continue }
            // A page's number falls in the middle of a sentence.
            if case .number = label, let before, before.breaksOff { continue }
            found.append((n, label))
        }
        // Where chapters are called that, a bare number is a part of one.
        if found.filter({ $0.label == .chapter }).count > 1 { found.removeAll { $0.label.number != nil } }
        // Numbers are chapters only where they count.
        let numbers = found.compactMap(\.label.number)
        var k = -1
        found = found.filter { entry in
            guard let number = entry.label.number else { return true }
            k += 1
            return number == 1 || (k > 0 && numbers[k - 1] == number - 1)
                || (k + 1 < numbers.count && numbers[k + 1] == number + 1)
        }
        var starts: [Int] = []
        var last: Int?
        for entry in found {
            let n = entry.paragraph
            let isUnderLast = last.map { last in
                paragraphs[last].hasOneLine && paragraphs[(last + 1)..<n].allSatisfy { $0.role == .possibleSceneBreak }
            } ?? false
            if !isUnderLast { starts.append(n) }
            last = n
        }
        return starts.count > 1 ? starts : []
    }

    // MARK: Cutting

    private struct Cuts {
        struct Line: Hashable {
            let paragraph: Int, line: Int
            init(_ paragraph: Int, _ line: Int) { self.paragraph = paragraph; self.line = line }
        }
        var starts: [Line: ImportedPart.Mark] = [:]
        /// The lines to stand on their own.
        var alone: Set<Line> = []

        mutating func start(_ paragraph: Int, line: Int, _ mark: ImportedPart.Mark) {
            starts[Line(paragraph, line)] = mark
            alone.insert(Line(paragraph, line))
        }
    }

    private func cutting(_ cuts: Cuts) -> ImportedDocument {
        guard !cuts.alone.isEmpty else { return self }
        let byParagraph = Dictionary(grouping: cuts.alone, by: \.paragraph)
        var out = self
        out.paragraphs = []
        for (n, paragraph) in paragraphs.enumerated() {
            guard let lines = byParagraph[n]?.map(\.line) else { out.paragraphs.append(paragraph); continue }
            for (line, var piece) in paragraph.cut(around: Set(lines)) {
                piece.startsPart = cuts.starts[.init(n, line)] ?? (line == 0 ? paragraph.startsPart : nil)
                out.paragraphs.append(piece)
            }
        }
        return out
    }
}

extension ImportedParagraph {
    /// Ordinary text, which a label or a title may stand in.
    fileprivate var isText: Bool {
        switch role {
        case .body, .verbatim, .title, .heading: return true
        case .listItem, .quote, .sceneBreak, .possibleSceneBreak, .table, .image, .script: return false
        }
    }

    fileprivate var rawLines: [String] { runs.map(\.text).joined().components(separatedBy: "\n") }

    /// Its first line with something in it, as the original shows it. A
    /// paragraph of a book is not gone through for it.
    var firstLine: String {
        var line = String.UnicodeScalarView()
        var hasText = false
        for run in runs where run.isShown(accepting: []) {
            for scalar in run.text.unicodeScalars {
                if MarkdownInline.isBreak(scalar) {
                    if hasText { return String(line) }
                } else {
                    line.append(scalar)
                    hasText = hasText || !MarkdownInline.isSpace(scalar)
                }
            }
        }
        return String(line)
    }

    fileprivate var hasOneLine: Bool { firstLine.trimmingCharacters(in: .whitespaces) == plainText }

    /// Whether it is a full line or more of text that ends in no stop.
    fileprivate var breaksOff: Bool {
        let text = plainText
        guard text.utf16.count > 60, let last = text.last else { return false }
        return last.isLetter || last.isNumber || ",;-".contains(last)
    }

    /// The paragraph cut so that each of `lines` stands on its own, each piece
    /// with the line it starts at. Lines are counted from the first with
    /// something in it, and the breaks cut at are not kept.
    fileprivate func cut(around lines: Set<Int>) -> [(line: Int, ImportedParagraph)] {
        var out: [(line: Int, ImportedParagraph)] = []
        var piece = self
        piece.runs = []
        var line = 0, starts = 0
        var isOpen = false
        /// Breaks since the last line, until something follows.
        var breaks = 0
        for run in runs {
            var text = String.UnicodeScalarView()
            func flush() {
                guard !text.isEmpty || run.footnote != nil && run.text.isEmpty else { return }
                var part = run
                part.text = String(text)
                piece.runs.append(part)
                text = .init()
            }
            for scalar in run.text.unicodeScalars {
                if MarkdownInline.isBreak(scalar), isOpen {
                    if breaks == 0, lines.contains(line) || lines.contains(line + 1) {
                        flush()
                        out.append((starts, piece))
                        piece = self
                        piece.runs = []
                        piece.startsPart = nil
                        piece.followsOn = true
                        starts = line + 1
                        breaks = 1
                    } else if breaks > 0 {
                        breaks += 1
                        piece.followsOn = false
                    } else {
                        text.append(scalar)
                    }
                    line += breaks > 1 ? 0 : 1
                } else {
                    breaks = 0
                    if !MarkdownInline.isSpace(scalar) { isOpen = true }
                    text.append(scalar)
                }
            }
            flush()
        }
        if !piece.runs.isEmpty || out.isEmpty { out.append((starts, piece)) }
        return out
    }
}

/// A line that is a chapter label and nothing else.
enum ChapterLabel: Equatable {
    /// "Chapter 7".
    case chapter
    /// "Part Two", "Book 3", "Prologue".
    case division
    /// "7", "VII", "Seven", which is one only where the file counts with them.
    case number(Int)

    var number: Int? { if case .number(let number) = self { return number } else { return nil } }

    init?(_ line: String) {
        guard line.utf16.count < 60 else { return nil }
        // A Markdown file's emphasis is not part of it.
        let bare = line.trimmingCharacters(in: CharacterSet.whitespaces.union(.init(charactersIn: "*_")))
        let words = bare.lowercased().split(whereSeparator: \.isWhitespace)
        switch words.first {
        case "prologue", "epilogue":
            guard words.count == 1 else { return nil }
            self = .division
        case "chapter", "part", "book":
            var rest = words.dropFirst().joined(separator: " ")
            if let last = rest.last, ".:".contains(last) { rest.removeLast() }
            guard Self.isNumber(rest) else { return nil }
            self = words.first == "part" || words.first == "book" ? .division : .chapter
        default:
            let digits = bare.hasSuffix(".") ? String(bare.dropLast()) : bare
            guard let number = Self.digits(digits, atMost: 3) ?? Self.roman(digits) ?? Self.word(bare.lowercased()) else { return nil }
            self = .number(number)
        }
    }

    /// "4", "iv" or "four", as it follows a word that says what is counted.
    static func isNumber(_ text: String) -> Bool {
        digits(text, atMost: 4) ?? roman(text.uppercased()) ?? word(text.lowercased()) != nil
    }

    private static func digits(_ text: String, atMost count: Int) -> Int? {
        guard (1...count).contains(text.utf8.count), text.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return Int(text)
    }

    /// Up to 99, in capitals and written the usual way.
    private static func roman(_ text: String) -> Int? {
        guard (1...9).contains(text.utf8.count) else { return nil }
        return romans[text]
    }

    private static func word(_ text: String) -> Int? { words[text.replacingOccurrences(of: " ", with: "-")] }

    private static let romans: [String: Int] = {
        let ones = ["", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX"]
        let tens = ["", "X", "XX", "XXX", "XL", "L", "LX", "LXX", "LXXX", "XC"]
        return Dictionary(uniqueKeysWithValues: (1...99).map { (tens[$0 / 10] + ones[$0 % 10], $0) })
    }()

    private static let words: [String: Int] = {
        let small = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
                     "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        var out = Dictionary(uniqueKeysWithValues: small.enumerated().map { ($1, $0 + 1) })
        for (t, ten) in tens.enumerated() {
            out[ten] = (t + 2) * 10
            for n in 0..<9 { out["\(ten)-\(small[n])"] = (t + 2) * 10 + n + 1 }
        }
        return out
    }()
}

/// What a piece is called: its own title where it has one, or its file's name.
enum ImportTitle {
    /// The longest line that is a title, and not text in a title's style.
    static let longest = 200

    /// A file's or folder's name as a title: without its extension or the
    /// "(1)" of a second download, and with the characters Drive could not keep
    /// put back where it is plain what they were.
    static func tidied(_ fileName: String) -> String {
        var name = withoutCopyMark(withoutExtension(fileName).precomposedStringWithCanonicalMapping)
        name = name.replacing(/-\d{8}T\d{6}Z-\d+(-\d+)*$/, with: "")
        if name.contains(where: \.isWhitespace) {
            name = name.replacing(/(\w)_(s|t|d|m|re|ve|ll)\b/.ignoresCase()) { "\($0.1)’\($0.2)" }
            name = name.replacing("_ ", with: ": ")
            while let last = name.last, "_: ".contains(last) { name.removeLast() }
        } else {
            name = name.replacing("_", with: " ")
        }
        name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return name.isEmpty ? "Untitled" : name
    }

    /// The same for a dropped folder or zip; empty for the name Drive gives any
    /// download of several files.
    static func ofFolder(_ name: String) -> String {
        let name = tidied(name)
        return name == "drive-download" ? "" : name
    }

    /// Whether `line` is the name of its own file, allowing for a `_` in the
    /// name in place of a character Drive could not keep, for spacing, case and
    /// the shape of quotes, and for the "(1)" of a second download.
    static func matches(_ line: String, fileName: String) -> Bool {
        let name = withoutExtension(fileName)
        return matches(line, name: name) || matches(line, name: withoutCopyMark(name))
    }

    private static func matches(_ line: String, name: String) -> Bool {
        guard line.utf16.count <= longest else { return false }
        let line = evened(line), name = evened(name)
        guard !line.isEmpty, line.count == name.count else { return false }
        return zip(line, name).allSatisfy { typed, kept in
            typed == kept || (kept == "_" && !typed.isLetter && !typed.isNumber)
        }
    }

    private static func evened(_ text: String) -> String {
        let text = text.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(text.map { character in
            switch character {
            case "‘", "’": return "'"
            case "“", "”": return "\""
            default: return character
            }
        })
    }

    private static func withoutExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."),
              ImportSource.isDocumentExtension(String(name[name.index(after: dot)...]).lowercased()) else { return name }
        return String(name[..<dot])
    }

    private static func withoutCopyMark(_ name: String) -> String { name.replacing(/\s*\(\d+\)\s*$/, with: "") }
}

/// The titles a piece may take from its own text.
extension ImportedDocument {
    struct FoundTitle: Equatable, Sendable {
        let text: String
        /// The paragraph that is the title and nothing else, for the text to
        /// leave out. Nil where the line has to stay.
        let paragraph: Int?
    }

    /// The title the paragraphs of `range` give themselves, asked of a document
    /// `markingParts` has been over: a first paragraph styled as one, a chapter
    /// label a part starts at, or, for a file's own first line, one that
    /// matches the file's name. A script's title page gives its title and stays.
    func title(of range: Range<Int>, fileName: String) -> FoundTitle? {
        guard let n = range.first(where: { paragraphs[$0].role != .possibleSceneBreak }) else { return nil }
        let paragraph = paragraphs[n]
        let isScript = manuscriptFormat?.isScreenplay == true
        if isScript || (n == 0 && paragraph.role == .body && paragraphs[range].contains { $0.scriptLine != nil }) {
            guard n == 0, let page = FountainTokenizer().parse(paragraph.plainText).titlePage,
                  let field = page.first(where: { $0.key == "Title" }) else { return nil }
            guard isScript else { return Self.found(field.value, at: nil) }
            // Fountain underlines with what is a plain character elsewhere.
            return Self.found(Self.unmarked(field.value).trimmingCharacters(in: .init(charactersIn: "_ ")), at: nil)
        }
        if paragraph.role.isTitleOrHeading { return Self.found(paragraph.plainText, at: n) }
        guard paragraph.role == .body || paragraph.role == .verbatim else { return nil }
        if manuscriptFormat != nil, let block = ManuscriptBlocks.parse(paragraph.firstLine).first,
           case .heading(_, let text, let label) = block.block {
            // A heading others may point at stays where it is.
            return Self.found(Self.unmarked(text), at: label == nil && paragraph.hasOneLine ? n : nil)
        }
        let isTitle = paragraph.startsPart == .label || (n == 0 && ImportTitle.matches(paragraph.firstLine, fileName: fileName))
        guard isTitle, paragraph.hasOneLine else { return nil }
        return Self.found(manuscriptFormat == nil ? paragraph.plainText : Self.unmarked(paragraph.plainText), at: n)
    }

    private static func found(_ text: String, at paragraph: Int?) -> FoundTitle? {
        let words = text.split(whereSeparator: \.isWhitespace)
        let title = words.joined(separator: " ")
        guard !title.isEmpty else { return nil }
        if title.count <= ImportTitle.longest { return FoundTitle(text: title, paragraph: paragraph) }
        // Text in a title's style: named by how it starts, and kept.
        var short = ""
        for word in words {
            if !short.isEmpty, short.count + word.count >= 60 { break }
            short += (short.isEmpty ? "" : " ") + word.prefix(60)
        }
        return FoundTitle(text: short + "…", paragraph: nil)
    }

    /// Without its marks of emphasis and their escapes.
    private static func unmarked(_ text: String) -> String {
        let scan = InlineEmphasisScanner.scan(text as NSString, options: .strikethrough)
        let out = NSMutableString(string: text)
        for range in (scan.markers + scan.escapes).sorted(by: { $0.location > $1.location }) { out.deleteCharacters(in: range) }
        return out as String
    }
}
