import XCTest
@testable import MaughamCore
@testable import Maugham

/// Told-not-silent plan 2, Task 7: **To resolve shows Maugham's notes** — a
/// From Maugham group, first, with Keep This and Use The Other. Pure
/// functions and plain values (tripwire 33: no mounted press waits for its
/// effect), plus the project walk over a real two-Mac collision.
///
/// Paragraph ids are 4-char from `ParagraphID`'s alphabet (tripwire 8).
@MainActor
final class ResolveMaughamNotesTests: XCTestCase {

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    // MARK: - Builders

    private let t = Date(timeIntervalSince1970: 1_700_000_000)

    private func maugham(_ id: String, on docId: String = "doc-a", pid: String = "aa11",
                         age: TimeInterval = 0, status: MaughamNote.Status = .open,
                         canUseTheOther: Bool = true) -> ProjectMaughamNote {
        ProjectMaughamNote(docId: docId, note: MaughamNote(
            id: id, kind: .replacedVersion, paragraphId: pid,
            replacedText: "The other version.", standingText: "The version on the page.",
            replacedBy: "01OP\(id)", createdAt: t.addingTimeInterval(-age),
            status: status, answeredAt: status == .settled ? t : nil,
            canUseTheOther: canUseTheOther))
    }

    private func note(_ id: String, on docId: String = "doc-a", pid: String? = "aa11") -> ProjectAnnotation {
        ProjectAnnotation(docId: docId, annotation: Annotation(
            id: id, kind: .comment, paragraphId: pid, body: id, suggestedText: nil, priorText: nil,
            createdAt: t, createdBySession: nil, status: .open,
            userResponse: nil, resolvedAt: nil, isStale: false))
    }

    private let structure: [StructureItem] = [
        StructureItem(id: "doc-a", title: "Arrival", type: .document, path: "manuscript/a.md"),
        StructureItem(id: "doc-b", title: "Breakfast", type: .document, path: "manuscript/b.md"),
    ]

    private func groups(_ items: [ResolveItem], scope: ResolveScope) -> [ResolveGroup] {
        ResolveGrouping.groups(
            ResolveSnapshot(items: items, sequences: ["doc-a": ["aa11", "bb22"], "doc-b": ["aa11"]],
                            paragraphText: ["aa11": "One.", "bb22": "Two."], unreadableDocIds: []),
            scope: scope, structure: structure, sceneIndex: nil, sceneTitles: [],
            figureNames: [:], book: PieceNoun.Book(type: .novel))
    }

    private let piece = ResolveScope.piece(docId: "doc-a", includesBookLevel: false)
    private let book = ResolveScope.pieces(docIds: ["doc-a", "doc-b"], includesBookLevel: true)

    // MARK: - The group

    func test_fromMaughamIsTheFirstGroupHoldingItsNotesNewestFirst() {
        let older = maugham("mn-old", age: 60), newer = maugham("mn-new", on: "doc-b")
        let items: [ResolveItem] = [
            .note(note("n-1", pid: "aa11")), .maughamNote(older), .note(note("n-2", pid: "bb22")),
            .maughamNote(newer),
        ]
        let result = groups(items, scope: book)
        let first = try? XCTUnwrap(result.first)
        XCTAssertEqual(first?.key, .fromMaugham)
        XCTAssertEqual(first?.title, "From Maugham")
        XCTAssertEqual(first?.items, [.maughamNote(newer), .maughamNote(older)], "newest first, across pieces")
        XCTAssertFalse(result.dropFirst().contains { $0.items.contains { if case .maughamNote = $0 { true } else { false } } },
                       "listed once, in From Maugham only")
    }

    func test_onAPieceTheGroupLeadsItsParagraphs() {
        let one = maugham("mn-one")
        let result = groups([.note(note("n-1", pid: "aa11")), .maughamNote(one),
                             .note(note("n-2", pid: "bb22"))], scope: piece)
        XCTAssertEqual(result.map(\.key), [.fromMaugham, .paragraph(docId: "doc-a", paragraphId: "aa11"),
                                           .paragraph(docId: "doc-a", paragraphId: "bb22")])
        XCTAssertEqual(result.first?.items.count, 1, "the count beside the title is its items'")
    }

