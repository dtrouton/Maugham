import XCTest
@testable import MaughamCore
@testable import Maugham

/// The page oracle (`Support/PageOracle.swift`) on hand-written scripts: what
/// it calls clean, what it calls a loss (a typed version, or an opening
/// paragraph nobody typed in), and two pins of today's behaviour (RULING-68's
/// resurrection is clean; two edits to one paragraph lose one).
/// Measured 2026-12-04 (final fix wave): 2.9 s for the twenty-three tests
/// (per-test sum, run beside the property suite); the first
/// `XCTExpectFailure` sometimes costs a one-off 1.1-1.3 s, the rest
/// 0.02-0.15 s each.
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
        oracle.type(on: a, "Alpha.", "Alpha one.")
        oracle.type(on: b, "Beta.", "Beta two.")
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
        XCTAssertEqual(report.staleShown, 0, "\(report.staleTexts)")
        XCTAssertEqual(a.page().map(\.text), ["Alpha one.", "Beta two."])
    }

    func test_typingOnWhatYouSawIsNotALoss() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.type(on: a, "Alpha.", "Alpha one.")
        try await rig.exchange(a, b)
        oracle.type(on: b, "Alpha one.", "Alpha two.")
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
        XCTAssertEqual(report.staleShown, 0, "\(report.staleTexts)")
        XCTAssertEqual(a.page().map(\.text), ["Alpha two.", "Beta."])
    }

    func test_aDeleteThatSawTheWordsIsNotALoss() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.type(on: a, "Beta.", "Beta one.")
        try await rig.exchange(a, b)
        oracle.type(on: b, "\n\nBeta one.", "")
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
        XCTAssertEqual(report.staleShown, 0, "\(report.staleTexts)")
        XCTAssertEqual(a.page().map(\.text), ["Alpha."])
    }

    /// RULING-68: a delete that never saw the typing does not take it.
    func test_typingADeleterNeverSawComesBack() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.type(on: a, "Beta.", "Beta one.")
        try await a.flush()
        oracle.type(on: b, "\n\nBeta.", "")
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
        oracle.type(on: a, "Alpha.", "Alpha kept.")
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

    func test_aRepeatedTypedTextIsRefused() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.", "Gamma.")
        XCTExpectFailure("a second Gamma. would excuse the first's loss", options: Self.matching("typed texts must be unique")) {
            oracle.type(on: b, "Beta.", "Gamma.")
        }
        XCTExpectFailure("the book's opening text, typed again", options: Self.matching("typed texts must be unique")) {
            oracle.type(on: b, "Gamma.", "Alpha.")
        }
    }

    /// A move puts the moved paragraph's text on the page again; it is not a
    /// repeated typed text. (Through `SyncMac.type` an unchanged paragraph
    /// keeps its id, so nothing is typed at all; the oracle's exemption for a
    /// move whose ids change covers a product that re-mints instead.)
    func test_aMoveIsNotRefused() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.\n\nBeta.", "Beta.\n\nAlpha.")
        XCTAssertEqual(a.page().map(\.text), ["Beta.", "Alpha."])
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
    }

    func test_wrappingAMergeIsRefused() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        try await a.flush()
        try a.send(to: b)
        XCTExpectFailure("a merge is not a writer's act", options: Self.matching("not a writer's act"))
        try await oracle.asyncWriterAct(on: b) { try await b.merge() }
        XCTAssertEqual(b.page().map(\.text), ["Alpha one.", "Beta."])
    }

    func test_screensThatHaveNotSyncedDisagree() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        try await a.flush()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [
            PageOracle.Violation(kind: .screensDisagree, mac: "mac-b", text: "", act: -1),
        ])
    }

    /// Typing not yet flushed is on the screen and not in the folder.
    func test_unflushedTypingIsAFolderDisagreement() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [
            PageOracle.Violation(kind: .folderDisagrees, mac: "mac-a", text: "", act: -1),
            PageOracle.Violation(kind: .screensDisagree, mac: "mac-b", text: "", act: -1),
        ])
    }

    /// A text on the page that no watched writer typed is shown more often
    /// than it was typed; the opening text it replaced, unseen, left the page.
    func test_aTextNoWatchedWriterTypedCountsAsShownTwice() async throws {
        let rig = try await book()
        let b = rig.macs[1]
        var oracle = PageOracle()
        oracle.begin(rig)
        b.type("Beta.", "Beta stray.")   // unwatched, on purpose
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [
            PageOracle.Violation(kind: .leftThePage, mac: "opening", text: "Beta.", act: -1),
        ])
        XCTAssertEqual(report.shownTwice, 1)
    }

    /// An opening paragraph nobody typed in is the writer's words too: an
    /// unwatched hand deleting it is a loss.
    func test_anOpeningParagraphThatVanishesUnseenIsReported() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        a.type("\n\nBeta.", "")   // unwatched, on purpose
        try await rig.settle()
        XCTAssertEqual(a.page().map(\.text), ["Alpha."])
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [
            PageOracle.Violation(kind: .leftThePage, mac: "opening", text: "Beta.", act: -1),
        ])
    }

    /// The same delete, by a watched writer who saw it: not a loss.
    func test_aWatchedDeleteOfAnOpeningParagraphIsNotALoss() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        oracle.type(on: a, "\n\nBeta.", "")
        try await rig.settle()
        XCTAssertEqual(a.page().map(\.text), ["Alpha."])
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
    }

    /// An opening text the book holds twice must stand twice: one copy gone
    /// unseen is one loss.
    func test_aMissingCopyOfARepeatedOpeningTextIsReported() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nRefrain.\n\nBeta.\n\nRefrain.", prefix: "PageOracle")
        self.rig = rig
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        a.type("Beta.\n\nRefrain.", "Beta.")   // unwatched, on purpose
        try await rig.settle()
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Refrain.", "Beta."])
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [
            PageOracle.Violation(kind: .leftThePage, mac: "opening", text: "Refrain.", act: -1),
        ])
    }

    /// A rewind puts the opening text back: not refused as a repeat.
    func test_aRewindRestoringAnEarlierTextIsNotRefused() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        let early = try await tip(a)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        try await a.flush()
        try await oracle.asyncWriterAct(on: a, restoring: true) {
            _ = try await a.doc.restoreToOp(opId: early)
        }
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta."])
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
    }

    /// After the rewind, "Alpha." no longer stands excused by the act that
    /// once replaced it: an unwatched hand taking it off is reported, and
    /// attributed to the rewind.
    func test_aLossAfterARewindIsReported() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.begin(rig)
        let early = try await tip(a)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        try await a.flush()
        try await oracle.asyncWriterAct(on: a, restoring: true) {
            _ = try await a.doc.restoreToOp(opId: early)
        }
        try await rig.settle()
        b.type("Alpha.", "Alpha gone.")   // unwatched: no writer saw it go
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [
            PageOracle.Violation(kind: .leftThePage, mac: "mac-a", text: "Alpha.", act: 1),
        ])
    }

    /// An unsynced screen still showing a replaced text does not withdraw the
    /// excuse: only what an act puts on the page does.
    func test_aStaleScreenKeepsAnotherWritersExcuse() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        try await rig.exchange(a, b)
        oracle.type(on: b, "Alpha one.", "Alpha two.")
        oracle.type(on: a, "Beta.", "Beta one.")   // A still shows "Alpha one."
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(a.page().map(\.text), ["Alpha two.", "Beta one."])
    }

    /// A "restore" that leaves its text beside an untouched copy is refused.
    func test_aRestoreThatLeavesItsTextTwiceIsRefused() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        XCTExpectFailure("two Alpha. paragraphs", options: Self.matching("a restore may not leave its text on the page twice"))
        await oracle.asyncWriterAct(on: a, restoring: true) { a.type("Beta.", "Alpha.") }
    }

    /// A rewind of an opening text, and nothing after it: the text is on the
    /// page once, and allowed once.
    func test_aRestoredOpeningTextIsNotShownTwice() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        let early = try await tip(a)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        try await a.flush()
        try await oracle.asyncWriterAct(on: a, restoring: true) {
            _ = try await a.doc.restoreToOp(opId: early)
        }
        try await rig.settle()
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
    }

    /// After that rewind, an unwatched hand copies the opening text into a
    /// second paragraph: the duplicate is counted (the restore's record does
    /// not raise what the opening text is allowed).
    func test_aDuplicateOfARestoredOpeningTextIsShownTwice() async throws {
        let rig = try await book()
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle()
        oracle.begin(rig)
        let early = try await tip(a)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        try await a.flush()
        try await oracle.asyncWriterAct(on: a, restoring: true) {
            _ = try await a.doc.restoreToOp(opId: early)
        }
        try await rig.settle()
        b.type("Beta.", "Alpha.")   // unwatched, on purpose
        try await rig.settle()
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Alpha."])
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.shownTwice, 1)
    }

    /// A replaced version back on the page beside its successor, put there
    /// by no watched act: counted as stale, not as shown twice.
    func test_aReplacedVersionBackOnThePageIsStale() async throws {
        let rig = try await book()
        let a = rig.macs[0]
        var oracle = PageOracle()
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.", "Alpha one.")
        a.type("Alpha one.", "Alpha one.\n\nAlpha.")   // unwatched, on purpose
        try await rig.settle()
        XCTAssertEqual(a.page().map(\.text), ["Alpha one.", "Alpha.", "Beta."])
        let report = try await oracle.check(rig)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.shownTwice, 0)
        XCTAssertEqual(report.staleShown, 1)
        XCTAssertEqual(report.staleTexts, ["Alpha."])
    }

    private func tip(_ mac: SyncMac) async throws -> String {
        try await mac.flush()
        let last = try await mac.doc.opLog().last?.opId
        return try XCTUnwrap(last)
    }

    private static func matching(_ phrase: String) -> XCTExpectedFailure.Options {
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { $0.compactDescription.contains(phrase) }
        return options
    }

    /// A and B each edit Alpha unsynced, both flush, the rig settles.
    private func twoEdits(_ rig: SyncRig, _ oracle: inout PageOracle) async throws {
        let (a, b) = (rig.macs[0], rig.macs[1])
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.", "Alpha from A.")
        oracle.type(on: b, "Alpha.", "Alpha from B.")
        try await a.flush()
        try await b.flush()
        try await rig.settle()
    }
}
