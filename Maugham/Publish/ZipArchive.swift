import Foundation
import Compression

/// A small zip writer and reader, in Swift over Apple's Compression framework, so
/// the DOCX packager and a writer's `reference.docx` need no process spawn.
///
/// `COMPRESSION_ZLIB` is raw RFC 1951 DEFLATE (no zlib header), which is exactly
/// what zip method 8 stores. The writer is deterministic (fixed 1980-01-01 DOS
/// timestamp), writes entries in the order given, UTF-8 names, no data
/// descriptors, no ZIP64. The reader sizes every entry from the central
/// directory, validates the CRC, and refuses ZIP64, encryption and unsafe names.
/// Data descriptors (flag bit 3) are accepted on read: the sizes and CRC come
/// from the central directory, never the local header, so a `reference.docx`
/// a streaming writer produced reads like any other.
enum ZipArchive {

    struct Entry {
        let path: String
        let data: Data
        let compress: Bool
    }

    enum WriteError: Error, LocalizedError, Equatable {
        /// A zip without ZIP64 holds at most 65 535 entries of under 4 GiB.
        case tooLarge

        /// Only a Word export writes one.
        var errorDescription: String? {
            switch self {
            case .tooLarge:
                return "Maugham can't make this Word file because it would be too big. "
                    + "Use fewer or smaller pictures, then try again."
            }
        }
    }

    enum ReadError: Error, Equatable {
        case notAZip
        case truncated
        case unsupported(String)
        case unsafeName(String)
        case duplicateName(String)
        case crcMismatch(String)
        case badData(String)
        /// `list` only: the directory's sizes add up past its cap.
        case tooLargeUnpacked
    }

    /// One file entry of `list`: its bytes, or why it alone could not be read.
    struct ListedEntry {
        let path: String
        /// The DOS date and time, which carry no time zone (read as local) and
        /// resolve to two seconds. Nil when unset, invalid, or the 1980-01-01
        /// 00:00 placeholder a writer with no date stamps (this one does).
        let modified: Date?
        /// A Unix symlink: its bytes are the target path, not a document.
        let isSymlink: Bool
        let result: Result<Data, ReadError>
    }

    /// The most `list` will unpack from one archive, all entries together.
    static let maxTotalBytes = 2 * 1024 * 1024 * 1024

    /// Entries larger than this are refused on read (a zip bomb guard).
    static let maxEntryBytes = 512 * 1024 * 1024

    // MARK: CRC-32 (IEEE 802.3, reflected 0xEDB88320; the zip polynomial)

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for b in buf { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFFFFFF
    }

    // MARK: Write

    private static let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1   // 1980-01-01
    private static let dosTime: UInt16 = 0

    static func write(_ entries: [Entry], to url: URL) throws {
        try Data(encode(entries)).write(to: url, options: .atomic)
    }

    static func encode(_ entries: [Entry]) throws -> [UInt8] {
        guard entries.count <= 0xFFFF else { throw WriteError.tooLarge }
        var out = [UInt8]()
        var central = [UInt8]()
        for e in entries {
            guard e.data.count < 0xFFFF_FFFF, out.count < 0xFFFF_FFFF else { throw WriteError.tooLarge }
            let name = Array(e.path.utf8)
            guard name.count <= 0xFFFF else { throw WriteError.tooLarge }
            let crc = crc32(e.data)
            var method: UInt16 = 0
            var payload = e.data
            if e.compress, let d = deflate(e.data), d.count < e.data.count {
                method = 8
                payload = d
            }
            let offset = UInt32(out.count)
            // Local file header.
            put32(&out, 0x04034b50); put16(&out, 20); put16(&out, 0x0800)
            put16(&out, method); put16(&out, dosTime); put16(&out, dosDate)
            put32(&out, crc); put32(&out, UInt32(payload.count)); put32(&out, UInt32(e.data.count))
            put16(&out, UInt16(name.count)); put16(&out, 0)
            out += name
            out += payload
            // Central directory header.
            put32(&central, 0x02014b50); put16(&central, 20); put16(&central, 20)
            put16(&central, 0x0800); put16(&central, method)
            put16(&central, dosTime); put16(&central, dosDate)
            put32(&central, crc); put32(&central, UInt32(payload.count)); put32(&central, UInt32(e.data.count))
            put16(&central, UInt16(name.count)); put16(&central, 0); put16(&central, 0)
            put16(&central, 0); put16(&central, 0); put32(&central, 0)
            put32(&central, offset)
            central += name
        }
        guard out.count + central.count < 0xFFFF_FFFF else { throw WriteError.tooLarge }
        let cdOffset = UInt32(out.count)
        out += central
        put32(&out, 0x06054b50); put16(&out, 0); put16(&out, 0)
        put16(&out, UInt16(entries.count)); put16(&out, UInt16(entries.count))
        put32(&out, UInt32(central.count)); put32(&out, cdOffset); put16(&out, 0)
        return out
    }

