import XCTest
@testable import MaughamCore
@testable import Maugham

/// Told-not-silent, Denver's decision of 2026-12-06: **the quiet line**. When
/// a new note from Maugham appears on the chapter in the editor, one line at
/// the top of the editor says so, with Show, which opens To resolve at the
/// note. The decision is a pure function over the notes read
/// (`MaughamNoteLine.reading`); a two-Mac rig drives it as the window does;
/// Show's act is a plain value (tripwire 33: no mounted press waits).
///
/// Paragraph ids are 4-char from `ParagraphID`'s alphabet (tripwire 8).
@MainActor
final class MaughamNoteLineTests: XCTestCase {

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    // MARK: - Builders

    private let t = Date(timeIntervalSince1970: 1_700_000_000)

    private func n(_ id: String, age: TimeInterval = 0, status: MaughamNote.Status = .open) -> MaughamNote {
        MaughamNote(id: id, kind: .replacedVersion, paragraphId: "aa11",
                    replacedText: "The other version.", standingText: "The version on the page.",
                    replacedBy: "01OP\(id)", createdAt: t.addingTimeInterval(-age),
                    status: status, answeredAt: status == .settled ? t : nil, canUseTheOther: true)
    }

    /// The state after the editor opened `doc` holding `notes`.
    private func opened(_ doc: String = "doc-a", _ notes: [MaughamNote] = []) -> MaughamNoteLine.State {
        MaughamNoteLine.reading(MaughamNoteLine.State(), docId: doc, notes: notes, readThrough: false)
    }

    private func read(_ s: MaughamNoteLine.State, _ notes: [MaughamNote], doc: String? = "doc-a",
                      readThrough: Bool = false) -> MaughamNoteLine.State {
        MaughamNoteLine.reading(s, docId: doc, notes: doc == nil ? nil : notes, readThrough: readThrough)
    }

    // MARK: - Row 1: a new open note raises one line

    func test_aNewOpenNoteRaisesTheLine() {
        let s = read(opened(), [n("mn-1")])
        let line = MaughamNoteLine.line(s)
        XCTAssertEqual(line?.message, "A paragraph here was changed on two devices. One version is waiting.")
        XCTAssertEqual(line?.newestNoteId, "mn-1")
        XCTAssertEqual(line?.docId, "doc-a")
        XCTAssertEqual(MaughamNoteLine.showTitle, "Show")
    }

    func test_severalNewNotesAreStillOneLineInThePlural() {
        let s = read(opened(), [n("mn-old", age: 60), n("mn-new")])
        XCTAssertEqual(MaughamNoteLine.line(s)?.message,
                       "Paragraphs here were changed on two devices. A version of each is waiting.")
        XCTAssertEqual(MaughamNoteLine.line(s)?.newestNoteId, "mn-new", "Show goes to the newest")
        // A second arrival while the line stands joins it.
        let one = read(opened(), [n("mn-1", age: 60)])
        let two = read(one, [n("mn-1", age: 60), n("mn-2")])
        XCTAssertEqual(MaughamNoteLine.line(two)?.message,
                       "Paragraphs here were changed on two devices. A version of each is waiting.")
        XCTAssertEqual(MaughamNoteLine.line(two)?.newestNoteId, "mn-2")
    }

    func test_noNoteNoLine() {
        XCTAssertNil(MaughamNoteLine.line(opened()))
        XCTAssertNil(MaughamNoteLine.line(read(opened(), [])))
    }

    // MARK: - Row 3: when it goes, and what it never announces

    func test_aNoteOpenWhenTheChapterOpenedRaisesNothing() {
        let s = opened("doc-a", [n("mn-1")])
        XCTAssertNil(MaughamNoteLine.line(s), "the binder's dot covers it")
        XCTAssertNil(MaughamNoteLine.line(read(s, [n("mn-1")])))
    }

    func test_showDismissesItAndItDoesNotComeBackForTheSameNote() {
        let s = MaughamNoteLine.dismissed(read(opened(), [n("mn-1")]))
        XCTAssertNil(MaughamNoteLine.line(s))
        XCTAssertNil(MaughamNoteLine.line(read(s, [n("mn-1")])), "already announced")
        // A different new note raises it again, for that note alone.
        let again = read(s, [n("mn-1"), n("mn-2")])
        XCTAssertEqual(MaughamNoteLine.line(again)?.newestNoteId, "mn-2")
        XCTAssertEqual(MaughamNoteLine.line(again)?.message,
                       "A paragraph here was changed on two devices. One version is waiting.")
    }

