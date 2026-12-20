import XCTest
@testable import MaughamCore
@testable import Maugham

/// An accept's line and a revert's line carry the paragraph's text themselves.
/// The next burst must not emit that text a second time: between the two, a
/// peer's Revert (or accept) can arrive, and the second line, being newest,
/// would put back what the peer took out. Typing after the accept or revert is
/// still the burst's.
@MainActor
final class AcceptNotReemittedTests: XCTestCase {

    private var dir: URL!
    private var doc: Document!
    private var pid = ""
    private var note = ""

    private func open() async throws {
        let (d, url) = try makeTestProject(prefix: "AcceptOnce", initialMd: "Alpha.\n\nBeta.")
        dir = d
        doc = try await Document.load(url: url, device: "m", session: "s", presenter: nil)
        // A Return, written, so the tests start from a written order.
        doc.setFullText("Alpha.\n\nBeta.\n\nLast.")
        try await doc.flushBurstNow()
        pid = doc.sequence[0]
        note = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "b", suggestedText: "Alpha SUGGESTED.")
    }

    override func tearDown() async throws {
        await doc?.close()
        doc = nil
    }

    private func ops() async throws -> [Op] {
        try await OpLogStore(projectURL: dir).load(docId: doc.docId)
    }

    /// A peer's accept or revert of the note, as its own Mac writes it.
    private func peer(_ kind: OpKind, prior: String, next: String) async throws {
        try await OpLogStore(projectURL: dir).append(Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(),
            device: "peer-mac", session: "peer", kind: kind,
            changes: [.init(paragraphId: pid, prior: prior, next: next)], sequence: nil,
            provenance: .init(sessionId: "peer", sourceAnnotationId: note)))
        try await doc.handleExternalLogChange()
    }

    private func peerLineElsewhere() async throws {
        try await OpLogStore(projectURL: dir).append(Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(),
            device: "peer-mac", session: "peer", kind: .typingBurst,
            changes: [.init(paragraphId: doc.sequence[1], prior: "Beta.", next: "Beta PEER.")],
            sequence: nil, provenance: nil))
        try await doc.handleExternalLogChange()
    }

    private func render(_ ops: [Op]) -> String {
        let s = Document.reconcile(derived: Deriver.deriveWithSequenceFallback(ops: ops))
        return s.sequence.compactMap { s.paragraphs[$0] }.joined(separator: "\n\n")
    }

    /// The text is `alpha` live, on screen, in the log, after a crash and after
    /// the next burst; the note's status is `status` in the live doc and to any
    /// reader of the log.
    private func assertAll(
        _ alpha: String, _ status: AnnotationStatus, beta: String = "Beta.",
        logHoldsTyping: Bool = true, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let expected = "\(alpha)\n\n\(beta)\n\nLast."
        XCTAssertEqual(doc.displayText, expected, "display", file: file, line: line)
        XCTAssertEqual(doc.paragraph(id: pid), alpha, "live", file: file, line: line)
        if logHoldsTyping {
            let log = render(try await ops())
            XCTAssertEqual(log, expected, "the log's derive", file: file, line: line)
        }
        XCTAssertEqual(
            doc.annotations(filter: .init(statuses: nil)).first { $0.id == note }?.status,
            status, "status", file: file, line: line)
        // The autosave, then a crash: nothing closed, the next launch loads.
        try await doc.performAutosave()
        let reloaded = try await Document.load(
            url: doc.url, device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, expected, "after a crash", file: file, line: line)
        XCTAssertEqual(
            reloaded.annotations(filter: .init(statuses: nil)).first { $0.id == note }?.status,
            status, "status after a crash", file: file, line: line)
        try await doc.flushBurstNow()
        let after = render(try await ops())
        XCTAssertEqual(after, expected, "after the next burst", file: file, line: line)
        await reloaded.close()
    }

    /// The bursts that name the paragraph since `mark`.
    private func bursts(since mark: Int) -> [Op.ParagraphChange] {
        doc.opLogSnapshot.dropFirst(mark).filter { $0.kind == .typingBurst }
            .flatMap(\.changes).filter { $0.paragraphId == pid }
    }

    // MARK: - The races

    func test_acceptThenAPeersRevert_theRevertStands() async throws {
        try await open()
        let mark = doc.opLogMirrorCount
        try await doc.acceptAnnotation(id: note)
        try await peer(.claudeAcceptRevert, prior: "Alpha SUGGESTED.", next: "Alpha.")
        XCTAssertEqual(bursts(since: mark), [])
        try await assertAll("Alpha.", .open)
        XCTAssertEqual(bursts(since: mark), [])
    }

    func test_revertThenAPeersAccept_theAcceptStands() async throws {
        try await open()
        try await doc.acceptAnnotation(id: note)
        try await doc.flushBurstNow()
        let mark = doc.opLogMirrorCount
        try await doc.revertAcceptedAnnotation(id: note)
        try await peer(.claudeAccept, prior: "Alpha.", next: "Alpha SUGGESTED.")
        XCTAssertEqual(bursts(since: mark), [])
        try await assertAll("Alpha SUGGESTED.", .accepted)
    }

    /// No merge at the time: the peer's line is on disk when the burst goes
    /// out, and is read afterwards.
    func test_acceptThenTheBurst_thenAPeersOlderRevertArrives() async throws {
        try await open()
        try await doc.acceptAnnotation(id: note)
        let revert = Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(),
            device: "peer-mac", session: "peer", kind: .claudeAcceptRevert,
            changes: [.init(paragraphId: pid, prior: "Alpha SUGGESTED.", next: "Alpha.")],
            sequence: nil, provenance: .init(sessionId: "peer", sourceAnnotationId: note))
        try await doc.flushBurstNow()
        try await OpLogStore(projectURL: dir).append(revert)
        try await doc.handleExternalLogChange()
        try await assertAll("Alpha.", .open)
    }

    // MARK: - Typing around it

    func test_accept_typing_thenAPeersLine_keepsTheTypingWithItsPrior() async throws {
        try await open()
        let mark = doc.opLogMirrorCount
        try await doc.acceptAnnotation(id: note)
        doc.setFullText("Alpha SUGGESTED, and typed.\n\nBeta.\n\nLast.")
        try await peerLineElsewhere()
        XCTAssertEqual(bursts(since: mark), [.init(
            paragraphId: pid, prior: "Alpha SUGGESTED.", next: "Alpha SUGGESTED, and typed.")])
        try await assertAll("Alpha SUGGESTED, and typed.", .accepted, beta: "Beta PEER.")
    }

    func test_revert_typing_hasItsPrior() async throws {
        try await open()
        try await doc.acceptAnnotation(id: note)
        try await doc.flushBurstNow()
        let mark = doc.opLogMirrorCount
        try await doc.revertAcceptedAnnotation(id: note)
        doc.setFullText("Alpha, typed.\n\nBeta.\n\nLast.")
        try await doc.flushBurstNow()
        XCTAssertEqual(bursts(since: mark), [.init(
            paragraphId: pid, prior: "Alpha.", next: "Alpha, typed.")])
        try await assertAll("Alpha, typed.", .open)
    }

    /// Typed and un-bursted, then accepted over: the typing is saved first, as
    /// its own burst (told-not-silent plan 4, Task 4 fix round 1: an accept
    /// whose `prior` is not the logged text raises a note), so it is the
    /// accept line's `prior`; no burst after the accept emits the older text
    /// over it.
    func test_typing_accept_theOlderTextIsNotEmittedOverTheAccept() async throws {
        try await open()
        doc.setFullText("Alpha typed first.\n\nBeta.\n\nLast.")
        let mark = doc.opLogMirrorCount
        try await doc.acceptAnnotation(id: note)
        XCTAssertEqual(bursts(since: mark), [.init(paragraphId: pid, prior: "Alpha.", next: "Alpha typed first.")],
                       "the typing, saved before the accept")
        XCTAssertEqual(doc.opLogSnapshot.last { $0.kind == .claudeAccept }?.changes.first?.prior,
                       "Alpha typed first.")
        let afterAccept = doc.opLogMirrorCount
        try await doc.flushBurstNow()
        XCTAssertEqual(bursts(since: afterAccept), [])
        XCTAssertEqual(doc.maughamNotes().map(\.replacedText), [], "the writer's own typing raises no note")
        try await assertAll("Alpha SUGGESTED.", .accepted)
        try await doc.revertAcceptedAnnotation(id: note)
        try await assertAll("Alpha typed first.", .open)
    }

    /// Typing in another paragraph, and a paragraph made, before the accept:
    /// both still go out. The accept saves the buffer first (plan 4, Task 4
    /// fix round 1), so they go out before it.
    func test_accept_savesOtherTypingFirst() async throws {
        try await open()
        doc.setFullText("Alpha.\n\nBeta.\n\nTyped new.\n\nLast.")
        try await doc.acceptAnnotation(id: note)
        XCTAssertTrue(doc.pending.isEmpty())
        XCTAssertTrue(doc.opLogSnapshot.contains { $0.kind == .typingBurst && $0.changes.contains { $0.next == "Typed new." } },
                      "saved as a burst")
        try await peer(.claudeAcceptRevert, prior: "Alpha SUGGESTED.", next: "Alpha.")
        try await assertAll("Alpha.", .open, beta: "Beta.\n\nTyped new.")
    }

    /// #164: a paragraph typed new, a suggestion in it accepted inside the
    /// autosave window, then a crash (no close, no autosave): the paragraph
    /// comes back in its place with the accepted words.
    func test_acceptInABrandNewParagraphThenACrashKeepsIt() async throws {
        try await open()
        doc.setFullText("Alpha.\n\nBeta.\n\nNew.\n\nLast.")
        let newId = doc.sequence[2]
        note = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: newId, body: "b", suggestedText: "New SUGGESTED.")
        try await doc.acceptAnnotation(id: note)
        let reloaded = try await Document.load(
            url: doc.url, device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, "Alpha.\n\nBeta.\n\nNew SUGGESTED.\n\nLast.",
            "the new paragraph is in place with the accepted words")
        XCTAssertEqual(reloaded.sequence, doc.sequence, "in place, under its own id")
        await reloaded.close()
    }

    /// #164's second shape (#171 F6): a paragraph typed new, a suggestion in
    /// it accepted, the autosave runs, a peer's line is merged, then a crash
    /// (the instance dropped without `close()`): the paragraph is in place
    /// with the accepted words and the peer's text, and the accept's words
    /// are not emitted a second time.
    func test_newParagraph_accept_autosave_aPeersLine_thenACrash() async throws {
        try await open()
        doc.setFullText("Alpha.\n\nBeta.\n\nNew.\n\nLast.")
        let newId = doc.sequence[2]
        note = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: newId, body: "b", suggestedText: "New SUGGESTED.")
        try await doc.acceptAnnotation(id: note)
        try await doc.performAutosave()
        try await peerLineElsewhere()
        let expected = "Alpha.\n\nBeta PEER.\n\nNew SUGGESTED.\n\nLast."

        let reloaded = try await Document.load(
            url: doc.url, device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, expected, "in place, with the accepted words and the peer's")
        XCTAssertEqual(reloaded.sequence, doc.sequence, "under its own id")
        XCTAssertEqual(
            reloaded.annotations(filter: .init(statuses: nil)).first { $0.id == note }?.status,
            .accepted)

        // The accept's words ride its own line only: no burst names them.
        let emitted = try await ops().filter {
            $0.kind == .typingBurst && $0.changes.contains { $0.paragraphId == newId && $0.next == "New SUGGESTED." }
        }
        XCTAssertEqual(emitted, [], "the accept is not re-emitted by a burst")
        let accepts = try await ops().filter { $0.kind == .claudeAccept && $0.provenance?.sourceAnnotationId == note }
        XCTAssertEqual(accepts.count, 1, "and the reload emitted no second accept")
        await reloaded.close()
        let finalLog = render(try await ops())
        XCTAssertEqual(finalLog, expected, "the log's derive after the reload")
    }

    /// Accepted over a paragraph no burst has carried yet: its text is the
    /// accept's, and its place is still the ordering's to carry.
    func test_acceptOverAParagraphNoBurstCarried_keepsItsPlace() async throws {
        try await open()
        doc.setFullText("Alpha.\n\nBeta.\n\nNew.\n\nLast.")
        note = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: doc.sequence[2], body: "b", suggestedText: "New SUGGESTED.")
        try await doc.acceptAnnotation(id: note)
        XCTAssertTrue(doc.pending.isEmpty(), "premise: only the order is left to write")
        try await assertAll("Alpha.", .accepted, beta: "Beta.\n\nNew SUGGESTED.", logHoldsTyping: false)
    }

    // MARK: - A crash before the burst

    /// No autosave, so no pending file: the accept's own line is the text.
    func test_accept_thenACrashBeforeAnything() async throws {
        try await open()
        try await doc.acceptAnnotation(id: note)
        let reloaded = try await Document.load(
            url: doc.url, device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, "Alpha SUGGESTED.\n\nBeta.\n\nLast.")
        await reloaded.close()
        try await assertAll("Alpha SUGGESTED.", .accepted)
    }

    /// The autosave's file was written BEFORE the accept, holding the typed
    /// text: the crash must not put it back over the accept.
    func test_typing_autosave_accept_thenACrash() async throws {
        try await open()
        doc.setFullText("Alpha typed first.\n\nBeta.\n\nLast.")
        doc.pending.setSequence(doc.sequence, stampedFrom: doc.pendingStamp)
        try await doc.pending.flushToDisk(writtenAt: Date(timeIntervalSinceNow: -5))
        try await doc.acceptAnnotation(id: note)
        let reloaded = try await Document.load(
            url: doc.url, device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, "Alpha SUGGESTED.\n\nBeta.\n\nLast.")
        await reloaded.close()
    }

    /// A crash after the peer's Revert, with a file this Mac's autosave wrote
    /// between the accept and the merge.
    func test_accept_autosave_aPeersRevert_thenACrash() async throws {
        try await open()
        try await doc.acceptAnnotation(id: note)
        try await doc.performAutosave()
        try await OpLogStore(projectURL: dir).append(Op(
            opId: ULID.generate(), docId: doc.docId, at: Date(),
            device: "peer-mac", session: "peer", kind: .claudeAcceptRevert,
            changes: [.init(paragraphId: pid, prior: "Alpha SUGGESTED.", next: "Alpha.")],
            sequence: nil, provenance: .init(sessionId: "peer", sourceAnnotationId: note)))
        let reloaded = try await Document.load(
            url: doc.url, device: "m", session: "crash", presenter: nil)
        XCTAssertEqual(reloaded.displayText, "Alpha.\n\nBeta.\n\nLast.")
        await reloaded.close()
        try await doc.handleExternalLogChange()
        try await assertAll("Alpha.", .open)
    }

    /// Nor does the close's own burst.
    func test_accept_thenAClose_writesTheAcceptAlone() async throws {
        try await open()
        let mark = try await ops().count
        try await doc.acceptAnnotation(id: note)
        let url = doc.url
        await doc.close()
        let after = try await ops()
        XCTAssertEqual(after.count, mark + 1, "the accept and nothing else")
        doc = try await Document.load(url: url, device: "m", session: "s2", presenter: nil)
        try await assertAll("Alpha SUGGESTED.", .accepted)
    }

    // MARK: - Undo and redo of the accept

    func test_undoAndRedoOfTheAccept_thenAPeersRevert() async throws {
        try await open()
        let um = UndoManager()
        let mark = doc.opLogMirrorCount
        try await doc.acceptAnnotation(id: note, undoManager: um)
        um.undo()
        await doc.awaitPendingUndoWork()
        try await assertAll("Alpha.", .open)
        um.redo()
        await doc.awaitPendingUndoWork()
        try await assertAll("Alpha SUGGESTED.", .accepted)
        try await peer(.claudeAcceptRevert, prior: "Alpha SUGGESTED.", next: "Alpha.")
        try await assertAll("Alpha.", .open)
        XCTAssertEqual(bursts(since: mark), [])
    }

    // MARK: - Sealing and saving keep their times

    /// The burst after the accept used to seal it. With nothing left to emit
    /// it still does, so no reader waits longer for a signature.
    func test_theNextBurstStillSealsTheAccept() async throws {
        let state = OpLogDeviceState(fileURL: TestTemp.root
            .appendingPathComponent("AcceptOnce-\(UUID().uuidString).json"))
        Document.localIdentitiesForTesting = .forTesting(author: .softwareForTesting())
        Document.deviceStateForTesting = state
        defer {
            Document.localIdentitiesForTesting = nil
            Document.deviceStateForTesting = nil
        }
        let (d, url) = try makeTestProject(prefix: "AcceptOnce", initialMd: "Alpha.\n\nBeta.")
        dir = d
        doc = try await Document.load(url: url, actor: .author, session: "s", presenter: nil)
        doc.setFullText("Alpha.\n\nBeta.\n\nLast.")
        try await doc.flushBurstNow()
        pid = doc.sequence[0]
        note = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "b", suggestedText: "Alpha SUGGESTED.")
        try await doc.acceptAnnotation(id: note)
        let file = try OpLogStore.opLogFileURL(
            forDocId: doc.docId, deviceSlug: doc.opStore.identities.author.slug, in: dir)
        func endsOnASeal() throws -> Bool {
            let lines = try Data(contentsOf: file).split(separator: 0x0A)
            return OpLogChain.isSealLine(Data(try XCTUnwrap(lines.last)))
        }
        XCTAssertFalse(try endsOnASeal(), "premise: not sealed by the accept itself")
        try await doc.flushBurstNow()
        XCTAssertTrue(try endsOnASeal())
    }
}