    private static func put16(_ a: inout [UInt8], _ v: UInt16) {
        a.append(UInt8(v & 0xFF)); a.append(UInt8(v >> 8))
    }

    private static func put32(_ a: inout [UInt8], _ v: UInt32) {
        for s in stride(from: 0, to: 32, by: 8) { a.append(UInt8((v >> UInt32(s)) & 0xFF)) }
    }

    /// Raw DEFLATE, or nil when the encoder cannot fit the result in the input's size
    /// (incompressible data is then stored).
    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var dst = [UInt8](repeating: 0, count: data.count)
        let n = data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(&dst, dst.count, base, data.count, nil, COMPRESSION_ZLIB)
        }
        guard n > 0 else { return nil }
        return Data(dst[0..<n])
    }

    // MARK: Read

    /// Every file entry by path. Directory entries (a trailing `/`) are skipped.
    static func read(_ url: URL) throws -> [String: Data] {
        let file = try Data(contentsOf: url) // adr-0018-ok: a zip archive's bytes, not a manuscript
        return try decode(Data([UInt8](file)))
    }

    static func decode(_ z: Data) throws -> [String: Data] {
        let bytes = [UInt8](z)
        let directory = try locateDirectory(bytes)
        var result = [String: Data]()
        try forEachRecord(bytes, directory) { record in
            try checkHeader(record)
            if record.name.hasSuffix("/") { return }
            guard record.usize <= maxEntryBytes else { throw ReadError.unsupported("entry too large") }
            guard result[record.name] == nil else { throw ReadError.duplicateName(record.name) }
            result[record.name] = try contents(of: record, bytes, directory)
        }
        return result
    }

    /// Every file entry in the central directory's order, directory entries
    /// skipped. One entry that cannot be read carries its own error and costs
    /// no other; only a directory that cannot be read, or one whose sizes add
    /// up past `maxTotalBytes` (checked before anything is inflated), throws.
    /// Two entries of one name are both listed.
    static func list(_ z: Data, maxTotalBytes: Int = maxTotalBytes) throws -> [ListedEntry] {
        let bytes = [UInt8](z)
        let directory = try locateDirectory(bytes)
        var records = [Record]()
        var total = 0
        try forEachRecord(bytes, directory) { record in
            if record.name.hasSuffix("/") { return }
            // A ZIP64 sentinel is no size; that entry is refused on its own.
            if record.usize != 0xFFFF_FFFF { total += record.usize }
            records.append(record)
        }
        guard total <= maxTotalBytes else { throw ReadError.tooLargeUnpacked }
        return records.map { record in
            let result: Result<Data, ReadError>
            do {
                try checkHeader(record)
                guard record.usize <= maxEntryBytes else { throw ReadError.unsupported("entry too large") }
                result = .success(try contents(of: record, bytes, directory))
            } catch let error as ReadError {
                result = .failure(error)
            } catch {
                result = .failure(.badData(record.name))
            }
            return ListedEntry(path: record.name, modified: date(record),
                               isSymlink: record.isSymlink, result: result)
        }
    }

    private struct Directory { let count, offset: Int }

    private struct Record {
        let name: String
        let flags, method: Int
        let crc: UInt32
        let csize, usize, localHeader: Int
        let dosTime, dosDate: Int
        let isSymlink: Bool
    }

    private static func u16(_ bytes: [UInt8], _ o: Int) throws -> Int {
        guard o >= 0, o + 2 <= bytes.count else { throw ReadError.truncated }
        return Int(bytes[o]) | Int(bytes[o + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ o: Int) throws -> Int {
        guard o >= 0, o + 4 <= bytes.count else { throw ReadError.truncated }
        return Int(bytes[o]) | Int(bytes[o + 1]) << 8 | Int(bytes[o + 2]) << 16 | Int(bytes[o + 3]) << 24
    }

    private static func locateDirectory(_ bytes: [UInt8]) throws -> Directory {
        guard bytes.count >= 22 else { throw ReadError.notAZip }
        // The end-of-central-directory record: scan back past a possible comment.
        var eocd = -1
        var i = bytes.count - 22
        let floor = max(0, bytes.count - 22 - 0xFFFF)
        while i >= floor {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                eocd = i; break
            }
            i -= 1
        }
        guard eocd >= 0 else { throw ReadError.notAZip }
        let count = try u16(bytes, eocd + 10)
        let cdSize = try u32(bytes, eocd + 12)
        let cdOffset = try u32(bytes, eocd + 16)
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            throw ReadError.unsupported("zip64")
        }
        guard cdOffset + cdSize <= eocd else { throw ReadError.truncated }
        return Directory(count: count, offset: cdOffset)
    }

    private static func forEachRecord(
        _ bytes: [UInt8], _ directory: Directory, _ body: (Record) throws -> Void
    ) throws {
        var p = directory.offset
        for _ in 0..<directory.count {
            guard try u32(bytes, p) == 0x02014b50 else { throw ReadError.badData("central directory") }
            let nlen = try u16(bytes, p + 28), xlen = try u16(bytes, p + 30), clen = try u16(bytes, p + 32)
            guard p + 46 + nlen <= bytes.count else { throw ReadError.truncated }
            // Version-made-by host 3 is Unix, 19 is OS X: the high half of the
            // external attributes is then a st_mode.
            let host = try u16(bytes, p + 4) >> 8
            let mode = try u32(bytes, p + 38) >> 16
            let record = Record(
                name: String(decoding: bytes[(p + 46)..<(p + 46 + nlen)], as: UTF8.self),
                flags: try u16(bytes, p + 8), method: try u16(bytes, p + 10),
                crc: UInt32(try u32(bytes, p + 16)),
                csize: try u32(bytes, p + 20), usize: try u32(bytes, p + 24),
                localHeader: try u32(bytes, p + 42),
                dosTime: try u16(bytes, p + 12), dosDate: try u16(bytes, p + 14),
                isSymlink: (host == 3 || host == 19) && mode & 0xF000 == 0xA000)
            p += 46 + nlen + xlen + clen
            try body(record)
        }
    }

    /// The refusals the directory alone answers: encryption, ZIP64, an unsafe name.
    private static func checkHeader(_ r: Record) throws {
        if r.flags & 0x1 != 0 || r.flags & 0x40 != 0 { throw ReadError.unsupported("encrypted") }
        if r.csize == 0xFFFF_FFFF || r.usize == 0xFFFF_FFFF || r.localHeader == 0xFFFF_FFFF {
            throw ReadError.unsupported("zip64")
        }
        if isUnsafe(r.name) { throw ReadError.unsafeName(r.name) }
    }

    private static func contents(of r: Record, _ bytes: [UInt8], _ directory: Directory) throws -> Data {
        let lho = r.localHeader
        guard try u32(bytes, lho) == 0x04034b50 else { throw ReadError.badData(r.name) }
        let start = lho + 30 + (try u16(bytes, lho + 26)) + (try u16(bytes, lho + 28))
        guard start + r.csize <= directory.offset else { throw ReadError.truncated }
        let raw = bytes[start..<(start + r.csize)]

        let data: Data
        switch r.method {
        case 0:
            guard r.csize == r.usize else { throw ReadError.badData(r.name) }
            data = Data(raw)
        case 8:
            data = try inflate(Array(raw), expecting: r.usize, name: r.name)
        default:
            throw ReadError.unsupported("method \(r.method)")
        }
        guard crc32(data) == r.crc else { throw ReadError.crcMismatch(r.name) }
        return data
    }

    private static func date(_ r: Record) -> Date? {
        if r.dosDate == Int(dosDate), r.dosTime == Int(dosTime) { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let parts = DateComponents(
            calendar: calendar,
            year: 1980 + (r.dosDate >> 9), month: (r.dosDate >> 5) & 0xF, day: r.dosDate & 0x1F,
            hour: r.dosTime >> 11, minute: (r.dosTime >> 5) & 0x3F, second: (r.dosTime & 0x1F) * 2)
        guard parts.isValidDate else { return nil }
        return calendar.date(from: parts)
    }

    private static func inflate(_ raw: [UInt8], expecting size: Int, name: String) throws -> Data {
        if size == 0 { return Data() }
        guard !raw.isEmpty else { throw ReadError.badData(name) }
        var dst = [UInt8](repeating: 0, count: size)
        let n = compression_decode_buffer(&dst, size, raw, raw.count, nil, COMPRESSION_ZLIB)
        guard n == size else { throw ReadError.badData(name) }
        return Data(dst)
    }

    /// Absolute names and any `..` component (either slash direction) escape the archive.
    private static func isUnsafe(_ name: String) -> Bool {
        if name.isEmpty || name.hasPrefix("/") || name.hasPrefix("\\") || name.contains("\0") { return true }
        if name.count >= 2, name.dropFirst().first == ":" { return true }
        return name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
    }
}