    /// Review M3: placed first to be read first, so open in a dense list too.
    func test_inADenseListFromMaughamStartsOpen() {
        let result = groups([.note(note("n-1", pid: "aa11")), .maughamNote(maugham("mn-one"))], scope: piece)
        XCTAssertEqual(ResolveFilter.expanded(result, cursor: nil, dense: true), [.fromMaugham])
    }

    func test_noMaughamNoteNoGroup() {
        let result = groups([.note(note("n-1", pid: "aa11")), .note(note("n-2", pid: "bb22"))], scope: piece)
        XCTAssertFalse(result.contains { $0.key == .fromMaugham })
    }

    // MARK: - The item and its source

    func test_theItemIsKeyedPlacedAndSourcedAsMaughams() {
        let entry = maugham("mn-abc", pid: "bb22")
        let item = ResolveItem.maughamNote(entry)
        XCTAssertEqual(item.id, "maugham:doc-a/mn-abc")
        XCTAssertEqual(item.docId, "doc-a")
        XCTAssertEqual(item.paragraphId, "bb22")
        XCTAssertFalse(item.isReplacedByTheNextCheck)
        XCTAssertEqual(ResolveFilter.source(of: item, localName: "Denver"), .maugham)
        XCTAssertEqual(ResolveFilter.chips([.note(note("n-1")), item], passes: [], localName: "Denver").first,
                       .maugham, "its chip leads, as its group does")
        XCTAssertEqual(ResolveFilterBar.label(.maugham, passes: []), "From Maugham")
    }

    /// Its click goes to the paragraph the way a note row's does: the
    /// paragraph event, on its piece.
    func test_itsClickGoesToItsParagraph() {
        let item = ResolveItem.maughamNote(maugham("mn-abc", pid: "bb22"))
        XCTAssertEqual(ResolveNavigation.payload(for: item, firstParagraph: "aa11"),
                       [ManuscriptNavigation.docIdKey: "doc-a", ResolveNavigation.paragraphIdKey: "bb22"])
    }

    // MARK: - The reader

    func test_theReaderListsOpenNotesOnTheScopesPiecesOnly() {
        let walk = ProjectAnnotationsSnapshot(
            annotations: [note("n-1")], unreadableDocIds: [], sequences: ["doc-a": ["aa11"]],
            maughamNotes: [maugham("mn-open"), maugham("mn-kept", status: .settled),
                           maugham("mn-b", on: "doc-b")])
        func read(_ scope: ResolveScope) -> [String] {
            ResolveReader.snapshot(scope: scope, annotations: walk, tasks: [], findings: [:],
                                   paragraphText: [:], figureOwners: [:])
                .items.compactMap { if case .maughamNote(let e) = $0 { e.note.id } else { nil } }
        }
        XCTAssertEqual(read(piece), ["mn-open"], "the piece's open note; a kept one is Settled's")
        XCTAssertEqual(Set(read(book)), ["mn-open", "mn-b"])
        XCTAssertEqual(read(.edition(language: "es", isSource: false, docIds: ["doc-a"])), [],
                       "an edition lists none: they are about the source's text")
    }

    func test_anOpenPieceAnswersForItsOwnNotes() {
        let walk = ProjectAnnotationsSnapshot(
            annotations: [], unreadableDocIds: [], sequences: [:],
            maughamNotes: [maugham("mn-stale"), maugham("mn-b", on: "doc-b")])
        let live = ["doc-a": ResolveLivePiece(notes: [], todos: [], sequence: ["aa11"], paragraphs: [:],
                                              maughamNotes: [maugham("mn-live").note])]
        let overlaid = ResolveReader.overlaying(walk, live: live)
        XCTAssertEqual(Set(overlaid.maughamNotes.map(\.note.id)), ["mn-live", "mn-b"])

        let held = ResolveSnapshot(items: [.maughamNote(maugham("mn-stale"))], sequences: [:],
                                   paragraphText: [:], unreadableDocIds: [])
        let spliced = ResolvePane.splicing(held, scope: piece, live: live)
        XCTAssertEqual(spliced.items, [.maughamNote(maugham("mn-live"))], "the live splice replaces it")
    }

