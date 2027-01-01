import Foundation
import MaughamCore

/// Text files, and Markdown and Fountain, which are passed through.
enum PlainTextReader {

    /// A line longer than this is a whole paragraph, as a word processor saves one.
    private static let paragraphLine = 100
    /// The columns a hard-wrapped file's longest line falls in.
    private static let wrapWidths = 50...100

    /// As much as an old Final Draft file may be, which is mostly text too: over
    /// two million words.
    static let mostBytes = FinalDraftBinary.mostBytes

    static func passingThrough(_ data: Data, format: DocumentFormat) throws -> ImportedDocument {
        guard data.count <= mostBytes else { throw ImportRefusal.tooLarge }
        var document = ImportedDocument(manuscriptFormat: format)
        let text = withoutMaughamsOwnMarks(try decode(data, losses: &document.losses))
        document.paragraphs = ParagraphParser.parse(text, preservesHeldBlankLines: format.preservesHeldBlankLines)
            .map { ImportedParagraph(role: .verbatim, runs: [ImportedRun(text: $0.text)]) }
        return document
    }

    /// Without the anchors of tasks an older Maugham left in a file, which a
    /// document would drop too; paragraphs' own go as it is cut into them. A
    /// page break is a line's end, as a document has it.
    private static func withoutMaughamsOwnMarks(_ text: String) -> String {
        let text = text.replacingOccurrences(of: "\u{0C}", with: "\n")
        guard text.contains("<!--t-") else { return text }
        let out = MarkdownDisplayFilter.stripTaskAnchorsInline(text)
        // Taking one out can make another of what stood round it.
        return MarkdownDisplayFilter.firstTaskAnchor(in: out) == nil ? out : out.replacingOccurrences(of: "<!--t-", with: "<!-- t-")
    }

    static func read(_ data: Data) throws -> ImportedDocument {
        guard data.count <= mostBytes else { throw ImportRefusal.tooLarge }
        var document = ImportedDocument()
        let text = try decode(data, losses: &document.losses)
        let pages = text.split(separator: "\u{0C}", omittingEmptySubsequences: false).map {
            $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        }
        let width = wrapWidth(pages.flatMap { $0 })

        var raw: [ImportedParagraph] = []
        var startsPage = false
        func add(_ text: String) {
            var paragraph = ImportedParagraph(runs: text.isEmpty ? [] : [ImportedRun(text: text)])
            if startsPage { paragraph.startsPart = .pageBreak }
            startsPage = false
            raw.append(paragraph)
        }
        for (n, lines) in pages.enumerated() {
            if n > 0 { startsPage = true }
            var open = ""
            var last: String?
            for line in lines {
                if isBlank(line) {
                    if last != nil { add(open) }
                    open = ""
                    last = nil
                    add("")
                    continue
                }
                if let before = last {
                    if let width {
                        if isFull(before, next: line, width: width), line.first?.isWhitespace != true {
                            if !(before.hasSuffix("-") && before.dropLast().last?.isLetter == true) { open += " " }
                            open += line
                            document.losses.add(.joinedLines)
                        } else {
                            add(open)
                            open = line
                        }
                    } else if before.count > paragraphLine {
                        add(open)
                        open = line
                    } else {
                        open += "\n" + line
                    }
                } else {
                    open = line
                }
                last = line
            }
            if last != nil { add(open) }
        }
        // The file's last line end is not a blank line.
        while raw.last?.isBlank == true, raw.last?.startsPart == nil { raw.removeLast() }
        document.paragraphs = ImportedDocument.settlingBlanks(raw).pageBreaksAsSceneBreaks()
        return document
    }

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

    /// The next line's first word would not have fitted on this one.
    private static func isFull(_ line: String, next: String, width: Int) -> Bool {
        line.count + 1 + next.prefix { !$0.isWhitespace }.count > width - 4
    }

    /// The width a file was hard-wrapped at, or nil. A wrapper leaves nearly
    /// every line that has another under it too full for the next word, and
    /// most of those next lines go on mid-sentence. Verse starts its lines with
    /// capitals and a script's lines are short of the width.
    private static func wrapWidth(_ lines: [String]) -> Int? {
        let width = lines.map(\.count).max() ?? 0
        guard wrapWidths.contains(width) else { return nil }
        let pairs = zip(lines, lines.dropFirst()).filter { !isBlank($0) && !isBlank($1) }
        guard pairs.count >= 4 else { return nil }
        let full = pairs.filter { isFull($0, next: $1, width: width) }.count
        let goingOn = pairs.filter { $1.first?.isLowercase == true }.count
        return full * 100 >= pairs.count * 85 && goingOn * 2 >= pairs.count ? width : nil
    }

