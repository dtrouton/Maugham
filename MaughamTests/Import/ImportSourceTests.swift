import XCTest
import MaughamCore
@testable import Maugham

final class ImportSourceTests: XCTestCase {

    private var dir: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        dir = TestTemp.root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    @discardableResult
    private func put(_ path: String, _ text: String = "invented words") throws -> URL {
        let url = dir.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func putZip(_ path: String, _ pairs: [(String, String)]) throws -> URL {
        let url = dir.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ZipArchive.write(pairs.map {
            ZipArchive.Entry(path: $0.0, data: Data($0.1.utf8), compress: true)
        }, to: url)
        return url
    }

    private func said(_ out: ImportSource.Expansion) -> [String: ImportPassedOver.Reason] {
        Dictionary(out.passedOver.map { ($0.name, $0.reason) }, uniquingKeysWith: { a, _ in a })
    }

    func test_aFileKeepsItsNameDateAndBytes() throws {
        let url = try put("Lantern.docx")
        let stamp = Date(timeIntervalSince1970: 1_300_000_000)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        let out = ImportSource.expand([url])
        XCTAssertEqual(out.files, [ImportFile(
            name: "Lantern.docx", modified: stamp, data: Data("invented words".utf8), topLevel: url)])
        XCTAssertEqual(out.passedOver, [])
    }

    func test_aFolderIsWalkedInNameOrderAndTwoFilesOfOneNameStayTwo() throws {
        try put("box/b.txt", "bee")
        try put("box/a/same.md", "one")
        try put("box/c/same.md", "two")
        let box = dir.appendingPathComponent("box")
        let out = ImportSource.expand([box])
        XCTAssertEqual(out.files.map(\.name), ["same.md", "b.txt", "same.md"])
        XCTAssertEqual(out.files.map { String(decoding: $0.data, as: UTF8.self) }, ["one", "bee", "two"])
        XCTAssertEqual(Set(out.files.map(\.topLevel)), [box])
    }

    func test_everyKnownKindPassesAndAnUnknownOneIsSaid() throws {
        let names = ["a.docx", "b.doc", "c.RTF", "d.txt", "e.text", "f.md", "g.markdown",
                     "h.\(DocumentFormat.fountain.fileExtension)", "i.pages", "j.fdr", "k.fdx", "l.fdxt", "Untyped Notes"]
        for n in names { try put("box/\(n)") }
        try put("box/z.xlsx")
        try put("box/doc.gdoc")
        let out = ImportSource.expand([dir.appendingPathComponent("box")])
        XCTAssertEqual(Set(out.files.map(\.name)), Set(names))
        XCTAssertEqual(said(out), ["z.xlsx": .unknownType, "doc.gdoc": .googleDocLink])
        XCTAssertTrue(ImportPassedOver.Reason.googleDocLink.message.contains("as Word"))
    }

    func test_clutterAndSymlinksAreSkippedWithoutAWord() throws {
        let real = try put("box/real.txt")
        try put("box/.DS_Store")
        try put("box/.hidden.txt")
        try put("box/.git/inside.txt")
        try put("box/~$real.docx")
        try put("box/__MACOSX/real.txt")
        let link = dir.appendingPathComponent("box/link.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let out = ImportSource.expand([dir.appendingPathComponent("box"), link])
        XCTAssertEqual(out.files.map(\.name), [".hidden.txt", "real.txt"])
        XCTAssertEqual(said(out), [".git": .hiddenFolder])
    }

    func test_aNameThatOpensWithDotsIsADocumentAndNotClutter() throws {
        try put("box/...And Then.txt")
        try put("box/...Later/inside.txt")
        try put("box/.cache/blob")
        try put("box/._x.txt")
        try put("box/.gitignore")
        let out = ImportSource.expand([dir.appendingPathComponent("box")])
        XCTAssertEqual(Set(out.files.map(\.name)), ["...And Then.txt", "inside.txt"])
        XCTAssertEqual(out.passedOver, [])
        let zipped = ImportSource.expand([try putZip("z.zip", [
            ("...And Then.txt", "1"), (".old/two.txt", "2"), (".old/three.txt", "3"), (".cache/blob", "x"),
        ])])
        XCTAssertEqual(zipped.files.map(\.name), ["...And Then.txt"])
        XCTAssertEqual(said(zipped), [".old": .hiddenFolder])
    }

    func test_aZipGivesItsFilesAndSkipsTheSameClutter() throws {
        let url = try putZip("drive.zip", [
            ("Stories/one.docx", "1"), ("__MACOSX/Stories/._one.docx", "x"), ("Stories/.DS_Store", "x"),
            ("Stories/~$one.docx", "x"), ("two.md", "2"), ("inner.zip", "x"), ("sheet.xlsx", "x"),
        ])
        let out = ImportSource.expand([url])
        XCTAssertEqual(out.files.map(\.name), ["one.docx", "two.md"])
        XCTAssertEqual(out.files.map(\.topLevel), [url, url])
        XCTAssertEqual(said(out), ["inner.zip": .zipInsideZip, "sheet.xlsx": .unknownType])
    }

    func test_aSymlinkInsideAZipIsSkippedWithoutAWord() throws {
        try put("src/real.txt")
        let src = dir.appendingPathComponent("src")
        try fm.createSymbolicLink(
            atPath: src.appendingPathComponent("link.txt").path, withDestinationPath: "real.txt")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.arguments = ["-qy", "../a.zip", "real.txt", "link.txt"]
        p.currentDirectoryURL = src
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let out = ImportSource.expand([dir.appendingPathComponent("a.zip")])
        XCTAssertEqual(out.files.map(\.name), ["real.txt"])
        XCTAssertEqual(out.passedOver, [])
    }

    func test_aZipInAFolderIsOpened() throws {
        try putZip("box/drive.zip", [("one.txt", "1")])
        let box = dir.appendingPathComponent("box")
        let out = ImportSource.expand([box])
        XCTAssertEqual(out.files.map(\.name), ["one.txt"])
        XCTAssertEqual(out.files.first?.topLevel, box)
    }

    func test_anEntryWithAnUnsafeNameIsSaidAndItsNeighboursRead() throws {
        let url = try putZip("a.zip", [("../escape.txt", "x"), ("ok.txt", "y")])
        let out = ImportSource.expand([url])
        XCTAssertEqual(out.files.map(\.name), ["ok.txt"])
        XCTAssertEqual(said(out), ["escape.txt": .unsafeName])
    }

    func test_aDamagedEntryIsSaidAndItsNeighboursRead() throws {
        let url = dir.appendingPathComponent("a.zip")
        var bytes = Data(try ZipArchive.encode([
            ZipArchive.Entry(path: "bad.txt", data: Data("first".utf8), compress: false),
            ZipArchive.Entry(path: "ok.txt", data: Data("second".utf8), compress: false),
        ]))
        let r = try XCTUnwrap(bytes.range(of: Data("first".utf8)))
        bytes[r.lowerBound] ^= 0x01
        try bytes.write(to: url)
        let out = ImportSource.expand([url])
        XCTAssertEqual(out.files.map(\.name), ["ok.txt"])
        XCTAssertEqual(said(out), ["bad.txt": .damaged])
    }

    func test_aZipPastTheCapOrNotAZipIsRefusedWithItsReason() throws {
        let big = try putZip("big.zip", [("a.txt", "0123456789")])
        let fake = try put("fake.zip")
        let out = ImportSource.expand([big, fake], maxZipBytes: 5)
        XCTAssertEqual(out.files, [])
        XCTAssertEqual(said(out), ["big.zip": .zipTooLarge, "fake.zip": .damaged])
    }

    func test_aMaughamProjectFolderIsRefused() throws {
        try put("Book/\(ProjectManifest.fileName)", "{}")
        try put("Book/chapter.md")
        try put("box/Inner/\(ProjectManifest.fileName)", "{}")
        try put("box/Inner/chapter.md")
        try put("box/loose.md")
        let zipped = try putZip("zipped.zip", [
            ("Zipped/\(ProjectManifest.fileName)", "{}"), ("Zipped/chapter.md", "x"), ("beside.txt", "y"),
        ])
        let out = ImportSource.expand(
            [dir.appendingPathComponent("Book"), dir.appendingPathComponent("box"), zipped])
        XCTAssertEqual(out.files.map(\.name), ["loose.md", "beside.txt"])
        XCTAssertEqual(said(out), ["Book": .maughamProject, "Inner": .maughamProject, "Zipped": .maughamProject])
        XCTAssertTrue(ImportPassedOver.Reason.maughamProject.message.contains("Open it instead"))
    }

    /// A package is one thing: its insides are never listed as documents.
    func test_aPackageIsOneThingOnDiskAndInAZip() throws {
        try put("box/Poem.pages/Index/inside.txt")
        try put("box/Novel.scriv/Files/inside.rtf")
        let zipped = try putZip("z.zip", [("Song.pages/Index/a.txt", "x"), ("Song.pages/preview.txt", "y")])
        let out = ImportSource.expand([dir.appendingPathComponent("box"), zipped])
        XCTAssertEqual(out.files.map(\.name), ["Poem.pages", "Song.pages"])
        XCTAssertEqual(out.files.map(\.data), [Data(), Data()])
        XCTAssertEqual(said(out), ["Novel.scriv": .unknownType])
    }

    func test_aMissingFileIsSaid() {
        let out = ImportSource.expand([dir.appendingPathComponent("gone.txt")])
        XCTAssertEqual(said(out), ["gone.txt": .damaged])
    }
}
