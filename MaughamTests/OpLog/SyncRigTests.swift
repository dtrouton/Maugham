import XCTest
@testable import MaughamCore
@testable import Maugham

/// The shared sync rig itself (`Support/SyncRig.swift`).
/// Suite time: measured about 0.17 s for the three tests.
@MainActor
final class SyncRigTests: XCTestCase {

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    func test_settleReachesAFixedPointAndEveryScreenAndFolderAgree() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", macs: 3, prefix: "SyncRig")
        self.rig = rig
        rig.macs[0].type("Alpha.", "Alpha one.")
        rig.macs[1].type("Beta.", "Beta two.")
        try await rig.settle()
        let pages = rig.macs.map { $0.page().map(\.text) }
        XCTAssertEqual(pages[0], ["Alpha one.", "Beta two."])
        XCTAssertEqual(pages[1], pages[0]); XCTAssertEqual(pages[2], pages[0])
        for mac in rig.macs {
            let logged = try await mac.logged()
            XCTAssertEqual(logged, "Alpha one.\n\nBeta two.")
        }
        let before = pages
        try await rig.settle()   // a second pass changes nothing
        XCTAssertEqual(rig.macs.map { $0.page().map(\.text) }, before)
    }

    func test_crashRecoversPendingTyping() async throws {
        let rig = try await SyncRig.book("Alpha.", prefix: "SyncRigCrash")
        self.rig = rig
        rig.macs[0].type("Alpha.", "Alpha typed.")
        try await rig.macs[0].doc.performAutosave()   // mirrors the pending file
        try await rig.macs[0].crash()
        XCTAssertEqual(rig.macs[0].page().map(\.text), ["Alpha typed."])
    }

    /// `settle` waits for the logs as well as the pages: a note changes no
    /// page, yet every Mac must end holding the same op-log files, same sizes.
    func test_settleLeavesEveryMacHoldingTheSameLogFiles() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", macs: 3, prefix: "SyncRigLogs")
        self.rig = rig
        let pid = try XCTUnwrap(rig.macs[1].doc.sequence.first)
        _ = try await rig.macs[1].doc.addAnnotation(
            kind: .comment, paragraphId: pid, body: "a page-neutral note")
        rig.macs[2].type("Beta.", "Beta typed.")
        try await rig.settle()
        let files = rig.macs.map { $0.opLogFiles().map { "\($0.name):\($0.size)" } }
        XCTAssertEqual(files[1], files[0])
        XCTAssertEqual(files[2], files[0])
    }
}