    // MARK: - Decoding

    /// The file's text with `\n` line ends, or a refusal for bytes that are no
    /// text. A byte order mark or validity says UTF-8 or UTF-16; past those, a
    /// file whose lines end in CR alone is an old Mac's and any other Windows'.
    static func decode(_ data: Data, losses: inout ImportLosses) throws -> String {
        guard case (var text, let replaced)? = string(data) else { throw ImportRefusal.notText }
        // Old files are padded, and DOS ended them with a control-Z.
        while text.unicodeScalars.last == "\0" || text.unicodeScalars.last == "\u{1A}" { text.unicodeScalars.removeLast() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        var out = String.UnicodeScalarView()
        var strays = 0, pictures = 0
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\r", "\u{85}", "\u{2028}", "\u{2029}", "\u{0B}": out.append("\n")
            case "\n", "\t", "\u{0C}": out.append(scalar)
            case "\0": throw ImportRefusal.notText
            case "\u{FFFC}": pictures += 1
            case "\u{FFFD}": strays += 1; out.append(scalar)
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F { strays += 1 } else { out.append(scalar) }
            }
        }
        // Bytes replaced in what is otherwise UTF-8 are no sign of another kind of file.
        let others = strays - replaced
        if others > 2, others * 200 > text.unicodeScalars.count { throw ImportRefusal.notText }
        if replaced > 0, text.unicodeScalars.last == "\u{FFFD}" { losses.add(.cutOff) }
        losses.add(.symbols, count: strays)
        losses.add(.images, count: pictures)
        return String(out)
    }

    /// The text, and how many bad bytes in it were replaced.
    private static func string(_ data: Data) -> (String, replaced: Int)? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return utf8(data.dropFirst(3), isMarked: true) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16).map { ($0, 0) }
        }
        if let wide = unmarkedUTF16(data) { return (wide, 0) }
        if let text = utf8(data, isMarked: false) { return text }
        let isOldMac = data.contains(0x0D) && !data.contains(0x0A)
        return String(data: data, encoding: isOldMac ? .macOSRoman : .windowsCP1252).map { ($0, 0) }
    }

    /// UTF-8, with a few bad bytes replaced. Unmarked, it is taken for UTF-8
    /// only where its letters past ASCII clearly outnumber them: a Windows or
    /// old Mac file has its accents as single bytes, each of them bad here.
    private static func utf8(_ data: Data, isMarked: Bool) -> (String, replaced: Int)? {
        if let text = String(data: data, encoding: .utf8) { return (text, 0) }
        let text = String(decoding: data, as: UTF8.self)
        var bad = 0, wide = 0
        for scalar in text.unicodeScalars where scalar.value >= 0x80 {
            if scalar == "\u{FFFD}" { bad += 1 } else { wide += 1 }
        }
        return isMarked || wide >= 3 * bad ? (text, bad) : nil
    }

    /// UTF-16 with no mark: mostly Latin text has a zero in every other byte,
    /// and on one side only.
    private static func unmarkedUTF16(_ data: Data) -> String? {
        guard data.count >= 4, data.count % 2 == 0 else { return nil }
        var zeros = [0, 0]
        for (i, byte) in data.enumerated() where byte == 0 { zeros[i % 2] += 1 }
        let half = data.count / 2
        func isSide(_ a: Int, _ b: Int) -> Bool { zeros[a] >= 2 && zeros[a] * 10 >= half * 3 && zeros[b] * 20 <= half }
        if isSide(1, 0) { return String(data: data, encoding: .utf16LittleEndian) }
        if isSide(0, 1) { return String(data: data, encoding: .utf16BigEndian) }
        return nil
    }
}

extension [ImportedParagraph] {
    /// For a format with no titles, where a page break starts no part: it is a
    /// possible scene break between two paragraphs of text.
    func pageBreaksAsSceneBreaks() -> [ImportedParagraph] {
        var out: [ImportedParagraph] = []
        for var paragraph in self {
            if paragraph.startsPart == .pageBreak {
                paragraph.startsPart = nil
                if let before = out.last, !before.role.standsApart, !paragraph.role.standsApart {
                    out.append(ImportedParagraph(role: .possibleSceneBreak))
                }
            }
            out.append(paragraph)
        }
        return out
    }
}
