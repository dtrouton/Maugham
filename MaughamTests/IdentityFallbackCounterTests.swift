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
        root = TestTemp.root.appendingPathComponent("Counter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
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

    // MARK: - Finding a project's counter (fix round 2)

    /// A close, then a reopen: the session let go of its counter with a
    /// write still scheduled, and the new counter must not read the file
    /// before that write and then overwrite it.
    func test_aReopenKeepsTheCountsTheClosedSessionHadNotWritten() {
        do {
            let closing = IdentityFallbackCounter(projectRoot: root, device: device, writeDelay: .seconds(60))
            closing.note(.noReport)
            closing.note(.inconsistent)
        }
        let reopened = IdentityFallbackCounter(projectRoot: root, device: device)
        XCTAssertEqual(reopened.counts, ["noReport": 1, "inconsistent": 1])
        reopened.note(.noReport)
        reopened.flush()
        XCTAssertEqual(IdentityFallbackCounter(projectRoot: root, device: device).counts,
                       ["noReport": 2, "inconsistent": 1])
    }

    /// A counter that a newer one replaced hands its later notes on, so its
    /// stale total never overwrites the file.
    func test_aReplacedCounterHandsItsLaterNotesOn() {
        let old = IdentityFallbackCounter(projectRoot: root, device: device)
        old.note(.noReport)
        let new = IdentityFallbackCounter(projectRoot: root, device: device)
        old.note(.staleBaseline)
        old.flush()
        new.flush()
        XCTAssertEqual(new.counts, ["noReport": 1, "staleBaseline": 1])
        XCTAssertEqual(IdentityFallbackCounter(projectRoot: root, device: device).counts,
                       ["noReport": 1, "staleBaseline": 1])
    }

    func test_theKeyIsTheFolderWhateverPathReachesIt() throws {
        let key = IdentityFallbackCounter.projectKey(for: root)
        XCTAssertEqual(IdentityFallbackCounter.projectKey(for: root.appendingPathComponent("")), key, "a trailing slash")
        let link = TestTemp.root.appendingPathComponent("counter-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        XCTAssertEqual(IdentityFallbackCounter.projectKey(for: link), key, "a symlink")
        let otherCase = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent.lowercased())
        guard FileManager.default.fileExists(atPath: otherCase.path) else {
            throw XCTSkip("this volume is case-sensitive")
        }
        XCTAssertEqual(IdentityFallbackCounter.projectKey(for: otherCase), key, "another case on a case-insensitive volume")
        let counter = IdentityFallbackCounter(projectRoot: root, device: device)
        XCTAssertTrue(IdentityFallbackCounter.counter(forProjectKey: IdentityFallbackCounter.projectKey(for: otherCase))
                      === counter)
    }

    /// A key computed before the project moved still finds its counter, and
    /// the counter writes into the folder where it now is, never re-creating
    /// the old one.
    func test_aProjectMovedWhileOpenIsStillCountedWhereItNowIs() throws {
        let counter = IdentityFallbackCounter(projectRoot: root, device: device)
        let key = IdentityFallbackCounter.projectKey(for: root)
        let moved = TestTemp.root.appendingPathComponent("Moved-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: root, to: moved)
        let found = try XCTUnwrap(IdentityFallbackCounter.counter(forProjectKey: key))
        XCTAssertTrue(found === counter)
        found.note(.noReport)
        found.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "the old folder is not re-created")
        XCTAssertEqual(IdentityFallbackCounter(projectRoot: moved, device: device).counts, ["noReport": 1])
    }

    /// A miss is never silent: the first for a key writes one log line, and
    /// later misses for it write none.
    func test_aFallbackNoProjectCountsIsLoggedOncePerFolder() {
        let before = IdentityFallbackCounter.uncountedLogLinesForTesting
        let nowhere = "path:/nowhere-\(UUID().uuidString)"
        XCTAssertNil(IdentityFallbackCounter.counter(forProjectKey: nowhere))
        XCTAssertNil(IdentityFallbackCounter.counter(forProjectKey: nowhere))
        XCTAssertEqual(IdentityFallbackCounter.uncountedLogLinesForTesting, before + 1)
        _ = IdentityFallbackCounter.counter(forProjectKey: "path:/elsewhere-\(UUID().uuidString)")
        XCTAssertEqual(IdentityFallbackCounter.uncountedLogLinesForTesting, before + 2)
    }

    /// Registration prunes the entries whose counters are gone.
    func test_registrationPrunesDeadEntries() throws {
        var deadKeys: [String] = []
        for _ in 0..<3 {
            let other = TestTemp.root.appendingPathComponent("counter-dead-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            _ = IdentityFallbackCounter(projectRoot: other, device: device)   // nothing holds it
            deadKeys.append(IdentityFallbackCounter.projectKey(for: other))
        }
        XCTAssertTrue(IdentityFallbackCounter.registryHoldsEntryForTesting(deadKeys[2]),
                      "premise: the last dead entry is still there until the next registration")
        let survivor = IdentityFallbackCounter(projectRoot: root, device: device)
        for key in deadKeys {
            XCTAssertFalse(IdentityFallbackCounter.registryHoldsEntryForTesting(key))
        }
        XCTAssertTrue(IdentityFallbackCounter.counter(forProjectKey: IdentityFallbackCounter.projectKey(for: root))
                      === survivor)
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
