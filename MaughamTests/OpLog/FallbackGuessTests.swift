import XCTest
@testable import MaughamCore
@testable import Maugham

/// **The fallback marks its guesses** (recorded, not guessed, plan 2a Task
/// 7; Denver D4; M9-OL-058). A delivery the words decided
/// (`RenderFilter.restorePairs`, a counted fallback) marks guesses only when
/// it both left an id out and minted or paired one by likeness: then each
/// such id is `guessed`, and each id it left out a guessed removal, `into`
/// the nearest of them by the matcher's score. A delivery that only deletes,
/// or pairs everything exactly (a drag in the editor), marks nothing: a mark
/// turns earlier notes Stale and can make Accept refuse (closing review 1.2).
/// The marks ride the next burst, are dropped for an id that returns before
/// it, and survive a crash in the pending file.
@MainActor
final class FallbackGuessTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private var rigs: [SyncRig] = []

    override func tearDown() async throws {
        for rig in rigs { await rig.closeAll() }
        rigs = []
    }

    private func rig(_ md: String, _ prefix: String) async throws -> SyncMac {
        let rig = try await SyncRig.book(md, macs: 1, prefix: prefix)
        rigs.append(rig)
        return rig.macs[0]
    }

    private func ops(_ mac: SyncMac) async throws -> [Op] {
        try await OpLogStore(projectURL: mac.dir).load(docId: mac.doc.docId)
    }

    /// Every guess mark the log holds: ids marked guessed, and guessed removals.
    private func marks(_ mac: SyncMac) async throws -> (guessed: [String], removals: [Op.Removal]) {
        let log = try await ops(mac)
        return (log.flatMap { $0.guessed ?? [] }, log.flatMap { ($0.removed ?? []).filter(\.isGuess) })
    }

    // MARK: - Nothing marked

    /// A whole-text write that only deletes a paragraph: every other one
    /// pairs exactly, so the fallback guessed nothing and marks nothing.
    func test_aFallbackThatOnlyDeletesWritesNoMark() async throws {
        let mac = try await rig("Alpha.\n\nBeta.\n\nGamma.", "GuessDeleteOnly")
        let beta = mac.page()[1].id
        mac.type("Beta.\n\n", "")
        XCTAssertNil(mac.doc.lastIdentityOutcome, "premise: the words decided")
        try await mac.flush()
        let log = try await ops(mac)
        XCTAssertTrue(log.contains { ($0.removed ?? []).contains { $0.paragraphId == beta } }, "premise: Beta removed")
        let found = try await marks(mac)
        XCTAssertEqual(found.guessed, [], "no guessed id")
        XCTAssertEqual(found.removals, [], "no guessed removal")
    }

    /// A drag-move in the editor, as the editor delivers it: the drop (a
    /// copy of Beta after Gamma) and, at the session's end, the source's
    /// deletion, each an `unsupportedAct` fallback, saved between. The drop
    /// mints and leaves nothing out; the deletion pairs every paragraph
    /// exactly. Neither marks a guess, so no note on the page turns Stale.
    func test_aDragShapedFallbackWritesNoMark() async throws {
        let mac = try await rig("Alpha.\n\nBeta.\n\nGamma.", "GuessDrag")
        let ids = mac.page().map(\.id)
        let note = try await mac.doc.addAnnotation(kind: .comment, paragraphId: ids[2], body: "on Gamma")
        mac.doc.noteEditIdentity(.unreportableEdit)
        mac.doc.setFullText("Alpha.\n\nBeta.\n\nGamma.\n\nBeta.")
        XCTAssertNil(mac.doc.lastIdentityOutcome, "premise: the drop fell back")
        try await mac.flush()
        mac.doc.noteEditIdentity(.unreportableEdit)
        mac.doc.setFullText("Alpha.\n\nGamma.\n\nBeta.")
        XCTAssertNil(mac.doc.lastIdentityOutcome, "premise: the source's deletion fell back")
        try await mac.flush()
        XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Gamma.", "Beta."], "premise: moved")
        let found = try await marks(mac)
        XCTAssertEqual(found.guessed, [], "a drag marks no guessed id")
        XCTAssertEqual(found.removals, [], "a drag marks no guessed removal")
        let n = try XCTUnwrap(mac.doc.annotations(filter: .init(statuses: nil)).first { $0.id == note })
        XCTAssertNotEqual(n.staleReason, .guessed, "the note on Gamma is not made Stale by a guess")
    }

    // MARK: - Marked

    /// A whole-text write that rewrites Gamma and takes Beta out: Gamma's
    /// id is paired by likeness and Beta's left out, so the line marks Gamma
    /// guessed and Beta a guessed removal into Gamma. A note on Gamma reads
    /// Stale "guessed"; a note on Beta goes with its likely successor, open,
    /// on the open Mac and cold.
    func test_aFallbackThatLeavesAnIdOutAndPairsByLikenessMarksItsGuesses() async throws {
        let mac = try await rig("Alpha.\n\nBeta is the second paragraph here.\n\nGamma is the third paragraph of these.",
                                "GuessLikeness")
        let ids = mac.page().map(\.id)
        let onGamma = try await mac.doc.addAnnotation(kind: .comment, paragraphId: ids[2], body: "on Gamma")
        let onBeta = try await mac.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        mac.doc.setFullText("Alpha.\n\nGamma is the third paragraph of these, rewritten.")
        XCTAssertNil(mac.doc.lastIdentityOutcome, "premise: the words decided")
        XCTAssertEqual(mac.page().map(\.id), [ids[0], ids[2]], "premise: Gamma paired by likeness")
        try await mac.flush()
        let found = try await marks(mac)
        XCTAssertEqual(found.guessed, [ids[2]], "Gamma, paired by likeness, is guessed")
        XCTAssertEqual(found.removals.map(\.paragraphId), [ids[1]], "Beta, left out, is a guessed removal")
        XCTAssertEqual(found.removals.map(\.into), [ids[2]], "into its nearest guess")
        let log = try await ops(mac)
        let cold = AnnotationAggregation.allAnnotations(ops: log)
        for (place, notes) in [("open", mac.doc.annotations(filter: .init(statuses: nil))), ("cold", cold)] {
            let gamma = try XCTUnwrap(notes.first { $0.id == onGamma }, place)
            XCTAssertEqual(gamma.staleReason, .guessed, "\(place): the note on a guessed paragraph says so")
            let beta = try XCTUnwrap(notes.first { $0.id == onBeta }, place)
            XCTAssertEqual(beta.paragraphId, ids[2], "\(place): Beta's note goes with its likely successor")
            XCTAssertEqual(beta.status, .open, "\(place): never archived")
        }
    }

    /// The marks survive a crash in the pending file: the recovery burst
    /// writes them as the burst would have.
    func test_theMarksSurviveACrash() async throws {
        let mac = try await rig("Alpha.\n\nBeta is the second paragraph here.\n\nGamma is the third paragraph of these.",
                                "GuessCrash")
        let ids = mac.page().map(\.id)
        mac.doc.setFullText("Alpha.\n\nGamma is the third paragraph of these, rewritten.")
        try await mac.doc.performAutosave()
        try await mac.crash()
        let found = try await marks(mac)
        XCTAssertEqual(found.guessed, [ids[2]], "recovered: Gamma guessed")
        XCTAssertEqual(found.removals.map(\.paragraphId), [ids[1]], "recovered: Beta a guessed removal")
    }

    /// A left-out id that comes back before the flush (the writer's ⌘Z of
    /// the write, through the door) is no guessed removal, and the guess it
    /// came with marks nothing either (closeout review, Minor 2): no
    /// `guessed` on Gamma, and Gamma's note is not Stale "guessed", before
    /// the flush or after it.
    func test_anIdThatReturnsBeforeTheFlushIsNoGuessedRemoval() async throws {
        let mac = try await rig("Alpha.\n\nBeta is the second paragraph here.\n\nGamma is the third paragraph of these.",
                                "GuessReturn")
        let ids = mac.page().map(\.id)
        let onGamma = try await mac.doc.addAnnotation(kind: .comment, paragraphId: ids[2], body: "on Gamma")
        mac.doc.setFullText("Alpha.\n\nGamma is the third paragraph of these, rewritten.")
        XCTAssertTrue(mac.doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta is the second paragraph here."),
                      "premise: Beta back as itself")
        let before = try XCTUnwrap(mac.doc.annotations(filter: .init(statuses: nil)).first { $0.id == onGamma })
        XCTAssertNotEqual(before.staleReason, .guessed, "unflushed: the undone guess makes Gamma's note no Stale")
        try await mac.flush()
        let found = try await marks(mac)
        XCTAssertEqual(found.removals, [], "Beta is back: no guessed removal")
        XCTAssertEqual(found.guessed, [], "the guess was undone: no `guessed` mark on Gamma")
        let log = try await ops(mac)
        for (place, notes) in [("open", mac.doc.annotations(filter: .init(statuses: nil))),
                               ("cold", AnnotationAggregation.allAnnotations(ops: log))] {
            let n = try XCTUnwrap(notes.first { $0.id == onGamma }, place)
            XCTAssertNotEqual(n.staleReason, .guessed, "\(place): Gamma's note is not Stale for an undone guess")
        }
    }
}
