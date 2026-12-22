import AppKit
import MaughamCore

/// RTF and old Word (`.doc`), read by `NSAttributedString` **with the document
/// type always named**: left to guess, it gives a damaged file back as its raw
/// bytes with no error. What it drops without a word is counted from the file's
/// own structure (`RTFSource`, `DocBinary`). Safe off the main thread for these
/// two types, unlike HTML.
enum AttributedReader {

    static func rtf(_ data: Data) throws -> ImportedDocument {
        let source = RTFSource(data)
        let text = try attributed(source.cleaned, .rtf)
        var document = document(from: text)
        if source.isCutOff { document.losses.add(.cutOff) }
        document.losses.add(.images, count: source.pictures)
        document.losses.add(.drawings, count: source.drawings)
        document.losses.add(.changes, count: source.changes)
        count(source.asides, shown: text.string, into: &document.losses)
        return document
    }

    static func doc(_ data: Data) throws -> ImportedDocument {
        // Office wraps a locked `.docx` in this older format, which says so.
        if data.range(of: Data("EncryptedPackage".utf8.flatMap { [$0, 0] })) != nil {
            throw ImportRefusal.passwordProtected
        }
        let file = CompoundFile(data)
        if let file {
            // A spreadsheet or a slide show is kept the same way.
            guard file.has("WordDocument") else { throw ImportRefusal.notWord }
            if DocBinary.isEncrypted(file) { throw ImportRefusal.passwordProtected }
        }
        let text = try attributed(data, .docFormat)
        var document = document(from: text)
        if let file { count(DocBinary.asides(in: file), shown: text.string, into: &document.losses) }
        return document
    }

