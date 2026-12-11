import XCTest
@testable import MaughamCore
@testable import Maugham

/// Plan 5 Task 5 (design Part 4, RULING-13): a note the writer left on a
/// re-minted copy's paragraph, before the chapter's real history arrived,
/// follows the paragraph. Where the copy is the original by its words, the
/// note is read on the original, stays open and is not archived by the
/// merge's sweep; it is stale where the words under it differ, by the
/// existing rule. A note on a copy that matches nothing stays on the copy.
@MainActor
final class ReMintNotesFollowTests: XCTestCase {

    private var macs: [SyncMac] = []

    override func tearDown() async throws {
        for mac in macs { await mac.doc?.close() }
        macs = []
    }

    /// A writes the book; Beta is typed and, by `flushBeta`, either written
    /// to the history or only autosaved. B gets the folder without the
    /// history and re-mints it. `afterCopy` is what A does next.
    private func reMint(
        flushBeta: Bool, afterCopy: (SyncMac) async throws -> Void
    ) async throws -> (a: SyncMac, b: SyncMac) {
        let (dirA, _) = try makeTestProject(prefix: "ReMintNotesFollow", initialMd: "Alpha.\n\nBeta.\n\nGamma.")
        let a = SyncMac(device: "mac-a", dir: dirA)
        try await a.open()
        macs.append(a)
        a.type("Beta.", "Beta. A typed.")
        if flushBeta { try await a.flush() }
        try await a.doc.performAutosave()
        let b = try SyncRig().reMintedCopy(of: a, device: "mac-b")
        try await afterCopy(a)
        try await a.flush()
        try await b.open()
        macs.append(b)
        return (a, b)
    }

    /// B leaves a comment on its copy of Beta, then the history arrives on
    /// B, and B's lines on A.
    private func commentOnTheCopyThenTheHistory(
        _ a: SyncMac, _ b: SyncMac
    ) async throws -> (noteId: String, copyId: String) {
        let copyId = b.doc.sequence[1]
        XCTAssertEqual(b.page()[1].text, "Beta. A typed.", "premise: B's copy of Beta")
        let noteId = try await b.doc.addAnnotation(kind: .comment, paragraphId: copyId, body: "Tighten this.")
        try a.send(to: b)
        try await b.merge()
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        return (noteId, copyId)
    }

    /// `SyncRig.settle` for these two: flush, send and merge both ways
    /// until two passes change no page and no log file.
    private func settle(_ a: SyncMac, _ b: SyncMac) async throws {
        func state() -> [[String]] {
            [a, b].map { mac in mac.page().flatMap { [$0.id, $0.text] } + mac.opLogFiles().map { "\($0.name):\($0.size)" } }
        }
        var quiet = 0
        for _ in 0..<10 {
            let before = state()
            for mac in [a, b] { try await mac.flush() }
            try a.send(to: b)
            try b.send(to: a)
            for mac in [a, b] { try await mac.merge() }
            quiet = state() == before ? quiet + 1 : 0
            if quiet == 2 { return }
        }
        throw SyncRigError.didNotSettle
    }

