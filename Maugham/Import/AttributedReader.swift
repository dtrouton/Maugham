import AppKit
import MaughamCore

/// RTF and old Word (`.doc`), read by `NSAttributedString` **with the document
/// type always named**: left to guess, it gives a damaged file back as its raw
/// bytes with no error. What it drops without a word is counted from the file's
/// own structure (`RTFSource`, `DocBinary`). Safe off the main thread for these
/// two types, unlike HTML.
enum AttributedReader {

    /// Mostly pictures in a file this long, which RTF spells out in letters. Its
    /// text is held to what plain text is (`attributed`).
    static let mostBytes = 128 * 1024 * 1024

    static func rtf(_ data: Data, maxDepth: Int = RTFSource.maxDepth) throws -> ImportedDocument {
        guard data.count <= mostBytes else { throw ImportRefusal.tooLarge }
        let source = RTFSource(data, maxDepth: maxDepth)
        if source.isTooDeep { throw ImportRefusal.tooDeep }
        let text = try attributed(source.cleaned, .rtf)
        var document = document(from: text)
        if source.isCutOff { document.losses.add(.cutOff) }
        document.losses.add(.images, count: source.pictures)
        document.losses.add(.drawings, count: source.drawings)
        document.losses.add(.changes, count: source.changes, words: source.insertedWords)
        if source.hiddenWords > 0 { document.losses.add(.hiddenText, words: source.hiddenWords) }
        if source.trailingWords > 0 { document.losses.add(.missing, words: source.trailingWords) }
        count(source.asides, shown: text.string, into: &document.losses)
        return document
    }

    static func doc(_ data: Data) throws -> ImportedDocument {
        guard data.count <= mostBytes else { throw ImportRefusal.tooLarge }
        // Office wraps a locked `.docx` in this older format, which says so.
        if data.range(of: Data("EncryptedPackage".utf8.flatMap { [$0, 0] })) != nil {
            throw ImportRefusal.passwordProtected
        }
        guard let file = CompoundFile(data) else { throw ImportRefusal.damaged }
        guard file.has("WordDocument") else {
            // A spreadsheet or a slide show is kept the same way.
            let isAnothers = ["Workbook", "Book", "PowerPoint Document"].contains(where: file.has)
            throw isAnothers ? ImportRefusal.notWord : .damaged
        }
        if DocBinary.isEncrypted(file) { throw ImportRefusal.passwordProtected }
        let prepared = DocBinary.prepared(data, file)
        let text = linked(try attributed(prepared.data, .docFormat), prepared)
        var document = document(from: text.text)
        document.losses.add(.links, count: prepared.unmarked + prepared.links.count - text.linked)
        // Those that came through as attachments are counted or carried already.
        document.losses.add(.images, count: prepared.pictures - document.images.count - document.losses.count(.images))
        document.losses.add(.changes, count: prepared.changes, words: prepared.insertedWords)
        if prepared.hiddenWords > 0 { document.losses.add(.hiddenText, words: prepared.hiddenWords) }
        let asides = DocBinary.asides(in: file)
        if let asides { count(asides, shown: text.text.string, into: &document.losses) }
        if let body = prepared.body {
            let gone = missing(of: body, in: text.text.string)
            if gone > 0 { document.losses.add(.missing, words: gone) }
        }
        // Once, whichever of the two could not be done.
        if asides == nil || prepared.body == nil { document.losses.add(.unchecked) }
        return document
    }