    // MARK: - Counts

    /// An open note counts in To resolve's own totals; nothing that counts
    /// annotations for a pass, a round or the board's column sees it.
    func test_itCountsInToResolveAndNotOnTheBoard() async throws {
        let item = ResolveItem.maughamNote(maugham("mn-abc", on: "doc-b"))
        XCTAssertEqual(ResolveHead.bookCount([item], scope: book, figureOwners: [:]).pieces, 1)
        XCTAssertTrue(ResolveHead.hasItemsToAnswer([item], docId: "doc-b"), "answered on the open piece")

        let (rig, a, _, n) = try await collision()
        await rig.closeAll()
        self.rig = nil
        let store = try await ProjectStore.load(from: a.dir)
        let walk = store.listAnnotationsAcrossProject()
        XCTAssertEqual(walk.maughamNotes.map(\.note), [n], "premise")
        XCTAssertEqual(walk.annotations, [], "not an annotation")
        XCTAssertEqual(store.openNotesSummaries(in: walk), [:], "the board's column counts none")
    }

    // MARK: - The walk over a real collision

    private func collision() async throws -> (SyncRig, SyncMac, SyncMac, MaughamNote) {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "ResolveMaugham")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        a.type("Alpha.", "Alpha from A.")
        b.type("Alpha.", "Alpha from B.")
        try await a.flush()
        try await b.flush()
        try await rig.settle()
        let note = try XCTUnwrap(a.doc.maughamNotes().first, "premise: one collision, one note")
        return (rig, a, b, note)
    }

    func test_theWalkCarriesAClosedAndAnOpenDocumentsNoteAlike() async throws {
        let (rig, a, _, n) = try await collision()
        let docId = a.doc.docId
        await rig.closeAll()
        self.rig = nil

        let store = try await ProjectStore.load(from: a.dir)
        let ds = try await DocumentStore.open(url: a.dir)
        store.documentStore = ds
        XCTAssertEqual(store.listAnnotationsAcrossProject().maughamNotes,
                       [ProjectMaughamNote(docId: docId, note: n)], "closed: worked out from its log")

        try await a.open()
        ds.register(document: a.doc, for: "manuscript/c1.md")
        defer { Task { await a.doc.close() } }
        XCTAssertEqual(store.listAnnotationsAcrossProject().maughamNotes,
                       [ProjectMaughamNote(docId: docId, note: n)], "open: the same note, off the Document")
    }

    // MARK: - What a flush costs (Task 7 fix round 1, review I1)

    /// The presence watch reads every open piece at every flush (its key
    /// carries `tasksVersion`). In a log no line could make a note in, that
    /// read derives nothing: the notes memo survives a local typing line
    /// whose every `prior` is the words standing.
    func test_aFlushInALogWithNoCollisionCostsThePresenceReadNoDerive() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "ResolveMaughamCost")
        self.rig = rig
        let a = rig.macs[0]
        let ds = try await DocumentStore.open(url: a.dir)
        ds.register(document: a.doc, for: "manuscript/c1.md")
        let scope = ResolveScope.piece(docId: a.doc.docId, includesBookLevel: false)
        a.type("Alpha.", "Alpha, typed.")
        try await a.flush()
        XCTAssertEqual(ResolvePane.livePieces(scope: scope, documentStore: ds)[a.doc.docId]?.maughamNotes, [],
                       "premise: the first read works the notes out")
        for round in 1...3 {
            a.type(round == 1 ? "Alpha, typed." : "Alpha, typed \(round - 1).", "Alpha, typed \(round).")
            try await a.flush()
            let before = a.doc.mainActorDerivesForTesting
            XCTAssertEqual(ResolvePane.livePieces(scope: scope, documentStore: ds)[a.doc.docId]?.maughamNotes, [])
            XCTAssertEqual(a.doc.mainActorDerivesForTesting, before, "flush \(round): no derive for the notes")
        }
    }

    /// Ruling R8 (final review I3): in a chapter holding a note — here kept,
    /// so it stays settled for the life of its paragraph — typing in ANOTHER
    /// paragraph costs the presence read no derive.
    func test_aFlushBesideAKeptNoteCostsThePresenceReadNoDerive() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "ResolveMaughamCostNoted")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        a.type("Alpha.", "Alpha from A.")
        b.type("Alpha.", "Alpha from B.")
        try await a.flush()
        try await b.flush()
        try await rig.settle()
        let n = try XCTUnwrap(a.doc.maughamNotes().first, "premise: the collision is one note")
        try await a.doc.keepThis(noteId: n.id, undoManager: nil)
        let ds = try await DocumentStore.open(url: a.dir)
        ds.register(document: a.doc, for: "manuscript/c1.md")
        let scope = ResolveScope.piece(docId: a.doc.docId, includesBookLevel: false)
        let kept = ResolvePane.livePieces(scope: scope, documentStore: ds)[a.doc.docId]?.maughamNotes
        XCTAssertEqual(kept?.map(\.status), [.settled], "premise: the first read works the kept note out")
        for round in 1...3 {
            a.type(round == 1 ? "Beta." : "Beta \(round - 1).", "Beta \(round).")
            try await a.flush()
            let before = a.doc.mainActorDerivesForTesting
            for _ in 1...3 {
                XCTAssertEqual(ResolvePane.livePieces(scope: scope, documentStore: ds)[a.doc.docId]?.maughamNotes, kept)
            }
            XCTAssertEqual(a.doc.mainActorDerivesForTesting, before, "flush \(round): no derive for the notes")
        }
    }

    /// Ruling R8's bootstrap clause: a junk bootstrap (older builds wrote
    /// one, `changes: []`, when a doc opened against an empty `.md`) aligns
    /// nothing, so it does not cost the memo; the kept memo still equals a
    /// cold derive. A later bootstrap carrying paragraphs (a re-mint) does.
    func test_aJunkBootstrapKeepsTheMemoAndARealReMintDoesNot() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "ResolveMaughamCostJunk")
        self.rig = rig
        let a = rig.macs[0]
        let first = try XCTUnwrap(a.doc._opLogMirror.first { $0.kind == .bootstrap })
        let junk = Op(opId: first.opId + "0", docId: a.doc.docId, at: first.at, device: "mac-old",
                      session: "s", kind: .bootstrap, changes: [], sequence: [])
        a.doc._opLogMirror.append(junk)
        a.doc._opLogMirror.sort { $0.opId < $1.opId }
        a.doc.invalidateRestoreStandingMemo()
        Document.checksKeptNoteMemoForTesting = true
        Document.keptNoteMemoMismatchesForTesting = []
        defer { Document.checksKeptNoteMemoForTesting = false }
        XCTAssertEqual(a.doc.maughamNotes(), [], "premise: the first read works the notes out")
        a.type("Alpha.", "Alpha, typed.")
        try await a.flush()
        let before = a.doc.mainActorDerivesForTesting
        XCTAssertEqual(a.doc.maughamNotes(), [])
        XCTAssertEqual(a.doc.mainActorDerivesForTesting, before, "a junk bootstrap costs no derive")
        XCTAssertEqual(Document.keptNoteMemoMismatchesForTesting, [], "the kept memo equals a cold derive")

        let reMint = Op(opId: first.opId + "1", docId: a.doc.docId, at: first.at, device: "mac-b",
                        session: "s", kind: .bootstrap,
                        changes: [.init(paragraphId: "zz99", prior: nil, next: "Alpha.")], sequence: ["zz99"])
        a.doc._opLogMirror.append(reMint)
        a.doc._opLogMirror.sort { $0.opId < $1.opId }
        a.doc.invalidateRestoreStandingMemo()
        _ = a.doc.maughamNotes()
        a.type("Beta.", "Beta, typed.")
        try await a.flush()
        let beforeReMint = a.doc.mainActorDerivesForTesting
        _ = a.doc.maughamNotes()
        XCTAssertEqual(a.doc.mainActorDerivesForTesting, beforeReMint + 1, "a re-mint re-derives")
    }

    /// Ruling R8 as a value: with a paragraph holding a record, a line that
    /// touches only others carries the memo, notes and all; one that types
    /// in, removes or names the noted paragraph re-derives.
    func test_aLineTouchingANotedParagraphReDerivesAndOneBesideItKeeps() {
        let noted = maugham("mn-a").note
        let memo = Document.MaughamNoteMemo(notes: [noted], replacedRaw: ["mn-a": "The other version."],
                                            held: ["aa11": "The version on the page.", "bb22": "Beta."],
                                            noted: ["aa11"])
        func line(_ changes: [Op.ParagraphChange], removed: [Op.Removal]? = nil, created: [String]? = nil) -> Op {
            Op(opId: "01Z", docId: "doc-a", at: Date(), device: "mac-a", session: "s", kind: .typingBurst,
               changes: changes, removed: removed, orderRule: Op.currentOrderRule, created: created)
        }
        let beside = memo.advanced(by: line([.init(paragraphId: "bb22", prior: "Beta.", next: "Beta, typed.")]))
        XCTAssertEqual(beside?.notes, [noted], "the note carried as it was")
        XCTAssertEqual(beside?.held?["bb22"], "Beta, typed.")
        XCTAssertEqual(beside?.noted, ["aa11"])
        XCTAssertNil(memo.advanced(by: line([.init(paragraphId: "aa11", prior: "The version on the page.",
                                                   next: "The version, typed.")])),
                     "typing in the noted paragraph can end or change its note")
        XCTAssertNil(memo.advanced(by: line([], removed: [.init(paragraphId: "aa11", witness: "01A")])),
                     "taking the noted paragraph out moves its note")
        XCTAssertNil(memo.advanced(by: line([.init(paragraphId: "aa11", prior: nil, next: "New.")], created: ["aa11"])),
                     "a line naming the noted paragraph re-derives, whatever it says")
    }

    /// The rule's other half, as a value: a typing line carries the memo
    /// only where every `prior` is the words standing (or it makes the
    /// paragraph); any other line — a stale `prior`, a line naming a
    /// paragraph the memo does not hold, an answer, a restore, an old
    /// line — re-derives.
    func test_onlyALineThatStartsFromTheWordsStandingCarriesTheMemo() {
        let memo = Document.MaughamNoteMemo(notes: [], replacedRaw: [:], held: ["aa11": "Alpha.", "bb22": "Beta."])
        func line(_ changes: [Op.ParagraphChange], kind: OpKind = .typingBurst, orderRule: Int? = Op.currentOrderRule,
                  created: [String]? = nil, restored: [String]? = nil) -> Op {
            Op(opId: "01Z", docId: "doc-a", at: Date(), device: "mac-a", session: "s", kind: kind,
               changes: changes, orderRule: orderRule, created: created, restored: restored)
        }
        let seen = line([.init(paragraphId: "aa11", prior: "Alpha.", next: "Alpha, typed.")])
        XCTAssertEqual(memo.advanced(by: seen)?.held?["aa11"], "Alpha, typed.")
        XCTAssertEqual(memo.advanced(by: line([.init(paragraphId: "cc33", prior: nil, next: "New.")],
                                              created: ["cc33"]))?.held?["cc33"], "New.")

        XCTAssertNil(memo.advanced(by: line([.init(paragraphId: "aa11", prior: "Alpha from B.", next: "A.")])),
                     "a stale prior can replace words unseen")
        XCTAssertNil(memo.advanced(by: line([.init(paragraphId: "zz99", prior: "Gone.", next: "Back.")])),
                     "a paragraph the memo does not hold (out of the text)")
        XCTAssertNil(memo.advanced(by: line([], restored: ["zz99"])), "a restore can bring a record back")
        XCTAssertNil(memo.advanced(by: line([], kind: .annotationStet)), "an answer moves the notes")
        XCTAssertNil(memo.advanced(by: line([], orderRule: nil)), "an old line")
        XCTAssertNil(Document.MaughamNoteMemo(notes: [], replacedRaw: [:], held: nil).advanced(by: seen),
                     "a memo that holds no text — a collision, a re-mint — always re-derives")
    }

    // MARK: - The row's verbs, as a value

    private func posture(_ permit: Permit) -> Posture {
        Posture(LocalWritePermit(permit: permit, actor: .author, documentClass: .piece("doc-a")))
    }

    func test_anAuthoringPostureOffersBothAnswersAndAReadOnlyOneNeither() {
        let author = MaughamNoteRowVerbs.decide(posture: .author, mayAct: true)
        XCTAssertEqual(author, MaughamNoteRowVerbs(keepThis: true, useTheOther: true, keepBoth: true,
                                                   removeThisOne: true, reopen: true))
        XCTAssertEqual(author.otherVersion(for: maugham("mn-a").note), .offered)

        let reviewer = MaughamNoteRowVerbs.decide(posture: posture(.reviewer), mayAct: true)
        XCTAssertEqual(reviewer, .none)
        XCTAssertEqual(reviewer.otherVersion(for: maugham("mn-a").note), .hidden)

        let yielding = MaughamNoteRowVerbs.decide(posture: Posture(.unrestricted, yieldingTo: "Sam"), mayAct: true)
        XCTAssertEqual(yielding, .none, "the root's cooperative yield hides both")

        XCTAssertEqual(MaughamNoteRowVerbs.decide(posture: .author, mayAct: false), .none,
                       "off the open piece the row reads and offers nothing (ResolveVerbGate)")
    }

    /// Ruling R4: where the page no longer shows the version that replaced
    /// it, the row says so in place of Use The Other, beside Keep This.
    func test_aChangedParagraphSaysSoInPlaceOfUseTheOther() {
        let verbs = MaughamNoteRowVerbs.decide(posture: .author, mayAct: true)
        let moved = maugham("mn-a", canUseTheOther: false).note
        XCTAssertEqual(verbs.otherVersion(for: moved), .changedSince)
        XCTAssertTrue(verbs.keepThis)
        XCTAssertEqual(MaughamNoteRow.changedSinceLine, "This paragraph has changed since.")
        XCTAssertEqual(verbs.otherVersion(for: maugham("mn-k", status: .settled).note), .hidden,
                       "a kept note offers Reopen, not the other version")
        XCTAssertEqual(MaughamNoteRowVerbs.none.otherVersion(for: moved), .hidden,
                       "the line stands beside Keep This, so not where Keep This is not offered")
    }

    /// Close-out piece B: a note whose paragraph the writer deleted says so
    /// in that place, beside Keep This; one whose paragraph only changed
    /// keeps "…has changed since.".
    func test_aDeletedParagraphsNoteSaysItWasDeleted() {
        let verbs = MaughamNoteRowVerbs.decide(posture: .author, mayAct: true)
        let gone = MaughamNote(
            id: "mn-d", kind: .replacedVersion(MaughamNote.Replaced(
                replacedText: "The other version.", standingText: "The version deleted.",
                replacedBy: "01OPd", canUseTheOther: false, paragraphDeleted: true)),
            paragraphId: "aa11", createdAt: t, status: .open, answeredAt: nil)
        XCTAssertEqual(verbs.otherVersion(for: gone), .changedSince, "Keep This only")
        XCTAssertEqual(MaughamNoteRow.sinceLine(for: gone), "This paragraph was deleted since.")
        XCTAssertEqual(MaughamNoteRow.sinceLine(for: gone), MaughamNotes.deletedSinceLine, "one spelling, Core's")
        XCTAssertEqual(MaughamNoteRow.sinceLine(for: maugham("mn-a", canUseTheOther: false).note),
                       MaughamNotes.changedSinceLine)
    }

    /// Task A fix round 1 (M1): once Use The Other is offered again, a
    /// "changed since" refusal is no longer true and goes; another refusal,
    /// or one made while a press runs, stays.
    func test_aChangedSinceRefusalGoesWhenUseTheOtherIsOfferedAgain() {
        let changed = MaughamNoteRow.changedSinceLine
        XCTAssertNil(MaughamNoteRowVerbs.refusal(changed, whenOtherVersionBecomes: .offered, pressing: false))
        XCTAssertEqual(MaughamNoteRowVerbs.refusal(changed, whenOtherVersionBecomes: .offered, pressing: true), changed)
        XCTAssertEqual(MaughamNoteRowVerbs.refusal(changed, whenOtherVersionBecomes: .changedSince, pressing: false),
                       changed)
        let clock = "The other version couldn't be used just now — this Mac's clock is behind another device's."
        XCTAssertEqual(MaughamNoteRowVerbs.refusal(clock, whenOtherVersionBecomes: .offered, pressing: false), clock)
        XCTAssertNil(MaughamNoteRowVerbs.refusal(nil, whenOtherVersionBecomes: .offered, pressing: false))
    }

    func test_theRowsWordsAreExact() {
        XCTAssertEqual(MaughamNoteRow.bodyLine, "A later edit replaced this version.")
        XCTAssertEqual(MaughamNoteRow.keepThisTitle, "Keep This")
        XCTAssertEqual(MaughamNoteRow.useTheOtherTitle, "Use The Other")
        XCTAssertEqual(MaughamNoteRow.keptLine, "Kept the version on the page.")
        XCTAssertFalse(MaughamNoteRow.needsShowAll("One.\nTwo.\nThree.\nFour."))
        XCTAssertTrue(MaughamNoteRow.needsShowAll("One.\nTwo.\nThree.\nFour.\nFive."))
    }

    func test_aRefusedAnswerIsSaidInItsOwnWords() {
        XCTAssertEqual(ResolveNoteVerbs.maughamNoteRefusal(MaughamNoteError.pageMovedOn),
                       "This paragraph has changed since.")
        let door = Document.PostureRefusal(kind: .typingBurst, leftAsItWas: "the text", cause: .textNotPermitted)
        XCTAssertEqual(ResolveNoteVerbs.maughamNoteRefusal(door),
                       "This Mac may not change this text, so it was left as it was.")
    }

    // MARK: - The Settled section

    func test_settledHoldsTheKeptNotesNewestAnswerFirst() {
        let early = MaughamNote(id: "mn-1", kind: .replacedVersion, paragraphId: "aa11", replacedText: "x",
                                standingText: "y", replacedBy: "op", createdAt: t, status: .settled,
                                answeredAt: t, canUseTheOther: true)
        let late = MaughamNote(id: "mn-2", kind: .replacedVersion, paragraphId: "aa11", replacedText: "x",
                               standingText: "y", replacedBy: "op", createdAt: t, status: .settled,
                               answeredAt: t.addingTimeInterval(5), canUseTheOther: true)
        XCTAssertEqual(ResolveSettled.kept([early, maugham("mn-open").note, late]).map(\.id), ["mn-2", "mn-1"])
    }

    // MARK: - History

    func test_historyNamesAnAnswerToAMaughamNote() {
        func op(_ kind: OpKind, _ source: String) -> Op {
            Op(opId: "01AA", docId: "doc-a", at: t, device: "mac", session: "s", kind: kind, changes: [],
               provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: source))
        }
        XCTAssertTrue(HistoryRow.answersAMaughamNote(op(.annotationStet, "mn-0123")))
        XCTAssertFalse(HistoryRow.answersAMaughamNote(op(.annotationStet, "01HZZZZZZZ")))
        XCTAssertEqual(HistoryRow.maughamNoteKeptLabel, "Kept this version")
        XCTAssertEqual(HistoryRow.maughamNoteReopenedLabel, "Reopened a note from Maugham")
    }

    // MARK: - The answers' ⌘Z and ⇧⌘Z, said (carried from Task 4's review)

    private func notices(during body: () async throws -> Void) async rethrows -> [String] {
        var seen: [String] = []
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let m = note.userInfo?[MaughamEvent.noticeMessageKey] as? String { seen.append(m) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try await body()
        return seen
    }

    func test_useTheOthersUndoRefusedByTheYieldSaysTheTextsSentence() async throws {
        let (_, a, _, n) = try await collision()
        var mayWrite = true
        let um = UndoManager()
        try await a.doc.useTheOther(noteId: n.id, undoManager: um, mayWrite: { mayWrite })
        mayWrite = false
        let said = await notices {
            um.undo()
            await a.doc.awaitPendingUndoWork()
        }
        XCTAssertEqual(said, ["Couldn't undo Use The Other — this Mac can't change this text right now."])
    }

    func test_useTheOthersRedoRefusedByTheYieldSaysItIsARedo() async throws {
        let (_, a, _, n) = try await collision()
        var mayWrite = true
        let um = UndoManager()
        try await a.doc.useTheOther(noteId: n.id, undoManager: um, mayWrite: { mayWrite })
        um.undo()
        await a.doc.awaitPendingUndoWork()
        mayWrite = false
        let said = await notices {
            um.redo()
            await a.doc.awaitPendingUndoWork()
        }
        XCTAssertEqual(said, ["Couldn't redo Use The Other — this Mac can't change this text right now."])
    }

    func test_useTheOthersRedoOverAMovedParagraphIsSaid() async throws {
        let (_, a, _, n) = try await collision()
        let um = UndoManager()
        try await a.doc.useTheOther(noteId: n.id, undoManager: um)
        um.undo()
        await a.doc.awaitPendingUndoWork()
        // The writer types into the paragraph between the ⌘Z and the ⇧⌘Z.
        a.type(n.standingText, n.standingText + " More.")
        let said = await notices {
            um.redo()
            await a.doc.awaitPendingUndoWork()
        }
        XCTAssertEqual(said, ["Couldn't redo Use The Other — the paragraph has changed since."])
    }

    func test_keepThissRedoOverANoteAnsweredElsewhereIsSaid() async throws {
        let (_, a, _, n) = try await collision()
        let um = UndoManager()
        try await a.doc.keepThis(noteId: n.id, undoManager: um)
        um.undo()
        await a.doc.awaitPendingUndoWork()
        // Another hand keeps it before the ⇧⌘Z.
        try await a.doc.keepThis(noteId: n.id, undoManager: nil)
        let said = await notices {
            um.redo()
            await a.doc.awaitPendingUndoWork()
        }
        XCTAssertEqual(said, ["Couldn't redo Keep This — the note changed on another device."])
    }

    /// To resolve's live splice is keyed on `annotationsVersion`: Use The
    /// Other and its ⌘Z move the notes by a typing line alone, so they move it.
    func test_useTheOtherAndItsUndoMoveTheSignalToResolveSplicesOn() async throws {
        let (_, a, _, n) = try await collision()
        let um = UndoManager()
        let before = a.doc.annotationsVersion
        try await a.doc.useTheOther(noteId: n.id, undoManager: um)
        XCTAssertNotEqual(a.doc.annotationsVersion, before)
        let after = a.doc.annotationsVersion
        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertNotEqual(a.doc.annotationsVersion, after)
        XCTAssertEqual(a.doc.maughamNotes(), [n])
    }
}
