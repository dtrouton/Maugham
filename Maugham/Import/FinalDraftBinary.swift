import Foundation
import MaughamCore

/// Old Final Draft's `.fdr`: a script whose every line is known for what it is.
///
/// The spec ("Reading old `.fdr` files") has the format as real files show it.
/// Its text is written by Paige, a text engine whose source is public
/// (github.com/nmatavka/Hermes-Paige), which settles what the files alone could
/// not: the blocks' tags are its keys (`PAIGE.H`), numbers are packed as
/// `pgPackNum` packs them, and a style's fields are in the order `PGWRITE.C`
/// writes them. Bold, italic and underline are the first three of a style's 32
/// looks. In the real files the 32 are where that order puts them, and all
/// capitals, the sixteenth, is on for the same four line types as in Final
/// Draft's own RTF; no file at hand has a bold, slanted or underlined word.
///
/// **It refuses rather than guess** (`ImportRefusal.oldFinalDraft`), and trusts no
/// number: a length is checked against the file before anything is read by it,
/// each block is walked once, and a count past `mostPieces` is refused.
enum FinalDraftBinary {

    /// Paragraphs, runs or styles. A feature has some four thousand paragraphs.
    static let mostPieces = 200_000
    /// Styles from a line's own to a built-in one. In the files at hand it is one already.
    static let deepestStyle = 32
    /// Over two hundred times the largest at hand.
    static let mostBytes = 16_000_000

    /// Whether the bytes are an old Final Draft file's, whatever its name.
    static func isOne(_ data: Data) -> Bool { Container([UInt8](data.prefix(64))) != nil }

    static func read(_ data: Data, mostPieces: Int = mostPieces) throws -> ImportedDocument {
        var steps = 0
        return try read(data, mostPieces: mostPieces, steps: &steps)
    }

    /// `steps` is how often one style was followed to the next, for whoever asks.
    static func read(_ data: Data, mostPieces: Int = mostPieces, steps: inout Int) throws -> ImportedDocument {
        guard isOne(data) else { throw ImportRefusal.oldFinalDraft }
        guard data.count <= mostBytes else { throw ImportRefusal.tooLarge }
        let bytes = [UInt8](data)
        guard let container = Container(bytes) else { throw ImportRefusal.oldFinalDraft }
        let stories = Story.all(in: bytes)
        let places = container.places(in: bytes)
        guard let start = places.first, let script = stories.first(where: { $0.start == start }), script.isFromAMac(bytes),
              let text = script.text(bytes), !text.isEmpty else { throw ImportRefusal.oldFinalDraft }

        var document = ImportedDocument()
        document.paragraphs = try lines(of: script, text, bytes, mostPieces, &steps, &document.losses)
        try addAsides(stories.filter { $0.start != start }, titlePageAt: places.dropFirst().first, container, bytes, mostPieces, to: &document)
        // Where the end of the file is gone, what was in it can't be told.
        let end = (bytes.lastIndex { $0 != 0xFF } ?? -1) + 1
        if stories.contains(where: { $0.isCut(container: container, end: end) }) { document.losses.add(.damagedEnd) }
        return document
    }

    // MARK: - The script

    private static func lines(
        of script: Story, _ text: [UInt8], _ bytes: [UInt8], _ most: Int, _ steps: inout Int, _ losses: inout ImportLosses
    ) throws -> [ImportedParagraph] {
        guard text.lazy.filter({ $0 == 0x0D }).count < most else { throw ImportRefusal.tooLarge }
        guard let kinds = try script.runs(.paragraphRuns, bytes, textLength: text.count, most),
              let looks = try script.runs(.characterRuns, bytes, textLength: text.count, most),
              let types = try LineTypes.table(script, bytes, most, &steps) else { throw ImportRefusal.oldFinalDraft }
        let words = Words(text: text, runs: looks, looks: try Look.table(script, bytes, most))
        var out: [ImportedParagraph] = []
        var run = 0, look = 0, start = 0
        while start < text.count {
            let end = text[start...].firstIndex(of: 0x0D) ?? text.count
            while run + 1 < kinds.count, kinds[run + 1].offset <= start { run += 1 }
            // A line of two types is of neither.
            guard run + 1 == kinds.count || kinds[run + 1].offset > min(end, text.count - 1),
                  types.indices.contains(kinds[run].style), let type = types[kinds[run].style] else { throw ImportRefusal.oldFinalDraft }
            out.append(ImportedParagraph(role: .script(type), runs: words.runs(start..<end, from: &look, &losses)))
            start = end + 1
        }
        return out
    }

