import Foundation

/// The container old Office files are kept in: a small file system of named
/// streams. Every offset in it is checked, and a chain that leaves the data or
/// runs in a circle fails.
struct CompoundFile {
    private let bytes: [UInt8]
    private let sectorSize: Int
    private var table: [Int] = []
    private var miniTable: [Int] = []
    private var mini: [UInt8] = []
    private var entries: [String: (start: Int, size: Int)] = [:]
    private let miniCutoff: Int
    private var rootStart = 0

    init?(_ data: Data) {
        bytes = [UInt8](data)
        guard bytes.count >= 512 else { return nil }
        let shift = Self.number(bytes, 0x1E, 2)
        guard shift == 9 || shift == 12 else { return nil }
        sectorSize = 1 << shift
        miniCutoff = Self.number(bytes, 0x38, 4)

        // Which sectors hold the allocation table: 109 in the header, the rest chained.
        var tableSectors = (0..<109).map { Self.number(bytes, 0x4C + 4 * $0, 4) }
        var next = Self.number(bytes, 0x44, 4)
        // Each sector once, and no more of them than the file holds: a list
        // that repeats one would build a table far larger than the file.
        var seen: Set<Int> = []
        // The count of sectors is an outer bound, so the walk ends whatever the
        // test below it does.
        for _ in 0..<(bytes.count / sectorSize) where next < 0xFFFF_FFFA {
            guard seen.insert(next).inserted, let sector = sector(next) else { return nil }
            tableSectors += (0..<(sectorSize / 4 - 1)).map { Self.number(sector, 4 * $0, 4) }
            next = Self.number(sector, sectorSize - 4, 4)
        }
        let count = Self.number(bytes, 0x2C, 4)
        guard count <= bytes.count / sectorSize - 1 else { return nil }
        var listed: Set<Int> = []
        for index in tableSectors.prefix(count) where index < 0xFFFF_FFFA {
            guard listed.insert(index).inserted, let sector = sector(index) else { return nil }
            table += (0..<(sectorSize / 4)).map { Self.number(sector, 4 * $0, 4) }
        }

        guard let directory = chain(Self.number(bytes, 0x30, 4)), directory.count >= 128 else { return nil }
        var root: (start: Int, size: Int)?
        for at in stride(from: 0, through: directory.count - 128, by: 128) {
            let length = Self.number(directory, at + 64, 2)
            guard length >= 2, length <= 64, directory[at + 66] != 0 else { continue }
            let units = stride(from: at, to: at + length - 2, by: 2).map { UInt16(Self.number(directory, $0, 2)) }
            let entry = (start: Self.number(directory, at + 116, 4), size: Self.number(directory, at + 120, 4))
            if directory[at + 66] == 5 { root = entry } else { entries[String(decoding: units, as: UTF16.self)] = entry }
        }
        if let root, root.size > 0 {
            mini = chain(root.start) ?? []
            rootStart = root.start
        }
        if let smallSectors = chain(Self.number(bytes, 0x3C, 4)) {
            miniTable = stride(from: 0, to: smallSectors.count - 3, by: 4).map { Self.number(smallSectors, $0, 4) }
        }
    }

    func has(_ name: String) -> Bool { entries[name] != nil }

    func stream(_ name: String) -> [UInt8]? {
        guard let entry = entries[name], entry.size <= bytes.count else { return nil }
        if entry.size >= miniCutoff {
            guard let all = chain(entry.start), all.count >= entry.size else { return nil }
            return Array(all.prefix(entry.size))
        }
        var out: [UInt8] = []
        var at = entry.start
        var seen: Set<Int> = []
        while out.count < entry.size {
            guard seen.insert(at).inserted, at >= 0, at < miniTable.count, (at + 1) * 64 <= mini.count else { return nil }
            out += mini[(at * 64)..<((at + 1) * 64)]
            at = miniTable[at]
        }
        return Array(out.prefix(entry.size))
    }