    func test_itGoesWhenEveryNoteThatRaisedItIsAnsweredOrCeases() {
        let up = read(opened(), [n("mn-1", age: 60), n("mn-2")])
        // Keep This on one: the other still holds the line, in the singular.
        let one = read(up, [n("mn-1", age: 60), n("mn-2", status: .settled)])
        XCTAssertEqual(MaughamNoteLine.line(one)?.newestNoteId, "mn-1")
        XCTAssertEqual(MaughamNoteLine.line(one)?.message,
                       "A paragraph here was changed on two devices. One version is waiting.")
        // Use The Other on the other: it ceases (no record, no note).
        XCTAssertNil(MaughamNoteLine.line(read(one, [n("mn-2", status: .settled)])))
    }

    func test_leavingTheChapterTakesItAwayAndComingBackDoesNotBringItBack() {
        let up = read(opened(), [n("mn-1")])
        let away = read(up, [], doc: "doc-b")
        XCTAssertNil(MaughamNoteLine.line(away))
        let back = read(away, [n("mn-1")], doc: "doc-a")
        XCTAssertNil(MaughamNoteLine.line(back), "open when the chapter was opened again")
        // Nothing in the editor (the Book, the canvas): no chapter, no line.
        XCTAssertNil(MaughamNoteLine.line(read(up, [], doc: nil)))
    }

    /// A chapter whose document is still loading reads nothing: its notes
    /// are its baseline when it arrives, never new.
    func test_aChapterStillLoadingTakesItsBaselineWhenItArrives() {
        let loading = MaughamNoteLine.reading(MaughamNoteLine.State(), docId: "doc-a", notes: nil,
                                              readThrough: false)
        let arrived = read(loading, [n("mn-1")])
        XCTAssertNil(MaughamNoteLine.line(arrived))
    }

    /// "Already announced" is keyed on note ids, for the window's life: a
    /// note announced, then left, is not announced again even if the chapter
    /// is reopened before it was ever seen there.
    func test_alreadyAnnouncedIsKeyedOnNoteIdsForTheWindow() {
        let up = read(opened(), [n("mn-1")])
        XCTAssertEqual(up.announced, ["mn-1"])
        let elsewhere = read(up, [], doc: "doc-b")
        XCTAssertEqual(elsewhere.announced, ["mn-1"], "kept across chapters")
    }

    // MARK: - Row 4: never for a settled note, an undone answer, or read-through

    func test_aNoteArrivingSettledRaisesNothing() {
        XCTAssertNil(MaughamNoteLine.line(read(opened(), [n("mn-1", status: .settled)])))
    }

    /// ⌘Z after Use The Other brings the same note (same id) back open; ⌘Z
    /// after Keep This, and Reopen in Settled, reopen it. The writer's own
    /// act: no line.
    func test_theWritersOwnAnswerUndoneRaisesNothing() {
        let seen = opened("doc-a", [n("mn-1")])
        let used = read(seen, [])                       // Use The Other: it ceases
        XCTAssertNil(MaughamNoteLine.line(read(used, [n("mn-1")])), "⌘Z brings it back: no line")
        let kept = read(seen, [n("mn-1", status: .settled)])
        XCTAssertNil(MaughamNoteLine.line(read(kept, [n("mn-1")])), "Reopen: no line")
        // And a note seen settled when the chapter opened, reopened.
        let settledAtOpen = opened("doc-a", [n("mn-2", status: .settled)])
        XCTAssertNil(MaughamNoteLine.line(read(settledAtOpen, [n("mn-2")])))
    }