    /// What each number in the paragraph runs stands for, by the file's own table.
    private enum LineTypes {
        /// Each worked out here, once, however many lines have it: nil for a style
        /// that leads to no built-in one. Nil for a table that does not add up,
        /// or a style that takes more than `deepestStyle` others to settle, as
        /// one in a circle does.
        static func table(_ story: Story, _ bytes: [UInt8], _ most: Int, _ steps: inout Int) throws -> [ScriptLine?]? {
            guard let block = story.only(.paragraphStyles) else { return nil }
            guard block.count <= most else { throw ImportRefusal.tooLarge }
            var numbers = PackedNumbers(bytes, block.data)
            // A style's own number is above nought; one made from it has that
            // number below nought. One to eight are the built-in types.
            var ids: [Int] = []
            var bases: [Int: Int] = [:]
            for _ in 0..<block.count {
                // Its place, 37 fields and four for each tab stop.
                guard let head = numbers.next(30), (0...32).contains(head[29]), numbers.next(4 * head[29]) != nil,
                      let tail = numbers.next(7) else { return nil }
                ids.append(head[2])
                if head[2] > 0 { bases[head[2]] = tail[4] }
            }
            guard numbers.isAtEnd else { return nil }

            var types: [ScriptLine?] = []
            for style in ids {
                var id = abs(style), depth = 0
                while let base = bases[id], builtIn(id) == nil {
                    guard depth < deepestStyle else { return nil }
                    (id, depth, steps) = (base, depth + 1, steps + 1)
                }
                types.append(bases[id] == nil ? nil : builtIn(id))
            }
            return types
        }

        private static func builtIn(_ id: Int) -> ScriptLine? {
            switch id {
            case 1, 3: return .action
            case 2: return .sceneHeading(number: nil)
            case 4: return .character(isDual: false)
            case 5: return .parenthetical
            case 6: return .dialogue
            case 7: return .transition
            case 8: return .shot
            default: return nil
            }
        }
    }

    // MARK: - Beside the script

    /// The title page as Fountain's, and what the headers hold as lost. The
    /// same header is kept once for each kind of page.
    private static func addAsides(
        _ stories: [Story], titlePageAt place: Int?, _ container: Container, _ bytes: [UInt8], _ most: Int, to document: inout ImportedDocument
    ) throws {
        var left = bytes.count
        var seen: Set<[UInt8]> = []
        for story in stories {
            // Stories that share their bytes could add up to far more than the file.
            left -= story.textLength
            guard left >= 0 else { throw ImportRefusal.tooLarge }
            guard let text = story.text(bytes) else { document.losses.add(.missing); continue }
            // Runs that reach its end say the text is all there.
            if story.start == place, let runs = try story.runs(.characterRuns, bytes, textLength: text.count, most) {
                var look = 0, unread = ImportLosses()
                let words = try Words(text: text, runs: runs, looks: Look.table(story, bytes, most)).runs(0..<text.count, from: &look, &unread)
                guard let page = FinalDraftTitlePage.fields(words.map(\.text).joined()) else { continue }
                document.paragraphs.insert(ImportedParagraph(runs: [ImportedRun(text: page)]), at: 0)
                if words.contains(where: { !$0.traits.isEmpty || $0.underlined }) { document.losses.add(.formatting) }
            } else if seen.insert(text).inserted {
                // A page number is a mark and its full stop.
                let words = (String(bytes: text, encoding: .macOSRoman) ?? "").split(whereSeparator: \.isWhitespace)
                    .filter { $0.contains { $0.isLetter || $0.isNumber } }
                let kind = story.start == place || container == .single ? ImportLoss.Kind.missing : .headersAndFooters
                if !words.isEmpty { document.losses.add(kind, words: words.count) }
            }
        }
    }