    /// Where a stream's bytes are in the file: the start of each block of it,
    /// and the blocks' size. Only for a stream `stream(_:)` gives.
    func blocks(of name: String) -> (starts: [Int], size: Int)? {
        guard let entry = entries[name], let all = stream(name) else { return nil }
        let isSmall = entry.size < miniCutoff
        let size = isSmall ? 64 : sectorSize
        var rootSectors: [Int] = []
        var at = rootStart
        while isSmall, at >= 0, at < table.count, rootSectors.count < table.count {
            rootSectors.append(at)
            at = table[at]
        }
        var starts: [Int] = []
        at = entry.start
        while starts.count * size < all.count {
            guard at >= 0 else { return nil }
            if isSmall {
                let sector = at * 64 / sectorSize
                guard at < miniTable.count, sector < rootSectors.count else { return nil }
                starts.append((rootSectors[sector] + 1) * sectorSize + at * 64 % sectorSize)
                at = miniTable[at]
            } else {
                guard at < table.count else { return nil }
                starts.append((at + 1) * sectorSize)
                at = table[at]
            }
        }
        return (starts, size)
    }

    private func sector(_ index: Int) -> [UInt8]? {
        let start = (index + 1) * sectorSize
        guard index >= 0, start + sectorSize <= bytes.count else { return nil }
        return Array(bytes[start..<(start + sectorSize)])
    }

    private func chain(_ start: Int) -> [UInt8]? {
        var out: [UInt8] = []
        var at = start
        while at < 0xFFFF_FFFA {
            guard out.count < bytes.count, at < table.count, let sector = sector(at) else { return nil }
            out += sector
            at = table[at]
        }
        return out
    }

    static func number(_ bytes: [UInt8], _ at: Int, _ width: Int) -> Int {
        guard at >= 0, at + width <= bytes.count else { return 0 }
        return (0..<width).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
    }
}

/// What a Word 97 file says about itself: whether it is locked, and the text it
/// keeps outside its body. Offsets are those of `[MS-DOC]`'s FIB.
enum DocBinary {
    static func isEncrypted(_ file: CompoundFile) -> Bool {
        guard let main = file.stream("WordDocument") else { return false }
        return CompoundFile.number(main, 0x0A, 2) & 0x0100 != 0
    }

    /// A file made ready for `NSAttributedString`, which gives a field's code
    /// as text. Each code is written over **in the file's own characters**, by
    /// the piece table, so words typed elsewhere cannot be taken for it. A
    /// link's result is set between two characters the file holds nowhere else.
    struct Prepared {
        var data: Data
        /// Where each marked link goes, in the order the marks come.
        var links: [String] = []
        /// The two characters round a link's result.
        var marks: (open: UInt16, close: UInt16)?
        /// Links that could not be marked.
        var unmarked = 0
        /// Places a picture or a drawn object is anchored in the body.
        var pictures = 0
        /// Stretches marked as a tracked insertion or deletion, and the words
        /// of the insertions.
        var changes = 0
        var insertedWords = 0
        var hiddenWords = 0
        /// The body as it is to be read: what the system's answer must hold.
        /// Nil where the file's characters could not be found.
        var body: String?
    }

    /// What a character's own properties (`[MS-DOC]` sprms) say of it.
    private struct Marks: OptionSet {
        let rawValue: Int
        static let deleted = Marks(rawValue: 1), inserted = Marks(rawValue: 2), hidden = Marks(rawValue: 4)
    }

    private struct Field {
        let begin: Int
        var separator: Int?
        var end = 0
    }