    private func note(_ mac: SyncMac, _ id: String) -> Annotation? {
        mac.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == id }
    }

    /// Matched, same words: the note is open on the original on both
    /// devices, and not stale.
    func test_aCommentOnAMatchedCopyFollowsItOntoTheOriginal() async throws {
        let (a, b) = try await reMint(flushBeta: true) { _ in }
        let (noteId, copyId) = try await commentOnTheCopyThenTheHistory(a, b)
        let original = try XCTUnwrap(b.doc.aliases[copyId], "premise: the copy aliases to A's Beta")
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta. A typed.", "Gamma."], "\(mac.device)'s page")
            let n = try XCTUnwrap(note(mac, noteId), "the note is in \(mac.device)'s projection")
            XCTAssertEqual(n.status, .open, "not archived on \(mac.device)")
            XCTAssertEqual(n.paragraphId, original, "read on the original on \(mac.device)")
            XCTAssertFalse(n.isStale, "the same words under it on \(mac.device)")
            XCTAssertFalse(mac.doc._opLogMirror.contains { $0.kind == .claudeArchive },
                           "no archive line on \(mac.device)")
        }
    }

    /// Matched, but A typed on in Beta after the copy: the note follows the
    /// paragraph and is marked stale, the words under it having changed.
    func test_aCommentOnAMatchedCopyWhoseOriginalChangedIsStaleNotArchived() async throws {
        let (a, b) = try await reMint(flushBeta: true) { a in a.type("Beta. A typed.", "Beta. A typed on.") }
        let (noteId, copyId) = try await commentOnTheCopyThenTheHistory(a, b)
        let original = try XCTUnwrap(b.doc.aliases[copyId], "premise: the copy aliases to A's Beta")
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta. A typed on.", "Gamma."], "\(mac.device)'s page")
            let n = try XCTUnwrap(note(mac, noteId), "the note is in \(mac.device)'s projection")
            XCTAssertEqual(n.status, .open, "not archived on \(mac.device)")
            XCTAssertEqual(n.paragraphId, original, "read on the original on \(mac.device)")
            XCTAssertTrue(n.isStale, "the words under it changed on \(mac.device)")
        }
    }

    /// Unmatched: the copy stays beside the original with its own id, and
    /// the note stays on it, open and not stale.
    func test_aCommentOnAnUnmatchedCopyStaysOnTheCopy() async throws {
        let (a, b) = try await reMint(flushBeta: false) { a in a.type("Beta. A typed.", "Beta. A typed on.") }
        let (noteId, copyId) = try await commentOnTheCopyThenTheHistory(a, b)
        XCTAssertNil(b.doc.aliases[copyId], "premise: the copy matches nothing")
        for mac in [a, b] {
            XCTAssertTrue(mac.page().contains { $0.id == copyId && $0.text == "Beta. A typed." },
                          "the copy stands on \(mac.device): \(mac.page())")
            let n = try XCTUnwrap(note(mac, noteId), "the note is in \(mac.device)'s projection")
            XCTAssertEqual(n.status, .open, "open on \(mac.device)")
            XCTAssertEqual(n.paragraphId, copyId, "on the copy on \(mac.device)")
            XCTAssertFalse(n.isStale, "on \(mac.device)")
        }
    }

    /// The copy that matched nothing comes to alias later: A gives the
    /// original the copy's words, so the copy now aliases onto it. On B,
    /// whose merge brings that line, the copy leaves the page and the note
    /// on it follows onto the original, open. On neither device does a
    /// sweep archive it.
    ///
    /// Found here, not this task's to fix: A, whose OWN line makes the
    /// alias, keeps the copy beside the original on its screen (and so the
    /// note on the copy) while its folder derives the paragraph once. Only
    /// a merge adopts the log; A's own burst does not. Pinned strictly.
    func test_aCommentOnACopyThatAliasesLaterFollowsItOntoTheOriginal() async throws {
        let (a, b) = try await reMint(flushBeta: false) { a in a.type("Beta. A typed.", "Beta. A typed on.") }
        let (noteId, copyId) = try await commentOnTheCopyThenTheHistory(a, b)
        XCTAssertNil(b.doc.aliases[copyId], "premise: the copy matches nothing yet")
        let originalId = try XCTUnwrap(a.page().first { $0.text == "Beta. A typed on." }?.id)
        a.type("Beta. A typed on.", "Beta. A typed.")
        try await a.flush()
        try await settle(a, b)
        XCTAssertEqual(b.doc.aliases[copyId], originalId, "premise: the copy now aliases onto the original")
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Beta. A typed.", "Gamma."], "B's page")
        let onB = try XCTUnwrap(note(b, noteId), "the note is in B's projection")
        XCTAssertEqual(onB.paragraphId, originalId, "read on the original on B")
        XCTAssertFalse(onB.isStale, "the same words under it on B")
        for mac in [a, b] {
            XCTAssertEqual(note(mac, noteId)?.status, .open, "not archived on \(mac.device)")
            XCTAssertFalse(mac.doc._opLogMirror.contains { $0.kind == .claudeArchive },
                           "no archive line on \(mac.device)")
        }
        let logged = try await a.logged()
        XCTAssertEqual(logged, "Alpha.\n\nBeta. A typed.\n\nGamma.", "A's folder holds the paragraph once")
        XCTExpectFailure(
            "A's own line aliased the copy onto the original; only a merge adopts the log, so A's screen still "
                + "shows the copy beside it (pre-existing; found by plan 5 Task 5)", strict: true) {
            XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta. A typed.", "Gamma."], "A's page")
            XCTAssertEqual(note(a, noteId)?.paragraphId, originalId, "read on the original on A")
        }
    }
}