    // MARK: - Words and their looks

    /// How a stretch of text looks.
    fileprivate struct Look: Equatable {
        var traits: EmphasisTraits = []
        var isUnderlined = false
        /// Typed as it may be, it prints in capitals.
        var isCapitals = false
        /// Two characters stand for something set in the line.
        var isObject = false
        /// It is not in its line type's own font, size or colour.
        var isOdd = false

        /// Nil where the styles are not as they are known to be written.
        static func table(_ story: Story, _ bytes: [UInt8], _ most: Int) throws -> [Look]? {
            guard let block = story.only(.characterStyles) else { return nil }
            guard block.count <= most else { throw ImportRefusal.tooLarge }
            var numbers = PackedNumbers(bytes, block.data)
            guard numbers.next(1) != nil else { return nil }
            var looks: [Look] = []
            var plain: [Int: [Int]] = [:]
            for _ in 0..<block.count {
                guard let fields = numbers.next(77) else { return nil }
                let isOn = fields[39..<71].map { $0 != 0 }
                var look = Look()
                if isOn[0] { look.traits.insert(.bold) }
                if isOn[1] { look.traits.insert(.italic) }
                if isOn[11] { look.traits.insert(.strikethrough) }
                look.isUnderlined = isOn[2] || isOn[7] || isOn[8] || isOn[9]
                look.isCapitals = isOn[15]
                look.isObject = fields[37] != 0
                // Font, raised or lowered, the two colours, size, and what Final
                // Draft keeps of its own. The thirtieth look marks a misspelling.
                let others = isOn.enumerated().filter { ![0, 1, 2, 7, 8, 9, 11, 15, 29].contains($0.offset) && $0.element }.map(\.offset)
                let rest = [fields[0], fields[6]] + fields[9...16] + [fields[18]] + fields[25...27] + others
                if fields[8] > 0 { plain[fields[8]] = rest } else if let own = plain[-fields[8]] { look.isOdd = own != rest }
                looks.append(look)
            }
            return numbers.isAtEnd ? looks : nil
        }
    }

    private struct Words {
        let text: [UInt8]
        let runs: [Story.Run]
        /// Nil where they could not be read, which is told.
        let looks: [Look]?

        /// `run` is the one `range` may start in, moved on as the text is gone through.
        func runs(_ range: Range<Int>, from run: inout Int, _ losses: inout ImportLosses) -> [ImportedRun] {
            var out: [ImportedRun] = []
            var last: Look?
            var at = range.lowerBound
            while at < range.upperBound {
                while run + 1 < runs.count, runs[run + 1].offset <= at { run += 1 }
                let end = run + 1 < runs.count ? min(runs[run + 1].offset, range.upperBound) : range.upperBound
                let known = looks.flatMap { looks in runs.indices.contains(run) && looks.indices.contains(runs[run].style) ? looks[runs[run].style] : nil }
                let look = known ?? Look()
                if known == nil || look.isOdd, losses.count(.formatting) == 0 { losses.add(.formatting) }
                defer { at = end }
                if look.isObject {
                    losses.add(.embedded)
                    // Whatever else is there was typed.
                    if text[at..<end].elementsEqual(Array("[]".utf8)) { continue }
                }
                // Other control characters are no text.
                let typed = String(bytes: text[at..<end].filter { $0 >= 0x20 && $0 != 0x7F || [0x09, 0x0A, 0x0D].contains($0) }, encoding: .macOSRoman) ?? ""
                let shown = look.isCapitals ? typed.uppercased() : typed
                if let last, last.traits == look.traits, last.isUnderlined == look.isUnderlined, !out.isEmpty {
                    out[out.count - 1].text += shown
                } else if !shown.isEmpty {
                    out.append(ImportedRun(text: shown, traits: look.traits, underlined: look.isUnderlined))
                    last = look
                }
            }
            return out
        }
    }
}