    static func prepared(_ data: Data, _ file: CompoundFile) -> Prepared {
        var out = Prepared(data: data)
        guard let main = word97(file), let text = characters(main, file),
              let blocks = file.blocks(of: "WordDocument") else { return out }
        let body = text.units.prefix(CompoundFile.number(main, 76, 4))

        // Only a field that ends is one: an unclosed mark hides no words.
        var open: [Field] = []
        var fields: [Field] = []
        for (at, unit) in body.enumerated() {
            switch unit {
            case 0x13: open.append(Field(begin: at))
            case 0x14: if !open.isEmpty { open[open.count - 1].separator = at }
            case 0x15:
                if var field = open.popLast() {
                    field.end = at
                    fields.append(field)
                }
            default: break
            }
        }
        // How many codes each character is inside, by their two ends.
        var edges = Array(repeating: 0, count: body.count + 1)
        for field in fields {
            edges[field.begin + 1] += 1
            edges[field.separator ?? field.end] -= 1
        }
        var depth = 0
        let isCode = body.indices.map { at -> Bool in
            depth += edges[at]
            return depth > 0
        }
        // The text is read as it was before the changes: what was deleted has
        // its mark taken off, and what was inserted is written over, as what is
        // hidden is. A paragraph's end stays, since its properties are by it.
        let (marks, deletions) = properties(main, file, text, count: body.count)
        let isOver = body.indices.map { at in
            !marks[at].isDisjoint(with: [.inserted, .hidden]) && ![0x07, 0x0C, 0x0D].contains(body[at])
        }
        var inserted = [UInt16](), hidden = [UInt16](), kept = [UInt16]()
        var wasChanged = false
        for at in body.indices {
            let isChanged = !marks[at].isDisjoint(with: [.inserted, .deleted])
            if isChanged, !wasChanged { out.changes += 1 }
            wasChanged = isChanged
            inserted.append(marks[at].contains(.inserted) ? body[at] : 0x20)
            hidden.append(marks[at].contains(.hidden) && !marks[at].contains(.inserted) ? body[at] : 0x20)
            kept.append(isOver[at] ? 0x20 : body[at])
        }
        func words(_ units: [UInt16]) -> Int {
            shown(units[...]).split(whereSeparator: \.isWhitespace).count
        }
        out.insertedWords = words(inserted)
        out.hiddenWords = words(hidden)
        // Without the control characters, which stand in words and not between them.
        out.body = shown(kept.enumerated().filter { at, unit in unit >= 0x20 || [0x07, 0x09, 0x0B, 0x0C, 0x0D, 0x13, 0x14, 0x15].contains(unit) }.map(\.element)[...])
        // No sample at hand has a picture in an old Word file: this counts the
        // characters `[MS-DOC]` anchors one with.
        out.pictures = body.indices.filter { (body[$0] == 0x01 || body[$0] == 0x08) && !isCode[$0] && !isOver[$0] }.count
        if fields.isEmpty, deletions.isEmpty, !isOver.contains(true) { return out }

        var bytes = [UInt8](data)
        func write(_ value: UInt8, streamOffset: Int) {
            let block = streamOffset / blocks.size
            guard block < blocks.starts.count else { return }
            let at = blocks.starts[block] + streamOffset % blocks.size
            if at < bytes.count { bytes[at] = value }
        }
        func write(_ unit: UInt16, at position: Int) {
            guard let place = text.place(of: position) else { return }
            write(UInt8(unit & 0xFF), streamOffset: place.offset)
            if place.width == 2 { write(UInt8(unit >> 8), streamOffset: place.offset + 1) }
        }

        let used = Set(text.units)
        let free = ([0xA4, 0xA6, 0xAC, 0xB1, 0xB5, 0xD7, 0xF7] as [UInt16]).filter { !used.contains($0) }
        var links: [(at: Int, end: Int, address: String)] = []
        var codeLeft = body.count
        for field in fields {
            guard let separator = field.separator, !isCode[field.begin], !isOver[separator] else { continue }
            // Nested codes are read once between them, not once each.
            let length = separator - field.begin - 1
            guard length <= codeLeft else { continue }
            codeLeft -= length
            let code = body[(field.begin + 1)..<separator].filter { $0 >= 0x20 }
            guard let address = Walk.address(inCode: String(decoding: code, as: UTF16.self)) else { continue }
            links.append((separator, field.end, address))
        }
        if free.count >= 2 {
            out.marks = (free[0], free[1])
            for link in links.sorted(by: { $0.at < $1.at }) {
                write(free[0], at: link.at)
                write(free[1], at: link.end)
                out.links.append(link.address)
            }
        } else {
            out.unmarked = links.count
        }
        // A field's end mark is dropped when read, and so is a code made of them.
        for at in body.indices where (isCode[at] && body[at] != 0x0D) || isOver[at] { write(UInt16(0x15), at: at) }
        for offset in deletions { write(UInt8(0), streamOffset: offset) }
        // Without its table of fields, the reader takes the marks as they stand.
        for i in 0..<4 { write(UInt8(0), streamOffset: 0x11E + i) }
        out.data = Data(bytes)
        return out
    }

