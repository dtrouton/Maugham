import XCTest
@testable import MaughamCore

/// Handwritten pages plan 2 Task 1 (D6): what Scribe knows about a notebook's
/// pages that is not the writer's words, one file per notebook. Losing it
/// costs the state, never a word.
final class NotebookRecordTests: XCTestCase {

    private let notebook = "res-0b0c0d0e"
    private let page = "res-1a2b3c4d"
    private let when = Date(timeIntervalSince1970: 1_797_000_000)

    private func fullRecord() -> NotebookRecord {
        var record = NotebookRecord()
        record.pages[page] = NotebookRecord.Page(
            state: .read,
            scribeHash: TranscriptionSections.contentHash(ofText: "One."),
            doubts: [NotebookRecord.Doubt(
                quote: "emergeng", reason: "the ending runs together",
                region: NotebookRecord.Region(x: 0.1, y: 0.2, width: 0.3, height: 0.04))],
            leftOut: [NotebookRecord.LeftOut(region: nil),
                      NotebookRecord.LeftOut(region: NotebookRecord.Region(x: 0, y: 0, width: 1, height: 0.1))],
            continuesFromPrevious: false,
            failure: nil,
            checkFailure: "the check's reply held no report",
            readAt: when)
        record.pages["res-2b3c4d5e"] = NotebookRecord.Page(state: .failed, failure: "The bridge was not running.")
        return record
    }

    func test_aRecordRoundTripsAtItsOwnPath() throws {
        let root = TestTemp.root
        let record = fullRecord()
        try NotebookRecord.write(record, forNotebook: notebook, in: root)
        XCTAssertEqual(try NotebookRecord.read(forNotebook: notebook, in: root), record)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".maugham/notebooks/\(notebook).json").path))
    }

    func test_aPageWithNoEntryIsUnread() {
        let record = NotebookRecord()
        XCTAssertEqual(record.page(page).state, .unread)
        XCTAssertEqual(record.page(page), NotebookRecord.Page())
    }

    /// A missing or unreadable record is "nothing read yet", never an error.
    func test_aMissingOrUnreadableRecordLoadsAsNothingReadYet() throws {
        let root = TestTemp.root
        XCTAssertEqual(NotebookRecord.load(forNotebook: notebook, in: root), NotebookRecord())
        let dir = root.appendingPathComponent(NotebookRecord.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("\(notebook).json"))
        XCTAssertEqual(NotebookRecord.load(forNotebook: notebook, in: root), NotebookRecord())
        XCTAssertEqual(NotebookRecord.load(forNotebook: "../escape", in: root), NotebookRecord())
    }

    /// A newer build's keys (plan 3's `confirmed_hash`) and values this build
    /// has never heard of read without costing what it does know.
    func test_unknownKeysAndValuesAreTolerated() throws {
        let root = TestTemp.root
        let dir = root.appendingPathComponent(NotebookRecord.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("""
            {"pages": {
              "\(page)": {"state": "read", "scribe_hash": "abc", "confirmed_hash": "abc",
                          "doubts": [{"quote": "q", "reason": "r"}], "something_new": [1, 2]},
              "res-2b3c4d5e": {"state": "being-confirmed", "failure": "x"},
              "res-3c4d5e6f": "not an object"
            }, "later": true}
            """.utf8).write(to: dir.appendingPathComponent("\(notebook).json"))
        let record = NotebookRecord.load(forNotebook: notebook, in: root)
        XCTAssertEqual(record.page(page).state, .read)
        XCTAssertEqual(record.page(page).scribeHash, "abc")
        XCTAssertEqual(record.page(page).doubts, [NotebookRecord.Doubt(quote: "q", reason: "r", region: nil)])
        XCTAssertEqual(record.page("res-2b3c4d5e").state, .unread, "an unknown state is not a read")
        XCTAssertEqual(record.page("res-2b3c4d5e").failure, "x")
        XCTAssertEqual(record.page("res-3c4d5e6f"), NotebookRecord.Page())
    }

    func test_aHostileNotebookIdIsRefused_andNothingIsWritten() throws {
        let root = TestTemp.root
        for hostile in ["../escape", "a/b", ".hidden", "x.y", ""] {
            XCTAssertThrowsError(try NotebookRecord.write(NotebookRecord(), forNotebook: hostile, in: root))
            XCTAssertThrowsError(try NotebookRecord.read(forNotebook: hostile, in: root))
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".maugham").path), "nothing was created")
    }

    func test_removeTakesOnlyTheNamedNotebooksRecord() throws {
        let root = TestTemp.root
        try NotebookRecord.write(fullRecord(), forNotebook: notebook, in: root)
        try NotebookRecord.write(NotebookRecord(), forNotebook: "res-sibling", in: root)
        NotebookRecord.remove(forItems: [notebook, "../escape"], in: root)
        XCTAssertNil(try NotebookRecord.read(forNotebook: notebook, in: root))
        XCTAssertNotNil(try NotebookRecord.read(forNotebook: "res-sibling", in: root))
    }

    /// A region outside the page is not a region: it reads as none.
    func test_aRegionOutsideThePageIsRefused() {
        XCTAssertNotNil(NotebookRecord.Region(validX: 0.5, y: 0.5, width: 0.5, height: 0.5))
        XCTAssertNil(NotebookRecord.Region(validX: -0.1, y: 0, width: 0.2, height: 0.2))
        XCTAssertNil(NotebookRecord.Region(validX: 0.6, y: 0, width: 0.5, height: 0.2))
        XCTAssertNil(NotebookRecord.Region(validX: 0, y: 0, width: 0, height: 0.2))
        XCTAssertNil(NotebookRecord.Region(validX: 0, y: 1.2, width: 0.1, height: 0.1))
    }
}
