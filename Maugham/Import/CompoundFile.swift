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
        var hops = 0
        while next < 0xFFFF_FFFA {
            guard hops <= bytes.count / sectorSize, let sector = sector(next) else { return nil }
            hops += 1
            tableSectors += (0..<(sectorSize / 4 - 1)).map { Self.number(sector, 4 * $0, 4) }
            next = Self.number(sector, sectorSize - 4, 4)
        }
        for index in tableSectors.prefix(Self.number(bytes, 0x2C, 4)) where index < 0xFFFF_FFFA {
            guard let sector = sector(index) else { return nil }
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
        if let root, root.size > 0 { mini = chain(root.start) ?? [] }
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
        while out.count < entry.size {
            guard at >= 0, at < miniTable.count, (at + 1) * 64 <= mini.count else { return nil }
            out += mini[(at * 64)..<((at + 1) * 64)]
            at = miniTable[at]
        }
        return Array(out.prefix(entry.size))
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

    /// Footnotes, headers, comments and text boxes. Empty for a file older than
    /// Word 97, whose tables are laid out otherwise.
    static func asides(in file: CompoundFile) -> [(kind: ImportLoss.Kind, text: String)] {
        guard let main = file.stream("WordDocument"), main.count >= 426,
              CompoundFile.number(main, 0, 2) == 0xA5EC, CompoundFile.number(main, 2, 2) >= 0xC1 else { return [] }
        let tableName = CompoundFile.number(main, 0x0A, 2) & 0x0200 != 0 ? "1Table" : "0Table"
        guard let table = file.stream(tableName) else { return [] }

        // The piece table: where each stretch of the text is in the main stream.
        var at = CompoundFile.number(main, 0x1A2, 4)
        let end = min(table.count, at + CompoundFile.number(main, 0x1A6, 4))
        while at + 3 <= end, table[at] == 1 { at += 3 + CompoundFile.number(table, at + 1, 2) }
        guard at + 5 <= end, table[at] == 2 else { return [] }
        let count = (CompoundFile.number(table, at + 1, 4) - 4) / 12
        let positions = at + 5
        guard count > 0, positions + 12 * count + 4 <= table.count else { return [] }
        var text: [UInt16] = []
        for n in 0..<count {
            let length = CompoundFile.number(table, positions + 4 * (n + 1), 4) - CompoundFile.number(table, positions + 4 * n, 4)
            let place = CompoundFile.number(table, positions + 4 * (count + 1) + 8 * n + 2, 4)
            let isNarrow = place & 0x4000_0000 != 0
            let offset = isNarrow ? (place & 0x3FFF_FFFF) / 2 : place
            let width = isNarrow ? 1 : 2
            guard length >= 0, offset + length * width <= main.count else { return [] }
            if isNarrow {
                let narrow = String(bytes: main[offset..<(offset + length)], encoding: .windowsCP1252)
                    ?? String(decoding: main[offset..<(offset + length)], as: UTF8.self)
                text += Array(narrow.utf16)
            } else {
                text += (0..<length).map { UInt16(CompoundFile.number(main, offset + 2 * $0, 2)) }
            }
        }

        // The stretches follow the body in this order; offset 88 is macros.
        let stories: [(Int, ImportLoss.Kind?)] = [
            (80, .footnotes), (84, .headersAndFooters), (88, nil), (92, .comments), (96, .footnotes),
            (100, .textBoxes), (104, .textBoxes),
        ]
        var start = CompoundFile.number(main, 76, 4)
        var out: [(kind: ImportLoss.Kind, text: String)] = []
        for (field, kind) in stories {
            let length = CompoundFile.number(main, field, 4)
            defer { start += length }
            guard let kind, length > 0, start + length <= text.count else { continue }
            let shown = Self.shown(text[start..<(start + length)])
            if shown.contains(where: { !$0.isWhitespace }) { out.append((kind, shown)) }
        }
        return out
    }

    /// Without field codes (between 0x13 and 0x14) and Word's control marks.
    private static func shown(_ units: ArraySlice<UInt16>) -> String {
        var out: [UInt16] = []
        var fields: [Bool] = []
        for unit in units {
            switch unit {
            case 0x13: fields.append(true)
            case 0x14: if !fields.isEmpty { fields[fields.count - 1] = false }
            case 0x15: _ = fields.popLast()
            default:
                if fields.contains(true) { continue }
                out.append(unit == 0x0D || unit == 0x0B || unit == 0x07 ? 0x0A : unit < 0x20 ? 0x20 : unit)
            }
        }
        return String(decoding: out, as: UTF16.self)
    }
}
