import XCTest
import AppKit
@testable import Maugham
@testable import MaughamCore

/// **A changed snapshot, refreshed or kept** (#157 G1, RULING-66, decisions
/// D2 and D3). A figure made from a Research item by *Use in Document* says
/// "changed" when that item's file moves on. *Keep This Copy* records the
/// writer has seen it, so the mark and its To resolve item go until the
/// source changes again; *Refresh from Source* re-copies the source, keeping
/// the ids of rows that match so a note on one stays live. Each is one ⌘Z,
/// and each asks the figure's own door.
@MainActor
final class FigureSourceRefreshTests: XCTestCase {

    private var projectURL: URL!
    private var documentStore: DocumentStore?
    private static let pieceB = "doc-b"

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("sourcerefresh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        let identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: projectURL.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: projectURL.appendingPathComponent("registry-cache.json"),
            identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: projectURL.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
    }

    override func tearDown() async throws {
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        if let documentStore { await documentStore.closeFigures() }
        documentStore = nil
        try? FileManager.default.removeItem(at: projectURL)
    }

    // MARK: - Fixture

    /// Chapters A and B, each bootstrapped by this Mac's hand, and a window.
    private func openBook() async throws -> (DocumentStore, ProjectStore) {
        for slug in ["a", "b"] {
            try "Words.\n".write(to: file("manuscript/\(slug).md"), atomically: true, encoding: .utf8)
        }
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: ["a", "b"].map {
                StructureItem(id: "doc-\($0)", title: $0.uppercased(), type: .document,
                              path: "manuscript/\($0).md")
            },
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
        let store = try await DocumentStore.open(url: projectURL)
        for slug in ["a", "b"] {
            let doc = try await Document.load(
                url: file("manuscript/\(slug).md"), actor: .author, session: "boot", presenter: nil)
            await doc.close()
        }
        let projectStore = try await ProjectStore.load(from: projectURL)
        projectStore.documentStore = store
        store.projectStore = projectStore
        documentStore = store
        return (store, projectStore)
    }

    private func file(_ relative: String) -> URL { projectURL.appendingPathComponent(relative) }

    private func external(_ name: String, _ data: Data) throws -> URL {
        let folder = TestTemp.root.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// Every op in every file of the figure's stream, seals excluded.
    private func ops(of figureId: String) throws -> [Op] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        return try OpLogStore.opLogFileURLs(forDocId: figureId, in: projectURL).flatMap { url in
            try Data(contentsOf: url)
                .split(separator: UInt8(0x0A), omittingEmptySubsequences: true)
                .compactMap { line -> Op? in
                    let data = Data(line)
                    return OpLogChain.isSealLine(data) ? nil : try? dec.decode(Op.self, from: data)
                }
        }
    }

    /// **What the window's cards say, and what To resolve lists from them**:
    /// the card fill's changed set, and the figure's own To resolve items,
    /// built from the cards the tree builds (`FigureCardBook`).
    private func changed(_ store: DocumentStore, _ figure: FigureRecord) async throws -> (Bool, Int) {
        let read = await store.figureCardInputs()
        let inputs = try XCTUnwrap(read)
        let models = MaughamCore.FigureCardBook.build(
            records: inputs.records, states: inputs.states, workbook: inputs.workbook, locale: inputs.locale,
            pinChanged: inputs.pinChanged, sourceChanged: inputs.sourceChanged, openCellNotes: [:]).models
        let row = FigureListing.Row(figureId: figure.id, kind: figure.kind, name: figure.name, caption: "",
                                    number: "Table 1", usedIn: [], referencedFrom: [], pieceOfLine: nil)
        let changes = ResolveFigureChange.of(listing: [row], card: { models[$0] },
                                             sourceGone: { inputs.sourceGone.contains($0) })
        let items = ResolveReader.figureSourceItems(scope: .figure(id: figure.id), changes: changes,
                                                    sequences: [:], paragraphText: [:])
        return (inputs.sourceChanged.contains(figure.id), items.count)
    }

    /// The table's content, row by row in order, by value.
    private func contents(_ table: FigureTable) -> [[CellContent?]] {
        table.rows.map { r in table.columns.map { c in table[CellKey(row: r, column: c)]?.content } }
    }