    /// How many words of `body` are not in what was read, by their letters and
    /// digits alone and whatever their order.
    static func missing(of body: String, in shown: String) -> Int {
        func words(_ text: String) -> [String] {
            text.split(whereSeparator: \.isWhitespace).compactMap { word in
                let kept = String(String.UnicodeScalarView(word.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
                return kept.isEmpty ? nil : kept
            }
        }
        var left: [String: Int] = [:]
        for word in words(shown) { left[word, default: 0] += 1 }
        var gone = 0
        for word in words(body) {
            if let n = left[word], n > 0 { left[word] = n - 1 } else { gone += 1 }
        }
        return gone
    }

    /// Takes out the marks put round each link's result and links what was
    /// between them. Also answers how many links that reached.
    private static func linked(
        _ text: NSAttributedString, _ prepared: DocBinary.Prepared
    ) -> (text: NSAttributedString, linked: Int) {
        guard let marks = prepared.marks, !prepared.links.isEmpty else { return (text, 0) }
        let string = text.string as NSString
        let out = NSMutableAttributedString()
        var copied = 0, linked = 0, next = 0
        var open: [(address: String, from: Int)] = []
        for i in 0..<string.length {
            let unit = string.character(at: i)
            guard unit == marks.open || unit == marks.close else { continue }
            out.append(text.attributedSubstring(from: NSRange(location: copied, length: i - copied)))
            copied = i + 1
            if unit == marks.open, next < prepared.links.count {
                open.append((prepared.links[next], out.length))
                next += 1
            } else if unit == marks.close, let link = open.popLast(), out.length > link.from {
                out.addAttribute(.link, value: link.address, range: NSRange(location: link.from, length: out.length - link.from))
                linked += 1
            }
        }
        out.append(text.attributedSubstring(from: NSRange(location: copied, length: string.length - copied)))
        return (out, linked)
    }

    private static func attributed(_ data: Data, _ type: NSAttributedString.DocumentType) throws -> NSAttributedString {
        let text: NSAttributedString
        do {
            text = try NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil)
        } catch {
            throw ImportRefusal.damaged
        }
        guard text.length <= PlainTextReader.mostBytes else { throw ImportRefusal.tooLarge }
        return text
    }

    /// Text kept outside the body. One whose words are all in what was read is
    /// not lost; the same text box is often written twice.
    /// Answers the steps the search took, which grow with the body and the
    /// lines added together.
    @discardableResult
    static func count(
        _ asides: [(kind: ImportLoss.Kind, text: String)], shown: String, into losses: inout ImportLosses
    ) -> Int {
        func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
        let lines = asides.map { $0.text.split(separator: "\n").map { words(String($0)) }.filter { !$0.isEmpty } }
        let search = PhraseMatcher(lines.flatMap { $0 }).found(in: words(shown))
        var isShown = search.found.makeIterator()
        var boxes: Set<String> = []
        for (aside, lines) in zip(asides, lines) {
            let lost = lines.filter { _ in isShown.next() != true }
            if lost.isEmpty { continue }
            if aside.kind == .textBoxes, !boxes.insert(aside.text).inserted { continue }
            losses.add(aside.kind, words: lost.reduce(0) { $0 + $1.count })
        }
        return search.steps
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

    static func document(from text: NSAttributedString, maxCells: Int = 100_000) -> ImportedDocument {
        var mapper = Mapper(text: text, cellsLeft: maxCells)
        return mapper.run()
    }

    private struct Mapper {
        let text: NSAttributedString
        /// Once: each asking may copy the whole text.
        private let string: NSString
        /// What tables may still be padded to, across the document.
        private var cellsLeft: Int
        var document = ImportedDocument()
        private var numbers: [ObjectIdentifier: Int] = [:]
        private var looks: Set<String> = []
        private var isInOddLook = false
        private var hasLetteredList = false

        init(text: NSAttributedString, cellsLeft: Int) {
            self.text = text
            self.string = text.string as NSString
            self.cellsLeft = cellsLeft
        }

        mutating func run() -> ImportedDocument {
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
                append(string.substring(with: piece), attributes, to: &runs, pictures: &out.pictures)
            }
            var level: Int?
            var number: Int?
            // Old Word writes a list's mark as text.
            if let marker = Self.marker(runs.first?.text ?? "") {
                runs[0].text.removeFirst(marker.length)
                level = 0
                number = marker.number
                if marker.isLettered, !hasLetteredList {
                    hasLetteredList = true
                    document.losses.add(.formatting)
                }
            }
            if let lists = style?.textLists, let list = lists.last {
                level = lists.count - 1
                let format = list.markerFormat.rawValue
                if ["decimal", "alpha", "roman", "octal", "hexadecimal"].contains(where: format.contains) {
                    let id = ObjectIdentifier(list)
                    if numbers[id] == nil, !format.contains("decimal") { document.losses.add(.formatting) }
                    let next = numbers[id] ?? Self.counted(list.startingItemNumber)
                    number = next
                    numbers[id] = Self.counted(next + 1)
                } else {
                    number = nil
                }
            }
            out.paragraph.runs = runs.filter { !$0.text.isEmpty }
            if let level { out.paragraph.role = .listItem(level: level, number: number) }
            return out
        }

        private static func marker(_ text: String) -> (length: Int, number: Int?, isLettered: Bool)? {
            guard text.first == "\t", let end = text.dropFirst().firstIndex(of: "\t") else { return nil }
            let mark = String(text[text.index(after: text.startIndex)..<end])
            let length = mark.count + 2
            if ["\u{2022}", "\u{25E6}", "\u{25AA}", "\u{2023}", "\u{2043}", "\u{B7}"].contains(mark) { return (length, nil, false) }
            guard mark.count > 1, mark.count <= 12, mark.hasSuffix(".") || mark.hasSuffix(")") else { return nil }
            var inside = mark.dropLast()
            if inside.first == "(" { inside = inside.dropFirst() }
            if let number = Int(inside) { return (length, counted(number), false) }
            return lettered(inside.lowercased()).map { (length, $0, true) }
        }

        /// A letter's place in the alphabet, or a Roman numeral's value. `i`, `v`
        /// and `x` alone are read as numerals, which is what a list starts with.
        private static func lettered(_ mark: String) -> Int? {
            let roman: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100]
            if !mark.isEmpty, mark.allSatisfy({ roman[$0] != nil }), mark.count > 1 || "ivx".contains(mark) {
                var total = 0, above = 0
                for value in mark.reversed().compactMap({ roman[$0] }) {
                    total += value < above ? -value : value
                    above = max(above, value)
                }
                return total
            }
            guard mark.count == 1, let letter = mark.first?.asciiValue, (97...122).contains(letter) else { return nil }
            return Int(letter) - 96
        }

        /// A list number a manuscript can hold and that can be counted on from.
        private static func counted(_ number: Int) -> Int { min(max(number, 0), 999_999) }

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
            // In place: a copy of the text for each piece would grow with their square.
            if let n = runs.indices.last, Self.isSameLook(runs[n], run) {
                runs[n].text += run.text
            } else {
                runs.append(run)
            }
        }

        private static func isSameLook(_ a: ImportedRun, _ b: ImportedRun) -> Bool {
            a.traits == b.traits && a.underlined == b.underlined && a.link == b.link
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

        /// Whether the grid its cells span, padded out, is within what is left.
        private mutating func fits(_ cells: [Cell]) -> Bool {
            let rows = cells.map(\.row), columns = cells.map(\.column)
            guard let top = rows.max(), let right = columns.max(), rows.allSatisfy({ $0 >= 0 }),
                  columns.allSatisfy({ $0 >= 0 }), top < cellsLeft, right < cellsLeft else { return false }
            let (size, overflow) = (top + 1).multipliedReportingOverflow(by: right + 1)
            guard !overflow, size <= cellsLeft else { return false }
            cellsLeft -= size
            return true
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
                if inside.allSatisfy({ $0.cell?.isSimple == true }), fits(inside.compactMap(\.cell)) {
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
                    // Merged cells, a table in a table, or one far wider or longer
                    // than what is in it: its words, cell by cell.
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