// MARK: - The file

extension FinalDraftBinary {

    /// The two ways a file is laid out around its texts.
    fileprivate enum Container {
        /// The older: where the script starts, then a mark.
        case single
        /// A chain of records: what wrote it, the script, the title page.
        case records

        init?(_ bytes: [UInt8]) {
            if bytes.count >= 8, bytes[4..<8].elementsEqual("FDpG".utf8) {
                self = .single
            } else if bytes.starts(with: [0xFD, 0xFD, 0xFD, 0xFD]), let first = Self.record(bytes, at: 8),
                      String(decoding: bytes[first.lowerBound..<min(first.upperBound, bytes.count)].prefix(32), as: UTF8.self).contains("Final Draft") {
                self = .records
            } else {
                return nil
            }
        }

        /// Where the script starts, and then the title page if its place is known.
        func places(in bytes: [UInt8]) -> [Int] {
            switch self {
            case .single: return [Self.number(bytes, 0)]
            case .records:
                guard let first = Self.record(bytes, at: 8), let script = Self.record(bytes, at: first.upperBound) else { return [] }
                return [script.lowerBound] + (Self.record(bytes, at: script.upperBound).map { [$0.lowerBound] } ?? [])
            }
        }

        /// Eight bytes of `FF`, a length, and as much.
        private static func record(_ bytes: [UInt8], at start: Int) -> Range<Int>? {
            guard start + 12 <= bytes.count, bytes[start..<(start + 8)].allSatisfy({ $0 == 0xFF }) else { return nil }
            let data = start + 12
            return data..<(data + number(bytes, start + 8))
        }

        private static func number(_ bytes: [UInt8], _ at: Int) -> Int {
            bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
    }

    /// One text as Paige writes it: blocks, each a tag, the length of what
    /// follows, a number whose meaning is the tag's, and the bytes, `03` last.
    fileprivate struct Story {
        enum Tag: Int {
            case facts = 0, text = 2, characterRuns = 4, paragraphRuns = 5, characterStyles = 6, paragraphStyles = 7
        }
        struct Block { let tag: Int, count: Int, data: Range<Int> }
        struct Run { let offset: Int, style: Int }

        let start: Int
        private(set) var blocks: [Block] = []
        /// Its last block says it is the last.
        private(set) var isWhole = false
        /// Where the walk ended, past the end of a file that is cut off.
        private(set) var stop: Int

        private static let head = 20

        static func all(in bytes: [UInt8]) -> [Story] {
            let first = Array("FFFF00000006".utf8)
            var out: [Story] = []
            // No block is walked twice, however the lengths lead into each other.
            var seen: Set<Int> = []
            var at = 0
            while at + head + 6 <= bytes.count {
                if bytes[at] == 0x46, bytes[at..<(at + 12)].elementsEqual(first), bytes[(at + head)..<(at + head + 6)].elementsEqual("\u{1}77AA\u{3}".utf8) {
                    out.append(Story(bytes, at, &seen))
                    at += head + 6
                } else {
                    at += 1
                }
            }
            return out
        }

        private init(_ bytes: [UInt8], _ start: Int, _ seen: inout Set<Int>) {
            self.start = start
            stop = start + Self.head + 6
            while stop + Self.head <= bytes.count, let tag = PackedNumbers.hex(bytes, stop, 4), tag != 0xFFFF,
                  let length = PackedNumbers.hex(bytes, stop + 4, 8), let count = PackedNumbers.hex(bytes, stop + 12, 8),
                  seen.insert(stop).inserted {
                let data = (stop + Self.head)..<(stop + Self.head + length)
                stop = data.upperBound
                guard stop <= bytes.count else { return }
                if tag == 0xFFFE { isWhole = true; return }
                if Tag(rawValue: tag) != nil { blocks.append(Block(tag: tag, count: count, data: data)) }
            }
        }

        /// Whether the file's end cuts it off. `end` is where its bytes stop
        /// before the filler. No older file at hand is whole, so whether one
        /// says it is the last block is not known.
        func isCut(container: Container, end: Int) -> Bool {
            guard !isWhole else { return false }
            return container == .records || (stop != end && stop + Self.head > end)
        }

        func only(_ tag: Tag) -> Block? {
            let own = blocks.filter { $0.tag == tag.rawValue }
            return own.count == 1 ? own[0] : nil
        }

        /// Paige writes a Mac's number with nought here, and its text in Mac Roman.
        func isFromAMac(_ bytes: [UInt8]) -> Bool {
            guard let facts = only(.facts) else { return false }
            var numbers = PackedNumbers(bytes, facts.data)
            return numbers.next(2).map { $0[1] >= 0 && $0[1] & 0x0FFF_FF00 == 0 } ?? false
        }

        var textLength: Int { blocks.reduce(0) { $0 + ($1.tag == Tag.text.rawValue ? $1.data.count : 0) } }

        /// Nil unless its blocks join with no gap or overlap, each as long as it says.
        func text(_ bytes: [UInt8]) -> [UInt8]? {
            var out: [UInt8] = []
            for block in blocks where block.tag == Tag.text.rawValue {
                guard block.count == out.count, let first = block.data.first, bytes[first] == 0,
                      let comma = bytes[block.data].prefix(10).firstIndex(of: 0x2C),
                      let length = PackedNumbers.hex(bytes, first + 1, comma - first - 1),
                      comma + 1 + length + 1 == block.data.upperBound, bytes[block.data.upperBound - 1] == 3 else { return nil }
                out += bytes[(comma + 1)..<(comma + 1 + length)]
            }
            return out
        }

        /// Where each style starts, without the mark after the last. Nil unless
        /// there are as many as the block says, rising from nought to the end
        /// of the text, which Paige marks up to two past its last character.
        func runs(_ tag: Tag, _ bytes: [UInt8], textLength: Int, _ most: Int) throws -> [Run]? {
            guard let block = only(tag), block.count >= 2 else { return nil }
            guard block.count <= most else { throw ImportRefusal.tooLarge }
            var numbers = PackedNumbers(bytes, block.data)
            var out: [Run] = []
            for _ in 0..<block.count {
                guard let pair = numbers.next(2), pair[0] > (out.last?.offset ?? -1) else { return nil }
                out.append(Run(offset: pair[0], style: pair[1]))
            }
            guard numbers.isAtEnd, out[0].offset == 0, let end = out.popLast(), (textLength...(textLength + 2)).contains(end.offset),
                  out[out.count - 1].offset < textLength else { return nil }
            return out
        }
    }
}

/// Numbers as Paige packs them: `01` or `02`, then hex digits; with its high bit
/// set, the same number as before, and with the next bit too, as many times as
/// the byte after it says.
private struct PackedNumbers {
    private let bytes: [UInt8]
    private var at: Int
    private let end: Int
    private var last = 0
    private var repeats = 0

