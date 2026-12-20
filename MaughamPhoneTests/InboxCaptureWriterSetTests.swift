import XCTest
@testable import MaughamCore
@testable import MaughamPhone

/// A sitting's pages land as one set (handwritten pages, plan 1 Task 3, D3):
/// every asset, then every row, then one seal. Read back through the Mac's own
/// reader, as `InboxCaptureWriterTests` does.
@MainActor
final class InboxCaptureWriterSetTests: XCTestCase {
    private struct Planted: Error {}

    private var identity: DeviceIdentity!
    private var root: URL!

    override func setUpWithError() throws {
        identity = .softwareForTesting()
        root = TestTemp.root
            .appendingPathComponent("inbox-set-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var manifestURL: URL {
        InboxManifest.inboxManifestURL(forDeviceSlug: identity.slug, in: root)
    }

    private var imagesDir: URL {
        root.appendingPathComponent(".maugham/inbox/images", isDirectory: true)
    }

    private func loadEntries() async throws -> [InboxEntry] {
        try await JSONLAppendStore<InboxEntry>(fileURL: manifestURL).load()
    }

    private func manifestLines() throws -> [Data] {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return [] }
        return try Data(contentsOf: manifestURL)
            .split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
    }

    private func assetNames() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: imagesDir.path)) ?? [])
    }

    private func makeWriter(now: @escaping @Sendable () -> Date = { Date() }) -> InboxCaptureWriter {
        InboxCaptureWriter(projectRoot: root, identity: identity, now: now)
    }

    private func pages(_ n: Int) -> [(data: Data, ext: String)] {
        (0..<n).map { (data: Data([0xFF, 0xD8, UInt8($0)]), ext: "jpg") }
    }

    func test_aSetLandsEveryAssetAndEveryRowUnderOneBatchAndOneSeal() async throws {
        let written = try await makeWriter().writeImageSet(pages(3), title: "Pages")

        XCTAssertEqual(written.count, 3)
        let batch = try XCTUnwrap(written.first?.batchId)
        for (i, entry) in written.enumerated() {
            XCTAssertEqual(entry.kind, .image)
            XCTAssertEqual(entry.batchId, batch)
            XCTAssertEqual(entry.pageIndex, i)
            XCTAssertEqual(entry.pageCount, 3)
            XCTAssertEqual(entry.sourceFilename, "\(entry.id).jpg")
            XCTAssertEqual(entry.title, "Pages")
            let asset = imagesDir.appendingPathComponent("\(entry.id).jpg")
            XCTAssertEqual(try Data(contentsOf: asset), Data([0xFF, 0xD8, UInt8(i)]))
        }

        let read = try await loadEntries()
        XCTAssertEqual(read.map(\.id), written.map(\.id), "the Mac reads the rows the phone wrote, in order")
        XCTAssertEqual(read.map(\.batchId), written.map(\.batchId))
        XCTAssertEqual(read.map(\.pageIndex), [0, 1, 2])
        XCTAssertEqual(read.map(\.pageCount), [3, 3, 3])
        XCTAssertEqual(read.map(\.sourceFilename), written.map(\.sourceFilename))

        let lines = try manifestLines()
        XCTAssertEqual(lines.count, 4, "three rows, then one seal")
        XCTAssertFalse(lines.prefix(3).contains(where: OpLogChain.isSealLine))
        let seal = try XCTUnwrap(OpLogChain.Seal.parse(lines[3]))
        XCTAssertTrue(seal.verifies())
        XCTAssertEqual(seal.head, OpLogChain.lineHash(lines[2]),
                       "the one seal signs the last row, and through the chain every row")
    }

    func test_aSetOfOneIsAnOrdinaryImageCapture() async throws {
        let written = try await makeWriter().writeImageSet(pages(1))

        XCTAssertEqual(written.count, 1)
        let entry = try XCTUnwrap(written.first)
        XCTAssertNil(entry.batchId)
        XCTAssertNil(entry.pageIndex)
        XCTAssertNil(entry.pageCount)
        let read = try await loadEntries()
        XCTAssertEqual(read.map(\.id), written.map(\.id))
        XCTAssertNil(read.first?.batchId)
        XCTAssertEqual(try manifestLines().count, 2, "a row and its seal")
    }

    func test_anEmptySetWritesNothing() async throws {
        let written = try await makeWriter().writeImageSet([])
        XCTAssertEqual(written, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifestURL.path))
    }

    func test_writtenAtIsStrictlyIncreasingWithinTheSet() async throws {
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let written = try await makeWriter(now: { fixed }).writeImageSet(pages(4))

        let stamps = try written.map { try XCTUnwrap($0.writtenAt) }
        for (earlier, later) in zip(stamps, stamps.dropFirst()) {
            XCTAssertGreaterThan(later, earlier, "each row is strictly later than the one before")
        }
        for entry in written {
            XCTAssertGreaterThan(try XCTUnwrap(entry.writtenAt), entry.createdAt)
        }
    }

    /// No row before every asset: the third photograph failing to write leaves
    /// the manifest without a single row of the set.
    func test_aFailingAssetWriteAppendsNoRow() async throws {
        var writer = makeWriter()
        writer.assetWriteFailpointForTesting = { index in
            if index == 2 { throw Planted() }
        }

        do {
            _ = try await writer.writeImageSet(pages(4))
            XCTFail("a failed asset must throw")
        } catch let failure as InboxCaptureWriter.SetSaveFailure {
            XCTAssertEqual(failure.saved, 0)
            XCTAssertEqual(failure.total, 4)
        }

        XCTAssertEqual(try manifestLines().count, 0, "no row names a page whose set did not land")
        XCTAssertEqual(assetNames().count, 2,
                       "the two photographs written first are M8-IN-007's orphans")
    }

    /// The rows land whole or not at all: a manifest that cannot be written
    /// throws, says nothing was saved, and leaves no row.
    func test_aFailingRowWriteLeavesNoRowAndSaysNothingWasSaved() async throws {
        // A directory where the manifest file should be: every write to it fails.
        try FileManager.default.createDirectory(at: manifestURL, withIntermediateDirectories: true)

        do {
            _ = try await makeWriter().writeImageSet(pages(3))
            XCTFail("a failed row write must throw")
        } catch let failure as InboxCaptureWriter.SetSaveFailure {
            XCTAssertEqual(failure.saved, 0)
            XCTAssertEqual(failure.total, 3)
            XCTAssertTrue(failure.errorDescription?.hasPrefix("None of the 3 pages were saved.") ?? false,
                          failure.errorDescription ?? "")
        }
        XCTAssertEqual(assetNames().count, 3, "every asset was written before any row was tried")
    }

    func test_theSentenceSaysWhatLanded() {
        typealias F = InboxCaptureWriter.SetSaveFailure
        XCTAssertEqual(F.sentence(saved: 3, total: 6), "3 of 6 pages were saved.")
        XCTAssertEqual(F.sentence(saved: 0, total: 6), "None of the 6 pages were saved.")
        XCTAssertEqual(F.sentence(saved: 0, total: 1), "The page was not saved.")
        XCTAssertTrue(F.sentence(saved: 6, total: 6).hasPrefix("All 6 pages were saved"))
    }

    /// F4: one photograph whose row landed and whose seal failed is SAVED —
    /// `saved: 1`, the "not yet signed" sentence — so the Scan Pages sheet
    /// takes it off its list and Save again cannot write it twice. Disable
    /// experiment: let `writeImage` throw the seal's error bare and `saved`
    /// reads 0.
    func test_aSinglePhotographLandedButUnsealedIsReportedSaved() async throws {
        var writer = makeWriter()
        writer.sealFailpointForTesting = { throw Planted() }

        do {
            _ = try await writer.writeImage(Data([0xFF, 0xD8, 1]), ext: "jpg")
            XCTFail("an unsealed capture says so")
        } catch {
            let report = PageSetBuilder.report(error)
            XCTAssertEqual(report.saved, 1, "the row landed")
            XCTAssertTrue(report.message.hasPrefix("The page was saved but not yet signed"), report.message)
        }
        XCTAssertEqual(try manifestLines().count, 1, "the row, and no seal")
        let landed = try await loadEntries()
        XCTAssertEqual(landed.count, 1)
    }

    /// The same through `writeImageSet`'s set-of-one branch, and the sheet's
    /// list: the landed page leaves it, so there is nothing left to save.
    func test_aSetOfOneLandedButUnsealedLeavesNothingToSaveAgain() async throws {
        var writer = makeWriter()
        writer.sealFailpointForTesting = { throw Planted() }
        var strip = PageStrip<Int>()
        strip.add([1])

        do {
            _ = try await writer.writeImageSet(pages(1))
            XCTFail("an unsealed capture says so")
        } catch {
            strip.removeSaved(PageSetBuilder.report(error).saved)
        }
        XCTAssertFalse(strip.canSave, "Save again would write the page twice")
        let landed = try await loadEntries()
        XCTAssertEqual(landed.count, 1)
    }

    /// A set whose rows landed and whose seal failed: every page saved, said.
    func test_aSetLandedButUnsealedIsReportedSaved() async throws {
        var writer = makeWriter()
        writer.sealFailpointForTesting = { throw Planted() }

        do {
            _ = try await writer.writeImageSet(pages(3))
            XCTFail("an unsealed set says so")
        } catch let failure as InboxCaptureWriter.SetSaveFailure {
            XCTAssertEqual(failure.saved, 3)
            XCTAssertEqual(failure.total, 3)
        }
        XCTAssertEqual(try manifestLines().count, 3, "three rows, no seal")
    }

    func test_theSentenceForOneUnsignedPage() {
        XCTAssertEqual(InboxCaptureWriter.SetSaveFailure.sentence(saved: 1, total: 1),
                       "The page was saved but not yet signed; your next capture signs it.")
    }
}