    /// Read-through postpones the line, never cancels it (final review;
    /// controller's ruling, for Denver to confirm): nothing is drawn while
    /// it is on, and what would have shown shows when it ends.
    func test_aNoteArrivingDuringReadThroughShowsWhenItEnds() {
        let before = read(opened(), [], readThrough: true)
        let during = read(before, [n("mn-1")], readThrough: true)
        XCTAssertNil(MaughamNoteLine.line(during), "nothing during read-through")
        XCTAssertNil(MaughamNoteLine.line(read(during, [n("mn-1")], readThrough: true)))
        let after = read(during, [n("mn-1")])
        XCTAssertEqual(MaughamNoteLine.line(after)?.newestNoteId, "mn-1", "shown when it ends")
        XCTAssertEqual(MaughamNoteLine.announcement(from: during, to: after),
                       "A paragraph here was changed on two devices. One version is waiting.",
                       "and said then")
    }

    func test_aStandingLineHidesDuringReadThroughAndComesBackAfter() {
        let up = read(opened(), [n("mn-2")])
        XCTAssertNotNil(MaughamNoteLine.line(up), "premise")
        let during = read(up, [n("mn-2")], readThrough: true)
        XCTAssertNil(MaughamNoteLine.line(during))
        XCTAssertEqual(MaughamNoteLine.line(read(during, [n("mn-2")]))?.newestNoteId, "mn-2")
    }

    func test_aNoteAnsweredDuringReadThroughShowsNothingAfter() {
        let during = read(read(opened(), [], readThrough: true), [n("mn-1")], readThrough: true)
        let kept = read(during, [n("mn-1", status: .settled)], readThrough: true)
        XCTAssertNil(MaughamNoteLine.line(read(kept, [n("mn-1", status: .settled)])), "kept: nothing after")
        let ceased = read(during, [], readThrough: true)
        XCTAssertNil(MaughamNoteLine.line(read(ceased, [])), "ceased: nothing after")
        // A line standing before, answered during: nothing after either.
        let up = read(opened(), [n("mn-2")])
        let answered = read(read(up, [n("mn-2")], readThrough: true),
                            [n("mn-2", status: .settled)], readThrough: true)
        XCTAssertNil(MaughamNoteLine.line(read(answered, [n("mn-2", status: .settled)])))
    }

    // MARK: - Accessibility: announced once

    func test_theLineIsAnnouncedOnceWhenItAppears() {
        let before = opened()
        let up = read(before, [n("mn-1", age: 60)])
        XCTAssertEqual(MaughamNoteLine.announcement(from: before, to: up),
                       "A paragraph here was changed on two devices. One version is waiting.")
        let more = read(up, [n("mn-1", age: 60), n("mn-2")])
        XCTAssertNil(MaughamNoteLine.announcement(from: up, to: more), "already standing: said once")
        XCTAssertNil(MaughamNoteLine.announcement(from: up, to: read(up, [])))
    }

    // MARK: - Row 2: Show

    func test_showOpensToResolveAtTheNewestNote() throws {
        let line = try XCTUnwrap(MaughamNoteLine.line(read(opened(), [n("mn-old", age: 60), n("mn-new")])))
        XCTAssertEqual(MaughamNoteLine.show(line), MaughamNoteLine.ShowAct(
            opensInspector: true, position: .resolve,
            request: .showMaughamNote(docId: "doc-a", noteId: "mn-new")))
    }

    private func groups(_ notes: [ProjectMaughamNote]) -> [ResolveGroup] {
        let structure = [StructureItem(id: "doc-a", title: "Arrival", type: .document, path: "manuscript/a.md")]
        return ResolveGrouping.groups(
            ResolveSnapshot(items: notes.map(ResolveItem.maughamNote), sequences: ["doc-a": ["aa11"]],
                            paragraphText: ["aa11": "One."], unreadableDocIds: []),
            scope: .piece(docId: "doc-a", includesBookLevel: false), structure: structure,
            sceneIndex: nil, sceneTitles: [], figureNames: [:], book: PieceNoun.Book(type: .novel))
    }

