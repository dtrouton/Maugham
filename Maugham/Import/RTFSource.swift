import Foundation

/// A walk over RTF source: the file made readable where it was cut off, and
/// what `NSAttributedString` drops without a word, taken from its own groups.
struct RTFSource {
    /// The file without its binary data and filler, its open groups closed.
    private(set) var cleaned = Data()
    private(set) var isCutOff = false
    /// Nested past the limit, by its groups or by a table's depth. Nothing
    /// else is filled in: the system never finishes some such files.
    private(set) var isTooDeep = false
    /// Text kept outside the body, one entry for each group.
    private(set) var asides: [(kind: ImportLoss.Kind, text: String)] = []
    private(set) var pictures = 0
    private(set) var drawings = 0
    /// Stretches marked as a tracked insertion or deletion.
    private(set) var changes = 0
    /// Words of tracked insertions, and of hidden text: neither is in `cleaned`.
    private(set) var insertedWords = 0
    private(set) var hiddenWords = 0
    /// Words after the brace that ends the file, where they are not read.
    private(set) var trailingWords = 0
    /// Bytes looked at past the walk itself, to answer for a brace too many.
    /// Grows with the file and not with its braces.
    private(set) var lookedAhead = 0
    /// More stray braces than any file that is only damaged has.
    static let mostStrayBraces = 8

    private struct Group {
        var isIgnored = false
        /// Where in `asides` its text goes. One buffer for each, so nothing
        /// is copied up through the groups.
        var aside: Int?
        var isObject = false
        var isShape = false
        /// A shape with a picture or words in it is not an empty drawing.
        var isFilled = false
        var isStarred = false
        /// Character properties, which a group inside one has too.
        var isInserted = false
        var isHidden = false
        var isFirst = true
        var unicodeSkip = 1
    }

