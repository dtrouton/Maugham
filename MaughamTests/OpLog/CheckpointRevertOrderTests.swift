import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A checkpoint revert restores the chapter as it was** (recorded, not
/// guessed, plan 1 Task 7; #163; Denver, 2026-12-11: "the whole point of a
/// checkpoint restore is it restores the state and words as they were then").
/// Words, order and which paragraphs are in the chapter all return to the
/// checkpoint: paragraphs moved since go back, paragraphs written since leave
/// (History keeps them), paragraphs that had left come back as themselves,
/// with their notes. Through `Document.revertToCheckpoint` and the picker
/// that drives it, open or closed.
@MainActor
final class CheckpointRevertOrderTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private var rig: SyncRig?
    private var projectStore: ProjectStore?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
        projectStore = nil
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
    }

    private static let four = "Alpha.\n\nBeta.\n\nGamma.\n\nDelta."

    private func open(_ md: String, prefix: String) async throws -> Document {
        let (_, url) = try makeTestProject(prefix: prefix, initialMd: md)
        return try await Document.load(url: url, device: "test", session: "s", presenter: nil,
                                       burstIdle: .seconds(3600), burstMax: .seconds(3600))
    }

    private func status(_ doc: Document, _ note: String) -> AnnotationStatus? {
        doc.annotations(filter: .init(statuses: nil)).first { $0.id == note }?.status
    }

    private func reopens(_ doc: Document, of note: String) -> [Op] {
        doc.opLogSnapshot.filter {
            $0.kind == .annotationReopen && $0.provenance?.sourceAnnotationId == note
        }
    }

    private func page(_ doc: Document) -> [String] { doc.sequence.map { doc.paragraphs[$0] ?? "?" } }

    /// The newest op: a checkpoint's pointer for this document.
    private func pointer(_ doc: Document) throws -> String {
        try XCTUnwrap(doc.opLogSnapshot.last?.opId)
    }

    /// Beta deleted through the door, as the editor delivers it.
    private func deleteBeta(_ doc: Document) {
        doc.recordCommittedEdit(CommittedEdit(range: 6..<13, replacement: "", act: .typing))
        doc.setFullText(doc.displayText.replacingOccurrences(of: "Beta.\n\n", with: ""))
    }

    // MARK: - Order and membership, on both devices

    /// Move two paragraphs and add three after a checkpoint, revert: order
    /// and membership equal the checkpoint's on both Macs, and the three
    /// written since are in History, never lost.
    func test_aRevertPutsBackOrderAndMembershipOnBothDevices() async throws {
        let rig = try await SyncRig.book(Self.four, prefix: "revert-order")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        try await a.flush()
        let ids = a.doc.sequence
        let checkpointAt = try pointer(a.doc)

        a.doc.reorder(sequence: [ids[3], ids[1], ids[2], ids[0]])          // Delta and Alpha swap
        var added: [String] = []
        added.append(a.doc.insertParagraph(after: ids[3], text: "New one."))
        added.append(a.doc.insertParagraph(after: ids[2], text: "New two."))
        added.append(a.doc.insertParagraph(after: nil, text: "New three."))
        a.doc.setParagraph(id: ids[1], text: "Beta, rewritten.")
        try await a.flush()
        try await rig.settle()
        XCTAssertEqual(b.doc.sequence.count, 7, "premise: B has the moves and the three")

        let result = try await a.doc.revertToCheckpoint(pointer: checkpointAt, checkpointId: "ckpt-1")
        XCTAssertEqual(result.revertCounts,
                       Restore.RevertCounts(changed: 1, moved: 2, broughtBack: 0, removed: 3),
                       "Alpha and Delta swapped: two move back")
        try await rig.settle()

        for mac in [a, b] {
            XCTAssertEqual(mac.doc.sequence, ids, "\(mac.device): the checkpoint's order and membership")
            XCTAssertEqual(page(mac.doc), ["Alpha.", "Beta.", "Gamma.", "Delta."], "\(mac.device)")
            let logged = try await mac.logged()
            XCTAssertEqual(logged, Self.four, "\(mac.device): a cold read of the log agrees")
            let history = Deriver.absences(ops: mac.doc.opLogSnapshot)
            XCTAssertEqual(Set(history.filter { $0.absence == .removed }.map(\.id)), Set(added),
                           "\(mac.device): the three written since are in History")
        }
        let line = try XCTUnwrap(a.doc.opLogSnapshot.last { $0.kind == .checkpointRestore })
        XCTAssertEqual(line.sequence, ids, "the line stamps the checkpoint's order")
        XCTAssertEqual(Set((line.removed ?? []).map(\.paragraphId)), Set(added),
                       "and takes out the three, witnessed (the one removal door)")
        XCTAssertEqual(line.provenance?.sourceCheckpoint, "ckpt-1")
        XCTAssertNil(line.provenance?.synthesisSource, "no rewind window for TaskDeriver")
    }

    // MARK: - Two Macs at once (review I3)

    /// Both Macs' page and cold read, which must agree.
    private func agreed(_ rig: SyncRig) async throws -> [String] {
        let pages = rig.macs.map { page($0.doc) }
        XCTAssertEqual(pages[0], pages[1], "the two Macs agree on the page")
        XCTAssertEqual(rig.macs[0].doc.sequence, rig.macs[1].doc.sequence, "and on the order")
        for mac in rig.macs {
            let logged = try await mac.logged()
            XCTAssertEqual(logged, pages[0].joined(separator: "\n\n"),
                           "\(mac.device): a cold read of the log agrees")
        }
        return pages[0]
    }

    /// B reorders while A reverts, unseen by each other. The revert's line is
    /// the newer arrangement, so the checkpoint's order stands on both Macs,
    /// and the paragraph written since stays out (its removal is witnessed).
    func test_aReorderOnTheOtherMacWhileARevertRuns() async throws {
        let rig = try await SyncRig.book(Self.four, prefix: "revert-race-order")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        try await a.flush()
        let ids = a.doc.sequence
        let checkpointAt = try pointer(a.doc)
        let since = a.doc.insertParagraph(after: ids[3], text: "Since.")
        try await a.flush()
        try await rig.settle()
        XCTAssertTrue(b.doc.sequence.contains(since), "premise: B has the paragraph written since")

        b.doc.reorder(sequence: [ids[2], ids[0], ids[1], ids[3], since])
        try await b.flush()
        _ = try await a.doc.revertToCheckpoint(pointer: checkpointAt, checkpointId: "ckpt-1")
        try await rig.settle()

        let final = try await agreed(rig)
        XCTAssertEqual(final, ["Alpha.", "Beta.", "Gamma.", "Delta."])
        XCTAssertEqual(a.doc.sequence, ids, "the checkpoint's order, the newer arrangement")
    }

    /// The acts swapped: A reverts first; then B, not having merged A's line,
    /// reorders and flushes. The deciding rule is the newest arrangement
    /// line (`ParagraphMembership.resolveOrder`): B's reorder sorts after A's
    /// restore, so B's order stands on both Macs. Membership is still the
    /// checkpoint's: A's removal witnessed the paragraph written since, and
    /// B's line only arranged it (no edit), so it stays out (RULING-68).
    func test_aReorderOnTheOtherMacAfterARevertItHasNotSeen() async throws {
        let rig = try await SyncRig.book(Self.four, prefix: "revert-race-order-after")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        try await a.flush()
        let ids = a.doc.sequence
        let checkpointAt = try pointer(a.doc)
        let since = a.doc.insertParagraph(after: ids[3], text: "Since.")
        try await a.flush()
        try await rig.settle()
        XCTAssertTrue(b.doc.sequence.contains(since), "premise: B has the paragraph written since")

        _ = try await a.doc.revertToCheckpoint(pointer: checkpointAt, checkpointId: "ckpt-1")
        try await a.flush()
        b.doc.reorder(sequence: [ids[2], ids[0], ids[1], ids[3], since])
        try await b.flush()
        try await rig.settle()

        let final = try await agreed(rig)
        XCTAssertEqual(final, ["Gamma.", "Alpha.", "Beta.", "Delta."],
                       "B's newer arrangement, without the paragraph A's revert took out")
        XCTAssertEqual(a.doc.sequence, [ids[2], ids[0], ids[1], ids[3]])
    }

    /// B edits a paragraph written since, unseen by A, while A's revert takes
    /// it out: B's words were written over a paragraph B saw on the page, so
    /// it comes back with them, on both Macs (RULING-68: a paragraph leaves
    /// only by a witnessed removal, and the edit is newer than any witness).
    func test_anEditOnTheOtherMacToAParagraphWrittenSinceBringsItBack() async throws {
        let rig = try await SyncRig.book(Self.four, prefix: "revert-race-since")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        try await a.flush()
        let ids = a.doc.sequence
        let checkpointAt = try pointer(a.doc)
        let since = a.doc.insertParagraph(after: ids[3], text: "Since.")
        try await a.flush()
        try await rig.settle()

        b.doc.setParagraph(id: since, text: "Since, and more on B.")
        try await b.flush()
        _ = try await a.doc.revertToCheckpoint(pointer: checkpointAt, checkpointId: "ckpt-1")
        try await rig.settle()

        let final = try await agreed(rig)
        XCTAssertTrue(final.contains("Since, and more on B."),
                      "B's words come back on both Macs: \(final)")
    }

    /// B edits a paragraph A deleted after the checkpoint, unseen by A, and
    /// A's revert brings it back with the checkpoint's words. The lead's
    /// ruling (2026-12-13, review I2 of the fold guard): the revert stands
    /// on both Macs and B's unseen words wait in a "changed on two devices"
    /// note (RULING-69); the restore line's `prior` is the words A last saw.
    /// (Until then it recorded nothing and B's words were in History only.)
    /// More shapes in `RestoreOverUnseenWordsTests`.
    func test_anEditOnTheOtherMacToADepartedParagraphWhileARevertBringsItBack() async throws {
        let rig = try await SyncRig.book(Self.four, prefix: "revert-race-departed")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        try await a.flush()
        let ids = a.doc.sequence
        let checkpointAt = try pointer(a.doc)
        try await rig.settle()

        deleteBeta(a.doc)
        try await a.flush()
        b.doc.setParagraph(id: ids[1], text: "Beta, edited on B.")
        try await b.flush()
        _ = try await a.doc.revertToCheckpoint(pointer: checkpointAt, checkpointId: "ckpt-1")
        try await rig.settle()

        let final = try await agreed(rig)
        XCTAssertEqual(final, ["Alpha.", "Beta.", "Gamma.", "Delta."], "the revert stands: \(final)")
        for mac in rig.macs {
            XCTAssertEqual(mac.doc.maughamNotes().map(\.replacedText), ["Beta, edited on B."],
                           "\(mac.device): B's words wait in the note")
            XCTAssertEqual(mac.doc.maughamNotes().map(\.paragraphId), [ids[1]], "\(mac.device): on Beta")
        }
    }

    /// A paragraph that had left returns as itself, in its place, with the
    /// note the deletion's sweep archived reopened by Maugham's own line.
    func test_aParagraphThatHadLeftReturnsWithItsNoteReopened() async throws {
        let doc = try await open(Self.four, prefix: "revert-return")
        let ids = doc.sequence
        let note = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try await doc.flushBurstNow()
        let checkpointAt = try pointer(doc)
        deleteBeta(doc)
        try await doc.flushBurstNow()
        XCTAssertEqual(status(doc, note), .archived, "premise: the deletion's sweep archived it")

        let result = try await doc.revertToCheckpoint(pointer: checkpointAt, checkpointId: "ckpt-1")

        XCTAssertEqual(result.revertCounts, Restore.RevertCounts(broughtBack: 1))
        XCTAssertEqual(doc.sequence, ids, "Beta is back under its own id, in its place")
        XCTAssertEqual(status(doc, note), .open, "with its note open")
        let line = try XCTUnwrap(doc.opLogSnapshot.last { $0.kind == .checkpointRestore })
        XCTAssertEqual(line.restored, [ids[1]], "marked restored: a return, as itself")
        XCTAssertEqual(reopens(doc, of: note).map { $0.provenance?.synthesisSource }, [.paragraphDeleted],
                       "one reopen, Maugham's own, for the departure")
        await doc.close()
    }

    /// **The two reopens never answer one archive, nor fight.** A note the
    /// revert's own sweep archived (`.rewind`, its paragraph written since)
    /// comes back by the return journey; a note this Mac's deletion sweep
    /// archived (`.paragraphDeleted`) by the owed reopen; each gets exactly
    /// one reopen line, and a note the writer archived stays archived.
    func test_theReturnJourneyAndTheOwedReopenEachAnswerTheirOwnArchiveOnce() async throws {
        let doc = try await open("Alpha.\n\nBeta.\n\nGamma.", prefix: "revert-two-reopens")
        let ids = doc.sequence
        try await doc.flushBurstNow()
        let early = try pointer(doc)
        let delta = doc.insertParagraph(after: ids[2], text: "Delta.")
        try await doc.flushBurstNow()
        let onDelta = try await doc.addAnnotation(kind: .comment, paragraphId: delta, body: "on Delta")
        let writersOwn = try await doc.addAnnotation(kind: .comment, paragraphId: delta, body: "put down")
        try await doc.archiveAnnotation(id: writersOwn)
        let onBeta = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try await doc.flushBurstNow()
        let later = try pointer(doc)

        _ = try await doc.revertToCheckpoint(pointer: early, checkpointId: "ckpt-early")
        XCTAssertEqual(doc.sequence, ids, "premise: Delta, written since, left")
        XCTAssertEqual(status(doc, onDelta), .archived, "premise: the revert's sweep archived its note")
        deleteBeta(doc)
        try await doc.flushBurstNow()
        XCTAssertEqual(status(doc, onBeta), .archived, "premise: the deletion's sweep archived Beta's")

        let result = try await doc.revertToCheckpoint(pointer: later, checkpointId: "ckpt-later")

        XCTAssertEqual(doc.sequence, ids + [delta], "both come back, in their places")
        XCTAssertEqual(status(doc, onDelta), .open)
        XCTAssertEqual(status(doc, onBeta), .open)
        XCTAssertEqual(status(doc, writersOwn), .archived, "the writer's own archive stands")
        XCTAssertEqual(reopens(doc, of: onDelta).map { $0.provenance?.synthesisSource }, [.rewind],
                       "the return journey answers the revert's archive, once")
        XCTAssertEqual(reopens(doc, of: onBeta).map { $0.provenance?.synthesisSource }, [.paragraphDeleted],
                       "the owed reopen answers the deletion's archive, once")
        XCTAssertEqual(reopens(doc, of: writersOwn), [])
        XCTAssertEqual(result.travelReopenedAnnotationIds, [onDelta])
        await doc.close()
        // A cold open owes nothing more: no second reopen for either.
        let again = try await Document.load(url: doc.url, device: "test", session: "s2", presenter: nil)
        XCTAssertEqual(reopens(again, of: onDelta).count, 1)
        XCTAssertEqual(reopens(again, of: onBeta).count, 1)
        await again.close()
    }

    // MARK: - Review Focus 4

    /// A chapter whose old lines carry no order: the checkpoint's order comes
    /// from `deriveWithSequenceFallback`, every paragraph is kept, and a
    /// paragraph written since (also with no order) leaves.
    func test_revertOfALogWithNoRecordedOrderKeepsEveryParagraph() async throws {
        let (dir, url) = try makeTestProject(prefix: "revert-legacy", initialMd: "One.\n\nTwo.")
        let opStore = OpLogStore(projectURL: dir)
        func burst(_ changes: [Op.ParagraphChange]) -> Op {
            Op(opId: ULID.generate(), docId: "doc-test", at: Date(), device: "m",
               session: "legacy", kind: .typingBurst, changes: changes, sequence: nil)
        }
        let seed = burst([.init(paragraphId: "a1b2", prior: nil, next: "One."),
                          .init(paragraphId: "c3d4", prior: nil, next: "Two.")])
        try await opStore.append(seed)
        try await opStore.append(burst([.init(paragraphId: "a1b2", prior: "One.", next: "One, since."),
                                        .init(paragraphId: "e5f6", prior: nil, next: "Three.")]))
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: nil)
        let logged = try await doc.opLog()
        XCTAssertFalse(logged.contains { $0.sequence != nil && $0.opId <= seed.opId },
                       "premise: the checkpoint's lines carry no order")
        XCTAssertTrue(Deriver.derive(ops: [seed]).sequence.isEmpty,
                      "premise: the plain fold gives the checkpoint no order at all")

        let result = try await doc.revertToCheckpoint(pointer: seed.opId, checkpointId: "ckpt-legacy")

        XCTAssertEqual(doc.sequence, ["a1b2", "c3d4"], "every paragraph the checkpoint held, in order")
        XCTAssertEqual(page(doc), ["One.", "Two."])
        XCTAssertEqual(result.revertCounts, Restore.RevertCounts(changed: 1, removed: 1))
        let cold = Document.reconcile(derived: Deriver.deriveWithSequenceFallback(ops: try await doc.opLog()))
        XCTAssertEqual(cold.sequence, ["a1b2", "c3d4"], "a cold read agrees: the chapter never empties")
        await doc.close()
    }

    /// The ⌘Z of a revert on that same legacy log puts back the chapter from
    /// before the revert, all three paragraphs in their order, in memory, in
    /// a cold fold and in the render: the undo derives with the sequence
    /// fallback too, and never empties the chapter (review I1).
    func test_undoOfARevertOfALogWithNoRecordedOrderKeepsEveryParagraph() async throws {
        let (dir, url) = try makeTestProject(prefix: "revert-legacy-undo", initialMd: "One.\n\nTwo.")
        let opStore = OpLogStore(projectURL: dir)
        func burst(_ changes: [Op.ParagraphChange]) -> Op {
            Op(opId: ULID.generate(), docId: "doc-test", at: Date(), device: "m",
               session: "legacy", kind: .typingBurst, changes: changes, sequence: nil)
        }
        let seed = burst([.init(paragraphId: "a1b2", prior: nil, next: "One."),
                          .init(paragraphId: "c3d4", prior: nil, next: "Two.")])
        try await opStore.append(seed)
        try await opStore.append(burst([.init(paragraphId: "a1b2", prior: "One.", next: "One, since."),
                                        .init(paragraphId: "e5f6", prior: nil, next: "Three.")]))
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: nil)
        let before = (doc.sequence, page(doc))
        XCTAssertEqual(before.1, ["One, since.", "Two.", "Three."], "premise")

        let um = UndoManager()
        _ = try await doc.revertToCheckpointUndoable(
            pointer: seed.opId, checkpointId: "ckpt-legacy", undoManager: um)
        XCTAssertEqual(page(doc), ["One.", "Two."], "premise: reverted")

        um.undo(); await doc.awaitPendingUndoWork()
        XCTAssertEqual(doc.sequence, before.0, "⌘Z: every paragraph from before the revert, in order")
        XCTAssertEqual(page(doc), before.1)
        let cold = Document.reconcile(derived: Deriver.deriveWithSequenceFallback(ops: try await doc.opLog()))
        XCTAssertEqual(cold.sequence, before.0, "a cold fold agrees")
        try await doc.performAutosave()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       "One, since.\n\nTwo.\n\nThree.", "and the render")
        await doc.close()
    }

    /// The refusal of an empty moment is the checkpoint revert's alone:
    /// never History's own rewind, and never the ⌘Z of either, whose target
    /// is a state the chapter really had (re-review N1).
    func test_anEmptyMomentIsRefusedForTheRevertOnly() {
        let some = Deriver.deriveWithSequenceFallback(ops: [
            Op(opId: ULID.generate(), docId: "d", at: Date(), device: "m", session: "s",
               kind: .typingBurst, changes: [.init(paragraphId: "a1b2", prior: nil, next: "One.")],
               sequence: ["a1b2"])])
        let none = Deriver.deriveWithSequenceFallback(ops: [])
        XCTAssertTrue(Document.refusesAsEmpty(act: .checkpointRevert("c"), current: some, target: none))
        XCTAssertFalse(Document.refusesAsEmpty(act: .undoRewind, current: some, target: none),
                       "a chapter can really be empty: ⌘Z back to it is never refused")
        XCTAssertFalse(Document.refusesAsEmpty(act: .rewind(.rewind), current: some, target: none))
        XCTAssertFalse(Document.refusesAsEmpty(act: .undoRewind, current: some, target: some))
    }

    /// A chapter can really be empty, and ⌘Z back to it works (re-review
    /// N1): every word deleted, then History's Restore of an earlier moment,
    /// or a single open chapter's Revert, then ⌘Z — the chapter is empty
    /// again, in memory and in a cold fold, and ⇧⌘Z brings the text back.
    func test_undoBackToAnEmptiedChapterWorks_afterARestoreAndAfterARevert() async throws {
        for viaRevert in [false, true] {
            let doc = try await open("Alpha.\n\nBeta.", prefix: "revert-undo-empty-\(viaRevert)")
            try await doc.flushBurstNow()
            let earlier = try pointer(doc)
            doc.recordCommittedEdit(CommittedEdit(
                range: 0..<doc.displayText.utf16.count, replacement: "", act: .typing))
            doc.setFullText("")
            try await doc.flushBurstNow()
            XCTAssertEqual(doc.sequence, [], "premise: the chapter is empty")

            let um = UndoManager()
            if viaRevert {
                _ = try await doc.revertToCheckpointUndoable(
                    pointer: earlier, checkpointId: "ckpt-1", undoManager: um)
            } else {
                _ = try await doc.restoreToOpUndoable(opId: earlier, undoManager: um)
            }
            XCTAssertEqual(page(doc), ["Alpha.", "Beta."], "premise: the text is back (revert: \(viaRevert))")

            um.undo(); await doc.awaitPendingUndoWork()
            XCTAssertEqual(doc.sequence, [], "⌘Z: empty again, as it was (revert: \(viaRevert))")
            XCTAssertEqual(doc.displayText, "")
            let cold = Document.reconcile(derived: Deriver.deriveWithSequenceFallback(ops: try await doc.opLog()))
            XCTAssertEqual(cold.sequence, [], "a cold fold agrees (revert: \(viaRevert))")

            um.redo(); await doc.awaitPendingUndoWork()
            XCTAssertEqual(page(doc), ["Alpha.", "Beta."], "⇧⌘Z: back again (revert: \(viaRevert))")
            await doc.close()
        }
    }

    /// A checkpoint whose state holds no paragraph, over a chapter that has
    /// some, is refused and writes nothing.
    func test_aRevertToAnEmptyMomentIsRefusedAndWritesNothing() async throws {
        let doc = try await open("Alpha.\n\nBeta.", prefix: "revert-empty")
        try await doc.flushBurstNow()
        let before = doc.opLogSnapshot.count

        do {
            _ = try await doc.revertToCheckpoint(pointer: "0", checkpointId: "ckpt-before-all")
            XCTFail("an empty moment must be refused")
        } catch is Document.RevertRefused {}

        XCTAssertEqual(doc.opLogSnapshot.count, before, "nothing written")
        XCTAssertEqual(page(doc), ["Alpha.", "Beta."])
        await doc.close()
    }

    // MARK: - An open editor, and ⌘Z

    /// After a revert the identity door stands on the reverted page: the next
    /// keystroke is chosen from the edit, with its ids, and nothing falls back.
    func test_theNextKeystrokeAfterARevertIsChosenNotGuessed() async throws {
        let (dir, url) = try makeTestProject(prefix: "revert-door", initialMd: Self.four)
        let counter = IdentityFallbackCounter(projectRoot: dir, device: DeviceSlug.make(from: "test"))
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: nil,
                                          burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let ids = doc.sequence
        try await doc.flushBurstNow()
        let checkpointAt = try pointer(doc)
        doc.reorder(sequence: [ids[2], ids[0], ids[1], ids[3]])
        _ = doc.insertParagraph(after: ids[3], text: "Since.")
        try await doc.flushBurstNow()

        _ = try await doc.revertToCheckpoint(pointer: checkpointAt, checkpointId: "ckpt-1")
        XCTAssertEqual(doc.displayText, Self.four, "premise: the page shows the checkpoint")

        // Type " Still." at the end of Beta.
        let end = (Self.four as NSString).range(of: "Beta.").upperBound
        doc.recordCommittedEdit(CommittedEdit(range: end..<end, replacement: " Still.", act: .typing))
        doc.setFullText(Self.four.replacingOccurrences(of: "Beta.", with: "Beta. Still."))

        XCTAssertEqual(doc.lastIdentityOutcome?.slots, ids.map { .kept($0) }, "chosen from the edit")
        XCTAssertEqual(doc.sequence, ids)
        XCTAssertEqual(counter.counts, [:], "nothing fell back")
        withExtendedLifetime(counter) {}
        await doc.close()
    }

    /// ⌘Z puts the chapter back as it was before the revert — words, order
    /// and membership — and ⇧⌘Z reverts again.
    func test_undoOfARevertPutsTheChapterBackAsItWasBeforeIt() async throws {
        let doc = try await open(Self.four, prefix: "revert-undo")
        let ids = doc.sequence
        let note = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try await doc.flushBurstNow()
        let checkpointAt = try pointer(doc)
        deleteBeta(doc)
        doc.reorder(sequence: [ids[3], ids[0], ids[2]])
        let since = doc.insertParagraph(after: ids[2], text: "Since.")
        try await doc.flushBurstNow()
        let beforeRevert = (doc.sequence, page(doc))

        let um = UndoManager()
        _ = try await doc.revertToCheckpointUndoable(
            pointer: checkpointAt, checkpointId: "ckpt-1", undoManager: um)
        XCTAssertEqual(doc.sequence, ids, "premise: reverted")
        XCTAssertEqual(status(doc, note), .open, "premise: Beta's note came back")
        XCTAssertEqual(um.undoActionName, "Revert to Checkpoint")

        um.undo(); await doc.awaitPendingUndoWork()
        XCTAssertEqual(doc.sequence, beforeRevert.0, "⌘Z: the order and membership from before")
        XCTAssertEqual(page(doc), beforeRevert.1, "and the words")
        XCTAssertTrue(doc.sequence.contains(since))
        XCTAssertEqual(status(doc, note), .archived, "Beta left again, and its note with it")
        let cold = Document.reconcile(derived: Deriver.deriveWithSequenceFallback(ops: try await doc.opLog()))
        XCTAssertEqual(cold.sequence, beforeRevert.0, "a cold read agrees")

        um.redo(); await doc.awaitPendingUndoWork()
        XCTAssertEqual(doc.sequence, ids, "⇧⌘Z: reverted again")
        XCTAssertEqual(status(doc, note), .open)
        await doc.close()
    }

    /// M1 (plan 2a Task 6): B moves a paragraph after A's revert, and the
    /// move merges into A; then A presses ⌘Z on the revert. The words are as
    /// the revert left them, but the order is B's: the undo is declined, as
    /// for words, and B's order stands on both Macs. (It used to compare the
    /// words alone, and undid B's move untold.)
    func test_undoOfARevertIsDeclinedAfterAnotherMacsMoveMerges() async throws {
        let rig = try await SyncRig.book(Self.four, prefix: "revert-undo-move")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        try await a.flush()
        let ids = a.doc.sequence
        let checkpointAt = try pointer(a.doc)
        _ = a.doc.insertParagraph(after: ids[3], text: "Since.")
        try await a.flush()
        try await rig.settle()

        let um = UndoManager()
        _ = try await a.doc.revertToCheckpointUndoable(
            pointer: checkpointAt, checkpointId: "ckpt-1", undoManager: um)
        try await rig.settle()
        XCTAssertEqual(b.doc.sequence, ids, "premise: B has the revert")

        let moved = [ids[2], ids[0], ids[1], ids[3]]
        b.doc.reorder(sequence: moved)
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.doc.sequence, moved, "premise: B's move merged into A")
        XCTAssertEqual(page(a.doc).sorted(), ["Alpha.", "Beta.", "Delta.", "Gamma."], "premise: the same words")
        let lines = a.doc.opLogSnapshot.count

        um.undo(); await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.doc.sequence, moved, "declined: B's order stands")
        XCTAssertEqual(a.doc.opLogSnapshot.count, lines, "and nothing was written")
        try await rig.settle()
        let final = try await agreed(rig)
        XCTAssertEqual(final, ["Gamma.", "Alpha.", "Beta.", "Delta."])
    }

    /// A task paragraph written before the checkpoint and deleted since comes
    /// back with the revert as the same task: the restore writes the log's
    /// own words, anchor included (unlike the door's return, Task 5's gap).
    func test_aRevertBringsBackATaskParagraphAsTheSameTask() async throws {
        let doc = try await open("Alpha.\n\nBeta.", prefix: "revert-task")
        let ids = doc.sequence
        doc.setParagraph(id: ids[1], text: "- [ ] do it")
        try await doc.flushBurstNow()
        let all = TaskFilter(scope: .document(docId: doc.docId), statuses: Set(TaskStatus.allCases))
        let task = try XCTUnwrap(doc.tasks(filter: all).first, "premise: an inline task")
        try await doc.flushBurstNow()   // the derive's minted anchor reaches the log
        XCTAssertTrue(doc.opLogSnapshot.contains { $0.changes.contains { $0.next.contains("<!--t-\(task.id.split(separator: ":").last ?? "")-->") } },
                      "premise: the checkpoint's words carry the task's anchor")
        let checkpointAt = try pointer(doc)
        doc.deleteParagraph(id: ids[1])
        try await doc.flushBurstNow()
        XCTAssertTrue(doc.tasks(filter: .init(scope: .document(docId: doc.docId))).isEmpty,
                      "premise: the task left with its paragraph")

        _ = try await doc.revertToCheckpoint(pointer: checkpointAt, checkpointId: "ckpt-1")

        XCTAssertEqual(doc.sequence, ids)
        let back = doc.tasks(filter: all)
        XCTAssertEqual(back.map(\.id), [task.id], "the same task, its anchor back")
        XCTAssertEqual(back.first?.status, .open)
        await doc.close()
    }

    // MARK: - Through the picker: a closed piece, and the sentences

    private func openBook() async throws -> (DocumentStore, URL) {
        let (dir, _) = try makeTestProject(prefix: "revert-picker", initialMd: Self.four)
        let identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: dir.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: dir.appendingPathComponent("registry-cache.json"),
            identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: dir.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
        let store = try await DocumentStore.open(url: dir)
        let projectStore = try await ProjectStore.load(from: dir)
        projectStore.documentStore = store
        store.projectStore = projectStore
        self.projectStore = projectStore
        addTeardownBlock { await store.close() }
        return (store, dir)
    }

    private func picker(_ pointer: String, _ dir: URL, _ store: DocumentStore,
                        undoManager: UndoManager? = nil) -> PartialRestorePicker {
        PartialRestorePicker(
            checkpoint: Checkpoint(
                checkpointId: "ckpt-picker", label: "Then", labelSource: .user,
                at: Date(), device: "m", activeDoc: "doc-test",
                docPointers: ["doc-test": pointer], manuscriptWordCount: 4),
            projectURL: dir, activeDocId: "doc-test", allDocIds: ["doc-test"], figures: [],
            device: DeviceIdentity.author.deviceId, session: "s",
            docPaths: ["doc-test": "manuscript/c1.md"],
            documentStore: store, undoManager: undoManager, onComplete: {}, onCancel: {})
    }

    private func load(_ dir: URL) async throws -> Document {
        try await Document.load(url: dir.appendingPathComponent("manuscript/c1.md"),
                                actor: .author, session: "edit", presenter: nil)
    }

    /// A closed piece reverts the same way: loaded through the door-checked
    /// route, reverted, closed; its file is the checkpoint's clean render.
    func test_aClosedPieceRevertsTheSameWay() async throws {
        let (store, dir) = try await openBook()
        let first = try await load(dir)
        let ids = first.sequence
        try await first.flushBurstNow()
        let checkpointAt = try pointer(first)
        first.reorder(sequence: [ids[1], ids[0], ids[2], ids[3]])
        _ = first.insertParagraph(after: ids[3], text: "Since.")
        try await first.flushBurstNow()
        await first.close()
        let sheet = picker(checkpointAt, dir, store)

        let preview = await sheet.revertPreview(for: .document("doc-test"))
        let outcome = await sheet.revert(.document("doc-test"))

        XCTAssertEqual(preview, "Reverting will move 1 paragraph back and remove 1 written since.")
        XCTAssertNil(outcome.sheet, "everything asked for was done")
        XCTAssertEqual(outcome.result, "Reverted: 1 moved, 1 removed.")
        XCTAssertNil(store.document(forDocId: "doc-test"), "the piece was closed again")
        let md = try String(contentsOf: dir.appendingPathComponent("manuscript/c1.md"), encoding: .utf8)
        XCTAssertEqual(md.trimmingCharacters(in: .whitespacesAndNewlines), Self.four,
                       "the file is the checkpoint's clean render")
        let reopened = try await load(dir)
        XCTAssertEqual(reopened.sequence, ids, "order and membership as they were")
        await reopened.close()
        let after = await sheet.revertPreview(for: .document("doc-test"))
        XCTAssertEqual(after, "Nothing to revert: the text is as it was then.")
    }

    /// An open document reverts through the window's `Document`, and its ⌘Z
    /// lands on the window's undo manager.
    func test_anOpenDocumentRevertsInPlaceWithItsUndo() async throws {
        let (store, dir) = try await openBook()
        let doc = try await load(dir)
        store.register(document: doc, for: "manuscript/c1.md")
        let ids = doc.sequence
        try await doc.flushBurstNow()
        let checkpointAt = try pointer(doc)
        doc.setParagraph(id: ids[0], text: "Alpha, since.")
        try await doc.flushBurstNow()
        let um = UndoManager()

        let outcome = await picker(checkpointAt, dir, store, undoManager: um).revert(.document("doc-test"))

        XCTAssertEqual(outcome.result, "Reverted: 1 changed.")
        XCTAssertEqual(page(doc), ["Alpha.", "Beta.", "Gamma.", "Delta."], "the open document shows it")
        XCTAssertTrue(um.canUndo, "the revert's ⌘Z is on the window's manager")
        um.undo(); await doc.awaitPendingUndoWork()
        XCTAssertEqual(doc.paragraphs[ids[0]], "Alpha, since.")
        await doc.close()
    }

    /// **The Document layer only**: a whole-project revert registers no ⌘Z,
    /// and its wrapper (`revertToCheckpointUndoable` with no manager) clears
    /// no stack (the lead's ruling on review I2: a ⌘Z that undid only the
    /// open chapter would leave the book half reverted). No editor is
    /// mounted here: in the app, an open chapter whose text the revert
    /// changes clears its own window's steps through the editor's external
    /// apply, as any external apply does, and that clear stays (re-review N2).
    func test_aWholeProjectRevertRegistersNoUndoAndItsWrapperClearsNoStack() async throws {
        let (store, dir) = try await openBook()
        let doc = try await load(dir)
        store.register(document: doc, for: "manuscript/c1.md")
        let ids = doc.sequence
        try await doc.flushBurstNow()
        let checkpointAt = try pointer(doc)
        doc.setParagraph(id: ids[0], text: "Alpha, since.")
        try await doc.flushBurstNow()
        let um = UndoManager()
        final class Box: NSObject {}
        let box = Box()
        um.beginUndoGrouping(); um.registerUndo(withTarget: box) { _ in }; um.setActionName("Typing"); um.endUndoGrouping()

        let outcome = await picker(checkpointAt, dir, store, undoManager: um).revert(.wholeProject)

        XCTAssertEqual(outcome.result, "Reverted: 1 changed.")
        XCTAssertEqual(page(doc), ["Alpha.", "Beta.", "Gamma.", "Delta."], "the open chapter shows it")
        XCTAssertEqual(um.undoActionName, "Typing",
                       "no ⌘Z registered, and the wrapper left the stack as it was")
        await doc.close()
    }

    /// A revert that would be refused is said to be refused before Revert,
    /// never promised; and the attempt leaves the undo stack as it was
    /// (review M1).
    func test_aRefusedRevertIsSaidBeforeAndClearsNoStack() async throws {
        let (store, dir) = try await openBook()
        let doc = try await load(dir)
        store.register(document: doc, for: "manuscript/c1.md")
        try await doc.flushBurstNow()
        let sheet = picker("0", dir, store)

        let preview = await sheet.revertPreview(for: .document("doc-test"))
        XCTAssertEqual(preview, "Can't revert C1: the checkpoint holds none of its text.")

        let um = UndoManager()
        final class Box: NSObject {}
        let box = Box()
        um.beginUndoGrouping(); um.registerUndo(withTarget: box) { _ in }; um.setActionName("Typing"); um.endUndoGrouping()
        do {
            _ = try await doc.revertToCheckpointUndoable(pointer: "0", checkpointId: "c", undoManager: um)
            XCTFail("refused")
        } catch is Document.RevertRefused {}
        XCTAssertEqual(um.undoActionName, "Typing", "the stack is as it was")
        XCTAssertFalse(doc._undoCoherentApplyPending, "and no apply flag is left set")
        await doc.close()
    }

    /// The notes archived with the paragraphs a revert removes are named
    /// before and after (review M2; RULING-28, RULING-52).
    func test_theNotesArchivedWithRemovedParagraphsAreNamedBeforeAndAfter() async throws {
        let (store, dir) = try await openBook()
        let first = try await load(dir)
        let ids = first.sequence
        try await first.flushBurstNow()
        let checkpointAt = try pointer(first)
        let since = first.insertParagraph(after: ids[3], text: "Since.")
        _ = try await first.addAnnotation(kind: .comment, paragraphId: since, body: "on Since")
        _ = try await first.addAnnotation(kind: .comment, paragraphId: since, body: "and again")
        // A craft note on it is neither swept nor counted (re-review M2): the
        // sweep and the preview share one filter (open, not a craft note), and
        // a craft note derives no paragraph at all (`AnnotationDeriver`), so
        // neither can reach it on a removed paragraph.
        let craft = try await first.addAnnotation(kind: .craftNote, paragraphId: since, body: "craft")
        try await first.flushBurstNow()
        await first.close()
        let sheet = picker(checkpointAt, dir, store)

        let preview = await sheet.revertPreview(for: .document("doc-test"))
        let outcome = await sheet.revert(.document("doc-test"))

        XCTAssertEqual(preview, "Reverting will remove 1 paragraph written since and archive 2 notes on it.")
        XCTAssertEqual(outcome.result, "Reverted: 1 removed, 2 notes archived.")
        let after = try await load(dir)
        XCTAssertFalse(after.opLogSnapshot.contains {
            $0.kind == .claudeArchive && $0.provenance?.sourceAnnotationId == craft
        }, "the craft note was not archived")
        await after.close()
    }

    // MARK: - The sentences

    /// The archive clause rides after the removal it belongs to.
    func test_theArchiveClause() {
        typealias C = Restore.RevertCounts
        XCTAssertEqual(C(removed: 1, archived: 1).previewSentence,
                       "Reverting will remove 1 paragraph written since and archive 1 note on it.")
        XCTAssertEqual(C(changed: 2, moved: 1, removed: 3, archived: 2).previewSentence,
                       "Reverting will change 2 paragraphs, move 1 back, remove 3 written since, and archive 2 notes on them.")
        XCTAssertEqual(C(changed: 2, moved: 1, removed: 3, archived: 2).resultSentence,
                       "Reverted: 2 changed, 1 moved, 3 removed, 2 notes archived.")
        XCTAssertEqual(C(removed: 1, archived: 1).resultSentence, "Reverted: 1 removed, 1 note archived.")
    }

    /// Every combination of the four clauses, the all-zero one included, for
    /// the preview and the result line; the noun rides on the first clause.
    func test_thePreviewAndResultSentencesForEveryCombination() {
        typealias C = Restore.RevertCounts
        var seen = 0
        for mask in 0..<16 {
            let c = C(changed: mask & 1 != 0 ? 2 : 0, moved: mask & 2 != 0 ? 3 : 0,
                      broughtBack: mask & 4 != 0 ? 4 : 0, removed: mask & 8 != 0 ? 5 : 0)
            var preview: [String] = [], result: [String] = []
            func noun(_ n: Int) -> String { preview.isEmpty ? "\(n) paragraphs" : "\(n)" }
            if c.changed > 0 { preview.append("change \(noun(2))"); result.append("2 changed") }
            if c.moved > 0 { preview.append("move \(noun(3)) back"); result.append("3 moved") }
            if c.broughtBack > 0 { preview.append("bring back \(noun(4))"); result.append("4 brought back") }
            if c.removed > 0 { preview.append("remove \(noun(5)) written since"); result.append("5 removed") }
            let listed: String
            switch preview.count {
            case 0: listed = ""
            case 1: listed = preview[0]
            case 2: listed = preview.joined(separator: " and ")
            default: listed = preview.dropLast().joined(separator: ", ") + ", and " + preview.last!
            }
            XCTAssertEqual(c.previewSentence,
                           preview.isEmpty ? "Nothing to revert: the text is as it was then."
                                           : "Reverting will \(listed).", "mask \(mask)")
            XCTAssertEqual(c.resultSentence,
                           result.isEmpty ? nil : "Reverted: \(result.joined(separator: ", ")).", "mask \(mask)")
            seen += 1
        }
        XCTAssertEqual(seen, 16, "every combination ran")
        XCTAssertEqual(C(changed: 2, moved: 3, broughtBack: 4, removed: 5).previewSentence,
                       "Reverting will change 2 paragraphs, move 3 back, bring back 4, and remove 5 written since.",
                       "the brief's sentence, verbatim")
        XCTAssertEqual(C(changed: 2, moved: 3, broughtBack: 4, removed: 5).resultSentence,
                       "Reverted: 2 changed, 3 moved, 4 brought back, 5 removed.")
        XCTAssertEqual(C(moved: 1).previewSentence, "Reverting will move 1 paragraph back.", "one, singular")
        XCTAssertEqual(C(removed: 1).previewSentence, "Reverting will remove 1 paragraph written since.")
    }

    /// The counts: a paragraph that moved and changed counts once in each;
    /// a move counts as few paragraphs as the order needs.
    func test_theCounts() {
        func state(_ pairs: [(String, String)]) -> Deriver.DerivedState {
            Deriver.DerivedState(paragraphs: Dictionary(uniqueKeysWithValues: pairs),
                                 sequence: pairs.map(\.0), aliases: [:])
        }
        let then = state([("aaaa", "A"), ("bbbb", "B"), ("cccc", "C"), ("dddd", "D")])
        let now = state([("dddd", "D, changed"), ("aaaa", "A"), ("bbbb", "B"), ("eeee", "E")])
        XCTAssertEqual(Restore.RevertCounts(from: now, to: then),
                       .init(changed: 1, moved: 1, broughtBack: 1, removed: 1),
                       "D moved and changed: once in each; C back; E written since")
        let reversed = state([("dddd", "D"), ("cccc", "C"), ("bbbb", "B"), ("aaaa", "A")])
        XCTAssertEqual(Restore.RevertCounts(from: reversed, to: then).moved, 3,
                       "a reversed four: three move, one stays")
        XCTAssertTrue(Restore.RevertCounts(from: then, to: then).isZero)
    }
}