    /// `data` ends in the byte that closes a block.
    init(_ bytes: [UInt8], _ data: Range<Int>) {
        self.bytes = bytes
        at = data.lowerBound
        end = data.isEmpty || bytes[data.upperBound - 1] != 3 ? data.lowerBound - 1 : data.upperBound - 1
    }

    /// Every number was read, and the block has nothing else in it.
    var isAtEnd: Bool { at == end && repeats == 0 }

    mutating func next(_ count: Int) -> [Int]? {
        var out: [Int] = []
        for _ in 0..<count {
            guard let number = next() else { return nil }
            out.append(number)
        }
        return out
    }

    private mutating func next() -> Int? {
        if repeats > 0 { repeats -= 1; return last }
        guard at < end, [1, 2].contains(bytes[at] & 0x3F) else { return nil }
        let code = bytes[at]
        at += 1
        if code & 0x80 != 0 {
            guard code & 0x40 != 0 else { return last }
            guard at < end, bytes[at] > 0 else { return nil }
            repeats = Int(bytes[at]) - 1
            at += 1
            return last
        }
        guard code & 0x40 == 0 else { return nil }
        let isNegative = at < end && bytes[at] == 0x2D
        if isNegative { at += 1 }
        let start = at
        while at < end, at - start < 8, Self.digit(bytes[at]) != nil { at += 1 }
        guard let number = Self.hex(bytes, start, at - start) else { return nil }
        last = isNegative ? -number : number
        return last
    }