    /// To resolve takes the request: From Maugham opens and scrolls into
    /// view, the note's row is marked, and a filter hiding it gives way.
    func test_toResolveTakesShowToTheNoteInFromMaugham() {
        let older = ProjectMaughamNote(docId: "doc-a", note: n("mn-old", age: 60))
        let newer = ProjectMaughamNote(docId: "doc-a", note: n("mn-new"))
        let outcome = ResolvePane.apply(
            .showMaughamNote(docId: "doc-a", noteId: "mn-new"), groups: groups([older, newer]),
            sceneIndex: nil, chips: [.maugham, .mine], activePassId: nil, dense: true,
            selection: [.mine], choices: [.fromMaugham: false])
        XCTAssertEqual(outcome.scrollTo, .fromMaugham)
        XCTAssertEqual(outcome.choices[.fromMaugham], true, "opened")
        XCTAssertEqual(outcome.marked, "maugham:doc-a/mn-new")
        XCTAssertEqual(outcome.selection, [.maugham], "the filter gives way to the note's own source")
        XCTAssertNil(outcome.line)
    }

    /// A note answered between the press and the read: From Maugham, if it
    /// still has notes, is shown; nothing is said about a check.
    func test_showForANoteNoLongerListedSaysNothingAboutAFinding() {
        let other = ProjectMaughamNote(docId: "doc-a", note: n("mn-other"))
        let outcome = ResolvePane.apply(
            .showMaughamNote(docId: "doc-a", noteId: "mn-gone"), groups: groups([other]),
            sceneIndex: nil, chips: [.maugham], activePassId: nil, dense: false,
            selection: [], choices: [:])
        XCTAssertEqual(outcome.scrollTo, .fromMaugham)
        XCTAssertNil(outcome.marked)
        XCTAssertNil(outcome.line)
        XCTAssertFalse(outcome.settled)
        let none = ResolvePane.apply(
            .showMaughamNote(docId: "doc-a", noteId: "mn-gone"), groups: [],
            sceneIndex: nil, chips: [], activePassId: nil, dense: false, selection: [], choices: [:])
        XCTAssertNil(none.scrollTo)
        XCTAssertNil(none.line)
    }

    // MARK: - The mount

    /// Every decision lives in `MaughamNoteLine.swift`, so deleting the
    /// window's one mount line would leave this suite green and the writer
    /// never told. Counted in code, not comments (control below).
    func test_theWindowMountsTheLineOnce() throws {
        let token = ".modifier(MaughamNoteLineModifier("
        func count(_ text: String) -> Int {
            SourceScan.codeLines(of: text).reduce(0) { $0 + $1.components(separatedBy: token).count - 1 }
        }
        XCTAssertEqual(count(try SourceTree.read("Maugham/Views/ProjectWindow.swift")), 1)
        XCTAssertEqual(count("// \(token)"), 0, "control: a comment does not count")
        XCTAssertEqual(count("x\(token)"), 1, "control: the code shape does")
    }

    // MARK: - Two Macs

