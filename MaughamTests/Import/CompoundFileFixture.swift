import Foundation

/// An old Office container built in memory: sector 0 the allocation table,
/// 1 the directory, 2 the small table, 3 the small stream, then the big ones.
struct CompoundFileFixture {
    var streams: [(name: String, bytes: [UInt8])]

    func data() -> Data {
        var fat: [Int] = [0xFFFF_FFFD, 0xFFFF_FFFE, 0xFFFF_FFFE, 0xFFFF_FFFE]
        var miniFAT: [Int] = []
        var mini: [UInt8] = []
        var big: [UInt8] = []
        var entries: [(name: String, type: UInt8, start: Int, size: Int)] = []
        for stream in streams {
            let start: Int
            if stream.bytes.count < 4096 {
                start = miniFAT.count
                let count = (stream.bytes.count + 63) / 64
                for n in 0..<count { miniFAT.append(n + 1 < count ? start + n + 1 : 0xFFFF_FFFE) }
                mini += stream.bytes + [UInt8](repeating: 0, count: count * 64 - stream.bytes.count)
            } else {
                start = fat.count
                let count = (stream.bytes.count + 511) / 512
                for n in 0..<count { fat.append(n + 1 < count ? start + n + 1 : 0xFFFF_FFFE) }
                big += stream.bytes + [UInt8](repeating: 0, count: count * 512 - stream.bytes.count)
            }
            entries.append((stream.name, 2, start, stream.bytes.count))
        }
        precondition(mini.count <= 512 && entries.count <= 3 && fat.count <= 128)
        entries.insert(("Root Entry", 5, 3, mini.count), at: 0)

        var header = [UInt8](repeating: 0, count: 512)
        header.replaceSubrange(0..<8, with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        func put(_ value: Int, _ width: Int, _ at: Int, into out: inout [UInt8]) {
            for i in 0..<width { out[at + i] = UInt8((value >> (8 * i)) & 0xFF) }
        }
        put(9, 2, 0x1E, into: &header)
        put(1, 4, 0x2C, into: &header)
        put(1, 4, 0x30, into: &header)
        put(4096, 4, 0x38, into: &header)
        put(2, 4, 0x3C, into: &header)
        put(0xFFFF_FFFE, 4, 0x44, into: &header)
        for i in 0..<109 { put(i == 0 ? 0 : 0xFFFF_FFFF, 4, 0x4C + 4 * i, into: &header) }

        func sector(of values: [Int]) -> [UInt8] {
            var out = [UInt8](repeating: 0xFF, count: 512)
            for (i, value) in values.enumerated() { put(value, 4, 4 * i, into: &out) }
            return out
        }
        var directory = [UInt8](repeating: 0, count: 512)
        for (n, entry) in entries.enumerated() {
            let name = Array(entry.name.utf16)
            for (i, unit) in name.enumerated() { put(Int(unit), 2, 128 * n + 2 * i, into: &directory) }
            put(2 * name.count + 2, 2, 128 * n + 64, into: &directory)
            directory[128 * n + 66] = entry.type
            put(entry.start, 4, 128 * n + 116, into: &directory)
            put(entry.size, 4, 128 * n + 120, into: &directory)
        }
        let small = mini + [UInt8](repeating: 0, count: 512 - mini.count)
        return Data(header + sector(of: fat) + directory + sector(of: miniFAT) + small + big)
    }

    /// A Word 97 file's two streams. `stories` are the lengths of the body and
    /// what follows it; `pieces` say which bytes of `text` hold the characters,
    /// and by default are all of it once.
    static func word(
        _ text: [UInt8], stories: [Int: Int], pieces: [(length: Int, offset: Int)]? = nil, nFib: Int = 193,
        table: Bool = true
    ) -> CompoundFileFixture {
        let textAt = 1024
        var main = [UInt8](repeating: 0, count: textAt) + text
        func put(_ value: Int, _ width: Int, _ at: Int, into out: inout [UInt8]) {
            for i in 0..<width { out[at + i] = UInt8((value >> (8 * i)) & 0xFF) }
        }
        let pieces = pieces ?? [(text.count, 0)]
        var clx: [UInt8] = [2, 0, 0, 0, 0]
        var plc = [UInt8](repeating: 0, count: 4 * (pieces.count + 1) + 8 * pieces.count)
        var cp = 0
        for (n, piece) in pieces.enumerated() {
            cp += piece.length
            put(cp, 4, 4 * (n + 1), into: &plc)
            put((2 * (textAt + piece.offset)) | 0x4000_0000, 4, 4 * (pieces.count + 1) + 8 * n + 2, into: &plc)
        }
        put(plc.count, 4, 1, into: &clx)
        clx += plc
        put(0xA5EC, 2, 0, into: &main)
        put(nFib, 2, 2, into: &main)
        put(0x0200, 2, 0x0A, into: &main)
        for (field, length) in stories { put(length, 4, field, into: &main) }
        put(clx.count, 4, 0x1A6, into: &main)
        // A Word file's main stream is never small enough for the small ones.
        main += [UInt8](repeating: 0, count: max(0, 4096 - main.count))
        return CompoundFileFixture(streams: [("WordDocument", main)] + (table ? [("1Table", clx)] : []))
    }
}
