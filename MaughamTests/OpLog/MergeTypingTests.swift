import XCTest
@testable import MaughamCore
@testable import Maugham

/// A merge suspends: the burst it flushes, the trust table it resolves off the
/// main actor, the orphan sweep's appends. The writer can type in any of them,
/// and what they type must be in the live text and reach the log, beside what
/// the merge brought.
///
/// No sleeps or polls. The LOAD suspends for real: `OpLogStore.trust()` hops to
/// a detached task whenever the table is stale, so a main-actor task queued
/// before the merge runs inside that hop. The appends are entered through
/// `OpLogStore.beforeChainedAppendForTesting`.
@MainActor
final class MergeTypingTests: XCTestCase {

    private var dir: URL!
    private var doc: Document!

    private func open(_ md: String) async throws {
        let (d, url) = try makeTestProject(prefix: "MergeTyping", initialMd: md)
        dir = d
        doc = try await Document.load(url: url, device: "m", session: "s", presenter: nil)
        // A Return, written, so the tests start from a written order.
        doc.setFullText(md + "\n\nLast.")
        try await doc.flushBurstNow()
    }

    override func tearDown() async throws {
        await doc?.close()
        doc = nil
    }

    private func peer(
        _ changes: [(String, String)], sequence: [String]? = nil
    ) async throws {
        try await OpLogStore(projectURL: dir).append(Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(),
            device: "peer-mac", session: "peer", kind: .typingBurst,
            changes: changes.map { .init(paragraphId: $0.0, prior: nil, next: $0.1) },
            sequence: sequence, provenance: nil))
    }

    /// Merge, with `body` run inside the load's own suspension.
    private func merge(whileLoading body: @escaping @MainActor () -> Void) async throws {
        let doc = doc!
        doc.opStore.invalidateTrust()
        var merging = true, ranInside = false
        let task = Task { @MainActor in ranInside = merging; body() }
        try await doc.handleExternalLogChange()
        merging = false
        await task.value
        XCTAssertTrue(ranInside, "premise: typed while the merge was suspended")
    }

    /// Run `body` inside the `nth` append from now.
    private func duringAppend(_ nth: Int, _ body: @escaping @MainActor () -> Void) {
        var n = 0
        doc.opStore.beforeChainedAppendForTesting = {
            n += 1
            if n == nth { MainActor.assumeIsolated { body() } }
        }
    }

    private func type(_ old: String, _ new: String) {
        XCTAssertTrue(doc.displayText.contains(old), "premise: \(doc.displayText)")
        doc.setFullText(doc.displayText.replacingOccurrences(of: old, with: new))
    }

    private func render(_ s: Deriver.DerivedState) -> String {
        s.sequence.compactMap { s.paragraphs[$0] }.joined(separator: "\n\n")
    }

    /// Live paragraphs, display, the log's derive and a crash's reload agree,
    /// and nothing is left that a later burst would change them with.
    private func assertAll(
        _ expected: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertEqual(doc.displayText, expected, "display", file: file, line: line)
        XCTAssertEqual(
            render(.init(paragraphs: doc.paragraphs, sequence: doc.sequence)), expected,
            "live paragraphs", file: file, line: line)
        XCTAssertEqual(Set(doc.paragraphs.keys), Set(doc.sequence), "no orphans", file: file, line: line)
        let url = doc.url
        func logged() async throws -> String {
            render(Document.reconcile(derived: Deriver.deriveWithSequenceFallback(
                ops: try await OpLogStore(projectURL: dir).load(docId: doc.docId))))
        }
        let log = try await logged()
        XCTAssertEqual(log, expected, "the log's derive", file: file, line: line)
        // The crash: nothing closed, the next launch loads.
        let reloaded = try await Document.load(
            url: url, device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, expected, "after a crash", file: file, line: line)
        try await doc.flushBurstNow()
        let after = try await logged()
        XCTAssertEqual(after, expected, "after the next burst", file: file, line: line)
        XCTAssertTrue(doc.pending.isEmpty(), "pending", file: file, line: line)
        await reloaded.close()
    }

    // MARK: - Suspended in the load

    func test_load_typingInAParagraphTheMergeLeft() async throws {
        try await open("Alpha.\n\nBeta.")
        try await peer([(doc.sequence[1], "Beta PEER.")])
        try await merge { self.type("Alpha.", "Alpha typed.") }
        try await assertAll("Alpha typed.\n\nBeta PEER.\n\nLast.")
    }

    /// The writer's words stand, and their line keeps the text they typed
    /// over (told-not-silent Part 2): the peer's version, which they never
    /// saw, is recorded as replaced, not hidden under a rewritten `prior`.
    func test_load_typingInAParagraphTheMergeChanged() async throws {
        try await open("Alpha.\n\nBeta.")
        let beta = doc.sequence[1]
        try await peer([(beta, "Beta PEER.")])
        try await merge { self.type("Beta.", "Beta typed.") }
        try await assertAll("Alpha.\n\nBeta typed.\n\nLast.")
        let line = try XCTUnwrap(doc.opLogSnapshot.last { $0.changes.contains { $0.paragraphId == beta } })
        XCTAssertEqual(line.changes, [.init(paragraphId: beta, prior: "Beta.", next: "Beta typed.")])
        let derived = Deriver.deriveWithSequenceFallback(
            ops: try await OpLogStore(projectURL: dir).load(docId: doc.docId))
        XCTAssertEqual(derived.replaced.map(\.replacedText), ["Beta PEER."])
        XCTAssertEqual(derived.replaced.map(\.paragraphId), [beta])
    }

    /// A merge under unsaved typing writes no line of its own: the one line it
    /// ends with is the writer's typing, exactly as it was pending, and the
    /// collision lives in that line's `prior`, nowhere else.
    func test_aMergeUnderTypingWritesNothing() async throws {
        try await open("Alpha.\n\nBeta.")
        let beta = doc.sequence[1]
        try await peer([(beta, "Beta PEER.")])
        type("Beta.", "Beta typed.")
        let pendingBefore = doc.pending.snapshot()
        XCTAssertEqual(pendingBefore, [.init(paragraphId: beta, prior: "Beta.", next: "Beta typed.")], "premise")
        func own() async throws -> [Op] {
            try await OpLogStore(projectURL: dir).load(docId: doc.docId)
                .filter { $0.device != "peer-mac" }
        }
        let before = try await own()
        try await doc.handleExternalLogChange()
        let after = try await own()
        let new = after.filter { line in !before.contains { $0.opId == line.opId } }
        XCTAssertEqual(new.count, 1, "only the writer's own typing: \(new.map(\.kind))")
        XCTAssertEqual(new.first?.kind, .typingBurst)
        XCTAssertEqual(new.first?.changes, pendingBefore, "the typing as it was pending")
        try await assertAll("Alpha.\n\nBeta typed.\n\nLast.")
    }

    /// The merge already says what the writer typed: the entry is forgotten
    /// and no line of the writer's carries it; nothing is recorded.
    func test_typingTheMergeAlreadySaysIsForgotten() async throws {
        try await open("Alpha.\n\nBeta.")
        let beta = doc.sequence[1]
        try await peer([(beta, "Beta typed.")])
        try await merge { self.type("Beta.", "Beta typed.") }
        XCTAssertTrue(doc.pending.isEmpty(), "\(doc.pending.snapshot())")
        try await doc.flushBurstNow()
        try await assertAll("Alpha.\n\nBeta typed.\n\nLast.")
        let mine = try await OpLogStore(projectURL: dir).load(docId: doc.docId)
            .filter { $0.device != "peer-mac" }
        XCTAssertFalse(mine.contains { $0.kind == .typingBurst && $0.changes.contains { $0.paragraphId == beta } })
        let derived = Deriver.deriveWithSequenceFallback(
            ops: try await OpLogStore(projectURL: dir).load(docId: doc.docId))
        XCTAssertEqual(derived.replaced, [])
    }

    /// The merge brings back the text the writer began from (the peer's line
    /// restates it): no collision, and nothing is recorded.
    func test_aMergeRestatingTheTextTypedOverRecordsNothing() async throws {
        try await open("Alpha.\n\nBeta.")
        let beta = doc.sequence[1]
        try await peer([(beta, "Beta.")])
        try await merge { self.type("Beta.", "Beta typed.") }
        try await assertAll("Alpha.\n\nBeta typed.\n\nLast.")
        let derived = Deriver.deriveWithSequenceFallback(
            ops: try await OpLogStore(projectURL: dir).load(docId: doc.docId))
        XCTAssertEqual(derived.replaced, [])
    }

    /// The peer's new paragraph and the writer's both stay: the writer's line
    /// carries the whole order and is the newest.
    func test_load_typingANewParagraph() async throws {
        try await open("Alpha.\n\nBeta.")
        let s = doc.sequence
        try await peer([("pppp", "Peer new.")], sequence: [s[0], "pppp", s[1], s[2]])
        try await merge { self.type("Beta.", "Beta.\n\nTyped new.") }
        try await assertAll("Alpha.\n\nPeer new.\n\nBeta.\n\nTyped new.\n\nLast.")
    }

    func test_load_typingANewFirstParagraph() async throws {
        try await open("Alpha.\n\nBeta.")
        try await peer([(doc.sequence[1], "Beta PEER.")])
        try await merge { _ = self.doc.insertParagraph(after: nil, text: "Tail."); self.doc.reorder(
            sequence: [self.doc.sequence[3]] + self.doc.sequence.prefix(3)) }
        try await assertAll("Tail.\n\nAlpha.\n\nBeta PEER.\n\nLast.")
    }

    /// Typing the first words after an open: the burst carries no order
    /// (Task 1d), and the peer's paragraph stays.
    func test_load_theFirstTypingAfterAnOpenKeepsThePeersParagraph() async throws {
        try await open("Alpha.\n\nBeta.")
        let url = doc.url
        await doc.close()
        doc = try await Document.load(url: url, device: "m", session: "s2", presenter: nil)
        XCTAssertFalse(doc._orderingDirty, "a log with an order: the first burst carries none")
        let s = doc.sequence
        try await peer([("pppp", "Peer new.")], sequence: s + ["pppp"])
        try await merge { self.type("Alpha.", "Alpha typed.") }
        try await assertAll("Alpha typed.\n\nBeta.\n\nLast.\n\nPeer new.")
    }

    func test_load_deletingAParagraph() async throws {
        try await open("Alpha.\n\nBeta.")
        try await peer([(doc.sequence[0], "Alpha PEER.")])
        try await merge { self.type("\n\nBeta.", "") }
        try await assertAll("Alpha PEER.\n\nLast.")
    }

    /// Deleted through the API, which records the deletion as a change that
    /// empties the paragraph. RULING-68, as its typed sibling below: the
    /// deletion never saw the peer's words, so Beta stays with them (the
    /// lead's ruling (a), 2026-12-17; before, the emptying took them).
    func test_load_deletingAParagraphTheMergeChangedKeepsIt() async throws {
        try await open("Alpha.\n\nBeta.")
        let beta = doc.sequence[1]
        try await peer([(beta, "Beta PEER.")])
        try await merge { self.doc.deleteParagraph(id: beta) }
        try await assertAll("Alpha.\n\nBeta PEER.\n\nLast.")
    }

    /// RULING-68 in the merge's suspension: the writer typed Beta away
    /// before the peer's words in it reached the screen. The deletion never
    /// saw them, so Beta stays, with the peer's words, where it was.
    func test_load_typingAwayAParagraphTheMergeChangedKeepsIt() async throws {
        try await open("Alpha.\n\nBeta.")
        let beta = doc.sequence[1]
        try await peer([(beta, "Beta PEER.")])
        try await merge { self.type("\n\nBeta.", "") }
        try await assertAll("Alpha.\n\nBeta PEER.\n\nLast.")
    }

    /// Control: the writer typed Beta away after the peer's words reached the
    /// screen. The deletion saw them, so it stands.
    func test_load_typingAwayAParagraphAfterTheMergeChangedItDeletesIt() async throws {
        try await open("Alpha.\n\nBeta.")
        let beta = doc.sequence[1]
        try await peer([(beta, "Beta PEER.")])
        try await doc.handleExternalLogChange()
        type("\n\nBeta PEER.", "")
        try await doc.flushBurstNow()
        try await assertAll("Alpha.\n\nLast.")
        XCTAssertEqual(
            doc.opLogSnapshot.last { $0.removed != nil }?.removed?.map(\.paragraphId), [beta],
            "the deletion is written, with its witness")
    }

    func test_load_reordering() async throws {
        try await open("Alpha.\n\nBeta.")
        let s = doc.sequence
        try await peer([("pppp", "Peer new.")], sequence: [s[0], "pppp", s[1], s[2]])
        try await merge { self.doc.reorder(sequence: [s[2], s[1], s[0]]) }
        try await assertAll("Last.\n\nBeta.\n\nAlpha.\n\nPeer new.")
    }

    /// The merge took the paragraph out while the writer was typing in it: the
    /// words stay, where they were.
    func test_load_typingInAParagraphTheMergeDeleted() async throws {
        try await open("Alpha.\n\nBeta.")
        let s = doc.sequence
        try await peer([], sequence: [s[0], s[2]])
        try await merge { self.type("Beta.", "Beta typed.") }
        try await assertAll("Alpha.\n\nBeta typed.\n\nLast.")
    }

    /// RULING-68 with the peer's removal a step-2 line (witnessed) and the
    /// writer's typing kept with its own `prior`: the paragraph comes back
    /// with the writer's words, after a crash too, and nothing is recorded
    /// as replaced (the removed words are the ones the writer typed over).
    func test_load_typingInAParagraphAWitnessedRemovalTookOut() async throws {
        try await open("Alpha.\n\nBeta.")
        let s = doc.sequence
        let logged = try await OpLogStore(projectURL: dir).load(docId: doc.docId)
        let witness = try XCTUnwrap(Deriver.deriveWithSequenceFallback(ops: logged).latestChange[s[1]])
        try await OpLogStore(projectURL: dir).append(Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(),
            device: "peer-mac", session: "peer", kind: .typingBurst,
            changes: [], sequence: [s[0], s[2]], provenance: nil
        ).markedStepTwo(removed: [.init(paragraphId: s[1], witness: witness)]))
        try await merge { self.type("Beta.", "Beta typed.") }
        try await assertAll("Alpha.\n\nBeta typed.\n\nLast.")
        let line = try XCTUnwrap(doc.opLogSnapshot.last { $0.changes.contains { $0.paragraphId == s[1] } })
        XCTAssertEqual(line.changes, [.init(paragraphId: s[1], prior: "Beta.", next: "Beta typed.")])
        let derived = Deriver.deriveWithSequenceFallback(
            ops: try await OpLogStore(projectURL: dir).load(docId: doc.docId))
        XCTAssertEqual(derived.replaced, [])
    }

    /// The peer takes Beta out by a step-2 line witnessing the text the writer
    /// is typing over.
    private func peerRemovesBeta() async throws -> String {
        let s = doc.sequence
        let logged = try await OpLogStore(projectURL: dir).load(docId: doc.docId)
        let witness = try XCTUnwrap(Deriver.deriveWithSequenceFallback(ops: logged).latestChange[s[1]])
        try await OpLogStore(projectURL: dir).append(Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(),
            device: "peer-mac", session: "peer", kind: .typingBurst,
            changes: [], sequence: [s[0], s[2]], provenance: nil
        ).markedStepTwo(removed: [.init(paragraphId: s[1], witness: witness)]))
        return s[1]
    }

    /// The crash in the window between the merge's rebase and its closing
    /// burst. Typing is pending in Beta, which the peer took out; the merge
    /// has rebased (the entry keeps `prior: "Beta."`) and the autosave's mirror
    /// is written with the merged basis, then the app dies before the burst.
    /// The folder is copied as it stands at the burst's append, and the mirror
    /// written into the copy exactly as `Document`'s autosave writes it. The
    /// reload recovers the words, in Beta's place.
    func test_crashBetweenTheMergesRebaseAndItsBurstKeepsTheWords() async throws {
        try await open("Alpha.\n\nBeta.")
        let beta = try await peerRemovesBeta()
        type("Beta.", "Beta typed.")
        let crash = TestTemp.root.appendingPathComponent("MergeTypingCrash-\(UUID().uuidString)")
        let doc = doc!, dir = dir!
        var captured: (changes: [Op.ParagraphChange], sequence: [String], stamp: PendingBuffer.Stamp)?
        doc.opStore.beforeChainedAppendForTesting = {
            guard captured == nil else { return }
            MainActor.assumeIsolated {
                captured = (doc.pending.snapshot(), doc.sequence, doc.pendingStamp)
            }
            try? FileManager.default.copyItem(at: dir, to: crash)
        }
        try await doc.handleExternalLogChange()
        let window = try XCTUnwrap(captured, "premise: the merge's burst appended")
        XCTAssertEqual(window.changes, [.init(paragraphId: beta, prior: "Beta.", next: "Beta typed.")],
                       "premise: the rebase kept the prior")
        XCTAssertTrue(window.sequence.contains(beta), "premise: the live order keeps Beta")
        let mirror = PendingBuffer(projectURL: crash, docId: doc.docId, device: "m")
        for c in window.changes { mirror.recordChange(paragraphId: c.paragraphId, prior: c.prior, next: c.next) }
        mirror.setSequence(window.sequence, stampedFrom: window.stamp)
        try await mirror.flushToDisk()

        let reloaded = try await Document.load(
            url: crash.appendingPathComponent("manuscript/c1.md"), device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, "Alpha.\n\nBeta typed.\n\nLast.")
        XCTAssertEqual(reloaded.sequence[1], beta, "Beta in its place")
        await reloaded.close()
    }

    /// The nearer shape, with a stale basis: the mirror was written before the
    /// merge (so its entry holds `prior: "Beta."`, as before this change), the
    /// peer's removal synced in, and the app died before any merge ran.
    func test_crashWithTypingThePeersRemovalNeverReachedKeepsTheWords() async throws {
        try await open("Alpha.\n\nBeta.")
        let url = doc.url
        type("Beta.", "Beta typed.")
        doc.pending.setSequence(doc.sequence, stampedFrom: doc.pendingStamp)
        try await doc.pending.flushToDisk()
        let beta = try await peerRemovesBeta()
        let reloaded = try await Document.load(url: url, device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, "Alpha.\n\nBeta typed.\n\nLast.")
        XCTAssertEqual(reloaded.sequence[1], beta, "Beta in its place")
        await reloaded.close()
    }

    /// Control: a paragraph nobody typed in goes as the peer says.
    func test_load_aPeersDeletionStandsBesideTyping() async throws {
        try await open("Alpha.\n\nBeta.")
        let s = doc.sequence
        try await peer([], sequence: [s[0], s[2]])
        try await merge { self.type("Alpha.", "Alpha typed.") }
        try await assertAll("Alpha typed.\n\nLast.")
    }

    /// The autosave fired inside the load: the file it wrote has the pre-merge
    /// basis, and a crash after the merge must not read it as the newer copy.
    func test_load_anAutosaveInsideTheLoadThenACrash() async throws {
        try await open("Alpha.\n\nBeta.")
        let s = doc.sequence
        try await peer([("pppp", "Peer new.")], sequence: s + ["pppp"])
        let doc = doc!
        doc.opStore.invalidateTrust()
        var saved = false
        let task = Task { @MainActor in
            self.type("Alpha.", "Alpha typed.\n\nTyped new.")
            doc.pending.setSequence(doc.sequence, stampedFrom: doc.pendingStamp)
            try await doc.pending.flushToDisk()
            saved = true
        }
        try await doc.handleExternalLogChange()
        XCTAssertTrue(saved, "premise: mirrored while the merge was suspended")
        try await task.value
        try await assertAll("Alpha typed.\n\nTyped new.\n\nBeta.\n\nLast.\n\nPeer new.")
    }

    /// The real trigger: another Mac's record syncs in beside its line, so the
    /// next read resolves the table again.
    func test_load_aRegistryRecordArrivingIsTheSuspension() async throws {
        try await open("Alpha.\n\nBeta.")
        let peersOp = doc.sequence[1]
        try await peer([(peersOp, "Beta PEER.")])
        let before = doc.opStore.trustResolutionCount
        let folder = RegistryWriter.directoryURL(.devices, in: dir)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try RegistryPresence.ensureDeviceRecord(
            in: dir, identities: .softwareForTesting(), name: "Ren’s Mac", kind: .mac)
        var typedInside = false, merging = true
        let task = Task { @MainActor in typedInside = merging; self.type("Alpha.", "Alpha typed.") }
        try await doc.handleExternalLogChange()
        merging = false
        await task.value
        XCTAssertTrue(typedInside, "premise")
        XCTAssertGreaterThan(doc.opStore.trustResolutionCount, before, "premise")
        XCTAssertTrue(doc.displayText.contains("Alpha typed."), doc.displayText)
    }

    /// Typing twice, the second time after the merge: the editor holds the
    /// merged text, so what is pending must not be overwritten by it.
    func test_load_typingOnAfterTheMerge() async throws {
        try await open("Alpha.\n\nBeta.")
        try await peer([(doc.sequence[1], "Beta PEER.")])
        try await merge { self.type("Alpha.", "Alpha typed.") }
        type("Beta PEER.", "Beta PEER, and more.")
        try await doc.flushBurstNow()
        try await assertAll("Alpha typed.\n\nBeta PEER, and more.\n\nLast.")
    }

    /// Control: nothing new on disk. The typing stays pending as it was, and
    /// the merge writes nothing.
    func test_load_aPureEchoLeavesTheTypingPending() async throws {
        try await open("Alpha.\n\nBeta.")
        let before = doc.opLogMirrorCount
        try await merge { self.type("Alpha.", "Alpha typed.") }
        XCTAssertEqual(doc.displayText, "Alpha typed.\n\nBeta.\n\nLast.")
        XCTAssertEqual(doc.opLogMirrorCount, before, "an echo flushes nothing")
        XCTAssertEqual(doc.pending.snapshot().map(\.next), ["Alpha typed."])
        try await doc.flushBurstNow()
        try await assertAll("Alpha typed.\n\nBeta.\n\nLast.")
    }

    // MARK: - Suspended in the append of the burst the merge ends with
    //
    // The merge flushes nothing before it loads (Task 1d), so the one append is
    // its closing burst's. What is typed in it is on screen and pending, and
    // the next burst writes it, as for any burst's append (M9-OL-027).

    func test_append_typingInTheParagraphBeingFlushed() async throws {
        try await open("Alpha.\n\nBeta.")
        try await peer([(doc.sequence[1], "Beta PEER.")])
        type("Alpha.", "Alpha one.")
        duringAppend(1) { self.type("Alpha one.", "Alpha one two.") }
        try await doc.handleExternalLogChange()
        try await doc.flushBurstNow()
        try await assertAll("Alpha one two.\n\nBeta PEER.\n\nLast.")
    }

    func test_append_aReturnBesideAFlush() async throws {
        try await open("Alpha.\n\nBeta.")
        try await peer([(doc.sequence[1], "Beta PEER.")])
        type("Alpha.", "Alpha one.")
        duringAppend(1) { self.type("Alpha one.", "Alpha one.\n\nTyped new.") }
        try await doc.handleExternalLogChange()
        try await doc.flushBurstNow()
        try await assertAll("Alpha one.\n\nTyped new.\n\nBeta PEER.\n\nLast.")
    }

    func test_append_aDeletionBesideAFlush() async throws {
        try await open("Alpha.\n\nBeta.")
        try await peer([(doc.sequence[2], "Last PEER.")])
        type("Alpha.", "Alpha one.")
        duringAppend(1) { self.type("\n\nBeta.", "") }
        try await doc.handleExternalLogChange()
        try await doc.flushBurstNow()
        try await assertAll("Alpha one.\n\nLast PEER.")
    }

    /// Control: the append lands, nothing is typed, the merge emits one burst.
    func test_append_nothingTypedWritesNoSecondBurst() async throws {
        try await open("Alpha.\n\nBeta.")
        try await peer([(doc.sequence[1], "Beta PEER.")])
        type("Alpha.", "Alpha one.")
        let before = doc.opLogMirrorCount
        try await doc.handleExternalLogChange()
        XCTAssertEqual(doc.opLogMirrorCount, before + 2, "the burst and the peer's line")
        try await assertAll("Alpha one.\n\nBeta PEER.\n\nLast.")
    }

    // MARK: - Suspended in the sweep (the last await before the display)

    /// The peer deleted a paragraph with an open note, so the merge archives
    /// the note. The writer types over what is on screen at that moment; the
    /// peer's other change must not read as theirs to undo.
    func test_sweep_typingWhileTheSweepArchives() async throws {
        try await open("Alpha.\n\nBeta.")
        let s = doc.sequence
        _ = try await doc.addAnnotation(kind: .comment, paragraphId: s[1], body: "n")
        try await peer([(s[0], "Alpha PEER.")], sequence: [s[0], s[2]])
        var inSweep = false
        duringAppend(1) {
            inSweep = true
            self.type("Last.", "Last typed.")
        }
        try await doc.handleExternalLogChange()
        XCTAssertTrue(inSweep, "premise: the sweep appended")
        try await assertAll("Alpha PEER.\n\nLast typed.")
    }

    // MARK: - ⌘Z afterwards

    /// The real editor: a keystroke inside the load, the update pass, then ⌘Z.
    /// The stack is cleared because the buffer moved under it (ADR 0023 D1),
    /// so ⌘Z takes nothing, and the two texts agree.
    func test_undoAfterAMergeThatMovedTheText() async throws {
        let h = try await EditorIntegrationHarness.withRealDocument(initialText: "Alpha.\n\nBeta.")
        let d = h.document
        dir = h.projectURL
        doc = d
        let store = OpLogStore(projectURL: h.projectURL)
        for op in d._opLogMirror { try await store.append(op) }
        try await peer([(d.sequence[0], "Alpha PEER.")])
        let tv = h.harness.textView
        tv.allowsUndo = true
        d.opStore.invalidateTrust()
        var merging = true, inside = false
        let task = Task { @MainActor in
            inside = merging
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            tv.insertText(" typed", replacementRange: tv.selectedRange())
        }
        try await d.handleExternalLogChange()
        merging = false
        await task.value
        XCTAssertTrue(inside, "premise")
        func pump() {
            let keep = d.consumeUndoCoherentApplyFlag()
            if tv.string != d.displayText {
                h.harness.coordinator.applyExternalText(d.displayText, preserveUndoStack: keep)
            }
        }
        pump()
        XCTAssertEqual(tv.string, "Alpha PEER.\n\nBeta. typed")
        tv.undoManager?.undo()
        pump()
        XCTAssertEqual(tv.string, "Alpha PEER.\n\nBeta. typed")
        XCTAssertEqual(d.displayText, tv.string)
        try await assertAll("Alpha PEER.\n\nBeta. typed")
    }
}
