import Foundation

/// An old Final Draft file built in memory from invented text, block by block as
/// the spec has them ("Reading old `.fdr` files").
struct FinalDraftFixture {
    /// The built-in line types, by their numbers.
    enum Kind: Int, CaseIterable {
        case general = 1, scene, action, character, parenthetical, dialogue, transition, shot
        var isCapitals: Bool { self == .scene || self == .character || self == .transition || self == .shot }
    }

    struct Line {
        let kind: Kind
        /// Each with the looks switched on in it, by number, beside its type's own.
        let pieces: [(text: String, looks: Set<Int>)]

        init(_ kind: Kind, _ pieces: (String, Set<Int>)...) { self.kind = kind; self.pieces = pieces }
        init(_ kind: Kind, _ text: String) { self.init(kind, (text, [])) }
        var text: String { pieces.map(\.text).joined() }
    }

    struct Block {
        var tag: Int, count: Int, data: [UInt8]
        /// Written in place of the data's own length.
        var length: Int?

        var bytes: [UInt8] {
            Array((hex(tag, 4) + hex(length ?? data.count, 8) + hex(count, 8)).utf8) + data
        }
        private func hex(_ value: Int, _ width: Int) -> String {
            let digits = String(value, radix: 16, uppercase: true)
            return String(repeating: "0", count: max(width - digits.count, 0)) + digits
        }
    }

    enum Layout { case records, single }

    var lines: [Line]
    var layout = Layout.records
    /// Its lines are centred, and those of `titleFoot` under them at the left.
    var titlePage: String?
    var titleFoot: String?
    var headers = ["[]."]
    /// The types in the order their styles are numbered.
    var order = Kind.allCases
    var platform = 0x1000_0001
    var blockSize = 40
    /// The last chance to spoil the script's blocks, in tag order.
    var edit: (inout [Block]) -> Void = { _ in }

    init(_ lines: Line...) { self.lines = lines }

    func data() -> Data {
        var script = scriptBlocks()
        edit(&script)
        let main = Self.story(script, ends: layout == .records)
        let asides = headers.flatMap { Self.story(plain($0), ends: true) }
        switch layout {
        case .single: return Data([0, 0, 0, 0x14] + "FDpG".utf8 + [0, 2, 0, 1, 0, 2, 0, 1, 0, 0, 0, 0] + main + asides)
        case .records:
            let app = [0, 0, 0, 17] + Array("Final Draft, Inc.".utf8) + [0, 0, 0, 0]
            return Data([0xFD, 0xFD, 0xFD, 0xFD, 0, 0, 0, 9] + Self.record(app) + Self.record(main + asides)
                + (titlePage.map { Self.record(Self.story(plain($0, foot: titleFoot, centred: true), ends: true)) } ?? []))
        }
    }

    static func record(_ data: [UInt8]) -> [UInt8] {
        [UInt8](repeating: 0xFF, count: 8) + (0..<4).map { UInt8(data.count >> (24 - 8 * $0) & 0xFF) } + data
    }

    static func story(_ blocks: [Block], ends: Bool) -> [UInt8] {
        let head = Block(tag: 0xFFFF, count: 0x20001, data: Array("\u{1}77AA\u{3}".utf8))
        let tail = Block(tag: 0xFFFE, count: 0x20001, data: Array("\u{1}77AA\u{3}".utf8))
        return ([head] + blocks + (ends ? [tail] : [])).flatMap(\.bytes)
    }

    // MARK: - Blocks

    private func scriptBlocks() -> [Block] {
        let custom = order.enumerated().map { (id: -$1.rawValue, style: 9 + $0) }
        var characters: [(kind: Kind, looks: Set<Int>)] = []
        var paragraphRuns: [(Int, Int)] = [], characterRuns: [(Int, Int)] = []
        var text: [UInt8] = []
        for (n, line) in lines.enumerated() {
            if n > 0 { text.append(0x0D) }
            let style = custom.first { $0.id == -line.kind.rawValue }!.style
            if paragraphRuns.last?.1 != style { paragraphRuns.append((text.count, style)) }
            for piece in line.pieces where !piece.text.isEmpty {
                let looks = piece.looks.union(line.kind.isCapitals ? [15] : [])
                let known = characters.firstIndex { $0.kind == line.kind && $0.looks == looks }
                if known == nil { characters.append((line.kind, looks)) }
                let style = 9 + (known ?? characters.count - 1)
                if characterRuns.last?.1 != style { characterRuns.append((characterRuns.isEmpty ? 0 : text.count, style)) }
                text += Self.macRoman(piece.text)
            }
        }
        if characterRuns.isEmpty { characterRuns = [(0, 0)] }
        let builtIn = [(0, Set<Int>())] + Kind.allCases.map { ($0.rawValue, $0.isCapitals ? [15] : []) }
        return [Self.facts(platform)] + textBlocks(text)
            + [Self.runs(4, characterRuns, end: text.count), Self.runs(5, paragraphRuns, end: text.count),
               Self.characterStyles(builtIn + characters.map { (-$0.kind.rawValue, $0.looks) }),
               Self.paragraphStyles(Array(0...8) + custom.map(\.id))]
    }

