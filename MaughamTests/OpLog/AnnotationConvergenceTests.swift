import XCTest
import MaughamCore
@testable import Maugham

/// **Sync never changes the manuscript to settle a note** (RULING-33
/// withdrawn 2026-12-01; `docs/superpowers/specs/2026-12-01-remove-reject-repair-design.md`).
///
/// Status is the newest LIFECYCLE line; text is a fold of every line's
/// `changes`. A reject that beats an accept across a merge therefore leaves
/// the note rejected and the accepted words in the text, as an archive or a
/// stet over an accept always did. A merge used to rewrite the paragraph to
/// make the two agree, and could not tell the writer's own typing from the
/// accept's text. Now no merge changes a paragraph to settle a note, and a
/// reject that beats an accept makes the merge write nothing (the orphan sweep
/// still archives open notes on a paragraph a merge dropped). The writer takes
/// the words out (Reopen, Accept, Revert).
///
/// Lines the old repair wrote are in real logs, and an older Mac still writes
/// them: they fold, and History words them apart.
@MainActor
final class AnnotationConvergenceTests: XCTestCase {

    // MARK: - Harness

    /// A suggestion on the first paragraph, accepted locally — i.e. the text is
    /// spliced and the annotation reads `accepted`. Returns everything a peer
    /// op needs to land on top of it.
    private struct Spliced {
        let dir: URL
        let doc: Document
        let pid: String
        let annotationId: String
        let originalText: String
        let suggestedText: String
    }

