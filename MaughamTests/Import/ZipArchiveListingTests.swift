import XCTest
@testable import Maugham

final class ZipArchiveListingTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = TestTemp.root.appendingPathComponent("list-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func encode(_ pairs: [(String, String)]) throws -> Data {
        Data(try ZipArchive.encode(pairs.map {
            ZipArchive.Entry(path: $0.0, data: Data($0.1.utf8), compress: false)
        }))
    }

    private func zip(_ args: [String], in cwd: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.arguments = args
        p.currentDirectoryURL = cwd
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(
            year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    func test_entriesComeInArchiveOrderWithTheirData() throws {
        let listed = try ZipArchive.list(encode([("z.txt", "one"), ("d/", ""), ("a.txt", "two")]))
        XCTAssertEqual(listed.map(\.path), ["z.txt", "a.txt"])
        XCTAssertEqual(try listed.map { try $0.result.get() }, [Data("one".utf8), Data("two".utf8)])
        XCTAssertEqual(listed.map(\.isSymlink), [false, false])
    }

    /// DOS dates are local time, to two seconds.
    func test_readsTheDatesOfAZipMadeWithRealOnes() throws {
        let src = dir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let stamps = ["even.txt": date(2014, 3, 9, 16, 45, 30), "odd.txt": date(2021, 11, 30, 23, 1, 7)]
        for (name, stamp) in stamps {
            let url = src.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        }
        try zip(["-Xq", "../a.zip", "even.txt", "odd.txt"], in: src)
        let listed = try ZipArchive.list(Data(contentsOf: dir.appendingPathComponent("a.zip")))
        XCTAssertEqual(listed.first?.modified, stamps["even.txt"])
        let odd = try XCTUnwrap(listed.last?.modified)
        XCTAssertLessThan(abs(odd.timeIntervalSince(stamps["odd.txt"]!)), 2)
    }

    func test_thePlaceholderDateOfOurOwnWriterIsNoDate() throws {
        let entry = try XCTUnwrap(ZipArchive.list(encode([("a", "x")])).first)
        XCTAssertNil(entry.modified)
    }

    func test_aSymlinkEntryIsMarked() throws {
        let src = dir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: src.appendingPathComponent("real.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: src.appendingPathComponent("link.txt").path, withDestinationPath: "real.txt")
        try zip(["-qy", "../a.zip", "real.txt", "link.txt"], in: src)
        let listed = try ZipArchive.list(Data(contentsOf: dir.appendingPathComponent("a.zip")))
        XCTAssertEqual(listed.map(\.isSymlink), [false, true])
    }

    func test_oneBadEntryDoesNotCostTheOthers() throws {
        var bytes = try encode([("a.txt", "first"), ("b.txt", "second"), ("../evil", "x"), ("c.txt", "third")])
        let r = try XCTUnwrap(bytes.range(of: Data("second".utf8)))
        bytes[r.lowerBound] ^= 0x01
        let listed = try ZipArchive.list(bytes)
        XCTAssertEqual(listed.map(\.path), ["a.txt", "b.txt", "../evil", "c.txt"])
        XCTAssertEqual(try listed[0].result.get(), Data("first".utf8))
        XCTAssertEqual(listed[1].result, .failure(.crcMismatch("b.txt")))
        XCTAssertEqual(listed[2].result, .failure(.unsafeName("../evil")))
        XCTAssertEqual(try listed[3].result.get(), Data("third".utf8))
    }

    /// The directory's sizes refuse the zip before anything is inflated: the
    /// second entry is damaged, and the answer is still "too large".
    func test_aZipUnpackingPastTheCapIsRefused() throws {
        let z = try encode([("a", "12345678"), ("b", "12345678")])
        XCTAssertThrowsError(try ZipArchive.list(z, maxTotalBytes: 15)) {
            XCTAssertEqual($0 as? ZipArchive.ReadError, .tooLargeUnpacked)
        }
        XCTAssertEqual(try ZipArchive.list(z, maxTotalBytes: 16).count, 2)
        XCTAssertEqual(ZipArchive.maxTotalBytes, 2 * 1024 * 1024 * 1024)
    }

    func test_twoEntriesOfOneNameAreBothListed() throws {
        let listed = try ZipArchive.list(encode([("a", "one"), ("a", "two")]))
        XCTAssertEqual(try listed.map { try $0.result.get() }, [Data("one".utf8), Data("two".utf8)])
    }

    func test_aFileThatIsNoZipThrows() {
        XCTAssertThrowsError(try ZipArchive.list(Data("not a zip at all, just words".utf8))) {
            XCTAssertEqual($0 as? ZipArchive.ReadError, .notAZip)
        }
    }
}