    private static let ignored: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "fldinst", "objdata", "listtable", "listoverridetable",
        "nonshppict", "xe", "tc",
    ]
    private static let asideWords: [String: ImportLoss.Kind] = [
        "footnote": .footnotes, "annotation": .comments, "shptxt": .textBoxes, "dptxbxtext": .textBoxes,
        "header": .headersAndFooters, "headerl": .headersAndFooters, "headerr": .headersAndFooters,
        "headerf": .headersAndFooters, "footer": .headersAndFooters, "footerl": .headersAndFooters,
        "footerr": .headersAndFooters, "footerf": .headersAndFooters,
    ]
    /// Starred destinations that are walked into.
    private static let walked: Set<String> = ["shppict", "shpinst", "do"]
    private static let spaces: Set<String> = ["par", "line", "tab", "cell", "row", "sect", "page", "nestcell"]

    static let maxDepth = 1000

    init(_ data: Data, maxDepth: Int = RTFSource.maxDepth) {
        var bytes = [UInt8](data)
        while bytes.last == 0x00 || bytes.last == 0xFF { bytes.removeLast() }

        var groups: [Group] = []
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var encoding = String.Encoding.windowsCP1252
        var skip = 0
        var i = 0
        var strayBraces = 0
        /// Where the file's last `\par` starts, when its last byte is a brace;
        /// found once.
        var lastParagraph: Int??
        var inserted = String.UnicodeScalarView(), hidden = String.UnicodeScalarView()
        // Apple gives the list's mark itself where there is a list table, and
        // drops the one written out either way.
        let hasListTable = bytes.firstRange(of: Array("\\listtable".utf8)) != nil
        /// Text that is not to be read: tracked in, or hidden.
        var isLeftOut: Bool { groups.last.map { ($0.isInserted || $0.isHidden) && !$0.isIgnored } ?? false }

        func write(_ text: String) {
            guard let group = groups.last, !group.isIgnored else { return }
            // Text that is read ends a stretch of text that is not.
            if !group.isInserted, inserted.last != " " { inserted.append(" ") }
            if !group.isHidden, hidden.last != " " { hidden.append(" ") }
            if group.isInserted {
                inserted.append(contentsOf: text.unicodeScalars)
            } else if group.isHidden {
                hidden.append(contentsOf: text.unicodeScalars)
            } else if let aside = group.aside {
                asides[aside].text += text
            }
        }
        func byte(_ value: UInt8) {
            if skip > 0 { skip -= 1; return }
            write(String(bytes: [value], encoding: encoding) ?? "?")
        }
        func close() {
            guard let group = groups.popLast() else { return }
            if group.isShape, !group.isFilled { drawings += 1 }
            if group.isFilled, let top = groups.indices.last { groups[top].isFilled = true }
        }
        func mark(_ property: WritableKeyPath<Group, Bool>, _ isOn: Bool) {
            if let top = groups.indices.last { groups[top][keyPath: property] = isOn }
        }
        func open(_ kind: ImportLoss.Kind) -> Int {
            asides.append((kind, ""))
            return asides.count - 1
        }

        scan: while i < bytes.count {
            let c = bytes[i]
            switch c {
            case UInt8(ascii: "{"):
                if groups.count >= maxDepth {
                    isTooDeep = true
                    return
                }
                var group = Group()
                if let parent = groups.last {
                    group.isIgnored = parent.isIgnored
                    group.aside = parent.aside
                    group.unicodeSkip = parent.unicodeSkip
                    group.isObject = parent.isObject
                    group.isInserted = parent.isInserted
                    group.isHidden = parent.isHidden
                }
                if let top = groups.indices.last { groups[top].isFirst = false }
                groups.append(group)
                out.append(c)
                i += 1
                skip = 0
            case UInt8(ascii: "}"):
                i += 1
                skip = 0
                if groups.count == 1 {
                    // One brace too many, where what follows is still the file.
                    if strayBraces < Self.mostStrayBraces {
                        if lastParagraph == nil {
                            let found = Self.lastParagraph(in: bytes)
                            lastParagraph = found.at
                            lookedAhead += found.steps
                        }
                        if let at = lastParagraph ?? nil, at >= i {
                            strayBraces += 1
                            continue
                        }
                    }
                    trailingWords = Self.words(after: bytes[i...])
                    lookedAhead += bytes.count - i
                }
                out.append(c)
                close()
                // Anything after the file's own group is filler.
                if groups.isEmpty { break scan }
            case 0x0A, 0x0D:
                out.append(c)
                i += 1
            case UInt8(ascii: "\\"):
                guard i + 1 < bytes.count else { break scan }
                let next = bytes[i + 1]
                guard Self.isLetter(next) else {
                    var length = 2
                    if next == UInt8(ascii: "'") {
                        guard i + 3 < bytes.count else { break scan }
                        length = 4
                        if let value = UInt8(String(decoding: bytes[(i + 2)...(i + 3)], as: UTF8.self), radix: 16) {
                            byte(value)
                        }
                    } else if next == UInt8(ascii: "*") {
                        if let top = groups.indices.last { groups[top].isStarred = true }
                    } else if next == UInt8(ascii: "~") {
                        write(" ")
                    } else if [UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "\\")].contains(next) {
                        byte(next)
                    } else if next == 0x0A || next == 0x0D {
                        write("\n")
                    }
                    // Its symbol goes with the text it is; `\*` is not text.
                    if !isLeftOut || next == UInt8(ascii: "*") { out += bytes[i..<(i + length)] }
                    i += length
                    continue
                }
                var end = i + 1
                while end < bytes.count, Self.isLetter(bytes[end]) { end += 1 }
                let word = String(decoding: bytes[(i + 1)..<end], as: UTF8.self)
                let digits = end
                if end < bytes.count, bytes[end] == UInt8(ascii: "-") { end += 1 }
                while end < bytes.count, (0x30...0x39).contains(bytes[end]) { end += 1 }
                // One too long for an `Int` is past every limit, not absent.
                let number = bytes[digits..<end].contains { (0x30...0x39).contains($0) }
                    ? Int(String(decoding: bytes[digits..<end], as: UTF8.self)) ?? Int.max : nil
                // Cut in the middle of a word or its number.
                if end == bytes.count, !groups.isEmpty { break scan }
                if end < bytes.count, bytes[end] == 0x20 { end += 1 }
                if word == "bin" {
                    let length = max(0, number ?? 0)
                    guard length <= bytes.count - end else { break scan }
                    i = end + length // raw bytes, braces among them: left out
                    continue
                }
                let isDropped = (isLeftOut && (word == "u" || Self.textWords.contains(word)))
                    || (!hasListTable && (word == "listtext" || word == "pntext"))
                if !isDropped { out += bytes[i..<end] }
                // The list's mark, dropped as its own group, is read as the
                // line's first words: a tab, the mark and a tab.
                if isDropped, word == "listtext" || word == "pntext", !bytes[end...].starts(with: Array("\\tab".utf8)) {
                    out += Array("\\tab ".utf8)
                }
                i = end

                switch word {
                case "mac": encoding = .macOSRoman
                case "ansicpg" where number == 10000: encoding = .macOSRoman
                case "uc": if let top = groups.indices.last { groups[top].unicodeSkip = min(max(number ?? 1, 0), 32) }
                case "itap":
                    if let number, number > maxDepth {
                        isTooDeep = true
                        return
                    }
                case "u":
                    if let number, let scalar = Unicode.Scalar(number < 0 ? number + 65536 : number) {
                        write(String(scalar))
                    }
                    skip = groups.last?.unicodeSkip ?? 1
                case "deleted", "revised":
                    guard number != 0, groups.last?.isIgnored == false else { if word == "revised" { mark(\.isInserted, false) }; break }
                    changes += 1
                    if word == "revised" { mark(\.isInserted, true) }
                case "v": mark(\.isHidden, number != 0)
                case "plain":
                    mark(\.isInserted, false)
                    mark(\.isHidden, false)
                case "emdash": write("\u{2014}")
                case "endash": write("\u{2013}")
                case "lquote": write("\u{2018}")
                case "rquote": write("\u{2019}")
                case "ldblquote": write("\u{201C}")
                case "rdblquote": write("\u{201D}")
                case _ where Self.spaces.contains(word): write(word == "par" ? "\n" : " ")
                default: break
                }

                guard let top = groups.indices.last else { continue }
                let isFirst = groups[top].isFirst
                groups[top].isFirst = false
                guard isFirst, !groups[top].isIgnored else { continue }
                if let kind = Self.asideWords[word] {
                    groups[top].aside = open(kind)
                    if kind == .textBoxes { groups[top].isFilled = true }
                } else if word == "result", groups[top].isObject {
                    groups[top].aside = open(.embedded)
                } else if word == "object" {
                    groups[top].isObject = true
                } else if word == "shp" || word == "do" {
                    groups[top].isShape = true
                } else if word == "pict" {
                    pictures += 1
                    groups[top].isFilled = true
                    groups[top].isIgnored = true
                } else if Self.ignored.contains(word) || (groups[top].isStarred && !Self.walked.contains(word)) {
                    groups[top].isIgnored = true
                }
            default:
                if let top = groups.indices.last { groups[top].isFirst = false }
                if !isLeftOut { out.append(c) }
                byte(c)
                i += 1
            }
        }

        if !groups.isEmpty {
            isCutOff = true
            out += repeatElement(UInt8(ascii: "}"), count: groups.count)
            while !groups.isEmpty { close() }
        }
        cleaned = Data(out)
        insertedWords = String(inserted).split(whereSeparator: \.isWhitespace).count
        hiddenWords = String(hidden).split(whereSeparator: \.isWhitespace).count
    }

    /// Control words that are themselves text, or end a line of it.
    private static let textWords: Set<String> = [
        "par", "line", "tab", "page", "emdash", "endash", "emspace", "enspace", "bullet", "lquote", "rquote",
        "ldblquote", "rdblquote", "chftn",
    ]

    /// Where the last paragraph of a file that ends with a brace starts, and
    /// the bytes looked at to find it. A brace before there has paragraphs and
    /// the file's own end after it.
    private static func lastParagraph(in bytes: [UInt8]) -> (at: Int?, steps: Int) {
        var end = bytes.count
        while end > 0, [0x00, 0x09, 0x0A, 0x0D, 0x20].contains(bytes[end - 1]) { end -= 1 }
        guard end > 4, bytes[end - 1] == UInt8(ascii: "}") else { return (nil, bytes.count - end) }
        let par = Array("\\par".utf8)
        var at = end - par.count
        while at >= 0, !bytes[at..<(at + par.count)].elementsEqual(par) { at -= 1 }
        return (at >= 0 ? at : nil, bytes.count - max(at, 0))
    }

    /// The words among bytes nobody reads: what has a letter in it.
    private static func words(after rest: ArraySlice<UInt8>) -> Int {
        var count = 0
        var hasLetter = false
        for byte in rest {
            if [0x00, 0x09, 0x0A, 0x0D, 0x20].contains(byte) {
                if hasLetter { count += 1 }
                hasLetter = false
            } else if isLetter(byte) {
                hasLetter = true
            }
        }
        return count + (hasLetter ? 1 : 0)
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }
}
