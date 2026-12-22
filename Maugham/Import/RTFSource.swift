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

        func write(_ text: String) {
            guard let group = groups.last, let aside = group.aside, !group.isIgnored else { return }
            asides[aside].text += text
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
                }
                if let top = groups.indices.last { groups[top].isFirst = false }
                groups.append(group)
                out.append(c)
                i += 1
                skip = 0
            case UInt8(ascii: "}"):
                out.append(c)
                i += 1
                skip = 0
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
                    out += bytes[i..<(i + length)]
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
                out += bytes[i..<end]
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
                case "deleted", "revised": if groups.last?.isIgnored == false { changes += 1 }
                case "emdash", "endash": write("\u{2014}")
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
                byte(c)
                out.append(c)
                i += 1
            }
        }

        if !groups.isEmpty {
            isCutOff = true
            out += repeatElement(UInt8(ascii: "}"), count: groups.count)
            while !groups.isEmpty { close() }
        }
        cleaned = Data(out)
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }
}
