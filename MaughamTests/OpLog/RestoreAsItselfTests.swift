import XCTest
import SwiftUI
@testable import MaughamCore
@testable import Maugham

/// **Restore and Recovered History bring a lost paragraph back as itself**
/// (recorded, not guessed, plan 1 Task 8; design part 3): the same id, in
/// its place, its note open again and its translation attached, because the
/// id is the same. Driven through the production entry points: To resolve's
/// `ResolveNoteVerbs.restoreLostWords` and the sheet's
/// `RecoveredHistorySheet.append`. A paragraph id still standing, or never
/// this document's, is set down as a new paragraph, as before.
@MainActor
final class RestoreAsItselfTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private var rig: SyncRig?
    private var sessions: [ProjectSession] = []

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
        for session in sessions { await session.close() }
        sessions = []
    }

    /// Beta is a to-do paragraph, so its words carry a task anchor the page
    /// never shows.
    private static let book = "Alpha.\n\nBeta [[todo: tighten]].\n\nGamma."

    private struct Planted {
        let a: SyncMac, b: SyncMac
        let ids: [String]
        let note: String
        let betaStored: String
        let toDo: String
        var beta: String { ids[1] }
        var alpha: String { ids[0] }
    }

    /// Two Macs on the book; a note on Beta and a translation of it, both
    /// seen by B; then A's writer deletes Beta and the deletion's sweep
    /// archives the note.
    private func plant(prefix: String, bTypesFirst: Bool = false) async throws -> Planted {
        let rig = try await SyncRig.book(Self.book, prefix: prefix)
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        XCTAssertEqual(ids.count, 3, "premise: three paragraphs")
        // A read of the to-do list anchors the inline to-do in Beta's words.
        XCTAssertEqual(a.doc.tasks(filter: TaskFilter(scope: .document(docId: a.doc.docId))).count, 1)
        try await a.flush()
        let stored = try XCTUnwrap(a.doc.paragraphs[ids[1]])
        XCTAssertTrue(stored.contains("<!--t-"), "premise: Beta's words carry a task anchor: \(stored)")
        let toDo = try XCTUnwrap(allToDos(a.doc).first?.id)
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try await a.flush()
        try await rig.exchange(a, b)
        XCTAssertEqual(status(b.doc, note), .open, "premise: B holds the note")
        if bTypesFirst {
            b.type("Beta", "Beta, revised on B,")
            try await b.flush()
        }
        deleteBeta(a.doc)
        try await a.flush()
        XCTAssertEqual(status(a.doc, note), .archived, "premise: the deletion's sweep archived the note")
        XCTAssertTrue(a.doc.opLogSnapshot.contains {
            $0.kind == .taskArchive && $0.provenance?.taskId == toDo && $0.provenance?.userResponse == "user-deleted"
        }, "premise: the deletion archived the to-do")
        XCTAssertEqual(a.doc.sequence, [ids[0], ids[2]])
        return Planted(a: a, b: b, ids: ids, note: note, betaStored: stored, toDo: toDo)
    }

    /// The writer selects Beta with the blank line before it and deletes:
    /// the editor's report, through the door.
    private func deleteBeta(_ doc: Document) {
        let display = doc.displayText as NSString
        let r = display.range(of: "\n\nBeta")
        let end = display.range(of: "\n\nGamma.")
        XCTAssertNotEqual(r.location, NSNotFound, "premise: \(doc.displayText)")
        let range = r.location..<end.location
        doc.recordCommittedEdit(CommittedEdit(range: range, replacement: "", act: .typing))
        doc.setFullText(display.replacingCharacters(in: NSRange(location: r.location, length: end.location - r.location),
                                                    with: ""))
    }

    private func allToDos(_ doc: Document) -> [WriterTask] {
        doc.tasks(filter: TaskFilter(scope: .document(docId: doc.docId), statuses: Set(TaskStatus.allCases)))
    }

    private func status(_ doc: Document, _ note: String) -> AnnotationStatus? {
        doc.annotations(filter: .init(statuses: nil)).first { $0.id == note }?.status
    }

    /// A Spanish translation of `id`, read against the page as the
    /// translation layer reads it: attached means an entry, not an orphan.
    private func translation(of id: String, on doc: Document) -> (attached: Bool, orphaned: Bool) {
        let record = TranslationRecord(paragraphId: id, language: "es", text: "Beta en español.",
                                       sourceHash: TranslationHash.hash("Beta."))
        let derived = TranslationDeriver.derive(records: [record], sequence: doc.sequence,
                                                paragraphs: doc.paragraphs, language: "es")
        return (derived.entries.contains { $0.paragraphId == id && $0.translatedText == "Beta en español." },
                derived.orphans.contains { $0.paragraphId == id })
    }

    private func cold(_ mac: SyncMac) async throws -> Deriver.DerivedState {
        Document.reconcile(derived: Deriver.deriveWithSequenceFallback(
            ops: try await OpLogStore(projectURL: mac.dir).load(docId: mac.doc.docId)))
    }

    private func idsEverGivenText(_ doc: Document) async throws -> Set<String> {
        Set(try await doc.opLog().filter { Deriver.appliesToManuscript($0.kind) }
            .flatMap { $0.changes.map(\.paragraphId) })
    }

    /// The counter `doc`'s project counts its identity fallbacks in.
    private func counter(for mac: SyncMac) -> IdentityFallbackCounter {
        IdentityFallbackCounter(projectRoot: mac.dir, device: DeviceSlug.make(from: mac.device))
    }

    /// To resolve's verbs over `doc`, in a session whose store holds it
    /// (`UnexplainedLossSurfaceTests`' rig).
    private func verbs(for doc: Document, undoManager: UndoManager?) async throws
        -> (verbs: ResolveNoteVerbs, net: UnexplainedLossStore) {
        let url = try await ProjectFactory.createNovelProject(
            named: "RestoreAsItself-\(UUID().uuidString.prefix(6))", in: TestTemp.root)
        let session = try await ProjectSession.open(url: url)
        sessions.append(session)
        session.documentStore.register(document: doc, for: "manuscript/c1.md")
        let verbs = ResolveNoteVerbs(
            store: session.projectStore, documentStore: session.documentStore, world: nil,
            userPreferences: UserPreferences(defaults: UserDefaults(suiteName: "restore-\(UUID().uuidString)")!),
            undoManager: undoManager, onChoiceOfferChanged: { _ in },
            projectSnapshot: { session.projectStore.listAnnotationsAcrossProject() },
            visibleAnnotations: { _ in [] }, effectiveSelection: { _ in [] },
            staleConfirm: .constant(nil), anchorLostNotice: .constant(nil),
            revertConfirm: .constant(nil), rulingNotice: .constant(nil),
            ledgerNotice: .constant(nil), choiceOffer: .constant(nil),
            stetFlourishIds: .constant([]), bulkInFlight: .constant(false),
            selectedIds: .constant([]), bulkNotice: .constant(nil),
            letterLedgerRevision: .constant(0), projectRefreshToken: .constant(0))
        return (verbs, session.unexplainedLosses)
    }

    private func lost(_ planted: Planted) -> UnexplainedLoss.Lost {
        UnexplainedLoss.Lost(docId: planted.a.doc.docId, paragraphId: planted.beta,
                             text: Deriver.visibleText(planted.betaStored), afterParagraphId: planted.alpha,
                             at: Date())
    }

    // MARK: - Restore

    func test_restoreBringsTheParagraphBackAsItself_onBothMacs_andAfterAColdReload() async throws {
        let p = try await plant(prefix: "restore-itself")
        let a = p.a
        let um = UndoManager()
        let (verbs, net) = try await verbs(for: a.doc, undoManager: um)
        let loss = lost(p)
        net.record([loss])
        let fallbacks = counter(for: a)
        let givenBefore = try await idsEverGivenText(a.doc)

        let refusal = await verbs.restoreLostWords(a.doc, loss, store: net)

        XCTAssertNil(refusal)
        XCTAssertEqual(a.doc.sequence, p.ids, "Beta is back under its own id, after Alpha")
        XCTAssertEqual(a.doc.paragraphs[p.beta], p.betaStored, "its words, task anchor and all")
        // The to-do comes back on Beta under its own anchor, and open: the
        // deletion's archive ("user-deleted") is answered by this Mac's reopen
        // (fix round 1, I4).
        let toDos = allToDos(a.doc)
        XCTAssertEqual(toDos.map { $0.anchor?.paragraphId }, [p.beta], "its to-do is anchored on it again")
        XCTAssertEqual(toDos.map(\.id), [p.toDo], "under its own id")
        XCTAssertEqual(toDos.map(\.status), [.open], "and open again")
        XCTAssertEqual(status(a.doc, p.note), .open, "the note the deletion archived is open again")
        XCTAssertEqual(translation(of: p.beta, on: a.doc).attached, true, "its translation is attached")
        XCTAssertEqual(translation(of: p.beta, on: a.doc).orphaned, false)
        XCTAssertTrue(net.entries.isEmpty, "saved: the entry goes")
        XCTAssertEqual(fallbacks.counts, [:], "a return is not a guess: nothing counted")
        let givenAfter = try await idsEverGivenText(a.doc)
        XCTAssertEqual(givenAfter, givenBefore, "History holds one paragraph Beta, never a second")
        let marked = a.doc.opLogSnapshot.last { $0.kind == .typingBurst }
        XCTAssertEqual(marked?.restored, [p.beta], "the line marks Beta restored")

        // Cold: what any device derives from the log, and a reopen.
        let derived = try await cold(a)
        XCTAssertEqual(derived.sequence, p.ids)
        XCTAssertEqual(derived.paragraphs[p.beta], p.betaStored)
        await a.doc.close()
        try await a.open()
        XCTAssertEqual(a.doc.sequence, p.ids, "a reopen shows Beta in its place")
        XCTAssertEqual(status(a.doc, p.note), .open, "and its note open")
        XCTAssertEqual(allToDos(a.doc).map(\.status), [.open], "and its to-do open")
        XCTAssertEqual(a.doc.tasksOwedReopening().count, 0, "answered once: nothing more is owed")

        // The other Mac, after the merge.
        try a.send(to: p.b)
        try await p.b.merge()
        XCTAssertEqual(p.b.doc.sequence, p.ids, "B shows the same paragraph, in the same place")
        XCTAssertEqual(p.b.doc.paragraphs[p.beta], p.betaStored)
        XCTAssertEqual(status(p.b.doc, p.note), .open, "the note is open on B too")
        XCTAssertEqual(allToDos(p.b.doc).map(\.status), [.open], "and the to-do")

        // The reopen does not pin the status: ticking the to-do's markup
        // still reads done (TaskDeriver.isReturnsReopen clears the archive).
        let ticked = try XCTUnwrap(a.doc.paragraphs[p.beta]).replacingOccurrences(of: "[[todo:", with: "[[done:")
        a.doc.setParagraph(id: p.beta, text: ticked)
        XCTAssertEqual(allToDos(a.doc).map(\.status), [.done], "the markup decides again")

        // Control: the counter counts a delivery the door cannot explain.
        a.type("Gamma.", "Gamma!")
        XCTAssertGreaterThan(fallbacks.total, 0, "control: the counter is live for this project")
    }

    func test_undoOfARestoreRemovesTheReturnedParagraph_andRedoReturnsItAgain() async throws {
        let p = try await plant(prefix: "restore-undo")
        let a = p.a
        let um = UndoManager()
        let (verbs, net) = try await verbs(for: a.doc, undoManager: um)
        let loss = lost(p)
        net.record([loss])
        _ = await verbs.restoreLostWords(a.doc, loss, store: net)
        XCTAssertEqual(a.doc.sequence, p.ids, "premise: restored as itself")

        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.doc.sequence, [p.alpha, p.ids[2]], "⌘Z takes Beta out")
        let removal = a.doc.opLogSnapshot.last { $0.kind == .typingBurst }
        XCTAssertEqual(removal?.removed?.map(\.paragraphId), [p.beta],
                       "through the removal door: the line names Beta removed")
        let afterUndo = try await cold(a)
        XCTAssertEqual(afterUndo.sequence, [p.alpha, p.ids[2]], "cold: Beta stays out")

        um.redo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.doc.sequence, p.ids, "⇧⌘Z returns Beta as itself again")
        XCTAssertEqual(status(a.doc, p.note), .open)
        let afterRedo = try await cold(a)
        XCTAssertEqual(afterRedo.sequence, p.ids)
    }

    /// The loss's id stands on the page (with other words): the words are
    /// set down as a new paragraph, as before.
    func test_restoreOfAnIdStillStandingIsANewParagraph() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", prefix: "restore-standing")
        self.rig = rig
        let doc = rig.macs[0].doc!
        let ids = doc.sequence
        let (verbs, net) = try await verbs(for: doc, undoManager: nil)
        let loss = UnexplainedLoss.Lost(docId: doc.docId, paragraphId: ids[2], text: "Lost words.",
                                        afterParagraphId: ids[0], at: Date())
        net.record([loss])

        let refusal = await verbs.restoreLostWords(doc, loss, store: net)

        XCTAssertNil(refusal)
        XCTAssertEqual(doc.sequence.count, 4)
        let fresh = doc.sequence[1]
        XCTAssertFalse(ids.contains(fresh), "a new id: the standing one keeps its own words")
        XCTAssertEqual(doc.paragraphs[fresh], "Lost words.")
        XCTAssertEqual(doc.paragraphs[ids[2]], "Gamma.")
        XCTAssertFalse(doc.mayReturnAsItself(ids[2]))
        XCTAssertFalse(doc.mayReturnAsItself("zzzz"), "an id this log never held is never returned")
    }

    // MARK: - Recovered History

    /// B revised Beta, unseen, while A deleted it having seen only "Beta":
    /// B's file, returned to A without moving, carries words no draft A can
    /// see. Restore returns Beta as itself with B's words.
    private func report(_ p: Planted) async throws -> RecoveredHistoryReport {
        let current = try await p.a.doc.opLog()
        let bOps = try await OpLogStore(projectURL: p.b.dir).load(docId: p.b.doc.docId)
        let bDevice = try XCTUnwrap(bOps.last { $0.kind == .typingBurst }?.device, "premise: B typed")
        let returned = bOps.filter { $0.device == bDevice }
        return RecoveredHistory.report(currentOps: current, returnedOps: returned, mergeHappened: false)
    }

    func test_recoveredHistoryRestoresTheOrphanAsItselfInItsPlace_onBothMacs_andAfterAColdReload() async throws {
        let p = try await plant(prefix: "recovered-itself", bTypesFirst: true)
        let a = p.a
        let report = try await report(p)
        let orphan = try XCTUnwrap(report.orphans.first { $0.paragraphId == p.beta }, "premise: \(report.orphans)")
        XCTAssertEqual(orphan.afterParagraphId, p.alpha, "premise: its recorded place")
        let um = UndoManager()
        let fallbacks = counter(for: a)
        let givenBefore = try await idsEverGivenText(a.doc)

        let restored = try await RecoveredHistorySheet.append(orphan, to: a.doc, postureNow: { nil }, undoManager: um)

        XCTAssertEqual(restored, p.beta, "the orphan's own id")
        XCTAssertEqual(a.doc.sequence, p.ids, "after Alpha, where it stood")
        XCTAssertEqual(Deriver.visibleText(a.doc.paragraphs[p.beta] ?? ""), "Beta, revised on B, [[todo: tighten]].")
        XCTAssertEqual(status(a.doc, p.note), .open, "the note is open again")
        XCTAssertEqual(translation(of: p.beta, on: a.doc).attached, true, "its translation is attached")
        XCTAssertEqual(fallbacks.counts, [:], "nothing counted")
        let givenAfter = try await idsEverGivenText(a.doc)
        XCTAssertEqual(givenAfter, givenBefore, "no second paragraph in History")

        let derived = try await cold(a)
        XCTAssertEqual(derived.sequence, p.ids)
        await a.doc.close()
        try await a.open()
        XCTAssertEqual(a.doc.sequence, p.ids)
        XCTAssertEqual(status(a.doc, p.note), .open)

        try a.send(to: p.b)
        try await p.b.merge()
        XCTAssertEqual(p.b.doc.sequence, p.ids, "B: the same paragraph in the same place")
        XCTAssertEqual(Deriver.visibleText(p.b.doc.paragraphs[p.beta] ?? ""), "Beta, revised on B, [[todo: tighten]].")
        XCTAssertEqual(status(p.b.doc, p.note), .open, "and its note open")
    }

    func test_undoOfARecoveredHistoryRestoreRemovesTheReturnedParagraph() async throws {
        let p = try await plant(prefix: "recovered-undo", bTypesFirst: true)
        let a = p.a
        let found = try await report(p)
        let orphan = try XCTUnwrap(found.orphans.first { $0.paragraphId == p.beta })
        let um = UndoManager()
        _ = try await RecoveredHistorySheet.append(orphan, to: a.doc, postureNow: { nil }, undoManager: um)
        XCTAssertEqual(a.doc.sequence, p.ids, "premise: restored as itself")

        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.doc.sequence, [p.alpha, p.ids[2]], "⌘Z takes Beta out")
        let removal = a.doc.opLogSnapshot.last { $0.kind == .typingBurst }
        XCTAssertEqual(removal?.removed?.map(\.paragraphId), [p.beta], "through the removal door")
        let derived = try await cold(a)
        XCTAssertEqual(derived.sequence, [p.alpha, p.ids[2]])
    }

    /// The orphan's id stands: a new paragraph, at the end (no order held
    /// the orphan here).
    func test_recoveredHistoryOfAnIdStillStandingIsANewParagraph() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "recovered-standing")
        self.rig = rig
        let doc = rig.macs[0].doc!
        let ids = doc.sequence
        let orphan = RecoveredHistoryReport.Orphan(paragraphId: ids[0], text: "Other words.")
        let restored = try await RecoveredHistorySheet.append(orphan, to: doc, postureNow: { nil })
        let fresh = try XCTUnwrap(restored)
        XCTAssertFalse(ids.contains(fresh))
        XCTAssertEqual(doc.sequence, ids + [fresh])
        XCTAssertEqual(doc.paragraphs[ids[0]], "Alpha.")
    }

    /// The recorded predecessor gone: the nearest earlier one in the same
    /// order that stands; none standing, the chapter's end; first there, the
    /// top.
    func test_recoveredHistoryPlacesAfterTheNearestRecordedPredecessorThatStands() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "recovered-place")
        self.rig = rig
        let doc = rig.macs[0].doc!
        let ids = doc.sequence
        func place(_ predecessors: [String]?) -> UnexplainedLoss.Place {
            doc.restorePlace(for: .init(paragraphId: "zzzz", text: "Z.", recordedPredecessors: predecessors))
        }
        XCTAssertEqual(place(["yyyy", ids[0]]), .after(ids[0]), "walks back past a predecessor that is gone")
        XCTAssertEqual(place([ids[1], ids[0]]), .after(ids[1]))
        XCTAssertEqual(place(["yyyy", "xxxx"]), .end)
        XCTAssertEqual(place([]), .top)
        XCTAssertEqual(place(nil), .end)
    }

    // MARK: - Fix round 1

    private struct Refused: Error {}

    /// I1: two presses of one orphan, the second before the first is saved:
    /// it is set down once, both presses answer its id, and the first
    /// press's ⌘Z survives the second.
    func test_twoOverlappingRestoresOfOneOrphanSetItDownOnce() async throws {
        let p = try await plant(prefix: "recovered-twice", bTypesFirst: true)
        let a = p.a
        let found = try await report(p)
        let orphan = try XCTUnwrap(found.orphans.first { $0.paragraphId == p.beta })
        let um = UndoManager()
        let doc = try XCTUnwrap(a.doc)
        let first = Task { try await RecoveredHistorySheet.append(orphan, to: doc, postureNow: { nil }, undoManager: um) }
        let second = Task { try await RecoveredHistorySheet.append(orphan, to: doc, postureNow: { nil }, undoManager: um) }
        let one = try await first.value, two = try await second.value

        XCTAssertEqual(one, p.beta)
        XCTAssertEqual(two, p.beta, "the second finds the first one's paragraph")
        XCTAssertEqual(a.doc.sequence, p.ids, "set down once")
        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.doc.sequence, [p.alpha, p.ids[2]], "the first press's ⌘Z survived the second")
    }

    /// I1: a press after a save that failed finds the paragraph on the page
    /// and writes nothing; the run says it is restored.
    func test_aPressAfterAFailedSaveDoesNotSetTheOrphanDownTwice() async throws {
        let p = try await plant(prefix: "recovered-failed-save", bTypesFirst: true)
        let a = p.a
        let found = try await report(p)
        let orphan = try XCTUnwrap(found.orphans.first { $0.paragraphId == p.beta })
        let before = RecoveredHistorySheet.wordsShowing([orphan], in: a.doc)
        a.doc.burstAppendDidLandForTesting = { throw Refused() }
        let failed = await RecoveredHistorySheet.restore(
            [orphan], to: a.doc, postureNow: { nil }, undoManager: nil,
            afterEarlierRestores: false, showingBefore: before)
        XCTAssertNotNil(failed.refusal, "premise: the save failed and the sheet says so")
        XCTAssertEqual(failed.restored, [p.beta: p.beta], "on the page all the same: never offered again")
        XCTAssertEqual(a.doc.sequence, p.ids, "premise: Beta stands")

        let again = try await RecoveredHistorySheet.append(orphan, to: a.doc, postureNow: { nil },
                                                           showingBefore: before[orphan.id] ?? 0)
        XCTAssertEqual(again, p.beta)
        XCTAssertEqual(a.doc.sequence, p.ids, "the press writes nothing")
        let shown = a.doc.sequence.filter { Deriver.visibleText(a.doc.paragraphs[$0] ?? "") == Deriver.visibleText(orphan.text) }
        XCTAssertEqual(shown.count, 1, "the words stand once")
    }

    /// I2: an id named only by a note's line (the file that created it set
    /// aside), and an id whose creating line departed, come back as new
    /// paragraphs; the live page and a cold derive agree.
    func test_anIdWithoutATrustedCreationComesBackAsANewParagraph() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", macs: 3, prefix: "restore-untrusted")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1], c = rig.macs[2]
        // Departed: C creates Delta, B types in it, only B's file reaches A.
        let delta = c.doc.insertParagraph(after: c.doc.sequence.last, text: "Delta.")
        try await c.flush()
        try c.send(to: b)
        try await b.merge()
        XCTAssertTrue(b.doc.sequence.contains(delta), "premise: B has Delta")
        b.doc.setParagraph(id: delta, text: "Delta, typed on B.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertFalse(a.doc.sequence.contains(delta), "premise: not on A's page")
        XCTAssertTrue(Deriver.departed(ops: a.doc.opLogSnapshot).contains(delta), "premise: departed on A")

        // Named only by a note: C creates Echo, A notes it, C's file set aside.
        let echo = c.doc.insertParagraph(after: c.doc.sequence.last, text: "Echo.")
        try await c.flush()
        try c.send(to: a)
        try await a.merge()
        _ = try await a.doc.addAnnotation(kind: .comment, paragraphId: echo, body: "on Echo")
        try await a.flush()
        await a.doc.close()
        let ops = a.dir.appendingPathComponent(".maugham/ops")
        let slug = DeviceSlug.make(from: c.device).raw
        for name in try FileManager.default.contentsOfDirectory(atPath: ops.path) where name.contains(".\(slug).") {
            try FileManager.default.removeItem(at: ops.appendingPathComponent(name))
        }
        try await a.open()
        XCTAssertFalse(a.doc.sequence.contains(echo), "premise: Echo is not on A's page")
        XCTAssertTrue(a.doc.opLogSnapshot.contains { !Deriver.appliesToManuscript($0.kind) && $0.changes.contains { $0.paragraphId == echo } },
                      "premise: a note's line names Echo")

        for (id, words) in [(delta, "Delta, typed on B."), (echo, "Echo.")] {
            XCTAssertFalse(a.doc.mayReturnAsItself(id), "\(words)")
            let before = a.doc.sequence
            let orphan = RecoveredHistoryReport.Orphan(paragraphId: id, text: words, recordedPredecessors: [before.last!])
            let restored = try await RecoveredHistorySheet.append(orphan, to: a.doc, postureNow: { nil })
            let fresh = try XCTUnwrap(restored)
            XCTAssertNotEqual(fresh, id, "\(words): a new paragraph")
            XCTAssertEqual(a.doc.sequence, before + [fresh])
            let derived = try await cold(a)
            XCTAssertEqual(derived.sequence, a.doc.sequence, "\(words): cold equals live")
            XCTAssertEqual(derived.sequence.map { Deriver.visibleText(derived.paragraphs[$0] ?? "") },
                           a.doc.sequence.map { Deriver.visibleText(a.doc.paragraphs[$0] ?? "") })
        }
    }

    /// I3: an orphan reported under a re-mint's copy id returns as the root
    /// the log folds it onto, so the live page equals a cold derive.
    func test_aCopyIdReturnsAsItsRoot_liveEqualsCold() async throws {
        let (dirA, _) = try makeTestProject(prefix: "recovered-copy", initialMd: "Alpha.\n\nBeta.\n\nGamma.")
        let a = SyncMac(device: "mac-a", dir: dirA)
        try await a.open()
        let rig = SyncRig()
        self.rig = rig
        try await a.flush()
        try await a.doc.performAutosave()
        let b = try rig.reMintedCopy(of: a, device: "mac-b")
        try await b.open()
        let roots = a.doc.sequence
        let copy = b.doc.sequence[1]
        XCTAssertNotEqual(copy, roots[1], "premise: B's Beta is a copy")
        try a.send(to: b)
        try await b.merge()
        XCTAssertEqual(b.doc.sequence, roots, "premise: B reads its copies as A's")
        XCTAssertEqual(b.doc.aliases[copy], roots[1])
        b.doc.recordCommittedEdit(CommittedEdit(range: 6..<13, replacement: "", act: .typing))
        b.doc.setFullText("Alpha.\n\nGamma.")
        try await b.flush()
        XCTAssertEqual(b.doc.sequence, [roots[0], roots[2]], "premise: Beta deleted on B")

        let orphan = RecoveredHistoryReport.Orphan(paragraphId: copy, text: "Beta.", recordedPredecessors: [roots[0]])
        let restored = try await RecoveredHistorySheet.append(orphan, to: b.doc, postureNow: { nil })

        XCTAssertEqual(restored, roots[1], "the root, not the copy")
        XCTAssertEqual(b.doc.sequence, roots)
        let derived = try await cold(b)
        XCTAssertEqual(derived.sequence, b.doc.sequence, "cold equals live")
        await a.doc.close()
        await b.doc.close()
    }

    /// M2, as measured: Restore, ⌘Z (a `deleteParagraph` line, which logs
    /// the emptied text), ⇧⌘Z. The return's prior is that emptied text, the
    /// fold's standing text after the line, so the live page equals a cold
    /// derive; a prior of the words it emptied would leave Beta empty there.
    func test_theRedoOfARestoreAgreesWithAColdDerive() async throws {
        let p = try await plant(prefix: "restore-redo-prior")
        let a = p.a
        let um = UndoManager()
        let (verbs, net) = try await verbs(for: a.doc, undoManager: um)
        let loss = lost(p)
        net.record([loss])
        _ = await verbs.restoreLostWords(a.doc, loss, store: net)
        um.undo()
        await a.doc.awaitPendingUndoWork()
        um.redo()
        await a.doc.awaitPendingUndoWork()
        let line = try XCTUnwrap(a.doc.opLogSnapshot.last { $0.restored?.contains(p.beta) ?? false })
        XCTAssertEqual(line.changes.first { $0.paragraphId == p.beta }?.prior, "", "the emptied text it returns over")
        XCTAssertEqual(a.doc.sequence, p.ids)
        let derived = try await cold(a)
        XCTAssertEqual(derived.sequence, p.ids, "cold equals live")
        XCTAssertEqual(derived.paragraphs[p.beta], p.betaStored)
    }

    /// M2 with a peer: B revised the restored Beta, unseen by A, before A's
    /// ⌘Z took it out; A merges, then ⇧⌘Z. A's ⌘Z (`deleteParagraph`, an
    /// emptying line) never saw B's revision, so it does not take it
    /// (RULING-68, the lead's ruling (a) of 2026-12-17; before, B's words
    /// were left in History only); the redo returns A's words beside it.
    /// Both Macs and a cold derive agree; nothing is lost.
    func test_theRedoOfARestoreOverAPeersUnseenWordsLeavesBothMacsAgreeing() async throws {
        let p = try await plant(prefix: "restore-redo-peer")
        let a = p.a, b = p.b
        let um = UndoManager()
        let (verbs, net) = try await verbs(for: a.doc, undoManager: um)
        let loss = lost(p)
        net.record([loss])
        _ = await verbs.restoreLostWords(a.doc, loss, store: net)
        try a.send(to: b)
        try await b.merge()
        XCTAssertEqual(b.doc.sequence, p.ids, "premise: B has Beta back")
        b.doc.setParagraph(id: p.beta, text: "Beta, revised on B after the restore.")
        try await b.flush()
        um.undo()
        await a.doc.awaitPendingUndoWork()
        try b.send(to: a)
        try await a.merge()
        um.redo()
        await a.doc.awaitPendingUndoWork()
        try await rig!.settle()
        let coldA = try await cold(a)
        XCTAssertEqual(a.page().map(\.text), b.page().map(\.text), "both Macs agree")
        XCTAssertEqual(coldA.sequence.map { Deriver.visibleText(coldA.paragraphs[$0] ?? "") }, a.page().map(\.text),
                       "and a cold derive")
        XCTAssertEqual(a.page().map(\.text),
                       ["Alpha.", "Beta [[todo: tighten]].", "Beta, revised on B after the restore.", "Gamma."],
                       "the redo's words stand, and B's revision beside them")
        XCTAssertTrue(a.doc.opLogSnapshot.contains { $0.changes.contains { $0.next == "Beta, revised on B after the restore." } },
                      "B's words are in History")
    }

    /// M3: a returning `t-` anchor that stands in another paragraph now is
    /// left out of the returned words.
    func test_aReturnedTaskAnchorStandingElsewhereIsLeftOut() async throws {
        let p = try await plant(prefix: "restore-anchor-elsewhere")
        let a = p.a
        let anchor = try XCTUnwrap(TaskAnchorID.anchors(in: p.betaStored).first)
        let comment = TaskAnchorID.formatComment(anchor)
        a.doc.setParagraph(id: p.ids[2], text: "Gamma [[todo: tighten]]\(comment).")
        try await a.flush()
        let words = a.doc.wordsToReturn(p.beta, shown: Deriver.visibleText(p.betaStored))
        XCTAssertFalse(words.contains(comment), "one to-do is never in two paragraphs: \(words)")
        XCTAssertEqual(Deriver.visibleText(words), Deriver.visibleText(p.betaStored))
    }

    /// The book Restore All runs on: Beta and Gamma deleted together.
    private func twoLeft(prefix: String) async throws -> (doc: Document, ids: [String], orphans: [RecoveredHistoryReport.Orphan]) {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.\n\nDelta.", macs: 1, prefix: prefix)
        self.rig = rig
        let doc = try XCTUnwrap(rig.macs[0].doc)
        let ids = doc.sequence
        doc.recordCommittedEdit(CommittedEdit(range: 6..<22, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nDelta.")
        try await rig.macs[0].flush()
        XCTAssertEqual(doc.sequence, [ids[0], ids[3]], "premise: Beta and Gamma deleted")
        let places = RecoveredHistory.recordedPredecessors(of: [ids[1], ids[2]], in: doc.opLogSnapshot)
        let orphans = [(ids[1], "Beta."), (ids[2], "Gamma.")].map {
            RecoveredHistoryReport.Orphan(paragraphId: $0.0, text: $0.1, recordedPredecessors: places[$0.0])
        }
        return (doc, ids, orphans)
    }

    /// M4: Restore All with two adjacent orphans, in either report order,
    /// puts them back in their recorded order; each is its own ⌘Z; the
    /// first press clears the stack.
    func test_restoreAllPutsTwoAdjacentOrphansBackInTheirRecordedOrder_eachItsOwnUndo() async throws {
        for reversed in [false, true] {
            let (doc, ids, orphans) = try await twoLeft(prefix: "restore-all-\(reversed)")
            let um = UndoManager()
            final class Typing: NSObject { @objc func noop() {} }
            let typing = Typing()
            um.registerUndo(withTarget: typing) { _ in }
            let run = await RecoveredHistorySheet.restore(
                reversed ? orphans.reversed() : orphans, to: doc, postureNow: { nil }, undoManager: um,
                afterEarlierRestores: false, showingBefore: [:])
            XCTAssertNil(run.refusal)
            XCTAssertEqual(run.restored, [ids[1]: ids[1], ids[2]: ids[2]], "reversed: \(reversed)")
            XCTAssertEqual(doc.sequence, ids, "reversed: \(reversed): the recorded order")
            let derived = try await cold(rig!.macs[0])
            XCTAssertEqual(derived.sequence, ids)
            um.undo()
            await doc.awaitPendingUndoWork()
            XCTAssertEqual(doc.sequence.count, 3, "one ⌘Z takes one paragraph out")
            um.undo()
            await doc.awaitPendingUndoWork()
            XCTAssertEqual(doc.sequence, [ids[0], ids[3]], "the second ⌘Z the other")
            XCTAssertFalse(um.canUndo, "the first press cleared what was there before")
            await rig?.closeAll()
            rig = nil
        }
    }

    /// M4: a later press of the same sheet keeps the earlier Restore's ⌘Z.
    func test_aLaterPressKeepsTheEarlierRestoresUndo() async throws {
        let (doc, ids, orphans) = try await twoLeft(prefix: "restore-later-press")
        let um = UndoManager()
        _ = await RecoveredHistorySheet.restore([orphans[0]], to: doc, postureNow: { nil }, undoManager: um,
                                                afterEarlierRestores: false, showingBefore: [:])
        _ = await RecoveredHistorySheet.restore([orphans[1]], to: doc, postureNow: { nil }, undoManager: um,
                                                afterEarlierRestores: true, showingBefore: [:])
        XCTAssertEqual(doc.sequence, ids)
        um.undo()
        await doc.awaitPendingUndoWork()
        um.undo()
        await doc.awaitPendingUndoWork()
        XCTAssertEqual(doc.sequence, [ids[0], ids[3]], "both ⌘Zs stood")
    }

    /// M5: an orphan that came back as a new paragraph stands in for its
    /// own id in the place of the orphan after it.
    func test_restoreAllPlacesASuccessorAfterAPredecessorThatCameBackAsANewParagraph() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nGamma.\n\nDelta.", macs: 1, prefix: "restore-all-new")
        self.rig = rig
        let doc = try XCTUnwrap(rig.macs[0].doc)
        let ids = doc.sequence
        doc.recordCommittedEdit(CommittedEdit(range: 6..<14, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nDelta.")
        try await rig.macs[0].flush()
        XCTAssertEqual(doc.sequence, [ids[0], ids[2]], "premise: Gamma deleted")
        let never = RecoveredHistoryReport.Orphan(paragraphId: "zzzz", text: "Lost words.", recordedPredecessors: [ids[0]])
        let gamma = RecoveredHistoryReport.Orphan(paragraphId: ids[1], text: "Gamma.", recordedPredecessors: ["zzzz", ids[0]])

        let run = await RecoveredHistorySheet.restore([never, gamma], to: doc, postureNow: { nil }, undoManager: nil,
                                                      afterEarlierRestores: false, showingBefore: [:])

        let fresh = try XCTUnwrap(run.restored["zzzz"])
        XCTAssertNotEqual(fresh, "zzzz", "premise: a new paragraph")
        XCTAssertEqual(doc.sequence, [ids[0], fresh, ids[1], ids[2]], "Gamma lands after it")
    }

    /// I4, the editor's ⌘Z through the identity door: a deleted to-do
    /// paragraph comes back with one to-do on it, open. Measured: the
    /// editor delivers the words as the page shows them, without the `t-`
    /// anchor, so the to-do is anchored afresh (a new id), and the old id's
    /// deletion archive, which carries no body, lists nothing.
    func test_theEditorsUndoOfADeletedToDoParagraphReopensItsToDo() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "todo-editor-undo")
        self.rig = rig
        let mac = rig.macs[0]
        let doc = try XCTUnwrap(mac.doc)
        let toDo = try XCTUnwrap(allToDos(doc).first?.id)
        try await mac.flush()
        let shown = doc.displayText
        deleteBeta(doc)
        try await mac.flush()
        let display = shown as NSString
        let r = display.range(of: "\n\nBeta")
        let end = display.range(of: "\n\nGamma.")
        doc.recordCommittedEdit(CommittedEdit(range: r.location..<r.location,
                                              replacement: display.substring(with: NSRange(location: r.location, length: end.location - r.location)),
                                              act: .undo))
        doc.setFullText(shown)
        try await mac.flush()
        let back = allToDos(doc)
        XCTAssertEqual(back.map { $0.anchor?.paragraphId }, [doc.sequence[1]], "one to-do, on Beta")
        XCTAssertEqual(back.map(\.status), [.open], "and open")
        XCTAssertNotEqual(back.map(\.id), [toDo], "measured: anchored afresh")
        await doc.close()
        try await mac.open()
        XCTAssertEqual(allToDos(mac.doc).map(\.status), [.open], "after a reopen too")
    }

    /// I4, a checkpoint revert that brings a to-do paragraph back.
    func test_aRevertThatBringsBackAToDoParagraphReopensItsToDo() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "todo-revert")
        self.rig = rig
        let mac = rig.macs[0]
        let doc = try XCTUnwrap(mac.doc)
        let toDo = try XCTUnwrap(allToDos(doc).first?.id)
        try await mac.flush()
        let ids = doc.sequence
        let pointer = try XCTUnwrap(doc.opLogSnapshot.last?.opId)
        deleteBeta(doc)
        try await mac.flush()
        _ = try await doc.revertToCheckpoint(pointer: pointer, checkpointId: "ckpt-1")
        XCTAssertEqual(doc.sequence, ids, "premise: Beta is back")
        XCTAssertEqual(allToDos(doc).map(\.id), [toDo])
        XCTAssertEqual(allToDos(doc).map(\.status), [.open], "its to-do open")
    }

    /// N4: a rewind past a to-do paragraph's deletion. The deletion's
    /// archive is inside the rewind's window, so `TaskDeriver` reads it as
    /// undone and the to-do is what the rewind restored; no reopen is owed
    /// and none is written.
    func test_aRewindThatBringsBackAToDoParagraphWritesNoReopen() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "todo-rewind")
        self.rig = rig
        let mac = rig.macs[0]
        let doc = try XCTUnwrap(mac.doc)
        let toDo = try XCTUnwrap(allToDos(doc).first?.id)
        try await mac.flush()
        let ids = doc.sequence
        let target = try XCTUnwrap(doc.opLogSnapshot.last?.opId)
        deleteBeta(doc)
        try await mac.flush()
        _ = try await doc.restoreToOp(opId: target)
        try await mac.flush()
        XCTAssertEqual(doc.sequence, ids, "premise: Beta is back")
        XCTAssertEqual(allToDos(doc).map(\.id), [toDo])
        XCTAssertEqual(allToDos(doc).map(\.status), [.open], "what the rewind restored")
        XCTAssertFalse(doc.opLogSnapshot.contains { TaskDeriver.isReturnsReopen($0) }, "no reopen line")
        XCTAssertTrue(doc.tasksOwedReopening().isEmpty)
    }

    /// I4: a writer who archives the returned to-do on purpose is not
    /// overruled, by a reopen of the document or a merge.
    func test_aToDoTheWriterArchivesAfterTheReturnStaysArchived() async throws {
        let p = try await plant(prefix: "todo-writer-archives")
        let a = p.a
        let (verbs, net) = try await verbs(for: a.doc, undoManager: nil)
        let loss = lost(p)
        net.record([loss])
        _ = await verbs.restoreLostWords(a.doc, loss, store: net)
        XCTAssertEqual(allToDos(a.doc).map(\.status), [.open], "premise: reopened")
        a.doc.setTaskStatus(id: p.toDo, status: .done)
        XCTAssertEqual(a.doc.tasksOwedReopening().count, 0)
        try await a.flush()
        await a.doc.close()
        try await a.open()
        XCTAssertEqual(allToDos(a.doc).first { $0.id == p.toDo }?.status, .done, "the writer's word stands")
    }
}

