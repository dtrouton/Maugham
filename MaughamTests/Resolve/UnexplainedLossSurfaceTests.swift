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
        let author = UnexplainedLossRowVerbs.decide(posture: .author, mayAct: true, readThrough: false, wordsStand: false)
        XCTAssertEqual(author, UnexplainedLossRowVerbs(show: true, restore: true, dismiss: true))
        let showAndDismiss = UnexplainedLossRowVerbs(show: true, restore: false, dismiss: true)
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: .author, mayAct: true, readThrough: true, wordsStand: false),
                       showAndDismiss, "read-through: no Restore")
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: posture(.reviewer), mayAct: true, readThrough: false, wordsStand: false),
                       showAndDismiss, "a posture that may not write text: no Restore")
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: Posture(.unrestricted, yieldingTo: "Sam"),
                                                      mayAct: true, readThrough: false, wordsStand: false),
                       showAndDismiss, "the yield hides it")
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: .author, mayAct: false, readThrough: false, wordsStand: false),
                       showAndDismiss, "off the open piece: no Restore")
        XCTAssertEqual(UnexplainedLossRowVerbs.decide(posture: .author, mayAct: true, readThrough: false,
                                                      wordsStand: true),
                       showAndDismiss, "the words are on the page again: no Restore")
    }

    func test_theWordsStandWhenAParagraphOnThePageShowsThem() {
        let shown = ["aa11": "Alpha.", "cc33": "Gamma, gone."]
        XCTAssertTrue(UnexplainedLoss.wordsStand(lost("l1"), paragraphs: shown, sequence: ["aa11", "cc33"]))
        XCTAssertFalse(UnexplainedLoss.wordsStand(lost("l1"), paragraphs: shown, sequence: ["aa11"]),
                       "only a paragraph on the page counts")
        XCTAssertFalse(UnexplainedLoss.wordsStand(lost("l1"), paragraphs: ["aa11": "Gamma, gone, and more."],
                                                  sequence: ["aa11"]))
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

    @MainActor private struct VerbRig {
        let session: ProjectSession
        let doc: Document
        let verbs: ResolveNoteVerbs
        let gamma: UnexplainedLoss.Lost
        let delta: UnexplainedLoss.Lost
        var net: UnexplainedLossStore { session.unexplainedLosses }
    }

    /// A session, a registered "Alpha. / Beta." piece, two recorded losses
    /// on it ("Gamma." after Alpha, "Delta." at the top), and the verbs.
    private func verbRig(undoManager: UndoManager? = nil) async throws -> VerbRig {
        let url = try await ProjectFactory.createNovelProject(
            named: "LossVerb-\(UUID().uuidString.prefix(6))", in: TestTemp.root)
        let session = try await ProjectSession.open(url: url)
        let (_, docURL) = try makeTestProject(prefix: "LossVerb", initialMd: "Alpha.\n\nBeta.")
        let doc = try await Document.load(url: docURL, device: "test", session: "s", presenter: nil)
        session.documentStore.register(document: doc, for: "manuscript/c1.md")
        let gamma = UnexplainedLoss.Lost(docId: doc.docId, paragraphId: "cc33", text: "Gamma.",
                                         afterParagraphId: doc.sequence[0], at: t)
        let delta = UnexplainedLoss.Lost(docId: doc.docId, paragraphId: "dd44", text: "Delta.",
                                         afterParagraphId: nil, at: t)
        session.unexplainedLosses.record([gamma, delta])
        let verbs = ResolveNoteVerbs(
            store: session.projectStore, documentStore: session.documentStore, world: nil,
            userPreferences: UserPreferences(defaults: UserDefaults(suiteName: "loss-\(UUID().uuidString)")!),
            undoManager: undoManager, onChoiceOfferChanged: { _ in },
            projectSnapshot: { session.projectStore.listAnnotationsAcrossProject() },
            visibleAnnotations: { _ in [] }, effectiveSelection: { _ in [] },
            staleConfirm: .constant(nil), anchorLostNotice: .constant(nil),
            revertConfirm: .constant(nil), rulingNotice: .constant(nil),
            ledgerNotice: .constant(nil), choiceOffer: .constant(nil),
            stetFlourishIds: .constant([]), bulkInFlight: .constant(false),
            selectedIds: .constant([]), bulkNotice: .constant(nil),
            letterLedgerRevision: .constant(0), projectRefreshToken: .constant(0))
        return VerbRig(session: session, doc: doc, verbs: verbs, gamma: gamma, delta: delta)
    }

    private func close(_ rig: VerbRig) async {
        await rig.doc.close()
        await rig.session.close()
    }

    /// The verb forgets the entry once the words are back, and keeps it
    /// when the press is refused. ⌘Z after Restore takes the words out and
    /// leaves the record as Restore left it: the row does not come back.
    func test_theVerbForgetsTheEntryOnceTheWordsAreBack_andUndoDoesNotBringTheRowBack() async throws {
        let um = UndoManager()
        let rig = try await verbRig(undoManager: um)
        let refusal = await rig.verbs.restoreLostWords(rig.doc, rig.gamma, store: rig.net)
        XCTAssertNil(refusal)
        XCTAssertEqual(page(rig.doc), ["Alpha.", "Gamma.", "Beta."])
        XCTAssertEqual(rig.net.entries.map(\.id), [rig.delta.id])

        um.undo()
        await rig.doc.awaitPendingUndoWork()
        XCTAssertEqual(page(rig.doc), ["Alpha.", "Beta."], "premise: ⌘Z took the words out")
        XCTAssertEqual(rig.net.entries.map(\.id), [rig.delta.id], "the row does not come back")

        await rig.doc.close()
        let refused = await rig.verbs.restoreLostWords(rig.doc, rig.delta, store: rig.net)
        XCTAssertNotNil(refused, "a closed piece refuses, in words")
        XCTAssertEqual(rig.net.entries.map(\.id), [rig.delta.id], "kept: the words are not back")
        await rig.session.close()
    }

    /// Fix wave M1: a save that fails after the words landed keeps the
    /// entry, the only copy of them a quit would leave, for Show and
    /// Dismiss. The words standing on the page refuse a second press, so it
    /// cannot set them down twice; once the press saves, the entry goes.
    func test_aFailedSaveKeepsTheEntry_andASecondPressWritesNothingTwice() async throws {
        let rig = try await verbRig()
        struct SaveFailed: Error {}
        rig.doc.burstAppendDidLandForTesting = { throw SaveFailed() }
        let refusal = await rig.verbs.restoreLostWords(rig.doc, rig.gamma, store: rig.net)
        XCTAssertNotNil(refusal, "premise: the save failed, and said so")
        XCTAssertEqual(page(rig.doc).filter { $0 == "Gamma." }.count, 1, "the words are on the page once")
        XCTAssertEqual(Set(rig.net.entries.map(\.id)), [rig.gamma.id, rig.delta.id],
                       "kept: the words are not saved")
        XCTAssertTrue(UnexplainedLoss.wordsStand(rig.gamma, paragraphs: rig.doc.paragraphs, sequence: rig.doc.sequence),
                      "Restore is hidden while they stand")
        rig.doc.burstAppendDidLandForTesting = nil
        let second = await rig.verbs.restoreLostWords(rig.doc, rig.gamma, store: rig.net)
        XCTAssertEqual(second, "These words are on the page again.")
        XCTAssertEqual(page(rig.doc).filter { $0 == "Gamma." }.count, 1, "never twice")
        await close(rig)
    }

    /// Fix wave M2: the lost words are one of two twins ("CUT TO:"); the
    /// other still stands. Restore is offered and lands, and only a second
    /// instance on the page counts as the words back.
    func test_restoreBringsBackOneOfTwoTwinsWhileTheOtherStands() async throws {
        let rig = try await verbRig()
        let twin = UnexplainedLoss.Lost(docId: rig.doc.docId, paragraphId: "ee55", text: "Beta.",
                                        afterParagraphId: rig.doc.sequence[1], at: t, othersShowingTheWords: 1)
        rig.net.record([twin])
        XCTAssertFalse(UnexplainedLoss.wordsStand(twin, paragraphs: rig.doc.paragraphs, sequence: rig.doc.sequence),
                       "the twin that stayed is not the lost one back")
        let refusal = await rig.verbs.restoreLostWords(rig.doc, twin, store: rig.net)
        XCTAssertNil(refusal)
        XCTAssertEqual(page(rig.doc), ["Alpha.", "Beta.", "Beta."])
        XCTAssertFalse(rig.net.entries.contains { $0.id == twin.id }, "saved: the entry goes")
        await close(rig)
    }

    /// The words came back on their own: Restore is refused, in words, and
    /// sets nothing down; the entry stays for Show and Dismiss.
    func test_restoreRefusesWordsThatStandAgain() async throws {
        let rig = try await verbRig()
        rig.doc.setFullText("Alpha.\n\nGamma.\n\nBeta.")
        let refusal = await rig.verbs.restoreLostWords(rig.doc, rig.gamma, store: rig.net)
        XCTAssertEqual(refusal, "These words are on the page again.")
        XCTAssertEqual(page(rig.doc), ["Alpha.", "Gamma.", "Beta."])
        XCTAssertEqual(Set(rig.net.entries.map(\.id)), [rig.gamma.id, rig.delta.id])
        await close(rig)
    }

    /// #170 N3: the words come back while the press saves the writer's
    /// typing (here, set down in the window after the save's line lands,
    /// where a merge the save waits for would bring them). Asked again after
    /// the save: refused in words, set down once, the entry kept.
    func test_restoreAsksAgainAfterSavingTheTypingWhetherTheWordsStand() async throws {
        let rig = try await verbRig()
        rig.doc.setFullText("Alpha, typed.\n\nBeta.")
        var landed = 0
        rig.doc.burstAppendDidLandForTesting = { [doc = rig.doc] in
            landed += 1
            guard landed == 1 else { return }
            _ = doc.insertParagraph(after: doc.sequence[0], text: "Gamma.")
        }
        let refusal = await rig.verbs.restoreLostWords(rig.doc, rig.gamma, store: rig.net)
        rig.doc.burstAppendDidLandForTesting = nil
        XCTAssertEqual(landed, 1, "premise: the typing was saved by the press")
        XCTAssertEqual(refusal, "These words are on the page again.")
        XCTAssertEqual(page(rig.doc), ["Alpha, typed.", "Gamma.", "Beta."], "the words once")
        XCTAssertEqual(Set(rig.net.entries.map(\.id)), [rig.gamma.id, rig.delta.id])
        await close(rig)
    }

    /// Read-through asked at the press, not only when the row was drawn.
    func test_restoreAsksReadThroughAtThePress() async throws {
        let rig = try await verbRig()
        let docId = rig.doc.docId
        rig.session.projectStore.readThroughPieceIds = { [docId] }
        let refusal = await rig.verbs.restoreLostWords(rig.doc, rig.gamma, store: rig.net)
        XCTAssertNotNil(refusal)
        XCTAssertEqual(page(rig.doc), ["Alpha.", "Beta."])
        XCTAssertEqual(Set(rig.net.entries.map(\.id)), [rig.gamma.id, rig.delta.id])
        await close(rig)
    }

    // MARK: - Pruning at the open

    private func trashed(_ item: StructureItem, unreadable: Bool = false) throws -> TrashEntry {
        TrashEntry(id: "20261211-000000-\(item.id)", trashedAt: t, originalRelativePath: item.path ?? "",
                   displayTitle: item.title, itemMetadata: try JSONEncoder().encode(item), isUnreadable: unreadable)
    }

    func test_pruneKeepsAChapterInTheTrash_andPrunesNothingItCannotJudge() throws {
        let kept = StructureItem(id: "d_kept", title: "One", type: .document, path: "manuscript/one.md")
        let binned = StructureItem(id: "d_binned", title: "Two", type: .document, path: "manuscript/two.md")
        XCTAssertEqual(UnexplainedLossStore.keptDocumentIds(
            structure: [kept], statements: ["st-1"], trash: [try trashed(binned)], manifestCameFromShadow: false),
                       ["d_kept", "d_binned", "st-1"], "a chapter in the Trash can come back with its entry")
        XCTAssertNil(UnexplainedLossStore.keptDocumentIds(
            structure: [kept], statements: [], trash: [], manifestCameFromShadow: true),
                     "a manifest from its shadow copy can lag: prune nothing")
        XCTAssertNil(UnexplainedLossStore.keptDocumentIds(
            structure: [kept], statements: [], trash: nil, manifestCameFromShadow: false),
                     "a Trash that would not list: prune nothing")
        XCTAssertNil(UnexplainedLossStore.keptDocumentIds(
            structure: [kept], statements: [], trash: [try trashed(binned, unreadable: true)],
            manifestCameFromShadow: false), "an unreadable Trash entry: prune nothing")
    }
}
