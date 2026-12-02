import XCTest
@testable import MaughamCore
@testable import Maugham

/// H1 (#152): `flushBurstNow` snapshots the pending buffer and the ordering
/// flags, then awaits `opStore.append`. The main actor is free during that
/// await, so the writer can type, press Return or delete a paragraph while the
/// burst is still being written. Those changes are not in the op the flush is
/// emitting, and the flush must not throw them away when the append returns:
/// it forgets only what it emitted, and it resets the ordering flags only if no
/// ordering change happened after its snapshot.
///
/// Each test acts from `OpLogStore.beforeChainedAppendForTesting`, which runs
/// on the main actor after the flush has taken its snapshot and before the
/// line is written, and then reloads the book from disk.
@MainActor
final class BurstFlushConcurrentEditTests: XCTestCase {

    /// Run `body` once, from inside the next op-log append.
    private func duringTheNextAppend(of doc: Document, _ body: @escaping @MainActor () -> Void) {
        var fired = false
        doc.opStore.beforeChainedAppendForTesting = {
            guard !fired else { return }
            fired = true
            MainActor.assumeIsolated { body() }
        }
    }

    // 1. A keystroke in P during the append survives.
    func test_typingIntoAParagraphDuringTheAppendSurvivesAReload() async throws {
        let (_, url) = try makeTestProject(
            prefix: "BFC", initialMd: "Alpha.\n\nBravo.")
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s1", presenter: nil)
            doc.setFullText("Alpha one.\n\nBravo.")
            duringTheNextAppend(of: doc) {
                doc.setFullText("Alpha one two.\n\nBravo.")
            }
            try await doc.flushBurstNow()
            await doc.close()
        }
        let reopened = try await Document.load(
            url: url, device: "m", session: "s2", presenter: nil)
        XCTAssertEqual(reopened.displayText, "Alpha one two.\n\nBravo.",
            "a keystroke made while the burst was being written must reach the op log")
    }

    // 2. The finding's own failure: Return during the append of a
    //    sequence-bearing burst, type into the new paragraph, close with no
    //    further ordering change.
    func test_aReturnDuringTheAppendKeepsTheNewParagraphInTheSequence() async throws {
        let (_, url) = try makeTestProject(
            prefix: "BFC", initialMd: "Alpha.\n\nBravo.")
        let newId: String
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s1", presenter: nil)
            // A burst carries `sequence` only after an ordering change: a
            // move, here put back where it was.
            doc.reorder(sequence: doc.sequence)
            doc.setFullText("Alpha edited.\n\nBravo.")
            XCTAssertTrue(doc._orderingDirty,
                "premise: this burst is sequence-bearing")
            var minted: String?
            duringTheNextAppend(of: doc) {
                doc.setFullText("Alpha edited.\n\nBravo.\n\nCharlie.")
                minted = doc.sequence.last
            }
            try await doc.flushBurstNow()
            newId = try XCTUnwrap(minted)
            // Typing into the new paragraph, then closing: no further ordering
            // change, so only the flags the first flush left decide whether the
            // close's burst names the new id in `sequence`.
            doc.setFullText("Alpha edited.\n\nBravo.\n\nCharlie, more.")
            XCTAssertEqual(doc.sequence.last, newId)
            await doc.close()
        }
        let reopened = try await Document.load(
            url: url, device: "m", session: "s2", presenter: nil)
        XCTAssertTrue(reopened.sequence.contains(newId),
            "the paragraph made by a Return during the append must be in the reloaded sequence")
        XCTAssertEqual(reopened.displayText, "Alpha edited.\n\nBravo.\n\nCharlie, more.")
    }

    // 3. A paragraph deleted during the append stays deleted.
    func test_aParagraphDeletedDuringTheAppendStaysDeleted() async throws {
        let (_, url) = try makeTestProject(
            prefix: "BFC", initialMd: "Alpha.\n\nBravo.\n\nCharlie.")
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s1", presenter: nil)
            let bravo = doc.sequence[1]
            doc.setFullText("Alpha edited.\n\nBravo.\n\nCharlie.")
            duringTheNextAppend(of: doc) {
                doc.deleteParagraph(id: bravo)
            }
            try await doc.flushBurstNow()
            await doc.close()
        }
        let reopened = try await Document.load(
            url: url, device: "m", session: "s2", presenter: nil)
        XCTAssertEqual(reopened.displayText, "Alpha edited.\n\nCharlie.",
            "a paragraph deleted while the burst was being written must not come back")
    }

    // 2b. The close is the other trigger the finding names: a Return and a
    //     keystroke during the close's own burst append survive too.
    func test_aReturnDuringTheClosesOwnBurstSurvivesAReload() async throws {
        let (_, url) = try makeTestProject(
            prefix: "BFC", initialMd: "Alpha.\n\nBravo.")
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s1", presenter: nil)
            doc.setFullText("Alpha edited.\n\nBravo.")
            duringTheNextAppend(of: doc) {
                doc.setFullText("Alpha edited.\n\nBravo.\n\nCharlie.")
            }
            await doc.close()
        }
        let reopened = try await Document.load(
            url: url, device: "m", session: "s2", presenter: nil)
        XCTAssertEqual(reopened.displayText, "Alpha edited.\n\nBravo.\n\nCharlie.",
            "a Return made while the close's burst was being written must survive")
    }

    // 4. Control: with nothing happening during the append, the flush clears
    //    exactly as before, and the next flush emits nothing.
    func test_aFlushWithNoConcurrentChangeClearsEverythingAndTheNextEmitsNothing() async throws {
        let (project, url) = try makeTestProject(
            prefix: "BFC", initialMd: "Alpha.\n\nBravo.")
        let doc = try await Document.load(
            url: url, device: "m", session: "s1", presenter: nil)
        doc.setFullText("Alpha.\n\nBravo.\n\nCharlie.")
        XCTAssertTrue(doc._orderingChangedSinceLoad, "premise: an ordering change")
        try await doc.flushBurstNow()
        XCTAssertTrue(doc.pending.isEmpty())
        XCTAssertFalse(doc._orderingDirty)
        XCTAssertFalse(doc._orderingChangedSinceLoad)
        XCTAssertTrue(doc.pending.sequence.isEmpty)
        let pendingDir = project.appendingPathComponent(".maugham/pending")
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: pendingDir.path)) ?? []
        XCTAssertTrue(leftover.filter { $0.hasPrefix(doc.docId) }.isEmpty,
            "a settled flush removes the pending file")

        let before = try await OpLogStore(projectURL: project).load(docId: doc.docId).count
        try await doc.flushBurstNow()
        let after = try await OpLogStore(projectURL: project).load(docId: doc.docId).count
        XCTAssertEqual(after, before, "a settled buffer must not be emitted again")
        await doc.close()
    }

    // MARK: - #152 I1 (T1 × T3): an autosave inside the append, then a crash

    /// An autosave during the append stamps the PRE-burst basis and writes P's
    /// newer text and the new paragraph N. The flush leaves that file (the
    /// buffer is unsettled), so it must leave it with a CURRENT basis: a crash
    /// before the next autosave reloads from it, and a stale basis had the
    /// load skip P (this device's burst touched it) and recover N with no
    /// sequence, an orphan.
    func test_anAutosaveInsideTheAppendThenACrashKeepsTheTypingAndTheReturn() async throws {
        let (_, url) = try makeTestProject(
            prefix: "BFC", initialMd: "Alpha.\n\nBravo.")
        let doc = try await Document.load(
            url: url, device: "m", session: "s1", presenter: nil)
        doc.setFullText("Alpha one.\n\nBravo.")
        doc.burstAppendDidLandForTesting = {
            doc.setFullText("Alpha one two.\n\nBravo.\n\nCharlie.")
            try await doc.performAutosave()
        }
        try await doc.flushBurstNow()

        // The crash: no close, no further autosave; the next launch loads.
        let reloaded = try await Document.load(
            url: url, device: "m", session: "s2", presenter: nil)
        XCTAssertEqual(reloaded.displayText, "Alpha one two.\n\nBravo.\n\nCharlie.",
            "the words and the Return made during the append survive a crash after it")
        await reloaded.close()
        await doc.close()
    }

    /// The same autosave, and the crash comes INSIDE the append: the burst is
    /// on disk, the file still has the pre-burst basis, and it holds newer
    /// text for a paragraph the burst touched. The load must recover that text
    /// rather than skip it as superseded: the op's text is older.
    func test_aCrashInsideTheAppendRecoversTextNewerThanTheBurst() async throws {
        let (_, url) = try makeTestProject(
            prefix: "BFC", initialMd: "Alpha.\n\nBravo.")
        let doc = try await Document.load(
            url: url, device: "m", session: "s1", presenter: nil)
        doc.setFullText("Alpha one.\n\nBravo.")
        var reloadedText: String?
        doc.burstAppendDidLandForTesting = {
            doc.setFullText("Alpha one two.\n\nBravo.")
            try await doc.performAutosave()
            let reloaded = try await Document.load(
                url: url, device: "m", session: "s2", presenter: nil)
            reloadedText = reloaded.displayText
            await reloaded.close()
        }
        try await doc.flushBurstNow()
        XCTAssertEqual(reloadedText, "Alpha one two.\n\nBravo.",
            "text typed during the append is newer than the burst and must be recovered")
        await doc.close()
    }

    /// **A clock stepped back after the burst's mint** (#152 I1 re-review).
    /// `ULID.generate()` keeps its higher millisecond, so the op's time is
    /// ahead of the wall clock; the autosave inside the append must still
    /// stamp the file at or after that op, or the crash's reload reads the
    /// file as older and skips the words only it holds.
    func test_aClockSteppedBackBeforeTheAutosaveStillRecoversTheTyping() async throws {
        let (_, url) = try makeTestProject(
            prefix: "BFC", initialMd: "Alpha.\n\nBravo.")
        let doc = try await Document.load(
            url: url, device: "m", session: "s1", presenter: nil)
        doc.setFullText("Alpha one.\n\nBravo.")
        var reloadedText: String?
        doc.burstAppendDidLandForTesting = {
            doc.pending.wallClockForTesting = { Date().addingTimeInterval(-60) }
            doc.setFullText("Alpha one two.\n\nBravo.")
            try await doc.performAutosave()
            let reloaded = try await Document.load(
                url: url, device: "m", session: "s2", presenter: nil)
            reloadedText = reloaded.displayText
            await reloaded.close()
        }
        try await doc.flushBurstNow()
        XCTAssertEqual(reloadedText, "Alpha one two.\n\nBravo.",
            "a file written after the op reads as after it whatever the wall clock says")
        await doc.close()
    }
}
