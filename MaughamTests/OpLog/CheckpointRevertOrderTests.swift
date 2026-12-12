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

    // MARK: - The sentences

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