    private func makeSplicedAccept(
        _ prefix: String, original: String = "Alpha original.",
        suggestion: String = "Alpha SUGGESTED."
    ) async throws -> Spliced {
        let (dir, docURL) = try makeTestProject(
            prefix: prefix, initialMd: "\(original)\n")
        let doc = try await Document.load(
            url: docURL, device: "test", session: "s", presenter: nil)
        let pid = try XCTUnwrap(doc.sequence.first)
        let aid = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "try this",
            suggestedText: suggestion)
        try await doc.acceptAnnotation(id: aid)
        XCTAssertEqual(doc.paragraph(id: pid), suggestion,
                       "precondition: the accept spliced the suggestion in")
        return Spliced(dir: dir, doc: doc, pid: pid, annotationId: aid,
                       originalText: original, suggestedText: suggestion)
    }

    /// A peer device's lifecycle op, written straight to the shared op log the
    /// way a synced file would arrive. `at` is irrelevant to both derivations;
    /// the opId is what orders them, and `ULID.generate()` here is newer than
    /// the local accept, which is the losing-race case.
    private func peerOp(
        _ kind: OpKind, for annotationId: String, doc: Document,
        userResponse: String? = nil
    ) -> Op {
        Op(opId: ULID.generate(), docId: doc.docId, at: Date(),
           device: "peer-mac", session: "peer-session",
           kind: kind, changes: [], sequence: nil,
           provenance: Op.Provenance(
            sessionId: "peer-session",
            sourceAnnotationId: annotationId,
            userResponse: userResponse))
    }

    private func status(_ doc: Document, _ id: String) -> AnnotationStatus? {
        doc.annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }?.status
    }

    /// The peer's line merges: appended to the shared log, then re-read.
    private func merge(_ op: Op, into doc: Document, _ dir: URL) async throws {
        try await OpLogStore(projectURL: dir).append(op)
        try await doc.handleExternalLogChange()
    }

    /// A line from another Mac that has nothing to do with the note.
    private func unrelatedLine(_ doc: Document, paragraph: String) -> Op {
        Op(opId: ULID.generate(), docId: doc.docId, at: Date(),
           device: "peer-mac", session: "peer-session", kind: .typingBurst,
           changes: [.init(paragraphId: paragraph, prior: "Beta.", next: "Beta, edited elsewhere.")],
           sequence: nil, provenance: nil)
    }

    /// What the retired repair wrote, as an old log or an older Mac holds it.
    private func oldRepairLine(_ s: Spliced, userResponse: String? = nil) -> Op {
        Op(opId: ULID.generate(), docId: s.doc.docId, at: Date(),
           device: "older-mac", session: "older", kind: .claudeReject,
           changes: [.init(paragraphId: s.pid, prior: s.suggestedText, next: s.originalText)],
           sequence: nil,
           provenance: Op.Provenance(
            sessionId: "older", synthesisSource: .rejectConvergence,
            sourceAnnotationId: s.annotationId, userResponse: userResponse))
    }

    /// `text` stands in `paragraphs`, in what the log on disk derives, and in
    /// the display text; the note is rejected; and the log on disk is
    /// `before` plus `merged` and nothing else.
    private func assertStands(
        _ text: String, _ doc: Document, _ dir: URL, pid: String, id: String,
        before: [Op], merged: [Op], file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let ops = try await OpLogStore(projectURL: dir).load(docId: doc.docId)
        let derived = Deriver.derive(ops: ops)
        XCTAssertEqual(doc.paragraph(id: pid), text, "paragraphs", file: file, line: line)
        XCTAssertEqual(derived.paragraphs[pid], text, "the log's derive", file: file, line: line)
        XCTAssertTrue(doc.displayText.contains(text), "displayText: \(doc.displayText)", file: file, line: line)
        XCTAssertEqual(status(doc, id), .rejected, file: file, line: line)
        XCTAssertEqual(
            AnnotationDeriver.derive(ops: ops, paragraphs: derived.paragraphs)
                .first { $0.id == id }?.status,
            .rejected, "any reader of the merged log", file: file, line: line)
        XCTAssertEqual(ops.map(\.opId), (before + merged).map(\.opId).sorted(),
                       "the merge appended no line of its own", file: file, line: line)
    }

    private func log(_ doc: Document, _ dir: URL) async throws -> [Op] {
        try await doc.flushBurstNow()
        return try await OpLogStore(projectURL: dir).load(docId: doc.docId)
    }

    // MARK: - The plain race

    func test_aRejectThatBeatsAnAccept_leavesTheWords_andTheMergeWritesNothing() async throws {
        let s = try await makeSplicedAccept("Converge-A")
        let before = try await log(s.doc, s.dir)

        let reject = peerOp(.claudeReject, for: s.annotationId, doc: s.doc)
        try await merge(reject, into: s.doc, s.dir)
        try await assertStands(s.suggestedText, s.doc, s.dir, pid: s.pid, id: s.annotationId,
                               before: before, merged: [reject])

        // Nor does any later merge.
        let later = peerOp(.claudeArchive, for: "01UNRELATED", doc: s.doc)
        try await merge(later, into: s.doc, s.dir)
        try await assertStands(s.suggestedText, s.doc, s.dir, pid: s.pid, id: s.annotationId,
                               before: before, merged: [reject, later])
        await s.doc.close()
    }

    /// The way out: Reopen, Accept (status only, so no line records its own
    /// text), Revert, and the paragraph is as it was before the accept.
    func test_theWayOutOfThePlainRace_isReopenAcceptRevert() async throws {
        let s = try await makeSplicedAccept("Converge-Out")
        try await merge(peerOp(.claudeReject, for: s.annotationId, doc: s.doc), into: s.doc, s.dir)

        try await s.doc.reopenAnnotation(id: s.annotationId)
        XCTAssertEqual(status(s.doc, s.annotationId), .open)
        XCTAssertEqual(s.doc.paragraph(id: s.pid), s.suggestedText)
        try await s.doc.acceptAnnotation(id: s.annotationId)
        XCTAssertEqual(status(s.doc, s.annotationId), .accepted)
        XCTAssertEqual(s.doc.paragraph(id: s.pid), s.suggestedText)
        XCTAssertEqual(s.doc.opLogSnapshot.last { $0.kind == .claudeAccept }?.changes, [])
        let ops = try await log(s.doc, s.dir)
        XCTAssertFalse(ops.contains {
            [.claudeAccept, .claudeAcceptRevert].contains($0.kind)
                && $0.changes.contains { $0.prior == $0.next }
        })
        try await s.doc.revertAcceptedAnnotation(id: s.annotationId)
        XCTAssertEqual(s.doc.paragraph(id: s.pid), s.originalText)
        XCTAssertEqual(status(s.doc, s.annotationId), .open)
        try await s.doc.flushBurstNow()
        let after = try await OpLogStore(projectURL: s.dir).load(docId: s.doc.docId)
        XCTAssertEqual(Deriver.derive(ops: after).paragraphs[s.pid], s.originalText)
        await s.doc.close()
    }

    // MARK: - The writer's own typing

    /// One Mac sets it up: accept, rewind to before it, make the change by
    /// hand, reject the note. Another Mac's unrelated line then merges.
    func test_typedByHandAfterARewind_thenRejected_anUnrelatedMergeKeepsTheTyping() async throws {
        let (dir, docURL) = try makeTestProject(
            prefix: "Converge-Rewind", initialMd: "Alpha original.\n\nBeta.\n")
        let doc = try await Document.load(
            url: docURL, device: "test", session: "s", presenter: nil)
        let pid = try XCTUnwrap(doc.sequence.first)
        let other = try XCTUnwrap(doc.sequence.last)
        let id = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "try this",
            suggestedText: "Alpha SUGGESTED.")
        let early = try await log(doc, dir).last?.opId
        try await doc.acceptAnnotation(id: id)
        _ = try await doc.restoreToOp(opId: XCTUnwrap(early))
        XCTAssertEqual(doc.paragraph(id: pid), "Alpha original.", "premise: rewound")
        XCTAssertEqual(status(doc, id), .open, "premise: the rewind reopened it")
        doc.setParagraph(id: pid, text: "Alpha SUGGESTED.")
        try await doc.flushBurstNow()
        try await doc.rejectAnnotation(id: id)
        let before = try await log(doc, dir)

        let line = unrelatedLine(doc, paragraph: other)
        try await merge(line, into: doc, dir)

        XCTAssertEqual(doc.paragraph(id: other), "Beta, edited elsewhere.", "control: it merged")
        try await assertStands("Alpha SUGGESTED.", doc, dir, pid: pid, id: id,
                               before: before, merged: [line])
        await doc.close()
    }

    /// No rewind: accept, a peer's archive, Reopen, and the writer puts the
    /// old words back. Accept now refuses; they make the change by hand.
    private func wordsPutBack(_ prefix: String) async throws -> Spliced {
        let s = try await makeSplicedAccept(prefix)
        try await merge(peerOp(.claudeArchive, for: s.annotationId, doc: s.doc), into: s.doc, s.dir)
        try await s.doc.reopenAnnotation(id: s.annotationId)
        try await type(s.originalText, s)
        return s
    }

    private func type(_ text: String, _ s: Spliced) async throws {
        s.doc.setParagraph(id: s.pid, text: text)
        try await s.doc.flushBurstNow()
    }

    func test_typedByHand_thenRejected_anUnrelatedMergeKeepsTheTyping() async throws {
        let s = try await wordsPutBack("Converge-type-reject")
        try await type(s.suggestedText, s)
        try await s.doc.rejectAnnotation(id: s.annotationId)
        let before = try await log(s.doc, s.dir)
        let line = peerOp(.claudeArchive, for: "01UNRELATED", doc: s.doc)
        try await merge(line, into: s.doc, s.dir)
        try await assertStands(s.suggestedText, s.doc, s.dir, pid: s.pid, id: s.annotationId,
                               before: before, merged: [line])
        await s.doc.close()
    }

    func test_rejected_thenTypedByHand_anUnrelatedMergeKeepsTheTyping() async throws {
        let s = try await wordsPutBack("Converge-reject-type")
        try await s.doc.rejectAnnotation(id: s.annotationId)
        try await type(s.suggestedText, s)
        let before = try await log(s.doc, s.dir)
        let line = peerOp(.claudeArchive, for: "01UNRELATED", doc: s.doc)
        try await merge(line, into: s.doc, s.dir)
        try await assertStands(s.suggestedText, s.doc, s.dir, pid: s.pid, id: s.annotationId,
                               before: before, merged: [line])
        await s.doc.close()
    }

    func test_typedByHand_thenAnotherDevicesRejectMerges_keepsTheTyping() async throws {
        let s = try await wordsPutBack("Converge-phone-reject")
        try await type(s.suggestedText, s)
        let before = try await log(s.doc, s.dir)
        let line = peerOp(.claudeReject, for: s.annotationId, doc: s.doc)
        try await merge(line, into: s.doc, s.dir)
        try await assertStands(s.suggestedText, s.doc, s.dir, pid: s.pid, id: s.annotationId,
                               before: before, merged: [line])
        await s.doc.close()
    }

    // MARK: - Lines the retired repair wrote

    /// An old log, or an older Mac still running the repair: its line folds
    /// (the text goes back, the note reads rejected, with its reason), live
    /// and at load alike, and this Mac adds nothing of its own.
    func test_anOldRepairLineStillFolds() async throws {
        let s = try await makeSplicedAccept("Converge-Old")
        let before = try await log(s.doc, s.dir)
        let reject = peerOp(.claudeReject, for: s.annotationId, doc: s.doc,
                            userResponse: "not in this scene")
        let repair = oldRepairLine(s, userResponse: "not in this scene")
        try await OpLogStore(projectURL: s.dir).append(reject)
        try await merge(repair, into: s.doc, s.dir)

        try await assertStands(s.originalText, s.doc, s.dir, pid: s.pid, id: s.annotationId,
                               before: before, merged: [reject, repair])
        XCTAssertEqual(
            s.doc.annotations(filter: AnnotationFilter(statuses: nil))
                .first { $0.id == s.annotationId }?.userResponse,
            "not in this scene")
        let onDisk = try await OpLogStore(projectURL: s.dir).load(docId: s.doc.docId)
        XCTAssertEqual(onDisk.last?.provenance?.synthesisSource, .rejectConvergence,
                       "the stamp decodes off disk")
        await s.doc.close()
    }

    // MARK: - Controls

    /// A reject that LOSES the race: the accept is the latest lifecycle op,
    /// the annotation reads `accepted`, and the suggestion is in the manuscript.
    func test_anAcceptThatBeatsARejectIsLeftAlone() async throws {
        let (dir, docURL) = try makeTestProject(
            prefix: "Converge-Loser", initialMd: "Alpha original.\n")
        let doc = try await Document.load(
            url: docURL, device: "test", session: "s", presenter: nil)
        let pid = try XCTUnwrap(doc.sequence.first)
        let aid = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "try this",
            suggestedText: "Alpha SUGGESTED.")

        // The peer's reject lands FIRST, then the local accept beats it.
        try await OpLogStore(projectURL: dir).append(
            peerOp(.claudeReject, for: aid, doc: doc))
        try await doc.handleExternalLogChange()
        try await doc.acceptAnnotation(id: aid)
        try await doc.handleExternalLogChange()

        XCTAssertEqual(status(doc, aid), .accepted)
        XCTAssertEqual(doc.paragraph(id: pid), "Alpha SUGGESTED.")
    }

    /// The writer typed over the accepted paragraph before the reject merged:
    /// their sentence stands, and nothing is written.
    func test_aRejectMergedOverTheWritersOwnEdit_leavesIt() async throws {
        let s = try await makeSplicedAccept("Converge-Drift")
        try await type("Alpha, and then a sentence of mine.", s)
        let before = try await log(s.doc, s.dir)
        let line = peerOp(.claudeReject, for: s.annotationId, doc: s.doc)
        try await merge(line, into: s.doc, s.dir)
        try await assertStands("Alpha, and then a sentence of mine.", s.doc, s.dir,
                               pid: s.pid, id: s.annotationId, before: before, merged: [line])
        await s.doc.close()
    }

    // MARK: - A withdrawn suggestion is not acceptable

    /// M5-AN-028. Deleting your own annotation is Maugham telling you it is
    /// gone — it vanishes from every surface at every status. Accepting it
    /// afterwards used to splice its replacement in anyway, with no row left to
    /// notice and no Revert to reach for.
    func test_acceptingAWithdrawnSuggestionDoesNotRewriteTheManuscript() async throws {
        let (_, docURL) = try makeTestProject(
            prefix: "Converge-Withdrawn", initialMd: "Alpha original.\n")
        let doc = try await Document.load(
            url: docURL, device: "test", session: "s", presenter: nil)
        let pid = try XCTUnwrap(doc.sequence.first)
        let sid = try await doc.addReviewerAnnotation(
            kind: .suggestedChange, paragraphId: pid, span: nil, body: "s",
            suggestedText: "REPLACED.", authorName: "D")
        try await doc.withdrawReviewerAnnotation(id: sid, authorName: "D")

        let before = doc.opLogSnapshot.count
        try await doc.acceptAnnotation(id: sid)

        XCTAssertEqual(doc.paragraph(id: pid), "Alpha original.")
        XCTAssertEqual(doc.opLogSnapshot.count, before,
                       "no accept op either — the refusal is before the append")
    }

    /// The retired repair's lines are an act of Maugham's, not the writer's,
    /// and they are still in logs: a row reading plainly "Rejected" would put
    /// them in the writer's column, the misattribution the `.rewind` /
    /// `.paragraphDeleted` arms beside it already exist to avoid.
    ///
    /// A source census rather than a mounted row: what is worth guarding is
    /// that the distinction is DRAWN at all, in whichever of the pane's files
    /// draws the row (`HistoryRow`, since #116 F11). If this
    /// fails because the pane was refactored, the question to ask is whether the
    /// new shape still tells the writer who moved their paragraph.
    func test_theHistoryPaneTellsTheRepairApartFromTheWritersOwnReject() throws {
        let source = try HistoryPaneSource.surfaceSource()
        XCTAssertTrue(source.contains(".rejectConvergence"),
                      "the pane must branch on the old repair's synthesis source")
        XCTAssertTrue(source.contains("Rejection applied"),
                      "and give it a badge of its own, not the writer's 'Rejected'")
        XCTAssertTrue(
            source.contains("Removed a change accepted on another device"),
            "and say in the expanded row why the paragraph moved")
    }

    /// The instruction has duration but it is not permanent: reopen the
    /// annotation and Accept works again. The guard reads the withdraw/reopen
    /// pair latest-first, exactly as the deriver does.
    func test_reopeningAWithdrawnSuggestionMakesItAcceptableAgain() async throws {
        let (_, docURL) = try makeTestProject(
            prefix: "Converge-Reopened", initialMd: "Alpha original.\n")
        let doc = try await Document.load(
            url: docURL, device: "test", session: "s", presenter: nil)
        let pid = try XCTUnwrap(doc.sequence.first)
        let sid = try await doc.addReviewerAnnotation(
            kind: .suggestedChange, paragraphId: pid, span: nil, body: "s",
            suggestedText: "REPLACED.", authorName: "D")
        try await doc.withdrawReviewerAnnotation(id: sid, authorName: "D")
        try await doc.reopenAnnotation(id: sid)

        try await doc.acceptAnnotation(id: sid)
        XCTAssertEqual(doc.paragraph(id: pid), "REPLACED.")
        XCTAssertEqual(status(doc, sid), .accepted)
    }
}
