import XCTest
import SwiftUI
@testable import MaughamCore
@testable import Maugham

/// Plan 5 Task 8: the safety net's row — "This paragraph left the page and
/// Maugham can't say why." — as each Mac surface draws it: the row's words
/// and verbs, where Show and Restore go, its place in From Maugham, the quiet
/// line, the binder's dot, and Restore on a real `Document` with its ⌘Z.
@MainActor
final class UnexplainedLossSurfaceTests: XCTestCase {

    private let t = Date(timeIntervalSince1970: 1_800_000_000)

    private func lost(_ id: String, doc: String = "doc-a", after: String? = "aa11",
                      text: String = "Gamma, gone.", age: TimeInterval = 0) -> UnexplainedLoss.Lost {
        UnexplainedLoss.Lost(id: id, docId: doc, paragraphId: "cc33", text: text,
                             afterParagraphId: after, at: t.addingTimeInterval(-age))
    }

    private func replaced(_ id: String, age: TimeInterval = 0) -> MaughamNote {
        MaughamNote(id: id, kind: .replacedVersion, paragraphId: "aa11",
                    replacedText: "The other version.", standingText: "The version on the page.",
                    replacedBy: "01OP\(id)", createdAt: t.addingTimeInterval(-age),
                    status: .open, answeredAt: nil, canUseTheOther: true)
    }

    private func duplicate(_ id: String, age: TimeInterval = 0) -> MaughamNote {
        MaughamNote(id: id, kind: .possibleDuplicate(.init(text: "Beta, typed on A.", reMintOpId: "01RM\(id)")),
                    paragraphId: "bb22", createdAt: t.addingTimeInterval(-age),
                    status: .open, answeredAt: nil)
    }

    // MARK: - The row

    func test_theRowsWords() {
        XCTAssertEqual(UnexplainedLossRow.bodyLine, "This paragraph left the page and Maugham can't say why.")
        XCTAssertEqual(UnexplainedLossRow.showTitle, "Show")
        XCTAssertEqual(UnexplainedLossRow.restoreTitle, "Restore")
        XCTAssertEqual(UnexplainedLossRow.dismissTitle, "Dismiss")
    }

    private func posture(_ permit: Permit) -> Posture {
        Posture(LocalWritePermit(permit: permit, actor: .author, documentClass: .piece("doc-a")))
    }