    /// The collision lands on both Macs, each with the chapter in its
    /// editor: each line's model says show. Keep This on A clears A's; the
    /// sync carries the answer to B and clears B's.
    func test_aCollisionRaisesTheLineOnTheMacShowingTheChapterAndKeepThisClearsIt() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "MaughamNoteLine")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        let stores = (try await DocumentStore.open(url: a.dir), try await DocumentStore.open(url: b.dir))
        stores.0.register(document: a.doc, for: "manuscript/c1.md")
        stores.1.register(document: b.doc, for: "manuscript/c1.md")
        func look(_ s: MaughamNoteLine.State, _ mac: SyncMac, _ ds: DocumentStore) -> MaughamNoteLine.State {
            MaughamNoteLine.read(s, docId: mac.doc.docId, documentStore: ds, readThrough: false)
        }
        var lineA = look(MaughamNoteLine.State(), a, stores.0)
        var lineB = look(MaughamNoteLine.State(), b, stores.1)
        XCTAssertNil(MaughamNoteLine.line(lineA))

        a.type("Alpha.", "Alpha from A.")
        b.type("Alpha.", "Alpha from B.")
        try await a.flush()
        try await b.flush()
        let keyB = MaughamNoteLineModifier.key(docId: b.doc.docId, documentStore: stores.1, readThrough: false)
        try await rig.settle()
        XCTAssertNotEqual(
            MaughamNoteLineModifier.key(docId: b.doc.docId, documentStore: stores.1, readThrough: false), keyB,
            "the sync's merge moves what the window's reading is keyed on (review M5)")
        let note = try XCTUnwrap(a.doc.maughamNotes().first, "premise: the collision is one note")
        lineA = look(lineA, a, stores.0)
        lineB = look(lineB, b, stores.1)
        XCTAssertEqual(MaughamNoteLine.line(lineA)?.newestNoteId, note.id)
        XCTAssertEqual(MaughamNoteLine.line(lineB)?.newestNoteId, note.id)
        XCTAssertEqual(MaughamNoteLine.line(lineB)?.message,
                       "A paragraph here was changed on two devices. One version is waiting.")

        try await a.doc.keepThis(noteId: note.id, undoManager: nil)
        lineA = look(lineA, a, stores.0)
        XCTAssertNil(MaughamNoteLine.line(lineA), "Keep This clears it")
        try await rig.settle()
        lineB = look(lineB, b, stores.1)
        XCTAssertNil(MaughamNoteLine.line(lineB), "answered on the other Mac: settled here, gone")
    }

    /// Denver, 2026-12-08: the line shows when THIS Mac's version won too.
    /// B's typing is still held when A's edit to the same paragraph syncs in.
    /// The merge writes B's held typing as B's own line (`MergeTypingTests`)
    /// over A's version, which waits in a note; B's words stand. The line
    /// says so, in words true whichever version stands.
    func test_aNoteWhereThisMacsOwnTypingWonRaisesTheLine() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "MaughamNoteLineOwn")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        let ds = try await DocumentStore.open(url: b.dir)
        ds.register(document: b.doc, for: "manuscript/c1.md")
        func look(_ s: MaughamNoteLine.State) -> MaughamNoteLine.State {
            MaughamNoteLine.read(s, docId: b.doc.docId, documentStore: ds, readThrough: false)
        }
        var line = look(MaughamNoteLine.State())
        a.type("Alpha.", "Alpha from A.")
        try await a.flush()
        b.type("Alpha.", "Alpha from B.")
        let before = MaughamNoteLineModifier.key(docId: b.doc.docId, documentStore: ds, readThrough: false)
        try a.send(to: b)
        try await b.merge()
        try await b.flush()
        XCTAssertNotEqual(MaughamNoteLineModifier.key(docId: b.doc.docId, documentStore: ds, readThrough: false),
                          before, "the sync moves the key")
        let note = try XCTUnwrap(b.doc.maughamNotes().first, "premise: B's typing replaced A's version")
        XCTAssertEqual(note.replacedText, "Alpha from A.", "premise: the other Mac's version waits")
        XCTAssertEqual(b.page().first?.text, "Alpha from B.", "premise: this Mac's version stands")
        line = look(line)
        XCTAssertEqual(MaughamNoteLine.line(line)?.newestNoteId, note.id)
        XCTAssertEqual(MaughamNoteLine.line(line)?.message,
                       "A paragraph here was changed on two devices. One version is waiting.")
    }

    /// Row 5: the line reads the notes through the memo the presence read
    /// already warms; after a flush in a clean chapter the two reads together
    /// derive nothing.
    func test_aFlushInACleanChapterCostsTheLineNoDerive() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "MaughamNoteLineCost")
        self.rig = rig
        let a = rig.macs[0]
        let ds = try await DocumentStore.open(url: a.dir)
        ds.register(document: a.doc, for: "manuscript/c1.md")
        let scope = ResolveScope.piece(docId: a.doc.docId, includesBookLevel: false)
        a.type("Alpha.", "Alpha, typed.")
        try await a.flush()
        var state = MaughamNoteLine.read(MaughamNoteLine.State(), docId: a.doc.docId, documentStore: ds,
                                         readThrough: false)
        for round in 1...3 {
            a.type(round == 1 ? "Alpha, typed." : "Alpha, typed \(round - 1).", "Alpha, typed \(round).")
            try await a.flush()
            let before = a.doc.mainActorDerivesForTesting
            state = MaughamNoteLine.read(state, docId: a.doc.docId, documentStore: ds, readThrough: false)
            _ = ResolvePane.livePieces(scope: scope, documentStore: ds)
            XCTAssertEqual(a.doc.mainActorDerivesForTesting, before, "flush \(round): no derive")
            XCTAssertNil(MaughamNoteLine.line(state))
        }
    }
}
