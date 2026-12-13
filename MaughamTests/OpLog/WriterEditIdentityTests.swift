import XCTest
@testable import MaughamCore
@testable import Maugham

/// **Writers outside the editor name what they did** (recorded, not guessed,
/// plan 1 Task 6): project Replace and Replace All, the wiki-link rename,
/// a figure's relabel and its unwrite, a statement's append and the
/// statement editor's deposit hand the identity door the edits they made
/// (`Document.setFullText(_:reporting:)`), so their deliveries are chosen from the
/// edits and never matched by words. "Chosen" is read as the door reads it:
/// the delivery's outcome is non-nil and the fallback counter did not move.
@MainActor
final class WriterEditIdentityTests: XCTestCase {

    private var counter: IdentityFallbackCounter!

    private func countIn(_ dir: URL) {
        counter = IdentityFallbackCounter(projectRoot: dir, device: DeviceSlug.make(from: "test"))
    }

    /// A project of one chapter, open in a window (its live `Document`
    /// registered in the store the project's verbs write through).
    private func openBook(_ md: String, prefix: String) async throws -> (ProjectStore, DocumentStore, Document) {
        let (dir, url) = try makeTestProject(prefix: prefix, initialMd: md)
        countIn(dir)
        let store = try await ProjectStore.load(from: dir)
        let documents = try await DocumentStore.open(url: dir)
        store.documentStore = documents
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: documents.presenter,
                                          burstIdle: .seconds(3600), burstMax: .seconds(3600))
        documents.register(document: doc, for: "manuscript/c1.md")
        addTeardownBlock { await documents.close() }
        return (store, documents, doc)
    }

    private func search(_ store: ProjectStore, _ query: String) async throws -> SearchResults {
        await store.performSearch(query: query, options: SearchOptions())
        let deadline = Date().addingTimeInterval(10)
        while store.currentSearch?.query != query || store.currentSearch?.matchCount == 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        return try XCTUnwrap(store.currentSearch)
    }

    private func status(_ doc: Document, _ note: String) -> (AnnotationStatus?, String?) {
        let found = doc.annotations(filter: .init(statuses: nil)).first { $0.id == note }
        return (found?.status, found?.paragraphId)
    }

    // MARK: - Project Replace All

    /// Five lines, three of them `CUT TO:`; Replace All deletes every
    /// `SMASH ` (a replacement that changes the length and one that removes
    /// the match entirely), so the second line becomes a fourth `CUT TO:`.
    /// The matcher pairs look-alikes by words and would move ids among them
    /// (the premise); the door reads each match and keeps every id, and
    /// every note stays open on its own paragraph.
    func test_replaceAllOverLookAlikeParagraphsKeepsEveryIdAndNote() async throws {
        let md = ["CUT TO:", "SMASH CUT TO:", "CUT TO:", "She runs. SMASH to black.", "CUT TO:"]
            .joined(separator: "\n\n")
        let (store, _, doc) = try await openBook(md, prefix: "writer-replace")
        let ids = doc.sequence
        var notes: [String] = []
        for id in ids { notes.append(try await doc.addAnnotation(kind: .comment, paragraphId: id, body: "n")) }
        let after = ["CUT TO:", "CUT TO:", "CUT TO:", "She runs. to black.", "CUT TO:"].joined(separator: "\n\n")
        let matcher = RenderFilter.restorePairs(
            priorByIdStripped: Dictionary(uniqueKeysWithValues: ids.map { ($0, doc.paragraphs[$0]!) }),
            storedOrder: ids, displayParsed: ParagraphParser.parse(after))
        XCTAssertNotEqual(matcher.map(\.id), ids, "premise: the words alone would move an id among the look-alikes")

        try await store.replaceAll(in: try await search(store, "SMASH "), with: "")

        XCTAssertEqual(doc.displayText, after)
        XCTAssertEqual(doc.sequence, ids, "every line keeps its own id")
        XCTAssertNotNil(doc.lastIdentityOutcome, "the delivery's ids were chosen from the matches")
        XCTAssertEqual(counter.counts, [:], "nothing fell back")
        try await doc.flushBurstNow()
        for (note, id) in zip(notes, ids) {
            let (st, on) = status(doc, note)
            XCTAssertEqual(st, .open, "the note stays open")
            XCTAssertEqual(on, id, "on its own paragraph")
        }
    }

    /// A replacement that opens a paragraph break splits the paragraph it
    /// lands in by the design's convention: the first half keeps the id and
    /// the second is new; every other paragraph keeps its own.
    func test_replaceAllWhoseReplacementOpensABreakKeepsTheFirstHalf() async throws {
        let md = ["Mara waits. Beat. She goes.", "CUT TO:", "He stays. Beat. He sits."].joined(separator: "\n\n")
        let (store, _, doc) = try await openBook(md, prefix: "writer-replace-split")
        let ids = doc.sequence

        try await store.replaceAll(in: try await search(store, "Beat. "), with: "Beat.\n\nPause. ")

        XCTAssertEqual(doc.displayText, ["Mara waits. Beat.", "Pause. She goes.", "CUT TO:", "He stays. Beat.",
                                         "Pause. He sits."].joined(separator: "\n\n"))
        XCTAssertEqual(doc.lastIdentityOutcome?.slots, [.kept(ids[0]), .new, .kept(ids[1]), .kept(ids[2]), .new])
        XCTAssertEqual([doc.sequence[0], doc.sequence[2], doc.sequence[3]], ids)
        XCTAssertEqual(counter.counts, [:])
    }

    /// A piece nobody has open still goes through the door: chosen, nothing
    /// counted (it was `.noReport` before writers reported).
    func test_aReplaceOverAClosedPieceIsChosen() async throws {
        let (dir, url) = try makeTestProject(prefix: "writer-replace-closed", initialMd: "The cat sat.\n\nThe cat ran.")
        let seed = try await Document.load(url: url, device: "test", session: "seed", presenter: nil)
        let ids = seed.sequence
        await seed.close()
        countIn(dir)
        let store = try await ProjectStore.load(from: dir)
        XCTAssertNil(store.documentStore, "premise: the piece is closed")

        try await store.replaceAll(in: try await search(store, "cat"), with: "fox")

        XCTAssertEqual(counter.counts, [:])
        let reread = try await Document.load(url: url, device: "test", session: "read", presenter: nil)
        XCTAssertEqual(reread.displayText, "The fox sat.\n\nThe fox ran.")
        XCTAssertEqual(reread.sequence, ids)
        await reread.close()
    }

    // MARK: - The wiki-link rename

    /// Twelve paragraphs linking `[[Alpha]]`, several of them alike, in a
    /// chapter open in a window and in one nobody has open: the rename keeps
    /// every id in both and counts no fallback.
    func test_aLinkRenameAcrossTwelveParagraphsKeepsIdsAndCountsNoFallback() async throws {
        let body = (0..<12).map { $0 % 3 == 0 ? "See [[Alpha]]." : "Line \($0) by [[alpha]] and [[ Alpha ]]." }
            .joined(separator: "\n\n")
        let dir = TestTemp.root.appendingPathComponent("writer-rename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("manuscript"),
                                                withIntermediateDirectories: true)
        var structure: [StructureItem] = []
        for (id, title, text) in [("a", "Alpha", "The protagonist."), ("b", "Beta", body), ("c", "Gamma", body)] {
            let path = "manuscript/01-\(id).md"
            try text.write(to: dir.appendingPathComponent(path), atomically: true, encoding: .utf8)
            structure.append(StructureItem(id: id, title: title, type: .document, path: path))
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(ProjectManifest(type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
                                       structure: structure, research: []))
            .write(to: dir.appendingPathComponent("project.maugham.json"))
        countIn(dir)
        let store = try await ProjectStore.load(from: dir)
        let documents = try await DocumentStore.open(url: dir)
        store.documentStore = documents
        addTeardownBlock { await documents.close() }
        let open = try await Document.load(url: dir.appendingPathComponent("manuscript/01-b.md"), device: "test",
                                           session: "s", presenter: documents.presenter)
        documents.register(document: open, for: "manuscript/01-b.md")
        let openIds = open.sequence
        let closedURL = dir.appendingPathComponent("manuscript/01-c.md")
        let probe = try await Document.load(url: closedURL, device: "test", session: "probe", presenter: nil)
        let closedIds = probe.sequence
        await probe.close()
        XCTAssertEqual(openIds.count, 12)

        try await store.renameStructureItem(id: "a", newTitle: "Omega")

        XCTAssertFalse(open.displayText.lowercased().contains("alpha"), "every link was rewritten")
        XCTAssertEqual(open.sequence, openIds, "the open chapter keeps every id")
        XCTAssertNotNil(open.lastIdentityOutcome, "chosen from the links rewritten")
        XCTAssertEqual(counter.counts, [:], "no fallback, open or closed")
        let closed = try await Document.load(url: closedURL, device: "test", session: "read", presenter: nil)
        XCTAssertTrue(closed.displayText.contains("[[Omega]]"))
        XCTAssertEqual(closed.sequence, closedIds, "the closed chapter keeps every id")
        await closed.close()
    }

    // MARK: - In place, count-checked

    /// A writer that says `.inPlace` and moves a paragraph boundary is not
    /// taken at its word: the count differs, so the words decide, counted
    /// `.inconsistent`. Its control, the same claim with the count kept, is
    /// positional and chosen.
    func test_aPlantedBoundaryChangingInPlaceFallsBack() async throws {
        let (dir, url) = try makeTestProject(prefix: "writer-inplace", initialMd: "One here.\n\nTwo here.\n\nThree.")
        countIn(dir)
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: nil,
                                          burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let ids = doc.sequence

        doc.setFullText("Uno here.\n\nTwo here.\n\nThree.",
                        reporting: .edits([CommittedEdit(range: 0..<3, replacement: "Uno", act: .inPlace)]))
        XCTAssertEqual(doc.sequence, ids)
        XCTAssertNotNil(doc.lastIdentityOutcome, "control: an in-place rewrite that keeps the count is chosen")
        XCTAssertEqual(counter.counts, [:])

        doc.setFullText("Uno\n\nhere.\n\nTwo here.\n\nThree.",
                        reporting: .edits([CommittedEdit(range: 3..<4, replacement: "\n\n", act: .inPlace)]))
        XCTAssertNil(doc.lastIdentityOutcome, "a boundary moved under an in-place claim is not chosen")
        XCTAssertEqual(counter.counts, ["inconsistent": 1])
    }

    /// An in-place claim that splits one paragraph and joins two others
    /// keeps the count, so the count alone would take it positionally; the
    /// door refuses it, counted `.inconsistent`: once where the edits carry
    /// line breaks, once where they carry none but empty a line (a split)
    /// and write into a blank one (a join).
    func test_anInPlaceClaimThatSplitsAndJoinsAtAnEqualCountFallsBack() async throws {
        let (dir, url) = try makeTestProject(prefix: "writer-inplace-equal",
                                             initialMd: "One.\n\nTwo.\n\nThree four.")
        countIn(dir)
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: nil,
                                          burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertEqual(doc.sequence.count, 3)
        // Join One. and Two. (their blank line becomes a space), split Three
        // four. (a space becomes a blank line): three paragraphs still.
        let space = ("One. Two.\n\nThree" as NSString).length   // in the text after the join
        doc.setFullText("One. Two.\n\nThree\n\nfour.", reporting: .edits([
            CommittedEdit(range: 4..<6, replacement: " ", act: .inPlace),
            CommittedEdit(range: space..<(space + 1), replacement: "\n\n", act: .inPlace),
        ]))
        XCTAssertEqual(doc.displayText, "One. Two.\n\nThree\n\nfour.")
        XCTAssertEqual(doc.sequence.count, 3, "premise: the count is unchanged")
        XCTAssertNil(doc.lastIdentityOutcome, "line breaks under an in-place claim are refused")
        XCTAssertEqual(counter.counts, ["inconsistent": 1])

        // No line break in any edit: `x` emptied off its own line splits
        // Five from Six; an empty line given a word joins Seven and Eight.
        let (dir2, url2) = try makeTestProject(prefix: "writer-inplace-blank",
                                               initialMd: "Five\nx\nSix.\n\nSeven.\n\nEight.")
        countIn(dir2)
        let doc2 = try await Document.load(url: url2, device: "test", session: "s", presenter: nil,
                                           burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertEqual(doc2.displayText, "Five\nx\nSix.\n\nSeven.\n\nEight.", "premise: the text as written")
        XCTAssertEqual(doc2.sequence.count, 3, "premise: Five/x/Six, Seven., Eight.")
        let blank = ("Five\nx\nSix.\n\nSeven.\n" as NSString).length
        doc2.setFullText("Five\n\nSix.\n\nSeven.\ny\nEight.", reporting: .edits([
            CommittedEdit(range: blank..<blank, replacement: "y", act: .inPlace),
            CommittedEdit(range: 5..<6, replacement: "", act: .inPlace),
        ]))
        XCTAssertEqual(doc2.displayText, "Five\n\nSix.\n\nSeven.\ny\nEight.", "premise: the edits reproduce")
        XCTAssertEqual(doc2.sequence.count, 3, "premise: Five, Six., Seven./y/Eight.")
        XCTAssertNil(doc2.lastIdentityOutcome, "an emptied line and a written blank one are refused")
        XCTAssertEqual(counter.counts, ["inconsistent": 1])
    }

    /// The check by offsets: each edit's range is in the text before THAT
    /// edit, so an earlier edit's length change on a line above shifts the
    /// lines below and a second edit on one line sees the first's result.
    func test_theInPlaceCheckReadsEachEditAgainstTheTextBeforeIt() {
        let keep = Document.inPlaceEditsKeepEveryLine
        let text = "Alpha [[Old]] one.\n\nBravo [[Old]] two.\r\nCharlie."
        let long = "A much longer new name than before"
        let second = ("Alpha [[\(long)]] one.\n\nBravo " as NSString).length
        XCTAssertTrue(keep([
            CommittedEdit(range: 8..<11, replacement: long, act: .inPlace),
            CommittedEdit(range: (second + 2)..<(second + 5), replacement: "Newer name", act: .inPlace),
            CommittedEdit(range: (second + 2)..<(second + 7), replacement: "N", act: .inPlace),
        ], text), "a rename on two lines, the second shifted by the first, then on the same line again")
        // The shift the other way: a shortened line above, then an edit that
        // runs past Bravo's line end only once the shift is read.
        let past = ("Alpha [[O]] one.\n\nBravo [[Old]] two." as NSString).length
        XCTAssertFalse(keep([
            CommittedEdit(range: 8..<11, replacement: "O", act: .inPlace),
            CommittedEdit(range: (past - 1)..<(past + 1), replacement: "", act: .inPlace),
        ], text), "an edit across Bravo's line end, offset by the line above, is refused")
        XCTAssertTrue(keep([CommittedEdit(range: 0..<0, replacement: "x", act: .inPlace)], "a"))
        // Refusals: a range crossing a line end, past the text, or on the
        // empty line between CR and LF.
        XCTAssertFalse(keep([CommittedEdit(range: 16..<20, replacement: "", act: .inPlace)], text))
        XCTAssertFalse(keep([CommittedEdit(range: 200..<200, replacement: "x", act: .inPlace)], text))
        let crlf = ("Alpha [[Old]] one.\n\nBravo [[Old]] two.\r" as NSString).length
        XCTAssertFalse(keep([CommittedEdit(range: crlf..<crlf, replacement: "x", act: .inPlace)], text))
        // Emptying a line, blanking it, writing into an empty one, or making an anchor line.
        XCTAssertFalse(keep([CommittedEdit(range: 0..<1, replacement: "", act: .inPlace)], "a\nb"))
        XCTAssertFalse(keep([CommittedEdit(range: 0..<1, replacement: " ", act: .inPlace)], "a\nb"))
        XCTAssertFalse(keep([CommittedEdit(range: 2..<2, replacement: "y", act: .inPlace)], "a\n\nb"))
        XCTAssertFalse(keep([CommittedEdit(range: 0..<1, replacement: "<!-- x -->", act: .inPlace)], "a\nb"))
    }

    // MARK: - A figure's relabel, and its unwrite

    /// The relabel's sites (the line's label and file, two references) are
    /// rewritten in place and chosen; the unwrite reports their inverse and
    /// is chosen too, and the text and ids are as they were.
    func test_aFigureRelabelAndItsUnwriteAreChosen() async throws {
        let md = "![Cash](figures/cash.csv){#tbl:cash}\n\nSee @tbl:cash.\n\nSee @tbl:cash, again."
        let (dir, url) = try makeTestProject(prefix: "writer-relabel", initialMd: md)
        countIn(dir)
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: nil,
                                          burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let ids = doc.sequence
        let before = doc.displayText
        let edit = ProjectStore.HeldFigureTextEdit(
            change: .relabel(.init(old: ManuscriptLabel(reference: "tbl:cash")!, newName: "costs",
                                   oldFile: "cash.csv", newFile: "costs.csv")),
            manuscripts: [("C1", .init(doc: doc, isTransient: false))])

        let written = try edit.write()
        XCTAssertEqual(doc.displayText,
                       "![Cash](figures/costs.csv){#tbl:costs}\n\nSee @tbl:costs.\n\nSee @tbl:costs, again.")
        XCTAssertEqual(doc.sequence, ids)
        XCTAssertNotNil(doc.lastIdentityOutcome, "the relabel is chosen")
        XCTAssertEqual(counter.counts, [:])

        ProjectStore.HeldFigureTextEdit.unwrite(written)
        XCTAssertEqual(doc.displayText, before)
        XCTAssertEqual(doc.sequence, ids)
        XCTAssertNotNil(doc.lastIdentityOutcome, "the unwrite is chosen")
        XCTAssertEqual(counter.counts, [:])
    }

    // MARK: - Statements

    /// An append to a statement reports the insertion it is: chosen at the
    /// essay's end, every paragraph already there keeping its id.
    func test_aStatementAppendIsChosen() async throws {
        let (dir, _) = try makeTestProject(prefix: "writer-statement", initialMd: "A chapter.")
        countIn(dir)
        let store = try await ProjectStore.load(from: dir)
        let statement = try await store.createStatement(kind: .intent, scope: .project)
        try await store.appendToStatement("First thought.", to: statement, session: "t")
        let ops = try OpLogStore.loadSyncMerged(forDocId: statement.id, in: dir)
        let firstId = try XCTUnwrap(ops.flatMap(\.changes).first { $0.next == "First thought." }?.paragraphId)
        let baseline = counter.counts
        XCTAssertEqual(baseline, [:], "the first append, into a new statement, is chosen too")

        try await store.appendToStatement("Second thought.", to: statement, session: "t")

        XCTAssertEqual(counter.counts, baseline, "the append was chosen, not matched")
        let after = try OpLogStore.loadSyncMerged(forDocId: statement.id, in: dir)
        let derived = Deriver.deriveWithSequenceFallback(ops: after)
        XCTAssertEqual(derived.sequence.first, firstId, "the first thought keeps its id")
        XCTAssertEqual(derived.sequence.count, 2)
    }

    /// Words typed before a statement's file existed are deposited at the
    /// essay's end when its document binds: reported as that insertion, and
    /// chosen.
    func test_theStatementEditorsDepositIsChosen() async throws {
        let (dir, _) = try makeTestProject(prefix: "writer-deposit", initialMd: "A chapter.")
        countIn(dir)
        let store = try await ProjectStore.load(from: dir)
        let statement = try await store.createStatement(kind: .intent, scope: .project)
        try await store.appendToStatement("The essay so far.", to: statement, session: "t")
        let document = try await Document.load(url: dir.appendingPathComponent(statement.path), device: "test",
                                               session: "s", presenter: nil)
        addTeardownBlock { await document.close() }
        let ids = document.sequence
        let target = StatementTextTarget(splitsStrata: true)
        target.wantedScope = "intent|project"
        target.write("Typed before the file.")

        target.bind(document, id: statement.id, for: "intent|project")

        XCTAssertEqual(document.displayText, "The essay so far.\n\nTyped before the file.")
        XCTAssertEqual(Array(document.sequence.prefix(ids.count)), ids)
        XCTAssertNotNil(document.lastIdentityOutcome, "the deposit is chosen")
        XCTAssertEqual(counter.counts, [:])
    }
}

// MARK: - A writer beside a mounted editor

/// **The writer is a reporter of its own** (plan 1 Task 6): a Replace All
/// from the project, run while the chapter is open in an editor, never
/// inherits the editor's undo, redo, burst or held line, and leaves the
/// editor nothing to misjudge: the editor's ⌘Z after it falls back
/// (`.staleBaseline`), never judged against the write's record, and the
/// keystroke after that is chosen again.
@MainActor
final class WriterBesideTheEditorTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    static let prose = [
        "Alpha one two three four.",
        "Bravo five six seven eight.",
        "Charlie nine ten eleven twelve.",
    ].joined(separator: "\n\n")

    private func replaceAll(_ rig: EditIdentityRig, _ query: String, with replacement: String) async throws {
        rig.projectStore.documentStore = rig.documentStore
        await rig.projectStore.performSearch(query: query, options: SearchOptions())
        let deadline = Date().addingTimeInterval(10)
        while rig.projectStore.currentSearch?.query != query || rig.projectStore.currentSearch?.matchCount != 1,
              Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let results = try XCTUnwrap(rig.projectStore.currentSearch)
        try await rig.projectStore.replaceAll(in: results, with: replacement)
    }

    func test_anEditorUndoAfterAProjectReplaceAllFallsBackAndTheNextKeyIsChosen() async throws {
        let rig = try await EditIdentityRig.mount(Self.prose)
        rig.caret(rig.endOf("Bravo"))
        rig.typeChecking("xy", ["1", "2", "3"])

        try await replaceAll(rig, "nine", with: "NINE")
        XCTAssertTrue(rig.document.displayText.contains("NINE"))
        XCTAssertEqual(rig.labels, ["1", "2", "3"], "the Replace All keeps every id")
        XCTAssertNotNil(rig.document.lastIdentityOutcome, "and is chosen")
        XCTAssertEqual(rig.fallbacks, [:])

        // The editor is shown the page keeping its undo (the worst case: its
        // ⌘Z still holds the typing from before the write).
        rig.showTheDocument(undoCoherent: true)
        let before = rig.deliveries.count
        rig.undoOnce()
        XCTAssertEqual(rig.deliveries.count, before + 1, "the undo delivers")
        rig.check(["1", "2", "3"], fallbacks: ["staleBaseline": 1], chosen: false,
                  "the undo is never judged against the write's record")

        rig.caret(rig.endOf("Alpha"))
        rig.typeChecking("z", ["1", "2", "3"], fallbacks: ["staleBaseline": 1])
        await rig.tearDown()
    }

    /// The editor's typing run is not the write's: a Replace All made while
    /// the editor's run is open is read as the writer's own act. Its
    /// replacement, opening a break at Bravo's start, inherits Bravo whole
    /// (the first half keeps); read as typed in the editor's run, its words
    /// would give way and the first half would be new.
    func test_aReplaceAllDuringTheEditorsTypingRunIsNotReadAsTyped() async throws {
        let rig = try await EditIdentityRig.mount(Self.prose)
        rig.caret(rig.endOf("Alpha"))
        rig.typeChecking("x", ["1", "2", "3"])

        try await replaceAll(rig, "Bravo", with: "Delta\n\nEcho")

        XCTAssertTrue(rig.document.displayText.contains("Delta\n\nEcho five"))
        XCTAssertEqual(rig.labels, ["1", "2", "new", "3"], "the first half keeps Bravo's id")
        XCTAssertNotNil(rig.document.lastIdentityOutcome)
        XCTAssertEqual(rig.fallbacks, [:])
        await rig.tearDown()
    }
}