    static func hex(_ bytes: [UInt8], _ at: Int, _ width: Int) -> Int? {
        guard width > 0, width <= 8, at + width <= bytes.count else { return nil }
        var out = 0
        for byte in bytes[at..<(at + width)] {
            guard let digit = digit(byte) else { return nil }
            out = out << 4 | digit
        }
        return out
    }

    private static func digit(_ byte: UInt8) -> Int? {
        switch byte {
        case 0x30...0x39: return Int(byte) - 0x30
        case 0x41...0x46: return Int(byte) - 0x37
        default: return nil
        }
    }
}

// MARK: - The title page

/// Final Draft's title page is only lines and the space between them. It starts
/// as a form to fill in; what is left of the form is not the writer's.
enum FinalDraftTitlePage {

    private static let unfilled: Set<String> = [
        "(name of project)", "(name of first writer)", "(based on, if any)", "(names of subsequent writers,", "in order of work performed)",
        "(current writer, date)",
    ]
    private static let revised: Set<String> = ["revisions by", "current revisions by"]
    /// The form's last three lines, which are ordinary words anywhere else.
    private static let address: Set<String> = ["name", "address", "phone"]

    /// The page as Fountain's fields, or nil where nothing was filled in. Every
    /// line typed is in one of them.
    static func fields(_ text: String) -> String? {
        var stretches: [[String]] = [[]]
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { stretches[stretches.count - 1].append(line) } else if stretches[stretches.count - 1] != [] { stretches.append([]) }
        }
        stretches.removeAll(where: \.isEmpty)

        var title: [String] = [], credit: [String] = [], author: [String] = [], source: [String] = [], notes: [String] = [], contact: [String] = []
        for (n, stretch) in stretches.enumerated() {
            let isLast = n > 0 && n == stretches.count - 1
            let lines = stretch.filter { !unfilled.contains($0.lowercased()) && !(isLast && address.contains($0.lowercased())) }
            guard let first = lines.first?.lowercased() else { continue }
            if revised.contains(first) {
                if lines.count > 1 { notes += lines }
            } else if author.isEmpty, credit.isEmpty, let by = lines.firstIndex(where: { $0.lowercased() == "by" || $0.lowercased().hasSuffix(" by") }) {
                if title.isEmpty { title = Array(lines[..<by]) } else { notes += lines[..<by] }
                author = Array(lines[(by + 1)...])
                credit = [lines[by]]
            } else if n == 0 {
                title = lines
            } else if source.isEmpty, first.hasPrefix("based on") || first.hasPrefix("adapted from") || first.hasPrefix("from the") {
                source = lines
            } else if isLast {
                contact = lines
            } else {
                notes += lines
            }
        }
        // The form's own "by", with nobody after it.
        if author.isEmpty, credit.map({ $0.lowercased() }) == ["by"] { credit = [] }
        let out = [("Title", title), ("Credit", credit), ("Author", author), ("Source", source), ("Notes", notes), ("Contact", contact)]
            .filter { !$0.1.isEmpty }
            .map { key, lines in lines.count == 1 ? "\(key): \(lines[0])" : "\(key):\n" + lines.map { "    " + $0 }.joined(separator: "\n") }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }
}
