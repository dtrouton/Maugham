import XCTest
@testable import MaughamCore
@testable import Maugham

/// **This Mac's identity-fallback counts** (`IdentityFallbackCounter`):
/// counts by reason only, in `.maugham/identity-fallbacks.<slug>.json`,
/// written in batches, read back across a reopen, an unreadable file read as
/// empty; and the words Project Settings ▸ Advanced shows for them.
@MainActor
final class IdentityFallbackCounterTests: XCTestCase {

    private let device = DeviceSlug.make(from: "counter-mac")
    private var root: URL!

    override func setUp() async throws {
        root = TestTemp.root.appendingPathComponent("counter-\(UUID().uuidString)")
    }

    private var file: URL { IdentityFallbackCounter.fileURL(projectRoot: root, device: device) }

    func test_theFileIsThisMacsOwnUnderMaugham() {
        XCTAssertEqual(file.lastPathComponent, "identity-fallbacks.\(device.raw).json")
        XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, ".maugham")
    }

    func test_notesCountByReasonAndAreNotWrittenPerNote() {
        let counter = IdentityFallbackCounter(projectRoot: root, device: device)
        counter.note(.noReport)
        counter.note(.noReport)
        counter.note(.inconsistent)
        XCTAssertEqual(counter.counts, ["noReport": 2, "inconsistent": 1])
        XCTAssertEqual(counter.total, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path),
                       "a note schedules a write; it does not write on every keystroke")
    }

    func test_aFlushWritesCountsOnlyAndAReopenReadsThem() throws {
        let counter = IdentityFallbackCounter(projectRoot: root, device: device)
        counter.note(.noReport)
        counter.note(.staleBaseline)
        counter.flush()
        let json = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(json, #"{"counts":{"noReport":1,"staleBaseline":1}}"#, "counts by reason, nothing else")
        XCTAssertEqual(IdentityFallbackCounter(projectRoot: root, device: device).counts,
                       ["noReport": 1, "staleBaseline": 1])
    }

    func test_theScheduledWriteLandsWithoutAFlush() async throws {
        let counter = IdentityFallbackCounter(projectRoot: root, device: device, writeDelay: .milliseconds(50))
        counter.note(.parserDisagrees)
        let deadline = Date().addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: file.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(IdentityFallbackCounter(projectRoot: root, device: device).counts, ["parserDisagrees": 1])
    }

    func test_anUnreadableFileReadsAsEmptyAndIsOverwrittenAtTheNextWrite() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let counter = IdentityFallbackCounter(projectRoot: root, device: device)
        XCTAssertEqual(counter.counts, [:])
        counter.note(.unsupportedAct)
        counter.flush()
        XCTAssertEqual(IdentityFallbackCounter(projectRoot: root, device: device).counts, ["unsupportedAct": 1])
    }

    func test_aReasonANewerBuildWroteIsKept() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"counts":{"fromTheFuture":4}}"#.utf8).write(to: file)
        let counter = IdentityFallbackCounter(projectRoot: root, device: device)
        counter.note(.noReport)
        counter.flush()
        XCTAssertEqual(IdentityFallbackCounter(projectRoot: root, device: device).counts,
                       ["fromTheFuture": 4, "noReport": 1])
    }

    // MARK: - Project Settings ▸ Advanced

    func test_advancedSaysTheTotalThenEachReasonInTheReasonsOrder() {
        let lines = ProjectSettingsSheet.identityFallbackLines(
            ["staleBaseline": 2, "noReport": 40, "fromTheFuture": 1])
        XCTAssertEqual(lines.total, "Identity fallbacks: 43")
        XCTAssertEqual(lines.reasons, ["noReport: 40", "staleBaseline: 2", "fromTheFuture: 1"])
        XCTAssertEqual(ProjectSettingsSheet.identityFallbackLines([:]).total, "Identity fallbacks: 0")
        XCTAssertEqual(ProjectSettingsSheet.identityFallbackLines([:]).reasons, [])
    }
}