    private static func attributed(_ data: Data, _ type: NSAttributedString.DocumentType) throws -> NSAttributedString {
        do {
            return try NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil)
        } catch {
            throw ImportRefusal.damaged
        }
    }

    /// Text kept outside the body. One whose words are all in what was read is
    /// not lost; the same text box is often written twice.
    private static func count(
        _ asides: [(kind: ImportLoss.Kind, text: String)], shown: String, into losses: inout ImportLosses
    ) {
        func words(_ text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }
        let body = " " + words(shown).joined(separator: " ") + " "
        var boxes: Set<String> = []
        for aside in asides {
            let lines = aside.text.split(separator: "\n").map { words(String($0)) }.filter { !$0.isEmpty }
            let lost = lines.filter { !body.contains(" " + $0.joined(separator: " ") + " ") }
            if lost.isEmpty { continue }
            if aside.kind == .textBoxes, !boxes.insert(aside.text).inserted { continue }
            losses.add(aside.kind, words: lost.reduce(0) { $0 + $1.count })
        }
    }

    // MARK: - Mapping

    private struct Cell: Equatable {
        let table: ObjectIdentifier
        let row, column: Int
        let isSimple: Bool
    }

    private struct Line {
        var paragraph = ImportedParagraph()
        var cell: Cell?
        var pictures: [ImportedParagraph] = []
    }

    private static func document(from text: NSAttributedString) -> ImportedDocument {
        var mapper = Mapper(text: text)
        return mapper.run()
    }

    private struct Mapper {
        let text: NSAttributedString
        var document = ImportedDocument()
        private var numbers: [ObjectIdentifier: Int] = [:]
        private var looks: Set<String> = []
        private var isInOddLook = false

        init(text: NSAttributedString) { self.text = text }

        mutating func run() -> ImportedDocument {
            let string = text.string as NSString
            var lines: [Line] = []
            var start = 0
            var startsPage = false
            for i in 0...string.length {
                let unit = i < string.length ? string.character(at: i) : 0x0A
                guard [0x0A, 0x0D, 0x0C, 0x2029].contains(unit) else { continue }
                let isPage = unit == 0x0C
                // The last line end of the file closes nothing more.
                if i < string.length || i > start {
                    if !(isPage && i == start) {
                        var line = line(NSRange(location: start, length: i - start), end: min(i, string.length - 1))
                        if startsPage { line.paragraph.startsPart = .pageBreak; startsPage = false }
                        lines.append(line)
                    }
                }
                if isPage { startsPage = true }
                start = i + 1
            }
            if looks.count > 1 { document.losses.add(.formatting) }
            document.paragraphs = ImportedDocument.settlingBlanks(assembled(lines)).pageBreaksAsSceneBreaks()
            return document
        }

        private mutating func line(_ range: NSRange, end: Int) -> Line {
            var out = Line()
            guard end >= 0 else { return out }
            let style = text.attribute(.paragraphStyle, at: min(range.location, end), effectiveRange: nil) as? NSParagraphStyle
            if let blocks = style?.textBlocks, let block = blocks.compactMap({ $0 as? NSTextTableBlock }).last {
                out.cell = Cell(table: ObjectIdentifier(block.table), row: block.startingRow, column: block.startingColumn,
                                isSimple: blocks.count == 1 && block.rowSpan == 1 && block.columnSpan == 1)
            }
            var runs: [ImportedRun] = []
            text.enumerateAttributes(in: range) { attributes, piece, _ in
                append((text.string as NSString).substring(with: piece), attributes, to: &runs, pictures: &out.pictures)
            }
            var level: Int?
            var number: Int?
            // Old Word writes a list's mark as text.
            if let marker = Self.marker(runs.first?.text ?? "") {
                runs[0].text.removeFirst(marker.length)
                level = 0
                number = marker.number
            }
            if let lists = style?.textLists, let list = lists.last {
                level = lists.count - 1
                let format = list.markerFormat.rawValue
                if ["decimal", "alpha", "roman", "octal", "hexadecimal"].contains(where: format.contains) {
                    let id = ObjectIdentifier(list)
                    if numbers[id] == nil, !format.contains("decimal") { document.losses.add(.formatting) }
                    number = numbers[id] ?? list.startingItemNumber
                    numbers[id] = (number ?? 0) + 1
                } else {
                    number = nil
                }
            }
            out.paragraph.runs = runs.filter { !$0.text.isEmpty }
            if let level { out.paragraph.role = .listItem(level: level, number: number) }
            return out
        }

        private static func marker(_ text: String) -> (length: Int, number: Int?)? {
            guard text.first == "\t", let end = text.dropFirst().firstIndex(of: "\t") else { return nil }
            let mark = text[text.index(after: text.startIndex)..<end]
            let length = mark.count + 2
            if ["\u{2022}", "\u{25E6}", "\u{25AA}", "\u{2023}", "\u{2043}"].contains(String(mark)) { return (length, nil) }
            guard mark.hasSuffix("."), let number = Int(mark.dropLast()) else { return nil }
            return (length, number)
        }

        private mutating func append(
            _ piece: String, _ attributes: [NSAttributedString.Key: Any], to runs: inout [ImportedRun],
            pictures: inout [ImportedParagraph]
        ) {
            var shown = piece.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{0B}", with: "\n")
            let attachments = shown.unicodeScalars.filter { $0 == "\u{FFFC}" }.count
            if attachments > 0 {
                shown = String(String.UnicodeScalarView(shown.unicodeScalars.filter { $0 != "\u{FFFC}" }))
                if let image = image(attributes[.attachment] as? NSTextAttachment) {
                    document.images.append(image)
                    pictures.append(ImportedParagraph(role: .image(id: image.id)))
                    document.losses.add(.images, count: attachments - 1)
                } else {
                    document.losses.add(.images, count: attachments)
                }
            }
            guard !shown.isEmpty else { return }

            var run = ImportedRun(text: shown)
            let font = attributes[.font] as? NSFont
            let symbolic = font?.fontDescriptor.symbolicTraits ?? []
            if symbolic.contains(.bold) { run.traits.insert(.bold) }
            if symbolic.contains(.italic) { run.traits.insert(.italic) }
            if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { run.traits.insert(.strikethrough) }
            let address = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
            if let address {
                let scheme = address.prefix { $0 != ":" }.lowercased()
                if ["http", "https", "mailto"].contains(scheme) { run.link = address } else { document.losses.add(.links) }
            }
            run.underlined = address == nil && (attributes[.underlineStyle] as? Int ?? 0) != 0

            if shown.contains(where: { !$0.isWhitespace }) {
                if let font { looks.insert("\(font.familyName ?? "") \(font.pointSize)") }
                let isOdd = isOddLook(attributes, isLink: address != nil)
                if isOdd, !isInOddLook { document.losses.add(.formatting) }
                isInOddLook = isOdd
            }
            if var last = runs.last {
                let text = last.text
                last.text = run.text
                if last == run {
                    runs[runs.count - 1].text = text + run.text
                    return
                }
            }
            runs.append(run)
        }

        /// A colour or a raised line: what Maugham does not keep.
        private func isOddLook(_ attributes: [NSAttributedString.Key: Any], isLink: Bool) -> Bool {
            if attributes[.backgroundColor] != nil || (attributes[.superscript] as? Int ?? 0) != 0 { return true }
            guard !isLink, let colour = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB) else {
                return false
            }
            return colour.redComponent + colour.greenComponent + colour.blueComponent > 0.1
        }

        private func image(_ attachment: NSTextAttachment?) -> ImportedImage? {
            guard let wrapper = attachment?.fileWrapper, wrapper.isRegularFile,
                  let data = wrapper.regularFileContents, !data.isEmpty else { return nil }
            let ext = ((wrapper.preferredFilename ?? "") as NSString).pathExtension.lowercased()
            guard ["png", "jpg", "jpeg", "gif", "tiff", "bmp"].contains(ext) else { return nil }
            return ImportedImage(id: "picture\(document.images.count + 1)", data: data, fileExtension: ext)
        }

        /// Lines into paragraphs, a table's cells back into their table.
        private mutating func assembled(_ lines: [Line]) -> [ImportedParagraph] {
            var out: [ImportedParagraph] = []
            var i = 0
            while i < lines.count {
                guard let cell = lines[i].cell else {
                    if !lines[i].paragraph.isBlank || lines[i].pictures.isEmpty { out.append(lines[i].paragraph) }
                    out += lines[i].pictures
                    i += 1
                    continue
                }
                var end = i + 1
                while end < lines.count, lines[end].cell?.table == cell.table { end += 1 }
                let inside = lines[i..<end]
                if inside.allSatisfy({ $0.cell?.isSimple == true }) {
                    var rows: [[[ImportedRun]]] = []
                    for line in inside {
                        guard let at = line.cell else { continue }
                        while rows.count <= at.row { rows.append([]) }
                        while rows[at.row].count <= at.column { rows[at.row].append([]) }
                        if !rows[at.row][at.column].isEmpty, !line.paragraph.runs.isEmpty {
                            rows[at.row][at.column].append(ImportedRun(text: "\n"))
                        }
                        rows[at.row][at.column] += line.paragraph.runs
                    }
                    out.append(ImportedParagraph(role: .table(rows: rows)))
                } else {
                    // Merged cells or a table in a table: its words, cell by cell.
                    out += inside.map(\.paragraph)
                    document.losses.add(.tables)
                }
                out += inside.flatMap(\.pictures)
                i = end
            }
            return out
        }
    }
}
