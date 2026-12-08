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
        XCTAssertEqual(line?.message, "Another Mac's edit replaced a version of a paragraph here.")
        XCTAssertEqual(line?.newestNoteId, "mn-1")
        XCTAssertEqual(line?.docId, "doc-a")
        XCTAssertEqual(MaughamNoteLine.showTitle, "Show")
    }

    func test_severalNewNotesAreStillOneLineInThePlural() {
        let s = read(opened(), [n("mn-old", age: 60), n("mn-new")])
        XCTAssertEqual(MaughamNoteLine.line(s)?.message,
                       "Another Mac's edits replaced versions of paragraphs here.")
        XCTAssertEqual(MaughamNoteLine.line(s)?.newestNoteId, "mn-new", "Show goes to the newest")
        // A second arrival while the line stands joins it.
        let one = read(opened(), [n("mn-1", age: 60)])
        let two = read(one, [n("mn-1", age: 60), n("mn-2")])
        XCTAssertEqual(MaughamNoteLine.line(two)?.message,
                       "Another Mac's edits replaced versions of paragraphs here.")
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
                       "Another Mac's edit replaced a version of a paragraph here.")
    }

    func test_itGoesWhenEveryNoteThatRaisedItIsAnsweredOrCeases() {
        let up = read(opened(), [n("mn-1", age: 60), n("mn-2")])
        // Keep This on one: the other still holds the line, in the singular.
        let one = read(up, [n("mn-1", age: 60), n("mn-2", status: .settled)])
        XCTAssertEqual(MaughamNoteLine.line(one)?.newestNoteId, "mn-1")
        XCTAssertEqual(MaughamNoteLine.line(one)?.message,
                       "Another Mac's edit replaced a version of a paragraph here.")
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

    func test_readThroughRaisesNothingAndTakesAStandingLineAway() {
        let during = read(opened(), [n("mn-1")], readThrough: true)
        XCTAssertNil(MaughamNoteLine.line(during))
        XCTAssertNil(MaughamNoteLine.line(read(during, [n("mn-1")])),
                     "a note that arrived during read-through is not announced after it")
        let up = read(opened(), [n("mn-2")])
        XCTAssertNil(MaughamNoteLine.line(read(up, [n("mn-2")], readThrough: true)))
    }

    // MARK: - Accessibility: announced once

    func test_theLineIsAnnouncedOnceWhenItAppears() {
        let before = opened()
        let up = read(before, [n("mn-1", age: 60)])
        XCTAssertEqual(MaughamNoteLine.announcement(from: before, to: up),
                       "Another Mac's edit replaced a version of a paragraph here.")
        let more = read(up, [n("mn-1", age: 60), n("mn-2")])
        XCTAssertNil(MaughamNoteLine.announcement(from: up, to: more), "already standing: said once")
        XCTAssertNil(MaughamNoteLine.announcement(from: up, to: read(up, [])))
    }

    // MARK: - Row 2: Show

    func test_showOpensToResolveAtTheNewestNote() {
        let line = try? XCTUnwrap(MaughamNoteLine.line(read(opened(), [n("mn-old", age: 60), n("mn-new")])))
        let act = line.map(MaughamNoteLine.show)
        XCTAssertEqual(act, MaughamNoteLine.ShowAct(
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
        try await rig.settle()
        let note = try XCTUnwrap(a.doc.maughamNotes().first, "premise: the collision is one note")
        lineA = look(lineA, a, stores.0)
        lineB = look(lineB, b, stores.1)
        XCTAssertEqual(MaughamNoteLine.line(lineA)?.newestNoteId, note.id)
        XCTAssertEqual(MaughamNoteLine.line(lineB)?.newestNoteId, note.id)
        XCTAssertEqual(MaughamNoteLine.line(lineB)?.message,
                       "Another Mac's edit replaced a version of a paragraph here.")

        try await a.doc.keepThis(noteId: note.id, undoManager: nil)
        lineA = look(lineA, a, stores.0)
        XCTAssertNil(MaughamNoteLine.line(lineA), "Keep This clears it")
        try await rig.settle()
        lineB = look(lineB, b, stores.1)
        XCTAssertNil(MaughamNoteLine.line(lineB), "answered on the other Mac: settled here, gone")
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
