import CryptoKit
import Foundation
import MaughamCore

/// A written text as copies are judged: its words, and everything else it
/// holds. Read from Markdown or Fountain, which is all a piece in a project has,
/// by Maugham's own parsers, so a row and a piece are read alike.
struct ImportText: Sendable, Equatable {
    /// What a thing beside the words is, for telling the writer what differs.
    enum Kind: String, Sendable, CaseIterable {
        case title, emphasis, layout, links, footnotes, pictures, comments, changes
        /// What the file holds that no text of it does (`ImportLoss`).
        case leftBehind
        /// Wide gaps that may be scene breaks, written or not: a piece shows none.
        case gaps
    }
    struct Extra: Hashable, Sendable {
        let kind: Kind
        let what: String
    }

    /// Each line as shown, spacing and quote style evened out, one to a line.
    var words = ""
    var extras: [Extra: Int] = [:]

    mutating func add(_ kind: Kind, _ what: String = "") { extras[Extra(kind: kind, what: what), default: 0] += 1 }

    /// Past this many emphasis marks a block is read as it stands, marks and
    /// all: the scanner's cost grows with their square, and reading them as
    /// words can only make two texts differ.
    private static let mostMarks = 2_000

    static func evened(_ text: some StringProtocol) -> String {
        var out = String.UnicodeScalarView()
        var space = false
        for scalar in String(text).precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.properties.isWhitespace { space = !out.isEmpty; continue }
            if space { out.append(" "); space = false }
            switch scalar {
            case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{2039}", "\u{203A}": out.append("'")
            case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{AB}", "\u{BB}": out.append("\"")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    init() {}

    init(_ text: String, format: DocumentFormat) {
        var builder = Builder()
        switch format {
        case .markdown: builder.markdown(MarkdownBlockParser.parse(text), quoted: false)
        case .fountain: builder.fountain(text)
        }
        self = builder.out
        words = builder.lines.joined(separator: "\n")
    }

    /// A stretch of Markdown as it is shown, without its marks.
    static func shown(_ text: String) -> String {
        var builder = Builder()
        builder.evens = false
        builder.markdown([.paragraph(lines: text.components(separatedBy: "\n"))], quoted: false)
        return builder.lines.joined(separator: "\n")
    }

    private struct Builder {
        var out = ImportText()
        /// Whether spacing and quote style are evened out.
        var evens = true
        var lines: [String] = []

        /// Marks are told by the line they are on.
        private var here: String { "\(lines.count)" }

        mutating func markdown(_ blocks: [MarkdownBlock], quoted: Bool) {
            var inNote = false
            for block in blocks {
                if quoted { out.add(.layout, "quote \(here)") }
                switch block {
                case .paragraph(let raw):
                    let first = raw.first ?? ""
                    let note = first.hasPrefix("[^") && first.contains("]: ")
                    inNote = note || (inNote && first.hasPrefix("    "))
                    if inNote {
                        out.add(.footnotes, ImportText.evened(raw.joined(separator: " ").replacing(#/^\[\^[^\]]*\]: /#, with: "")))
                    } else {
                        paragraph(raw)
                    }
                    continue
                case .heading(let level, let text):
                    out.add(.layout, "heading \(level) \(here)")
                    paragraph([text])
                case .list(let ordered, let items):
                    for item in items {
                        out.add(.layout, "item \(ordered) \(here)")
                        paragraph(item)
                    }
                case .fence(let raw, _):
                    out.add(.layout, "fence \(here)")
                    for line in raw { append(line) }
                case .table(let header, let rows, _):
                    out.add(.layout, "table \(here)")
                    for cell in ([header] + rows).joined() { paragraph([cell]) }
                case .blockquote(let inner):
                    markdown(inner, quoted: true)
                case .thematicBreak:
                    out.add(.layout, "break \(here)")
                case .soloImage(let caption, _, _):
                    out.add(.pictures)
                    if !caption.isEmpty { out.add(.pictures, ImportText.evened(caption)) }
                }
                inNote = false
            }
        }

        /// One block's lines. A line after the first is a break inside a
        /// paragraph, which a text that sets them apart does not hold.
        private mutating func paragraph(_ raw: [String]) {
            var block = raw.joined(separator: "\n")
            if block.contains("[^") {
                block = block.replacing(/\[\^[^\[\]\n]*\]/) { _ in out.add(.footnotes); return "" }
            }
            if block.contains("](") {
                block = block.replacing(/(^|[^\\])\[((?:\\.|[^\[\]\\\n])*)\]\(([^()\s]*)\)/) {
                    out.add(.links, String($0.3))
                    return String($0.1) + String($0.2)
                }
            }
            block = emphasis(Self.unguarded(block), options: .strikethrough)
            appendLines(block)
        }

        /// Without the backslashes the writers put before what would otherwise
        /// be read as a mark, and which Maugham shows. Before the emphasis is
        /// read, so that a marked stretch holds its words only. The scanner's
        /// own escapes are left to it.
        private static func unguarded(_ text: String) -> String {
            guard text.contains("\\") else { return text }
            return text.replacing(/\\\\|\\([#>\[\]()!<.=@])/) { $0.1.map(String.init) ?? #"\\"# }
        }

        private mutating func appendLines(_ block: String) {
            var joined = false
            for line in block.split(whereSeparator: \.isNewline) {
                let before = lines.count
                if joined { out.add(.layout, "join \(here)") }
                append(line)
                joined = joined || lines.count > before
            }
        }

        private mutating func append(_ line: some StringProtocol) {
            let evened = evens ? ImportText.evened(line) : line.trimmingCharacters(in: .whitespaces)
            if !evened.isEmpty { lines.append(evened) }
        }

        private mutating func emphasis(_ block: String, options: InlineEmphasisScanner.Options) -> String {
            guard block.utf8.contains(where: { $0 == UInt8(ascii: "*") || $0 == UInt8(ascii: "~") || $0 == UInt8(ascii: "\\") })
            else { return block }
            guard block.utf8.reduce(0, { $0 + ($1 == UInt8(ascii: "*") || $1 == UInt8(ascii: "~") ? 1 : 0) }) <= ImportText.mostMarks
            else { return block }
            let text = block as NSString
            let scan = InlineEmphasisScanner.scan(text, options: options)
            for (trait, name) in [(EmphasisTraits.italic, "italic"), (.bold, "bold"), (.strikethrough, "struck")] {
                var stretch = ""
                var end = -1
                func close() {
                    if !stretch.isEmpty { out.add(.emphasis, "\(name) \(here) \(ImportText.evened(stretch))") }
                    stretch = ""
                }
                for run in scan.runs.sorted(by: { $0.range.location < $1.range.location }) where run.traits.contains(trait) {
                    // Another look's marks may stand between two runs of this one.
                    if run.range.location > end + 4 { close() }
                    stretch += text.substring(with: run.range)
                    end = NSMaxRange(run.range)
                }
                close()
            }
            var kept = ""
            var from = 0
            for range in (scan.markers + scan.escapes).sorted(by: { $0.location < $1.location }) where range.location >= from {
                kept += text.substring(with: NSRange(location: from, length: range.location - from))
                from = NSMaxRange(range)
            }
            return kept + text.substring(from: from)
        }

        /// A script's lines as printed: the marks that only say what a line is
        /// are not words.
        mutating func fountain(_ text: String) {
            var follows = false
            for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { follows = false; continue }
                if line == "***" || line == "###" || (line.count >= 3 && line.allSatisfy { $0 == "-" }) {
                    out.add(.layout, "break \(here)")
                    follows = false
                    continue
                }
                if let first = line.first, "!@>~".contains(first)
                    || (first == "." && line.dropFirst().first.map { $0 != "." } == true) {
                    out.add(.layout, "mark \(first) \(here)")
                    line.removeFirst()
                    if first == ">", line.hasSuffix("<") { line.removeLast() }
                }
                // Two who speak at once, and a scene's number.
                if line.hasSuffix("^") {
                    out.add(.layout, "mark ^ \(here)")
                    line.removeLast()
                } else if line.hasSuffix("#"), let open = line.dropLast().lastIndex(of: "#"),
                          case let number = line[open...].dropFirst().dropLast(), !number.isEmpty,
                          number.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) {
                    out.add(.layout, "number \(number) \(here)")
                    line.removeSubrange(open...)
                } else if line.hasSuffix("^\\") || line.hasSuffix("#\\") || line.hasSuffix("<\\") {
                    line.removeLast() // which held a typed one
                }
                if line.contains("_") {
                    line = line.replacing(/(^|[^\\\w])_([^_]+)_(?!\w)/) {
                        out.add(.emphasis, "italic \(here) \(ImportText.evened($0.2))")
                        return String($0.1) + String($0.2)
                    }
                }
                line = emphasis(Self.unguarded(line), options: [])
                if line.contains("\\_") { line = line.replacing("\\_", with: "_") }
                if follows { out.add(.layout, "join \(here)") }
                append(line)
                follows = true
            }
        }
    }

    // MARK: - A row

    /// What a row of `plan` holds: its text, and what its file has that the text
    /// does not say.
    init(_ row: ImportPlan.Row, in plan: ImportPlan) {
        self.init(row.written.text, format: row.form == .script ? .fountain : .markdown)
        let document = plan.files[row.file].document
        if let n = row.titleParagraph {
            add(.title, Self.evened(Self(document.paragraphs[n].plainText, format: .markdown).words))
        }
        // Each by the words before it.
        var words = 0, gaps = row.written.possibleSceneBreaks[...]
        for (n, paragraph) in row.written.paragraphs.enumerated() where !gaps.isEmpty {
            var isWritten = false
            while gaps.first == n {
                add(.gaps, "\(words)")
                gaps.removeFirst()
                isWritten = row.writesSceneBreaks
            }
            if !isWritten { words += paragraph.split(whereSeparator: \.isWhitespace).count }
        }
        let images = Dictionary(document.images.map { ($0.id, $0.data) }, uniquingKeysWith: { first, _ in first })
        for paragraph in document.paragraphs[row.paragraphs] {
            guard case .image(let id) = paragraph.role, let data = images[id] else { continue }
            add(.leftBehind, "picture " + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }

        let notes = ImportNotes(row.written, of: document, in: row.paragraphs)
        for note in notes.notes { add(note.author, note.body, note.span?.quote, note.replacement) }
        // What no note holds: a piece would not have it either.
        if notes.leftOut > 0 { add(.leftBehind, "notes past the most \(row.textVersion)") }
        let losses = plan.losses(of: row.id)
        for comment in document.comments where comment.isResolved && losses.count(.resolvedComments) > 0 {
            add(.leftBehind, "resolved " + Self.evened(([comment.text] + comment.replies.map(\.text)).joined(separator: "\u{1}")))
        }
        for loss in losses.all {
            switch loss.kind {
            case .textBoxes, .drawings, .headersAndFooters, .hiddenText, .comments, .changes, .resolvedComments,
                 .embedded, .images, .symbols, .tables, .unchecked, .missing, .sceneNumbers,
                 .omittedScenes, .alternates, .planning, .production:
                for n in 0..<loss.count { add(.leftBehind, "\(loss.kind) \(n)") }
            // How it was converted, not something the file holds besides.
            case .formatting, .cutOff, .damagedEnd, .joinedLines, .underline, .typedMarks, .typedLists, .heldSpaces, .emphasis, .lineBreaks,
                 .links, .footnotes, .nestedLists, .listNumbers, .lineTypes, .shots, .scriptAsProse, .titlePage:
                break
            }
        }
    }

    /// A piece already in a project. Its own title stands for a title paragraph
    /// a row took from its text.
    init(piece: ImportPieces.Piece) {
        self.init(piece.text, format: piece.format)
        add(.title, Self.evened(piece.title))
        for note in piece.notes { add(note.author, note.body, note.words, note.replacement) }
    }

    /// A note, the same from a file and from the history of the piece it is on.
    private mutating func add(_ author: String, _ body: String, _ words: String?, _ replacement: String?) {
        let isChange = replacement != nil || body.hasPrefix(ImportNotes.changeLead)
        let what = [ImportNames.cleaned(author), body, words ?? "", replacement.map { "+" + $0 } ?? ""]
        // A picture has its path only once it is in a project.
        add(isChange ? .changes : .comments, what.map {
            Self.evened($0.replacingOccurrences(of: #"!\[([^\]\n]*)\]\([^)\n]*\)"#, with: "![$1]", options: .regularExpression))
        }.joined(separator: "\u{1}"))
    }
}