    /// The marks of each of the first `count` characters, from the runs the file
    /// keeps them in (`PlcfBteChpx`: a page of runs for each stretch of the
    /// stream), and where in the stream each deletion is switched on. A file
    /// whose tables do not hold together has none: its words are still compared.
    /// Properties a fast save keeps with a piece are not read.
    private static func properties(
        _ main: [UInt8], _ file: CompoundFile, _ text: Characters, count: Int
    ) -> (marks: [Marks], deletions: [Int]) {
        var marks = Array(repeating: Marks(), count: count)
        var deletions: [Int] = []
        let tableName = CompoundFile.number(main, 0x0A, 2) & 0x0200 != 0 ? "1Table" : "0Table"
        let at = CompoundFile.number(main, 0xFA, 4), length = CompoundFile.number(main, 0xFE, 4)
        guard length >= 4, let table = file.stream(tableName), at + length <= table.count else { return (marks, []) }
        let entries = (length - 4) / 8
        // A page is 512 bytes and is read once.
        guard entries <= main.count / 512 else { return (marks, []) }
        var runs: [(start: Int, end: Int, marks: Marks)] = []
        var seen: Set<Int> = []
        for entry in 0..<entries {
            let page = (CompoundFile.number(table, at + 4 * (entries + 1) + 4 * entry, 4) & 0x3F_FFFF) * 512
            guard page + 512 <= main.count, seen.insert(page).inserted else { continue }
            let crun = Int(main[page + 511])
            guard 4 * (crun + 1) + crun <= 511 else { continue }
            var found: [Int: (marks: Marks, offset: Int?)] = [:]
            for run in 0..<crun {
                let word = Int(main[page + 4 * (crun + 1) + run])
                guard word > 0 else { continue }
                // Runs that look alike share one list of properties.
                if found[word] == nil { found[word] = look(main, page + 2 * word, end: page + 511) }
                guard let look = found[word], !look.marks.isEmpty else { continue }
                runs.append((CompoundFile.number(main, page + 4 * run, 4), CompoundFile.number(main, page + 4 * run + 4, 4), look.marks))
            }
            deletions += found.values.compactMap(\.offset)
        }
        guard !runs.isEmpty else { return (marks, deletions) }
        runs.sort { $0.start < $1.start }
        for position in 0..<count {
            guard let offset = text.place(of: position)?.offset else { continue }
            var low = 0, high = runs.count
            while low < high {
                let middle = (low + high) / 2
                if runs[middle].start <= offset { low = middle + 1 } else { high = middle }
            }
            if low > 0, offset < runs[low - 1].end { marks[position] = runs[low - 1].marks }
        }
        return (marks, deletions)
    }

    /// One list of properties, its length in its first byte, and where the
    /// operand that says it is deleted is.
    private static func look(_ main: [UInt8], _ start: Int, end: Int) -> (marks: Marks, offset: Int?) {
        guard start < end else { return ([], nil) }
        var out = Marks()
        var deletion: Int?
        var at = start + 1
        let last = min(end, at + Int(main[start]))
        /// The bytes of an operand, by the top three bits of its code.
        let sizes = [1, 1, 2, 4, 2, 2, 0, 3]
        while at + 2 < last {
            let code = CompoundFile.number(main, at, 2)
            let size = sizes[code >> 13] > 0 ? sizes[code >> 13] : 1 + Int(main[at + 2])
            guard at + 2 + size <= last else { break }
            // On, or the opposite of the style's, which is off in any real style.
            let isOn = main[at + 2] == 1 || main[at + 2] == 0x81
            switch code {
            case 0x0800:
                if isOn { out.insert(.deleted); deletion = at + 2 } else { out.remove(.deleted); deletion = nil }
            case 0x0801: if isOn { out.insert(.inserted) } else { out.remove(.inserted) }
            case 0x083C: if isOn { out.insert(.hidden) } else { out.remove(.hidden) }
            default: break
            }
            at += 2 + size
        }
        return (out, deletion)
    }

    /// Footnotes, headers, comments and text boxes; nil when they cannot be
    /// looked for: a file older than Word 97, whose tables are laid out
    /// otherwise, or tables that do not hold together.
    static func asides(in file: CompoundFile) -> [(kind: ImportLoss.Kind, text: String)]? {
        guard let main = word97(file) else { return nil }
        // The stretches follow the body in this order; offset 88 is macros.
        let stories: [(Int, ImportLoss.Kind?)] = [
            (80, .footnotes), (84, .headersAndFooters), (88, nil), (92, .comments), (96, .footnotes),
            (100, .textBoxes), (104, .textBoxes),
        ]
        let lengths = stories.map { CompoundFile.number(main, $0.0, 4) }
        if zip(stories, lengths).allSatisfy({ $0.0.1 == nil || $0.1 == 0 }) { return [] }
        guard let text = characters(main, file)?.units else { return nil }
        var start = CompoundFile.number(main, 76, 4)
        var out: [(kind: ImportLoss.Kind, text: String)] = []
        for ((_, kind), length) in zip(stories, lengths) {
            defer { start += length }
            guard let kind, length > 0 else { continue }
            guard start + length <= text.count else { return nil }
            let shown = Self.shown(text[start..<(start + length)])
            if shown.contains(where: { !$0.isWhitespace }) { out.append((kind, shown)) }
        }
        return out
    }

