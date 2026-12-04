import XCTest
@testable import MaughamCore
@testable import Maugham

/// The shared sync rig itself (`Support/SyncRig.swift`).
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
}