    func test_restoreIsOfferedOnlyWhereTheOpenPiecesTextMayBeWritten_showAndDismissAlways() {
        let author = UnexplainedLossRowVerbs.decide(posture: .author, mayAct: true, readThrough: false)
        XCTAssertEqual(author, UnexplainedLossRowVerbs(show: true, restore: true, dismiss: true))
        let showAndDismiss = UnexplainedLossRowVerbs(show: true, restore: false, dismiss: true)
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: .author, mayAct: true, readThrough: true),
                       showAndDismiss, "read-through: no Restore")
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: posture(.reviewer), mayAct: true, readThrough: false),
                       showAndDismiss, "a posture that may not write text: no Restore")
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: Posture(.unrestricted, yieldingTo: "Sam"),
                                                      mayAct: true, readThrough: false),
                       showAndDismiss, "the yield hides it")
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: .author, mayAct: false, readThrough: false),
                       showAndDismiss, "off the open piece: no Restore")
    }

    // MARK: - Where Show and Restore go

    func test_showGoesToTheNeighbour_orTheTopWhenItHasGone() {
        XCTAssertEqual(UnexplainedLoss.showParagraph(lost("l1"), sequence: ["zz99", "aa11", "bb22"]), "aa11")
        XCTAssertEqual(UnexplainedLoss.showParagraph(lost("l1"), sequence: ["zz99", "bb22"]), "zz99",
                       "the neighbour gone too: the chapter's top")
        XCTAssertEqual(UnexplainedLoss.showParagraph(lost("l1", after: nil), sequence: ["zz99", "bb22"]), "zz99")
        XCTAssertNil(UnexplainedLoss.showParagraph(lost("l1"), sequence: []))
    }

    func test_restoreGoesAfterTheNeighbour_theEndWhenItHasGone_theTopWhenItWasFirst() {
        XCTAssertEqual(UnexplainedLoss.restorePlace(lost("l1"), sequence: ["zz99", "aa11"]), .after("aa11"))
        XCTAssertEqual(UnexplainedLoss.restorePlace(lost("l1"), sequence: ["zz99"]), .end)
        XCTAssertEqual(UnexplainedLoss.restorePlace(lost("l1", after: nil), sequence: ["zz99"]), .top)
    }

    // MARK: - From Maugham

    private let scope = ResolveScope.piece(docId: "doc-a", includesBookLevel: false)

    func test_lossesLeadFromMaughamAboveTheNotes_newestFirst() {
        let note = ProjectMaughamNote(docId: "doc-a", note: replaced("mn-r"))
        let older = lost("l-old", age: 60), newer = lost("l-new")
        let snapshot = ResolveSnapshot(
            items: [.maughamNote(note), .unexplainedLoss(older), .unexplainedLoss(newer)],
            sequences: ["doc-a": ["aa11"]], paragraphText: [:], unreadableDocIds: [])
        let groups = ResolveGrouping.groups(snapshot, scope: scope, structure: [], sceneIndex: nil,
                                            sceneTitles: [], figureNames: [:], book: PieceNoun.Book(type: .novel))
        XCTAssertEqual(groups.first?.key, .fromMaugham)
        XCTAssertEqual(groups.first?.items.map(\.id), [
            ResolveItem.lossId(docId: "doc-a", lossId: "l-new"),
            ResolveItem.lossId(docId: "doc-a", lossId: "l-old"),
            ResolveItem.maughamNoteId(docId: "doc-a", noteId: "mn-r"),
        ])
        XCTAssertEqual(groups.count, 1, "a loss is placed in From Maugham only")
        XCTAssertEqual(ResolveFilter.source(of: .unexplainedLoss(newer), localName: "Denver"), .maugham)
        XCTAssertNil(ResolveItem.unexplainedLoss(newer).paragraphId, "its paragraph has left the page")
    }

    func test_theListHoldsTheScopesLossesAndNoEditionHoldsAny() {
        let mine = lost("l1"), elsewhere = lost("l2", doc: "doc-b")
        let held = ResolveSnapshot(items: [.unexplainedLoss(lost("stale"))], sequences: [:],
                                   paragraphText: [:], unreadableDocIds: [])
        XCTAssertEqual(ResolvePane.withLosses(held, [mine, elsewhere], scope: scope).items,
                       [.unexplainedLoss(mine)], "the scope's, in place of what it held")
        XCTAssertEqual(ResolvePane.withLosses(held, [], scope: scope).items, [], "a dismissed one leaves")
        XCTAssertEqual(ResolvePane.withLosses(held, [mine], scope: .pieceInLanguage(docId: "doc-a", language: "es"))
                        .items, [], "about the source's page")
    }

    func test_theQuietLinesShowFindsTheLossesRow() {
        let item = ResolveItem.unexplainedLoss(lost("l1"))
        let group = ResolveGroup(key: .fromMaugham, title: ResolveGrouping.fromMaughamTitle, items: [item])
        let outcome = ResolvePane.apply(
            .showLoss(docId: "doc-a", lossId: "l1"), groups: [group], sceneIndex: nil, chips: [.maugham],
            activePassId: nil, dense: false, selection: [], choices: [:], figureOwners: [:], localName: "Denver")
        XCTAssertEqual(outcome.marked, item.id)
        XCTAssertEqual(outcome.scrollTo, .fromMaugham)
    }

    // MARK: - The quiet line

    private func read(_ notes: [MaughamNote], _ losses: [UnexplainedLoss.Lost]) -> MaughamNoteLine.State {
        let opened = MaughamNoteLine.reading(MaughamNoteLine.State(), docId: "doc-a", notes: [], readThrough: false)
        return MaughamNoteLine.reading(opened, docId: "doc-a", notes: notes, losses: losses, readThrough: false)
    }

    /// A loss is a kind of its own: alone it says so; with a note of either
    /// kind the line names the piece, as two kinds of note do.
    func test_theQuietLineCountsALossAsAKindOfItsOwn() {
        XCTAssertEqual(MaughamNoteLine.line(read([], [lost("l1")]))?.message,
                       "A paragraph here left the page and Maugham can't say why.")
        XCTAssertEqual(MaughamNoteLine.line(read([], [lost("l1"), lost("l2", age: 5)]))?.message,
                       "Paragraphs here left the page and Maugham can't say why.")
        XCTAssertEqual(MaughamNoteLine.line(read([replaced("mn-r")], [lost("l1")]))?.message,
                       "Maugham has notes on this chapter.")
        XCTAssertEqual(MaughamNoteLine.line(read([duplicate("mn-d")], [lost("l1")]))?.message,
                       "Maugham has notes on this chapter.")
        XCTAssertTrue(MaughamNoteLine.namesThePiece([replaced("mn-r")], losses: 1))
        XCTAssertFalse(MaughamNoteLine.namesThePiece([], losses: 2))
    }

    func test_theQuietLinesShowGoesToTheNewest_aLossOrANote() throws {
        let lossNewest = try XCTUnwrap(MaughamNoteLine.line(read([replaced("mn-r", age: 60)], [lost("l1")])))
        XCTAssertEqual(MaughamNoteLine.show(lossNewest).request, .showLoss(docId: "doc-a", lossId: "l1"))
        let noteNewest = try XCTUnwrap(MaughamNoteLine.line(read([replaced("mn-r")], [lost("l1", age: 60)])))
        XCTAssertEqual(MaughamNoteLine.show(noteNewest).request, .showMaughamNote(docId: "doc-a", noteId: "mn-r"))
    }

    func test_aLossHeldWhenTheChapterOpenedRaisesNoLine_andARestoredOneLeavesIt() {
        let opened = MaughamNoteLine.reading(MaughamNoteLine.State(), docId: "doc-a", notes: [],
                                             losses: [lost("l1")], readThrough: false)
        XCTAssertNil(MaughamNoteLine.line(
            MaughamNoteLine.reading(opened, docId: "doc-a", notes: [], losses: [lost("l1")], readThrough: false)),
                     "the binder's dot told of it")
        let raised = MaughamNoteLine.reading(opened, docId: "doc-a", notes: [], losses: [lost("l1"), lost("l2")],
                                             readThrough: false)
        XCTAssertNotNil(MaughamNoteLine.line(raised))
        XCTAssertNil(MaughamNoteLine.line(
            MaughamNoteLine.reading(raised, docId: "doc-a", notes: [], losses: [lost("l1")], readThrough: false)),
                     "restored or dismissed: the line no longer stands for it")
    }

    // MARK: - The binder's dot

    func test_aPieceHoldingALossCarriesTheDot_andItsPartAndTheBook() {
        let chapter = StructureItem(id: "doc-a", title: "One", type: .document, path: "manuscript/one.md")
        let quiet = StructureItem(id: "doc-q", title: "Two", type: .document, path: "manuscript/two.md")
        let part = StructureItem(id: "part-1", title: "Part", type: .group, children: [chapter])
        let structure = [part, quiet]
        let marks = ResolvePresence.withLosses(.none, docIds: ["doc-a"], structure: structure)
        XCTAssertEqual(marks.pieces, ["doc-a", "part-1"])
        XCTAssertTrue(marks.book)
        XCTAssertEqual(ResolvePresence.withLosses(.none, docIds: [], structure: structure), .none)
        XCTAssertEqual(ResolvePresence.withLosses(.none, docIds: ["d_gone"], structure: structure), .none,
                       "a piece the book no longer holds marks nothing")
    }

    // MARK: - The undo sentences

    func test_theUndoSentences() {
        XCTAssertEqual(Document.UndoDecline.restoreLostWords.sentence(count: 1),
                       "Couldn't undo Restore — the paragraph has changed since.")
        XCTAssertEqual(Document.UndoDecline.restoreLostWords.sentence(count: 2),
                       "Couldn't undo Restore in 2 paragraphs — they have changed since.")
        XCTAssertEqual(Document.UndoDecline.restoreLostWordsText.sentence(count: 1),
                       "Couldn't undo Restore — this Mac can't change this text right now.")
        XCTAssertEqual(Document.UndoDecline.redoRestoreLostWordsText.sentence(count: 1),
                       "Couldn't redo Restore — this Mac can't change this text right now.")
    }

    // MARK: - Restore on a real Document

    private func page(_ doc: Document) -> [String] {
        doc.sequence.map { Deriver.visibleText(doc.paragraphs[$0] ?? "") }
    }

    func test_restorePutsTheWordsBackThroughTheOrdinaryInsert_andUndoTakesThemOut() async throws {
        let (_, docURL) = try makeTestProject(prefix: "LossRestore", initialMd: "Alpha.\n\nBeta.\n\nDelta.")
        let doc = try await Document.load(url: docURL, device: "test", session: "s", presenter: nil)
        defer { Task { await doc.close() } }
        let um = UndoManager()
        let neighbour = doc.sequence[1]
        let lines = doc.opLogSnapshot.count

        let pid = try await doc.restoreLostWords("Gamma.", at: .after(neighbour), undoManager: um)
        XCTAssertEqual(page(doc), ["Alpha.", "Beta.", "Gamma.", "Delta."])
        XCTAssertEqual(doc.sequence[2], pid)
        XCTAssertTrue(doc.pending.isEmpty(), "saved at once")
        XCTAssertGreaterThan(doc.opLogSnapshot.count, lines, "a line in the log, as typing writes")

        um.undo()
        await doc.awaitPendingUndoWork()
        XCTAssertEqual(page(doc), ["Alpha.", "Beta.", "Delta."])
        XCTAssertTrue(doc.pending.isEmpty(), "the ⌘Z is saved")

        um.redo()
        await doc.awaitPendingUndoWork()
        XCTAssertEqual(page(doc), ["Alpha.", "Beta.", "Gamma.", "Delta."])

        _ = try await doc.restoreLostWords("Omega.", at: .end, undoManager: nil)
        _ = try await doc.restoreLostWords("Zero.", at: .top, undoManager: nil)
        XCTAssertEqual(page(doc), ["Zero.", "Alpha.", "Beta.", "Gamma.", "Delta.", "Omega."])
    }

    func test_restoreAsksTheTextsDoorFirst() async throws {
        let (_, docURL) = try makeTestProject(prefix: "LossDoor", initialMd: "Alpha.")
        let doc = try await Document.load(url: docURL, device: "test", session: "s", presenter: nil)
        defer { Task { await doc.close() } }
        do {
            try await doc.restoreLostWords("Gamma.", at: .end, undoManager: nil, mayWrite: { false })
            XCTFail("not refused")
        } catch let refusal as Document.PostureRefusal {
            XCTAssertEqual(refusal.cause, .textNotPermitted)
        }
        XCTAssertEqual(page(doc), ["Alpha."])
    }

    /// The verb forgets the entry once the words are back, and keeps it
    /// when the press is refused.
    func test_theVerbForgetsTheEntryOnlyOnceTheWordsAreBack() async throws {
        let url = try await ProjectFactory.createNovelProject(
            named: "LossVerb-\(UUID().uuidString.prefix(6))", in: TestTemp.root)
        let session = try await ProjectSession.open(url: url)
        defer { Task { await session.close() } }
        let (_, docURL) = try makeTestProject(prefix: "LossVerb", initialMd: "Alpha.\n\nBeta.")
        let doc = try await Document.load(url: docURL, device: "test", session: "s", presenter: nil)
        session.documentStore.register(document: doc, for: "manuscript/c1.md")
        let entry = UnexplainedLoss.Lost(docId: doc.docId, paragraphId: "cc33", text: "Gamma.",
                                         afterParagraphId: doc.sequence[0], at: t)
        let kept = UnexplainedLoss.Lost(docId: doc.docId, paragraphId: "dd44", text: "Delta.",
                                        afterParagraphId: nil, at: t)
        session.unexplainedLosses.record([entry, kept])
        let verbs = ResolveNoteVerbs(
            store: session.projectStore, documentStore: session.documentStore, world: nil,
            userPreferences: UserPreferences(defaults: UserDefaults(suiteName: "loss-\(UUID().uuidString)")!),
            undoManager: nil, onChoiceOfferChanged: { _ in },
            projectSnapshot: { session.projectStore.listAnnotationsAcrossProject() },
            visibleAnnotations: { _ in [] }, effectiveSelection: { _ in [] },
            staleConfirm: .constant(nil), anchorLostNotice: .constant(nil),
            revertConfirm: .constant(nil), rulingNotice: .constant(nil),
            ledgerNotice: .constant(nil), choiceOffer: .constant(nil),
            stetFlourishIds: .constant([]), bulkInFlight: .constant(false),
            selectedIds: .constant([]), bulkNotice: .constant(nil),
            letterLedgerRevision: .constant(0), projectRefreshToken: .constant(0))

        let refusal = await verbs.restoreLostWords(doc, entry, store: session.unexplainedLosses)
        XCTAssertNil(refusal)
        XCTAssertEqual(page(doc), ["Alpha.", "Gamma.", "Beta."])
        XCTAssertEqual(session.unexplainedLosses.entries.map(\.id), [kept.id])

        await doc.close()
        let refused = await verbs.restoreLostWords(doc, kept, store: session.unexplainedLosses)
        XCTAssertNotNil(refused, "a closed piece refuses, in words")
        XCTAssertEqual(session.unexplainedLosses.entries.map(\.id), [kept.id], "kept: the words are not back")
    }
}
