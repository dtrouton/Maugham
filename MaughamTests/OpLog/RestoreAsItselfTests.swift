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
        XCTAssertEqual(a.doc.sequence, [ids[0], ids[2]])
        return Planted(a: a, b: b, ids: ids, note: note, betaStored: stored)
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
        // Pinned, not settled (carried finding M3): the to-do comes back on
        // Beta under its own anchor, but the deletion archived it
        // ("user-deleted") and the return does not reopen it.
        let toDos = a.doc.tasks(filter: TaskFilter(scope: .document(docId: a.doc.docId),
                                                   statuses: Set(TaskStatus.allCases)))
        XCTAssertEqual(toDos.map { $0.anchor?.paragraphId }, [p.beta], "its to-do is anchored on it again")
        XCTAssertEqual(toDos.map(\.status), [.archived], "today: still archived by the deletion")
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

        // The other Mac, after the merge.
        try a.send(to: p.b)
        try await p.b.merge()
        XCTAssertEqual(p.b.doc.sequence, p.ids, "B shows the same paragraph, in the same place")
        XCTAssertEqual(p.b.doc.paragraphs[p.beta], p.betaStored)
        XCTAssertEqual(status(p.b.doc, p.note), .open, "the note is open on B too")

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
}