    private static func word97(_ file: CompoundFile) -> [UInt8]? {
        guard let main = file.stream("WordDocument"), main.count >= 426,
              CompoundFile.number(main, 0, 2) == 0xA5EC, CompoundFile.number(main, 2, 2) >= 0xC1 else { return nil }
        return main
    }

    /// All the file's characters and where each stretch of them is.
    private struct Characters {
        var units: [UInt16] = []
        private var pieces: [(start: Int, offset: Int, width: Int)] = []

        mutating func add(_ piece: [UInt16], offset: Int, width: Int) {
            pieces.append((units.count, offset, width))
            units += piece
        }

        /// Where the character at `position` is in the main stream.
        func place(of position: Int) -> (offset: Int, width: Int)? {
            var low = 0, high = pieces.count
            while low < high {
                let middle = (low + high) / 2
                if pieces[middle].start <= position { low = middle + 1 } else { high = middle }
            }
            guard low > 0, position < units.count else { return nil }
            let piece = pieces[low - 1]
            return (piece.offset + (position - piece.start) * piece.width, piece.width)
        }
    }

    /// All the file's characters, by its piece table. Nil when the pieces add
    /// up to more than the stream could hold, which only repeats can.
    private static func characters(_ main: [UInt8], _ file: CompoundFile) -> Characters? {
        let tableName = CompoundFile.number(main, 0x0A, 2) & 0x0200 != 0 ? "1Table" : "0Table"
        guard let table = file.stream(tableName) else { return nil }
        var at = CompoundFile.number(main, 0x1A2, 4)
        let end = min(table.count, at + CompoundFile.number(main, 0x1A6, 4))
        while at + 3 <= end, table[at] == 1 { at += 3 + CompoundFile.number(table, at + 1, 2) }
        guard at + 5 <= end, table[at] == 2 else { return nil }
        let count = (CompoundFile.number(table, at + 1, 4) - 4) / 12
        let positions = at + 5
        guard count > 0, positions + 12 * count + 4 <= table.count else { return nil }
        var text = Characters()
        for n in 0..<count {
            let length = CompoundFile.number(table, positions + 4 * (n + 1), 4) - CompoundFile.number(table, positions + 4 * n, 4)
            let place = CompoundFile.number(table, positions + 4 * (count + 1) + 8 * n + 2, 4)
            let isNarrow = place & 0x4000_0000 != 0
            let offset = isNarrow ? (place & 0x3FFF_FFFF) / 2 : place
            let width = isNarrow ? 1 : 2
            guard length >= 0, offset + length * width <= main.count, text.units.count + length <= main.count else { return nil }
            if isNarrow {
                // One unit a byte, so a position stays a position.
                let narrow = main[offset..<(offset + length)].map { byte -> UInt16 in
                    byte < 0x80 || byte >= 0xA0 ? UInt16(byte)
                        : String(bytes: [byte], encoding: .windowsCP1252)?.utf16.first ?? UInt16(byte)
                }
                text.add(narrow, offset: offset, width: width)
            } else {
                text.add((0..<length).map { UInt16(CompoundFile.number(main, offset + 2 * $0, 2)) }, offset: offset, width: width)
            }
        }
        return text
    }

    /// Without field codes (between 0x13 and 0x14) and Word's control marks.
    private static func shown(_ units: ArraySlice<UInt16>) -> String {
        var out: [UInt16] = []
        var fields: [Bool] = []
        /// How many of them are still in their code: asked once for each character.
        var inCode = 0
        for unit in units {
            switch unit {
            case 0x13:
                fields.append(true)
                inCode += 1
            case 0x14:
                if fields.last == true {
                    fields[fields.count - 1] = false
                    inCode -= 1
                }
            case 0x15: if fields.popLast() == true { inCode -= 1 }
            default:
                if inCode > 0 { continue }
                out.append(unit == 0x0D || unit == 0x0B || unit == 0x07 ? 0x0A : unit < 0x20 ? 0x20 : unit)
            }
        }
        return String(decoding: out, as: UTF16.self)
    }
}