    private func plain(_ string: String, foot: String? = nil, centred: Bool = false) -> [Block] {
        let above = Self.macRoman(string)
        let text = above + (foot.map { [0x0D] + Self.macRoman($0) } ?? [])
        let runs = [(0, centred ? 1 : 0)] + (foot == nil ? [] : [(above.count + 1, 0)])
        return [Self.facts(platform)] + textBlocks(text)
            + [Self.runs(4, [(0, 0)], end: text.count), Self.runs(5, runs, end: text.count),
               Self.characterStyles([(0, [])]), Self.paragraphStyles([0, 0], centred: 1)]
    }

    private static func macRoman(_ text: String) -> [UInt8] { [UInt8](text.data(using: .macOSRoman)!) }

    private func textBlocks(_ text: [UInt8]) -> [Block] {
        stride(from: 0, to: text.count, by: blockSize).map { Self.text(Array(text[$0..<min($0 + blockSize, text.count)]), at: $0) }
    }

    static func text(_ text: [UInt8], at offset: Int) -> Block {
        Block(tag: 2, count: offset, data: [0] + String(text.count, radix: 16, uppercase: true).utf8 + [0x2C] + text + [3])
    }

    static func facts(_ platform: Int) -> Block { Block(tag: 0, count: 0, data: packed([(2, 0x20001), (2, platform), (2, -0x7FFC_6F00)])) }

    /// `end` is where the text does.
    static func runs(_ tag: Int, _ runs: [(Int, Int)], end: Int) -> Block {
        let all = runs + [(end + 2, runs.last?.1 ?? 0)]
        return Block(tag: tag, count: all.count, data: packed(all.flatMap { [(2, $0.0), (1, $0.1)] }))
    }

    static func characterStyles(_ styles: [(id: Int, looks: Set<Int>)], font: Int = 1) -> Block {
        let short = Set(0...6).union(9...16).union(39...70).union(73...75)
        return Block(tag: 6, count: styles.count, data: packed([(1, styles.count)] + styles.flatMap { style in
            (0..<77).map { field in
                (short.contains(field) ? 1 : 2,
                 field == 0 ? font : field == 8 ? style.id : field == 18 ? 0xC0000 : field == 30 ? 1
                    : (39..<71).contains(field) && style.looks.contains(field - 39) ? -1 : 0)
            }
        }))
    }

    /// `basedOn` is the style each says it is made from; `tabs` how many it has.
    /// `centred` is the place of the one that is.
    static func paragraphStyles(_ ids: [Int], basedOn: [Int: Int] = [:], tabs: Int = 0, centred: Int? = nil) -> Block {
        let short: Set = [0, 1, 2, 18, 29, 31, 33, 34, 35]
        return Block(tag: 7, count: ids.count, data: packed(ids.enumerated().flatMap { place, id in
            (0..<37).flatMap { field -> [(Int, Int)] in
                let value = field == 0 ? (place == centred ? 1 : 0) : field == 2 ? id : field == 3 ? 108 : field == 29 ? tabs : field == 34 ? basedOn[id] ?? 0 : 0
                return [(short.contains(field) ? 1 : 2, value)] + (field == 29 ? (0..<(4 * tabs)).map { (2, 36 * $0) } : [])
            }
        }))
    }

    /// Numbers as they are packed, each with its width: 1 short, 2 long.
    static func packed(_ numbers: [(width: Int, value: Int)]) -> [UInt8] {
        var out: [UInt8] = []
        var last: Int?
        var n = 0
        while n < numbers.count {
            let (width, value) = numbers[n]
            if value == last {
                let same = min(numbers[n...].prefix { $0.width == width && $0.value == value }.count, 127)
                out += same > 2 ? [UInt8(width) | 0xC0, UInt8(same)] : [UInt8](repeating: UInt8(width) | 0x80, count: same)
                n += same
            } else {
                out += [UInt8(width)] + (value < 0 ? "-" : "").utf8 + String(abs(value), radix: 16, uppercase: true).utf8
                last = value
                n += 1
            }
        }
        return out + [3]
    }
}