    private let budget = "Item,Amount\nRent,100\nFood,50\n"
    private let edited = "Item,Amount\nRent,100\nFood,60\nFuel,30\n"

    // MARK: - Keep This Copy

    /// **Keep This Copy clears the mark and its item; ⌘Z brings both back;
    /// the source changing again brings them back too.**
    func test_keepThisCopyClearsTheMark_undoBringsItBack_andAnotherEditBringsItBackAgain() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        let path = try XCTUnwrap(item.path)
        var (isChanged, items) = try await changed(store, figure)
        XCTAssertFalse(isChanged, "control: an untouched source")
        XCTAssertEqual(items, 0)

        try Data(edited.utf8).write(to: file(path))
        (isChanged, items) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "premise: the edited source says changed")
        XCTAssertEqual(items, 1, "premise: To resolve lists it")

        let host = try await store.openFigure(figureId: figure.id)
        let source = try XCTUnwrap(host.state.source)
        let um = UndoManager()
        let now = await projectStore.snapshotSourceHashNow(source)
        try await host.keepThisCopy(currentHash: now, undoManager: um)
        (isChanged, items) = try await changed(store, figure)
        XCTAssertFalse(isChanged, "kept: the mark clears")
        XCTAssertEqual(items, 0, "one To resolve item fewer")
        XCTAssertEqual(um.undoActionName, "Keep This Copy")
        XCTAssertEqual(contents(host.state.table).count, 3, "the copy is kept as it was")

        um.undo()
        await host.awaitPendingUndoWork()
        (isChanged, items) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "⌘Z brings the mark back")
        XCTAssertEqual(items, 1)

        um.redo()
        await host.awaitPendingUndoWork()
        (isChanged, _) = try await changed(store, figure)
        XCTAssertFalse(isChanged, "⇧⌘Z keeps it again")

        try Data("Item,Amount\nRent,90\n".utf8).write(to: file(path))
        (isChanged, items) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "the source changing again brings the mark back")
        XCTAssertEqual(items, 1, "and the item")
    }

    /// **Keep This Copy from To resolve's row, with no table open** (Task 7
    /// fix I1, the controller's ruling): Keep writes no cell, so with no
    /// grid on the table it acts through the figure's host on the window's
    /// undo manager — the mark clears, and one ⌘Z on the window brings it back.
    func test_keepFromTheRowWithNoTableOpenActsOnTheWindowsUndo() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        try Data(edited.utf8).write(to: file(try XCTUnwrap(item.path)))
        let shown = await store.figureCardInputs()?.sourceHashes[figure.id]
        var (isChanged, _) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "premise: changed")

        let window: NSWindow = TestWindow.make(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
            contentView: NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300)))
        addTeardownBlock { @MainActor in window.close() }
        var reported: [String] = []
        var actions = FigureActions(store: projectStore, figureWindows: FigureWindows(), typography: .defaults,
                                    windowRefusesWrites: { false }, readThrough: { .writing },
                                    report: { reported.append($0) })
        actions.window = window
        XCTAssertEqual(actions.gridReach(figure.id), .none, "premise: no table open")
        let offers = ResolveFigureSourceOffers.of(
            change: ResolveFigureChange(figureId: figure.id, number: "Table 1", title: "budget", pinsChanged: false,
                                        placements: [], sourceChanged: true, sourceInResearch: true),
            figureId: figure.id, docId: nil, hasTree: true, drawsFigure: true, atFigureScope: false,
            parked: false, mayEdit: actions.mayEdit(figure.id), tableWithNoGrid: true)
        XCTAssertTrue(offers.keep, "Keep is drawn with no table open")
        XCTAssertFalse(offers.refresh, "Refresh, which needs the table, is not")

        await actions.keepSnapshot(figure.id, title: "budget", shownHash: shown)?.value
        XCTAssertEqual(reported, [], "nothing refused")
        (isChanged, _) = try await changed(store, figure)
        XCTAssertFalse(isChanged, "kept: the mark clears")
        let undo = try XCTUnwrap(window.undoManager)
        XCTAssertEqual(undo.undoActionName, "Keep This Copy")
        undo.undo()
        await store.openFigure(forId: figure.id)?.awaitPendingUndoWork()
        (isChanged, _) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "one ⌘Z on the window brings the mark back")
    }

    /// **Keep This Copy with the table open in another window** (final
    /// review M5): Keep writes no cell, so it needs no grid. It acts through
    /// the figure's host on this window's undo, says nothing, and brings no
    /// other window front. The caption under the verbs names Refresh alone.
    func test_keepWithTheTableOpenInAnotherWindowKeepsHere() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        try Data(edited.utf8).write(to: file(try XCTUnwrap(item.path)))
        let shown = await store.figureCardInputs()?.sourceHashes[figure.id]

        let windows = FigureWindows()
        let grid = FigureWindowGrid()
        var focused = 0
        let registration = windows.opened(figure.id, focus: { focused += 1 }, grid: { [weak grid] in
            grid?.isFinished == false ? grid?.controller : nil
        }, close: {})
        grid.open(figureId: figure.id, store: store, projectStore: projectStore, windows: windows, close: {})
        await grid.opening?.value
        let gridsWindow: NSWindow = TestWindow.make(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
            contentView: NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300)))
        gridsWindow.contentView?.addSubview(grid.container)
        let thisWindow: NSWindow = TestWindow.make(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
            contentView: NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300)))
        addTeardownBlock { @MainActor in gridsWindow.close(); thisWindow.close() }
        var reported: [String] = []
        var actions = FigureActions(store: projectStore, figureWindows: windows, typography: .defaults,
                                    windowRefusesWrites: { false }, readThrough: { .writing },
                                    report: { reported.append($0) })
        actions.window = thisWindow
        XCTAssertEqual(actions.gridReach(figure.id), .inAnotherWindow, "premise: the table is open in another window")

        await actions.keepSnapshot(figure.id, title: "budget", shownHash: shown)?.value
        XCTAssertEqual(reported, [], "nothing said")
        XCTAssertEqual(focused, 0, "no other window comes front")
        let (isChanged, _) = try await changed(store, figure)
        XCTAssertFalse(isChanged, "kept: the mark clears")
        XCTAssertEqual(thisWindow.undoManager?.undoActionName, "Keep This Copy")

        XCTAssertEqual(FigureInspector.snapshotRefusal(kind: .table, mayEdit: true, reach: .inAnotherWindow,
                                                       readThrough: nil),
                       FigureActions.refreshInThatWindow)
        XCTAssertEqual(FigureInspector.snapshotRefusal(kind: .table, mayEdit: true, reach: .none, readThrough: nil),
                       FigureActions.openTheTableToRefresh)
        XCTAssertNil(FigureInspector.snapshotRefusal(kind: .image, mayEdit: true, reach: .none, readThrough: nil))
        grid.finish()
        windows.closed(registration)
        await grid.finishing?.value
    }

    /// **Keep records the hash the writer was shown** (Task 7 fix m2): a
    /// source edited again between the card and the press is refused with a
    /// notice, and nothing is kept.
    func test_keepRefusesWhenTheSourceMovedSinceItWasShown() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        let path = try XCTUnwrap(item.path)
        try Data(edited.utf8).write(to: file(path))
        let shown = await store.figureCardInputs()?.sourceHashes[figure.id]
        try Data("Item,Amount\nRent,1\n".utf8).write(to: file(path))
        var reported: [String] = []
        let actions = FigureActions(store: projectStore, figureWindows: FigureWindows(), typography: .defaults,
                                    windowRefusesWrites: { false }, readThrough: { .writing },
                                    report: { reported.append($0) })
        let before = try ops(of: figure.id).count
        await actions.keepSnapshot(figure.id, title: "budget", shownHash: shown)?.value
        XCTAssertEqual(reported, [FigureActions.sourceMovedSinceShown("budget")])
        XCTAssertEqual(try ops(of: figure.id).count, before, "nothing was kept")
    }

    // MARK: - Refresh from Source

    /// **Refresh from Source re-copies the edited table, keeps a note on an
    /// unchanged row live, and clears the mark; one ⌘Z restores both the
    /// cells and the mark.**
    func test_refreshRecopiesTheTable_keepsANoteOnAnUnchangedRow_andOneUndoRestoresBoth() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        let host = try await store.openFigure(figureId: figure.id)
        let before = host.state.table
        let rent = CellKey(row: before.rows[1], column: before.columns[1])
        let note = try FigureAnnotationOps.creation(
            kind: .comment, anchor: FigureCellAnchor(row: rent.row, column: rent.column), body: "Check the rent",
            author: AnnotationAuthor(sourceKind: .claude, displayName: "Claude"),
            stamp: .init(figureId: figure.id, device: Document.loadIdentities[.assistant].deviceId))
        try await store.addFigureAnnotation(note)
        try Data(edited.utf8).write(to: file(try XCTUnwrap(item.path)))
        var (isChanged, _) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "premise: changed")

        let um = UndoManager()
        let read = try await projectStore.readFigureSourceToRefresh(try XCTUnwrap(host.state.source), figureTitle: "budget")
        try await host.refreshFromSource(read, undoManager: um)
        await store.awaitOpenFigureRenderForTesting()

        let fresh = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        let freshHost = try await store.openFigure(figureId: fresh.id)
        XCTAssertEqual(contents(host.state.table), contents(freshHost.state.table),
                       "the cells are what Use in Document makes from the source now")
        XCTAssertEqual(host.state.table.rows[1], rent.row, "the unchanged row keeps its id")
        let kept = try XCTUnwrap(host.annotations().first { $0.id == note.opId })
        XCTAssertFalse(kept.figureOrphaned, "the note on the unchanged row stays live")
        XCTAssertFalse(kept.figureWaiting)
        XCTAssertNotNil(kept.figureAddress)
        (isChanged, _) = try await changed(store, figure)
        XCTAssertFalse(isChanged, "refreshed: the mark clears")
        XCTAssertEqual(um.undoActionName, "Refresh from Source")

        um.undo()
        await host.awaitPendingUndoWork()
        XCTAssertEqual(contents(host.state.table), contents(before), "one ⌘Z puts the cells back")
        (isChanged, _) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "and the mark")
        XCTAssertFalse(um.canUndo, "one step")
    }

    /// **A table refreshed through its grid is one step on that grid's
    /// stack** (Task 7 fix m3): the grid's own ⌘Z takes back the cells and the
    /// mark.
    func test_aTableRefreshThroughTheGridIsOneStepOnItsUndo() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        try Data(edited.utf8).write(to: file(try XCTUnwrap(item.path)))
        let grid = FigureWindowGrid()
        grid.open(figureId: figure.id, store: store, projectStore: projectStore, windows: FigureWindows(), close: {})
        await grid.opening?.value
        let controller = try XCTUnwrap(grid.controller)
        let host = try XCTUnwrap(store.openFigure(forId: figure.id))
        let before = contents(host.state.table)

        await controller.refreshSnapshotFromSource(reading: { source in
            try await projectStore.readFigureSourceToRefresh(source, figureTitle: "budget")
        })?.value
        XCTAssertNotEqual(contents(host.state.table), before, "refreshed")
        var (isChanged, _) = try await changed(store, figure)
        XCTAssertFalse(isChanged, "the mark clears")
        XCTAssertEqual(controller.gridUndo.undoActionName, "Refresh from Source")

        controller.gridUndo.undo()
        await host.awaitPendingUndoWork()
        XCTAssertEqual(contents(host.state.table), before, "one ⌘Z on the grid puts the cells back")
        (isChanged, _) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "and the mark")
        XCTAssertFalse(controller.gridUndo.canUndo, "one step")
        grid.finish()
        await grid.finishing?.value
    }

    /// **A Refresh whose re-copy deletes a row** (final review C1): its one
    /// ⌘Z on the grid revives what the merged stream held in the row at the
    /// delete, so another device's write into it that sorts before the
    /// Refresh, not read here when the writer refreshed, comes back too.
    func test_aRefreshThatDeletesARow_itsGridUndoPutsBackAnotherDevicesWriteThatSortsBefore() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        try Data("Item,Amount\nRent,100\n".utf8).write(to: file(try XCTUnwrap(item.path)))
        let grid = FigureWindowGrid()
        grid.open(figureId: figure.id, store: store, projectStore: projectStore, windows: FigureWindows(), close: {})
        await grid.opening?.value
        let controller = try XCTUnwrap(grid.controller)
        let host = try XCTUnwrap(store.openFigure(forId: figure.id))
        let food = CellKey(row: host.state.table.rows[2], column: host.state.table.columns[1])
        let typed = Cell(content: .value(.text("55, from the phone")))
        // Another Mac, admitted as a whole-book author, writes into Food's
        // row: on disk, honoured, but not read here.
        let other = LocalIdentities.softwareForTesting()
        _ = try await store.admit(device: other.author.fingerprint, label: "Ada", ownName: "Ada\u{2019}s Mac",
                                  permit: .author(.book))
        await store.postureSettled()
        let theirs = OpLogStore(
            projectURL: projectURL, identities: other,
            state: OpLogDeviceState(fileURL: projectURL.appendingPathComponent("other-\(UUID().uuidString).json")))
        try await theirs.append(Op(
            opId: ULID.generate(), docId: figure.id, at: Date(), device: other.author.deviceId,
            session: "x", kind: .figureCellSet, changes: [],
            figure: FigureOpPayload(cell: food, next: typed, prior: host.state.table[food])))
        _ = try await theirs.sealChain(docId: figure.id)

        await controller.refreshSnapshotFromSource(reading: { source in
            try await projectStore.readFigureSourceToRefresh(source, figureTitle: "budget")
        })?.value
        XCTAssertNil(host.state.table.rowIndex(of: food.row), "premise: the Refresh deleted Food's row")
        try await host.reload()
        XCTAssertNil(host.state.table.rowIndex(of: food.row), "premise: still deleted once their write is read")

        controller.gridUndo.undo()
        await host.awaitPendingUndoWork()
        XCTAssertNotNil(host.state.table.rowIndex(of: food.row), "one ⌘Z brings the row back")
        XCTAssertEqual(host.state.table[food], typed, "with the other device's words in it")
        grid.finish()
        await grid.finishing?.value
    }

    /// **A Refresh over a Research table whose column is wider than a figure
    /// can hold** (final review M3): a sidecar from 0.51.0 or earlier may say
    /// 5000. The Refresh writes the width the figure keeps (4096), so its one
    /// ⌘Z still puts back the cells it overwrote.
    func test_aRefreshOverAnOverWideSourceColumn_itsUndoStillPutsTheCellsBack() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        let host = try await store.openFigure(figureId: figure.id)
        let before = contents(host.state.table)
        let bytes = Data(edited.utf8)
        try bytes.write(to: file(try XCTUnwrap(item.path)))
        try ResearchTableSidecar.write(
            ResearchTableSidecar(contentHash: ContentHash.of(bytes), headerRows: host.state.table.headerRows,
                                 columnWidths: [nil, 5000]),
            forItem: item.id, in: projectURL)

        let um = UndoManager()
        let read = try await projectStore.readFigureSourceToRefresh(try XCTUnwrap(host.state.source), figureTitle: "budget")
        try await host.refreshFromSource(read, undoManager: um)
        XCTAssertNotEqual(contents(host.state.table), before, "premise: refreshed")
        let amount = host.state.table.columns[1]
        XCTAssertEqual(host.state.table.columnWidths[amount], FigureTable.maxColumnWidth, "the figure keeps 4096")
        let width = try ops(of: figure.id).compactMap { op -> Double?? in
            guard case let .columnWidth(column, width, _)? = op.figure?.settings, column == amount else { return nil }
            return .some(width)
        }.last
        XCTAssertEqual(width, .some(FigureTable.maxColumnWidth), "the op says the width the figure keeps")

        um.undo()
        await host.awaitPendingUndoWork()
        XCTAssertEqual(contents(host.state.table), before, "one ⌘Z puts the cells back")
        XCTAssertNil(host.state.table.columnWidths[amount], "and the width")
    }

    /// **A picture refreshed** (D3): the Research picture's new bytes replace
    /// the figure's, the mark clears, and one ⌘Z puts both back.
    func test_aPictureRefreshesFromItsSource_andOneUndoPutsBothBack() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(
            parentId: nil, fromURL: try external("map.png", try TestImageBytes.png(seed: 5)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        try TestImageBytes.png(seed: 9).write(to: file(try XCTUnwrap(item.path)))
        var (isChanged, _) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "premise: changed")

        let host = try await store.openFigure(figureId: figure.id)
        let prior = try XCTUnwrap(host.state.image)
        let um = UndoManager()
        let read = try await projectStore.readFigureSourceToRefresh(try XCTUnwrap(host.state.source), figureTitle: "map")
        try await host.refreshFromSource(read, undoManager: um)
        XCTAssertNotEqual(host.state.image?.contentHash, prior.contentHash, "the new picture")
        (isChanged, _) = try await changed(store, figure)
        XCTAssertFalse(isChanged, "refreshed: the mark clears")

        um.undo()
        await host.awaitPendingUndoWork()
        XCTAssertEqual(host.state.image, prior, "one ⌘Z puts the picture back")
        (isChanged, _) = try await changed(store, figure)
        XCTAssertTrue(isChanged, "and the mark")
    }

    /// **A source gone by the time Refresh runs** refuses, naming the figure.
    func test_aGoneSourceRefusesRefreshByName() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record
        let host = try await XCTUnwrap(documentStore).openFigure(figureId: figure.id)
        let source = try XCTUnwrap(host.state.source)
        projectStore.removeResearchItem(id: item.id)
        do {
            _ = try await projectStore.readFigureSourceToRefresh(source, figureTitle: "Cash at year end")
            XCTFail("a gone source was read")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "Couldn\u{2019}t refresh \u{201C}Cash at year end\u{201D}: its source is no longer in Research.")
        }
    }

    // MARK: - The door

    /// **With `.editFigure` refused** — the figure belongs to piece B, which
    /// this Mac yields to Sam — both verbs throw at the host and nothing is
    /// appended; the offers are not drawn and the inspector says why.
    func test_bothVerbsAskTheFiguresDoor() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try external("budget.csv", Data(budget.utf8)))
        let figure = try await projectStore.useInDocument(researchItemId: item.id, piece: Self.pieceB).record
        let host = try await store.openFigure(figureId: figure.id)
        try Data(edited.utf8).write(to: file(try XCTUnwrap(item.path)))
        let source = try XCTUnwrap(host.state.source)
        let read = try await projectStore.readFigureSourceToRefresh(source, figureTitle: "budget")
        let now = await projectStore.snapshotSourceHashNow(source)
        let sam = LocalIdentities.softwareForTesting()
        _ = try await store.admit(
            device: sam.author.fingerprint, label: "Sam", ownName: "Sam\u{2019}s Mac",
            permit: .author(.pieces([Self.pieceB])))
        await store.postureSettled()
        let before = try ops(of: figure.id).count

        do {
            try await host.keepThisCopy(currentHash: now)
            XCTFail("Keep This Copy on a yielded piece's figure was not refused")
        } catch let refused as FigureEditRefused {
            XCTAssertEqual(refused.site, "keepThisCopy")
        }
        do {
            try await host.refreshFromSource(read)
            XCTFail("Refresh from Source on a yielded piece's figure was not refused")
        } catch let refused as FigureEditRefused {
            XCTAssertEqual(refused.site, "refreshFromSource")
        }
        XCTAssertEqual(try ops(of: figure.id).count, before, "nothing was appended")

        let actions = FigureActions(store: projectStore, figureWindows: nil, typography: .defaults,
                                    windowRefusesWrites: { false }, readThrough: { .writing }, report: { _ in })
        let mayEdit = actions.mayEdit(figure.id)
        XCTAssertFalse(mayEdit, "the figure's door refuses")
        let change = ResolveFigureChange(figureId: figure.id, number: "Table 1", title: "budget",
                                         pinsChanged: false, placements: [], sourceChanged: true,
                                         sourceInResearch: true)
        let offers = ResolveFigureSourceOffers.of(change: change, figureId: figure.id, docId: nil, hasTree: true,
                                                  drawsFigure: true, atFigureScope: false,
                                                  parked: false, mayEdit: mayEdit)
        XCTAssertFalse(offers.refresh, "Refresh is not drawn")
        XCTAssertFalse(offers.keep, "Keep is not drawn")
        XCTAssertEqual(FigureInspector.snapshotRefusal(kind: .table, mayEdit: mayEdit, reach: actions.gridReach(figure.id),
                                                       readThrough: nil),
                       "This figure is read-only here.", "the inspector says the refusal")
    }
}
