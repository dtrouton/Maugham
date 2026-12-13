import XCTest
@testable import MaughamCore
@testable import Maugham

/// **Two identical edits crossing between two Macs** (recorded, not guessed,
/// plan 1 Task 10 fix round 1, I1). A saves its Beta edit and leaves Gamma
/// unsaved; C saves its Gamma edit and leaves Beta unsaved; the words are the
/// same on both. Confirmed on main 0071d65b by running the repro, 2026-12-13:
/// both Macs show "Beta, again." twice, with no note.
///
/// The cause is the whole-text fallback (`RenderFilter.restorePairs`): C's
/// whole-text write turns "Beta." into "Beta, again." while its Gamma reads
/// "Gamma, again.". "Beta, again." is short, so it reaches the character-
/// bigram tier, which reuses an id only when the best candidate scores at
/// least 0.6 AND leads the second by 0.1 (the matcher's margin rule); old
/// "Beta." and the current "Gamma, again." are too close, so it mints fresh.
/// C's line then removes Beta's id, witnessed by the bootstrap; A's edit of
/// that id is newer than the witness, so the paragraph comes back
/// (RULING-68) beside C's new one, and no words left a page, so no note.
///
/// Typed in the editor, each edit is reported to the door, which keeps
/// Beta's id: the milestone's evidence is the first test, which passes. The
/// control is the same acts as unreported whole-text writes, which still
/// reach the fallback (counted, `IdentityFallback.Reason.noReport`).
@MainActor
final class CrossingIdenticalEditsTests: XCTestCase {

    private static let book = "Alpha.\n\nBeta.\n\nGamma.\n\nDelta."

    /// The writer types `words` before the full stop of the paragraph that
    /// reads `paragraph`, as the editor reports it to the door.
    private func typeBeforeTheStop(_ mac: SyncMac, _ paragraph: String, _ words: String) throws {
        let text = mac.doc.displayText
        let range = try XCTUnwrap(text.range(of: paragraph), "premise: \(paragraph) on \(mac.device)")
        let stop = text.utf16.distance(from: text.utf16.startIndex, to: range.upperBound.samePosition(in: text.utf16)!) - 1
        let after = (text as NSString).replacingCharacters(in: NSRange(location: stop, length: 0), with: words)
        mac.edit([CommittedEdit(range: stop..<stop, replacement: words, act: .typing)], to: after)
        XCTAssertNotNil(mac.doc.lastIdentityOutcome, "the door chose the identities (\(mac.device) \(paragraph))")
    }

    private func settled(_ rig: SyncRig) async throws -> [String: (page: [String], notes: Int)] {
        try await rig.settle()
        var out: [String: (page: [String], notes: Int)] = [:]
        for mac in rig.macs { out[mac.device] = (mac.page().map(\.text), mac.doc.maughamNotes().count) }
        await rig.closeAll()
        return out
    }

    func test_crossingIdenticalEditsThroughTheDoor_showEachParagraphOnce() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: "CrossingDoor")
        let (a, c) = (rig.macs[0], rig.macs[1])
        let ids = a.page().map(\.id)
        try typeBeforeTheStop(a, "Beta.", ", again")
        try await a.flush()
        try typeBeforeTheStop(a, "Gamma.", ", again")
        try typeBeforeTheStop(c, "Gamma.", ", again")
        try await c.flush()
        try typeBeforeTheStop(c, "Beta.", ", again")
        try await rig.settle()
        for mac in [a, c] {
            XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta, again.", "Gamma, again.", "Delta."],
                           "\(mac.device): each paragraph once")
            XCTAssertEqual(mac.page().map(\.id), ids, "\(mac.device): each paragraph keeps its id")
            XCTAssertEqual(mac.doc.maughamNotes().count, 0, "\(mac.device): no two edits met, so no note")
        }
        await rig.closeAll()
    }

    /// The same acts as unreported whole-text writes (`SyncMac.type`): the
    /// fallback's duplicate, today, pinned so a change is noticed.
    func test_control_crossingIdenticalWholeTextWrites_reachTheFallbacksDuplicate() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: "CrossingFallback")
        let (a, c) = (rig.macs[0], rig.macs[1])
        a.type("Beta.", "Beta, again.")
        try await a.flush()
        a.type("Gamma.", "Gamma, again.")
        c.type("Gamma.", "Gamma, again.")
        try await c.flush()
        c.type("Beta.", "Beta, again.")
        let pages = try await settled(rig)
        XCTExpectFailure(
            "The whole-text fallback's duplicate (confirmed on main 0071d65b): \"Beta, again.\" reaches the "
                + "character-bigram tier, whose margin rule (best ≥ 0.6 and 0.1 ahead of the second) "
                + "finds old \"Beta.\" and current \"Gamma, again.\" too close and mints fresh; A's newer edit "
                + "of the old id brings it back (RULING-68). Only an unreported write reaches it.",
            strict: true)
        for (device, settled) in pages {
            XCTAssertEqual(settled.page, ["Alpha.", "Beta, again.", "Gamma, again.", "Delta."],
                           "\(device): each paragraph once (notes: \(settled.notes))")
        }
    }
}
