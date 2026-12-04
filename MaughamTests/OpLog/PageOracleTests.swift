import XCTest
@testable import MaughamCore
@testable import Maugham

/// The page oracle (`Support/PageOracle.swift`) on hand-written scripts: what
/// it calls clean, what it calls a loss, and two pins of today's behaviour
/// (RULING-68's resurrection is clean; two edits to one paragraph lose one).
/// Measured 2026-12-04: 0.3 s for the seven tests alone, about 1.0 s
/// inside the parallel fast loop (each 0.06-0.19 s).
@MainActor
final class PageOracleTests: XCTestCase {

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    private func book() async throws -> SyncRig {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "PageOracle")
        self.rig = rig
        return rig
    }

    func test_twoWritersInDifferentParagraphsLoseNothing() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.writerAct(on: a) { a.type("Alpha.", "Alpha one.") }
        oracle.writerAct(on: b) { b.type("Beta.", "Beta two.") }
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
        XCTAssertEqual(a.page().map(\.text), ["Alpha one.", "Beta two."])
    }

    func test_typingOnWhatYouSawIsNotALoss() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.writerAct(on: a) { a.type("Alpha.", "Alpha one.") }
        try await rig.exchange(a, b)
        oracle.writerAct(on: b) { b.type("Alpha one.", "Alpha two.") }
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
        XCTAssertEqual(a.page().map(\.text), ["Alpha two.", "Beta."])
    }

    func test_aDeleteThatSawTheWordsIsNotALoss() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.writerAct(on: a) { a.type("Beta.", "Beta one.") }
        try await rig.exchange(a, b)
        oracle.writerAct(on: b) { b.type("\n\nBeta one.", "") }
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
        XCTAssertEqual(a.page().map(\.text), ["Alpha."])
    }

    /// RULING-68: a delete that never saw the typing does not take it.
    func test_typingADeleterNeverSawComesBack() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.writerAct(on: a) { a.type("Beta.", "Beta one.") }
        try await a.flush()
        oracle.writerAct(on: b) { b.type("\n\nBeta.", "") }
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
        XCTAssertTrue(a.page().map(\.text).contains("Beta one."), "\(a.page())")
    }

    /// Today's behaviour, the loss RULING-70 is about: two Macs edit one
    /// paragraph unsynced, one version wins and the other leaves the page.
    func test_twoEditsToOneParagraphAreReported() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        try await twoEdits(rig, &oracle)
        let report = try await oracle.check(rig)
        let page = a.page().map(\.text)
        let lost = ["Alpha from A.", "Alpha from B."].filter { !page.contains($0) }
        XCTAssertEqual(lost.count, 1, "page: \(page)")
        XCTAssertEqual(report.violations.count, 1, "\(report.violations)")
        XCTAssertEqual(report.violations.first?.kind, .leftThePage)
        XCTAssertEqual(report.violations.first?.text, lost.first)
        XCTAssertEqual(report.violations.first?.mac, lost.first == "Alpha from A." ? a.device : b.device)
    }

    func test_aPlantedLossIsReported() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.writerAct(on: a) { a.type("Alpha.", "Alpha kept.") }
        oracle.plantTyped("Never on any page.", mac: "mac-a")
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [
            PageOracle.Violation(kind: .leftThePage, mac: "mac-a", text: "Never on any page.", act: -1),
        ])
    }

    func test_aNoteAccountsForAReplacedVersion() async throws {
        let rig = try await book()
        let versions = ["Alpha from A.", "Alpha from B."]
        var oracle = PageOracle(shownByNote: { mac in
            let page = mac.page().map(\.text)
            return versions.filter { !page.contains($0) }
        })
        try await twoEdits(rig, &oracle)
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
    }

    /// A and B each edit Alpha unsynced, both flush, the rig settles.
    private func twoEdits(_ rig: SyncRig, _ oracle: inout PageOracle) async throws {
        let (a, b) = (rig.macs[0], rig.macs[1])
        oracle.writerAct(on: a) { a.type("Alpha.", "Alpha from A.") }
        oracle.writerAct(on: b) { b.type("Alpha.", "Alpha from B.") }
        try await a.flush()
        try await b.flush()
        try await rig.settle()
    }
}
