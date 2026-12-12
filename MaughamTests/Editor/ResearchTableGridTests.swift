import XCTest
import AppKit
import SwiftUI
@testable import Maugham
@testable import MaughamCore

/// **A Research table in the grid** (report plan 8b Task 7, ruling D8-3): a
/// Research CSV opens in the table figures' grid (`ResearchTableHost` under a
/// `FigureGridController`, mounted by `ResearchTableMount`) and saves back to
/// its file — only on an edit, in its own separator, formulas as `=` cells,
/// the sidecar's hash following, a pinning figure told. Edits go through the
/// controller's own key and bar paths (the grid's delivery); no control is
/// pressed and no click synthesised (tripwire 33).
@MainActor
final class ResearchTableGridTests: XCTestCase {

    private var projectURL: URL!
    private var stores: [DocumentStore] = []
    private var mounts: [ResearchTableMount] = []
    private var windows: [NSWindow] = []

    override class func setUp() {
        super.setUp()
        FontWarmup.ensure()   // the grid styles its cells through production typography
    }

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("researchgrid-\(UUID().uuidString)")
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
        ResearchTableHost.wroteForTesting = nil
        ResearchTableHost.duringReloadForTesting = nil
        ResearchTableHost.sidecarWriteForTesting = nil
        for observer in noticeObservers { NotificationCenter.default.removeObserver(observer) }
        noticeObservers = []
        for mount in mounts {
            mount.leave()
            await mount.finishing?.value
        }
        mounts = []
        for window in windows {
            window.contentView = NSView(frame: .zero)
            window.close()
        }
        windows = []
        for store in stores { await store.close() }
        stores = []
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        try? FileManager.default.removeItem(at: projectURL)
    }

    // MARK: - Fixture

    /// A novel with one chapter and a window's stores.
    private func openBook() async throws -> (DocumentStore, ProjectStore) {
        try "Words.\n".write(to: file("manuscript/a.md"), atomically: true, encoding: .utf8)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-a", title: "A", type: .document, path: "manuscript/a.md")],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
        let store = try await DocumentStore.open(url: projectURL)
        stores.append(store)
        let doc = try await Document.load(
            url: file("manuscript/a.md"), actor: .author, session: "boot", presenter: nil)
        await doc.close()
        let projectStore = try await ProjectStore.load(from: projectURL)
        projectStore.documentStore = store
        store.projectStore = projectStore
        return (store, projectStore)
    }

    private func file(_ relative: String) -> URL { projectURL.appendingPathComponent(relative) }

    /// A Research table made from `text`, the way a writer drags a CSV in.
    private func researchTable(_ name: String, _ text: String, in projectStore: ProjectStore) async throws -> ResearchItem {
        let folder = TestTemp.root.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: url)
        XCTAssertEqual(item.kind, .table, "precondition: a Research table")
        return item
    }

    private func bytes(of item: ResearchItem) throws -> Data {
        try Data(contentsOf: file(try XCTUnwrap(item.path)))
    }

    private func text(of item: ResearchItem) throws -> String {
        try XCTUnwrap(String(data: try bytes(of: item), encoding: .utf8))
    }

    private func key(_ host: any FigureGridHost, _ column: Int, _ row: Int) -> CellKey {
        let table = host.state.table
        return CellKey(row: table.rows[row - 1], column: table.columns[column - 1])
    }

    /// Counts the host's writes.
    private func countWrites() -> () -> Int {
        var count = 0
        ResearchTableHost.wroteForTesting = { _ in count += 1 }
        return { count }
    }

    /// The scheduled save, waited out: its debounce, then its write.
    private func awaitTheSave(_ host: ResearchTableHost) async {
        await host.scheduledSave?.value
        await host.saving?.value
    }

    /// A mounted visit on `item`, opened.
    private func mount(_ item: ResearchItem, _ store: DocumentStore, _ projectStore: ProjectStore,
                       readThrough: ReadThroughRefusal? = nil, shareIsReadOnly: Bool = false) async -> ResearchTableMount {
        let mount = ResearchTableMount(itemId: item.id, readThrough: readThrough, shareIsReadOnly: shareIsReadOnly,
                                       presence: FigureGridPresence())
        mounts.append(mount)
        mount.open(title: item.title, store: store, projectStore: projectStore, typography: .defaults)
        await mount.opening?.value
        return mount
    }

    /// `text` typed into the cell at (`column`, `row`) and committed with
    /// Return, through the controller's key path.
    private func type(_ text: String, at column: Int, _ row: Int, in c: FigureGridController) async {
        c.handle(.click(key(c.host, column, row), extend: false))
        c.handle(.type(String(text.prefix(1))))
        c.handle(.editTextChanged(text))
        c.handle(.returnKey(backward: false))
        await c.settleWrites()
    }

    // MARK: - Writes only on an edit

    /// **Opening reads and writes nothing**: the file's bytes, and no sidecar,
    /// after the open, a flush and the mount leaving.
    func test_openingWritesNothing_evenWhenTheVisitEnds() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("rates.csv", "Name;Rate\nA;1,5\n", in: projectStore)
        let before = try bytes(of: item)
        let writes = countWrites()

        let mount = await mount(item, store, projectStore)
        let host = try XCTUnwrap(mount.host, "the table opened")
        XCTAssertEqual(mount.phase, .open)
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(1.5)), "read as a ';' file reads")
        try await store.flushPendingSave()
        mount.leave()
        await mount.finishing?.value

        XCTAssertEqual(writes(), 0)
        XCTAssertEqual(try bytes(of: item), before, "the file is as it was")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try ResearchTableSidecar.fileURL(forItem: item.id, in: projectURL).path), "and no sidecar was written")
    }

    /// **A Research table's grid never marks a cell** (report plan 9c-2):
    /// its host carries no notes, so the controller keeps none and the plan
    /// draws no dot.
    func test_aResearchTablesGridNeverMarksACell() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("rates.csv", "Name;Rate\nA;1,5\nB;2\n", in: projectStore)
        let mount = await mount(item, store, projectStore)
        let host = try XCTUnwrap(mount.host)
        let c = try XCTUnwrap(mount.controller)
        XCTAssertEqual(host.openCellNotes, .none)
        XCTAssertEqual(c.cellNotes, .none)
        let table = host.state.table
        for row in table.rows {
            for column in table.columns {
                XCTAssertFalse(c.figureGridIsMarked(CellKey(row: row, column: column)))
            }
        }
        XCTAssertEqual(c.gridView.currentPlan()?.marks ?? [], [])
        mount.leave()
        await mount.finishing?.value
    }

    /// **An edit saves once, after the debounce**: two edits, one write, the
    /// file still a ";" file with a decimal comma and the formula an `=` cell.
    func test_anEditSavesOnceAfterTheDebounce_inTheFilesSeparator_withFormulasAsCells() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("rates.csv", "Name;Rate;Double\nA;1,5;\n", in: projectStore)
        let writes = countWrites()
        let host = try await store.openResearchTable(itemId: item.id)
        host.saveDelay = .milliseconds(50)
        let um = UndoManager()

        try await host.setCell(Cell(content: .value(.number(2.5))), at: key(host, 2, 2), undoManager: um)
        guard case .success(let f) = FormulaParser.parse("B2*2", in: host.state.table) else { return XCTFail() }
        try await host.setCell(Cell(content: .formula(f)), at: key(host, 3, 2), undoManager: um)
        XCTAssertEqual(writes(), 0, "nothing is written before the debounce")
        await awaitTheSave(host)

        XCTAssertEqual(writes(), 1, "two edits, one write")
        let written = try text(of: item)
        XCTAssertEqual(TableCSV.rows(written).separator, ";", "the file keeps its separator: \(written)")
        XCTAssertEqual(TableCSV.rows(written).rows, [["Name", "Rate", "Double"], ["A", "2,5", "=B2*2"]])
        await store.releaseResearchTable(host)
    }

    // MARK: - The sidecar and the pins

    /// **The sidecar's hash follows the new bytes**, and who the table was —
    /// its figure, name and caption — is kept, with its header row.
    func test_theSidecarFollowsTheSave_keepingTheFigureItWasAndItsHeader() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("q3.csv", "Quarter,Revenue\nQ3,10\n", in: projectStore)
        let hash = ContentHash.of(try bytes(of: item))
        try ResearchTableSidecar.write(
            ResearchTableSidecar(figureId: "fig-q3", contentHash: hash, name: "Q3", caption: "Third quarter",
                                 headerRows: 1),
            forItem: item.id, in: projectURL)
        let host = try await store.openResearchTable(itemId: item.id)
        XCTAssertEqual(host.state.table.headerRows, 1, "the sidecar was laid on: it was written for these bytes")

        try await host.setCell(Cell(content: .value(.number(12))), at: key(host, 2, 2), undoManager: nil)
        await host.flush()

        let sidecar = try XCTUnwrap(ResearchTableSidecar.read(forItem: item.id, in: projectURL))
        XCTAssertEqual(sidecar.contentHash, ContentHash.of(try bytes(of: item)), "the hash is the new file's")
        XCTAssertNotEqual(sidecar.contentHash, hash)
        XCTAssertEqual([sidecar.figureId, sidecar.name, sidecar.caption], ["fig-q3", "Q3", "Third quarter"])
        XCTAssertEqual(sidecar.headerRows, 1)
        await store.releaseResearchTable(host)
    }

    /// **A Research table's column is no wider than a figure's** (final
    /// review M3): a width past `FigureTable.maxColumnWidth` is kept as that
    /// ceiling, so a figure refreshed from the table never writes what its
    /// fold cannot hold.
    func test_aColumnWidthPastTheCeilingIsKeptAtIt() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("q3.csv", "Quarter,Revenue\nQ3,10\n", in: projectStore)
        let host = try await store.openResearchTable(itemId: item.id)
        let column = host.state.table.columns[1]
        try await host.setColumnWidth(column, 5000, undoManager: nil)
        XCTAssertEqual(host.state.table.columnWidths[column], FigureTable.maxColumnWidth)
        try await host.setColumnWidth(column, .infinity, undoManager: nil)
        XCTAssertNil(host.state.table.columnWidths[column], "a width that is not finite is the automatic width")
        await store.releaseResearchTable(host)
    }

    /// **A sidecar that fails to write is said, and the next save writes the pair
    /// again** (#133): the reopened table keeps its header row.
    func test_aFailedSidecarWriteIsSaidAndTheNextSaveRetriesIt() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("q3.csv", "Quarter,Revenue\nQ3,10\n", in: projectStore)
        try ResearchTableSidecar.write(
            ResearchTableSidecar(figureId: "fig-q3", contentHash: ContentHash.of(try bytes(of: item)),
                                 name: "Q3", caption: nil, headerRows: 1),
            forItem: item.id, in: projectURL)
        let heard = listen()
        let host = try await store.openResearchTable(itemId: item.id)
        struct Refused: Error {}
        ResearchTableHost.sidecarWriteForTesting = { _ in throw Refused() }

        try await host.setCell(Cell(content: .value(.number(12))), at: key(host, 2, 2), undoManager: nil)
        await host.flush()
        XCTAssertTrue(heard.notices.contains { $0.contains("formatting") }, "said: \(heard.notices)")
        XCTAssertFalse(host.isDirty, "the CSV saved: the host is clean")
        XCTAssertNotNil(host.pendingSidecar, "and the sidecar waits")

        ResearchTableHost.sidecarWriteForTesting = nil
        await host.flush()   // no further edit: the retry alone
        XCTAssertNil(host.pendingSidecar)
        let sidecar = try XCTUnwrap(ResearchTableSidecar.read(forItem: item.id, in: projectURL))
        XCTAssertEqual(sidecar.contentHash, ContentHash.of(try bytes(of: item)), "the pair converged")
        await store.releaseResearchTable(host)

        let reopened = try await store.openResearchTable(itemId: item.id)
        XCTAssertEqual(reopened.state.table.headerRows, 1, "the header row survived")
        await store.releaseResearchTable(reopened)
    }

    /// **A sidecar failure leaves the host clean**: an outside change is then
    /// adopted, not sent to conflicts, and the stale pending sidecar is dropped.
    func test_afterASidecarFailureAnOutsideChangeIsAdoptedNotConflicted() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("q3.csv", "Quarter,Revenue\nQ3,10\n", in: projectStore)
        let host = try await store.openResearchTable(itemId: item.id)
        struct Refused: Error {}
        ResearchTableHost.sidecarWriteForTesting = { _ in throw Refused() }
        try await host.setCell(Cell(content: .value(.number(12))), at: key(host, 2, 2), undoManager: nil)
        await host.flush()
        ResearchTableHost.sidecarWriteForTesting = nil
        XCTAssertNotNil(host.pendingSidecar, "precondition: the sidecar waits")

        let outside = "Quarter,Revenue\nQ3,99\n"
        try Data(outside.utf8).write(to: file(try XCTUnwrap(item.path)))
        await host.fileMayHaveChanged()
        await host.flush()

        XCTAssertNil(host.pendingSidecar, "the stale sidecar was dropped")
        XCTAssertEqual(try text(of: item), outside, "the outside version stands")
        let conflicts = projectURL.appendingPathComponent(".maugham/conflicts")
        XCTAssertTrue(((try? FileManager.default.contentsOfDirectory(atPath: conflicts.path)) ?? []).isEmpty,
                      "and nothing went to conflicts")
        await store.releaseResearchTable(host)
    }

    /// **A figure pinning the table says "changed" once the grid's save
    /// lands**, with no other edit: the save tells the window's cards.
    func test_aFigurePinningTheTableSaysChangedAfterTheSave() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n2026,20\n", in: projectStore)
        let summary = try await projectStore.createFigure(kind: .table, name: "summary", piece: nil)
        let figure = try await store.openFigure(figureId: summary.id)
        guard case .success(let f) = FormulaParser.parse(
            "research:model!B2*2", in: figure.state.table, names: FormulaNames(research: [(item.id, item.title)]))
        else { return XCTFail("the formula did not parse") }
        try await figure.setCell(Cell(content: .formula(f)), at: key(figure, 1, 1))
        let calm = await store.figureCardInputs()
        XCTAssertEqual(calm?.pinChanged, [], "control: nothing changed yet")

        let host = try await store.openResearchTable(itemId: item.id)
        let revision = store.figureRevision
        try await host.setCell(Cell(content: .value(.number(15))), at: key(host, 2, 2), undoManager: nil)
        await host.flush()

        XCTAssertGreaterThan(store.figureRevision, revision, "the save told the cards")
        let after = await store.figureCardInputs()
        XCTAssertEqual(after?.pinChanged, [summary.id], "the pinning figure says changed")
        await store.releaseResearchTable(host)
        await store.closeFigure(figureId: summary.id)
    }

    // MARK: - Undo in the grid, flushed on leaving

    /// **⌘Z and ⇧⌘Z run the grid's own stack**, and leaving the subject
    /// writes what the grid holds — an edit still open in a cell included —
    /// before the debounce would have.
    func test_undoRunsTheGridsStack_andLeavingWritesTheOpenEdit() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let writes = countWrites()
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        let host = try XCTUnwrap(mount.host)

        await type("11", at: 2, 2, in: c)
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(11)))
        XCTAssertTrue(c.gridUndo.canUndo, "the edit is on the grid's stack")
        c.undoInGrid()
        await c.settleWrites()
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(10)), "⌘Z put it back")
        c.redoInGrid()
        await c.settleWrites()
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(11)), "⇧⌘Z made it again")

        // Typing left open in A2, then the subject moves on.
        c.handle(.click(key(host, 1, 2), extend: false))
        c.handle(.type("2"))
        c.handle(.editTextChanged("2030"))
        XCTAssertEqual(writes(), 0, "nothing written yet (the debounce is 750 ms)")
        mount.leave()
        await mount.finishing?.value

        XCTAssertEqual(writes(), 1, "leaving wrote once")
        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2030", "11"]])
        XCTAssertTrue(host.isClosed)
        XCTAssertNil(store.researchTables[item.id], "and the store let it go")
    }

    /// **⌘S (the store's flush) writes a pending edit** — the path the
    /// typed mover's pre-move flush and the store's close at ⌘Q share.
    func test_theStoresFlushWritesAPendingEdit() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let host = try await store.openResearchTable(itemId: item.id)
        try await host.setCell(Cell(content: .value(.number(12))), at: key(host, 2, 2), undoManager: nil)
        XCTAssertTrue(host.isDirty)

        try await store.flushPendingSave()

        XCTAssertFalse(host.isDirty)
        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2025", "12"]])
        await store.releaseResearchTable(host)
    }

    // MARK: - A file that can't be read

    /// **A file that can't be read says so — never an empty grid** (RULING-7's
    /// precedent): a missing file and a folder where the file should be each
    /// leave the mount unreadable with its reason, and nothing is written.
    func test_aFileThatCannotBeReadShowsTheErrorAndNeverAnEmptyGrid() async throws {
        let (store, projectStore) = try await openBook()
        let gone = try await researchTable("gone.csv", "a,b\n1,2\n", in: projectStore)
        try FileManager.default.removeItem(at: file(try XCTUnwrap(gone.path)))
        let folder = try await researchTable("folder.csv", "a,b\n1,2\n", in: projectStore)
        let folderURL = file(try XCTUnwrap(folder.path))
        try FileManager.default.removeItem(at: folderURL)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let writes = countWrites()

        for item in [gone, folder] {
            let mount = await mount(item, store, projectStore)
            guard case .unreadable(let message) = mount.phase else {
                return XCTFail("\(item.title) opened as \(mount.phase)")
            }
            XCTAssertFalse(message.isEmpty)
            XCTAssertNil(mount.controller, "no grid over a file that did not read")
            XCTAssertNil(mount.host)
        }
        XCTAssertEqual(writes(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(try XCTUnwrap(gone.path)).path),
                       "the missing file was not made")
    }

    // MARK: - Read-only

    /// **A table whose piece is in read-through reads, never edits**: the
    /// grid opens read-only (with read-through's own reason) and typing
    /// writes nothing. (Read-through is this grid's gate; the host is shared
    /// with any other window's grid.)
    func test_aTableInReadThroughOpensReadOnly() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let before = try bytes(of: item)
        let alpha = ReadThroughRefusal(pieceId: "alpha", title: "Alpha", others: 0)
        let mount = await mount(item, store, projectStore, readThrough: alpha)
        let c = try XCTUnwrap(mount.controller)
        let host = try XCTUnwrap(mount.host)
        XCTAssertEqual(c.mode, .readOnly(.readThrough(alpha)), "its reason names the piece")

        await type("99", at: 2, 2, in: c)
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(10)), "typing wrote nothing")
        XCTAssertFalse(c.gridUndo.canUndo, "and recorded no step")
        mount.leave()
        await mount.finishing?.value
        XCTAssertEqual(try bytes(of: item), before)
    }

    /// **A view-only share reads the table** — the grid and the host both
    /// refuse; the share becoming writable lets the grid edit (the gate asked
    /// again); and ⌘Z while read-only takes nothing back and keeps the step.
    func test_aViewOnlyShareOpensTheTableReadOnly_untilItIsNot_andUndoWaits() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let mount = await mount(item, store, projectStore, shareIsReadOnly: true)
        let c = try XCTUnwrap(mount.controller)
        let host = try XCTUnwrap(mount.host)
        XCTAssertEqual(c.mode, .readOnly(.viewOnlyShare))
        await type("99", at: 2, 2, in: c)
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(10)))
        do {
            try await host.setCell(nil, at: key(host, 2, 2), undoManager: nil)
            XCTFail("the shared host refuses under a view-only share")
        } catch let refused as ResearchTableHost.Refused {
            XCTAssertEqual(refused.reason, .viewOnlyShare)
        }

        mount.update(readThrough: nil, shareIsReadOnly: false)
        XCTAssertEqual(c.mode, .editable)
        await type("99", at: 2, 2, in: c)
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(99)))

        // Read-only again: ⌘Z is refused with the reason, the step kept.
        mount.update(readThrough: nil, shareIsReadOnly: true)
        c.undoInGrid()
        await c.settleWrites()
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(99)), "nothing taken back")
        XCTAssertTrue(c.gridUndo.canUndo, "the step waits")
        mount.update(readThrough: nil, shareIsReadOnly: false)
        c.undoInGrid()
        await c.settleWrites()
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(10)), "and is taken back once it may be")
    }

    // MARK: - Not a figure

    /// **The grid offers none of a figure's own commands** over a Research
    /// table: no name or caption field, no ⤢, Send to Research disabled in
    /// Format ▸ Table and the right-click menu, no Refresh from Research, and
    /// a name sent through the bar renames nothing.
    func test_theGridOffersNoFigureCommandOverAResearchTable() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        XCTAssertEqual(c.host.offers, .none)

        XCTAssertTrue(c.bars.nameField.isHidden, "no name field")
        XCTAssertTrue(c.bars.captionField.isHidden, "no caption field")
        XCTAssertEqual(c.bars.numberLabel.stringValue, item.title, "the bar names the table")
        var openedAWindow = false
        c.onOpenInWindow = { openedAWindow = true }
        XCTAssertTrue(c.bars.openInWindow.isHidden, "no ⤢, even with a window to open")
        c.perform(.openInWindow)
        XCTAssertFalse(openedAWindow)

        c.handle(.click(key(c.host, 2, 2), extend: false))
        c.researchPiece = "doc-a"
        for destination in FigureResearchDestination.allCases {
            XCTAssertFalse(c.menuState.isEnabled(.sendTo(destination)), "Format ▸ Table: no \(destination) send")
        }
        let menu = c.contextMenu(at: key(c.host, 2, 2))
        let send = try XCTUnwrap(menu.items.first { $0.title == FigureTableMenu.sendToResearchTitle })
        XCTAssertFalse(send.isEnabled, "right-click: Send to Research disabled")
        XCTAssertNil(c.refreshPinsFromResearch(), "no Refresh from Research")

        c.perform(.name("Renamed"))
        await c.settleWrites()
        XCTAssertNil(projectStore.manifest.figures?.first { $0.name == "Renamed" })
        XCTAssertEqual(projectStore.manifest.research.first { $0.id == item.id }?.title, item.title)
    }

    // MARK: - Review fixes (task 7 review I1–I5 and minors)

    /// Notices heard while the test runs.
    private final class Heard { var notices: [String] = [] }
    private var noticeObservers: [NSObjectProtocol] = []

    private func listen() -> Heard {
        let heard = Heard()
        noticeObservers.append(NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let message = note.userInfo?[MaughamEvent.noticeMessageKey] as? String {
                MainActor.assumeIsolated { heard.notices.append(message) }
            }
        })
        return heard
    }

    /// A figure made from `csv` and sent back to Research: its parked
    /// figure and the working copy's item.
    private func parkedCopy(_ csv: String, _ store: DocumentStore,
                            _ projectStore: ProjectStore) async throws -> (figure: FigureRecord, copy: ResearchItem) {
        let source = try await researchTable("model.csv", csv, in: projectStore)
        let figure = try await projectStore.useInDocument(researchItemId: source.id, piece: nil).record
        await store.awaitOpenFigureRenderForTesting()
        let copy = try await projectStore.sendToResearch(figureId: figure.id, scope: .shared)
        XCTAssertEqual(copy.kind, .table, "precondition: the working copy is a Research table")
        return (figure, copy)
    }

    /// **I1 — Use in Document reads what the grid holds**: an edit inside the
    /// debounce and one still open in a cell are both in the new figure; the
    /// grid stays open.
    func test_useInDocumentWritesTheGridFirst_aPendingEditAndAnOpenCell() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        await type("11", at: 2, 2, in: c)   // committed, inside the 750 ms debounce
        c.handle(.click(key(c.host, 1, 2), extend: false))
        c.handle(.type("2"))
        c.handle(.editTextChanged("2030"))   // still open in A2

        let record = try await projectStore.useInDocument(researchItemId: item.id, piece: nil).record

        let figure = try await store.openFigure(figureId: record.id)
        XCTAssertEqual(figure.state.table[key(figure, 2, 2)]?.content, .value(.number(11)), "the pending edit")
        XCTAssertEqual(figure.state.table[key(figure, 1, 2)]?.content, .value(.number(2030)), "the open cell")
        XCTAssertEqual(mount.phase, .open, "the grid is still open")
        await store.closeFigure(figureId: record.id)
    }

    /// **I1 — Bring Back reads what the grid holds** on the working copy.
    func test_bringBackWritesTheGridFirst() async throws {
        let (store, projectStore) = try await openBook()
        let (figure, copy) = try await parkedCopy("Year,Revenue\n2025,10\n", store, projectStore)
        let mount = await mount(copy, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        await type("11", at: 2, 2, in: c)
        c.handle(.click(key(c.host, 1, 2), extend: false))
        c.handle(.type("2"))
        c.handle(.editTextChanged("2030"))

        _ = try await projectStore.bringBack(researchItemId: copy.id, piece: nil)

        let host = try await store.openFigure(figureId: figure.id)
        XCTAssertNil(host.state.parked, "back in Figures")
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(11)))
        XCTAssertEqual(host.state.table[key(host, 1, 2)]?.content, .value(.number(2030)))
        await store.closeFigure(figureId: figure.id)
    }

    /// **I4 — the grid's header, total row and formats come back** with a
    /// parked copy: its sidecar was written for the bytes coming back.
    func test_bringBackKeepsTheHeaderTotalAndFormatsSetInTheGrid() async throws {
        let (store, projectStore) = try await openBook()
        let (figure, copy) = try await parkedCopy("Year,Revenue\n2025,10\n2026,20\n", store, projectStore)
        let host = try await store.openResearchTable(itemId: copy.id)
        try await host.setTotalRow(true, undoManager: nil)
        var cell = try XCTUnwrap(host.state.table[key(host, 2, 2)])
        cell.format.number = .percent(decimals: 0)
        try await host.setCell(cell, at: key(host, 2, 2), undoManager: nil)
        await host.flush()

        _ = try await projectStore.bringBack(researchItemId: copy.id, piece: nil)

        let back = try await store.openFigure(figureId: figure.id)
        XCTAssertTrue(back.state.table.hasTotalRow, "the total row set in the grid")
        XCTAssertEqual(back.state.table[key(back, 2, 2)]?.format.number, .percent(decimals: 0),
                       "the format set in the grid")
        XCTAssertEqual(back.state.table[key(back, 2, 3)]?.format.number, .general, "and only there")
        await store.releaseResearchTable(host)
        await store.closeFigure(figureId: figure.id)
    }

    /// **I4 — with the cells changed too**, the sidecar the grid wrote is the
    /// copy's own: its formats apply at the copy's positions, after a row the
    /// grid moved.
    func test_bringBackKeepsTheGridsFormats_whenTheCellsChangedToo() async throws {
        let (store, projectStore) = try await openBook()
        let (figure, copy) = try await parkedCopy("Year,Revenue\n2025,10\n2026,20\n", store, projectStore)
        let host = try await store.openResearchTable(itemId: copy.id)
        let row2026 = host.state.table.rows[2]
        try await host.moveRow(row2026, after: host.state.table.rows[0], undoManager: nil)   // 2026 first
        try await host.setCell(Cell(content: .value(.number(25))), at: key(host, 2, 2), undoManager: nil)
        var cell = try XCTUnwrap(host.state.table[key(host, 2, 3)])   // 2025's revenue, now row 3
        cell.format.number = .percent(decimals: 0)
        try await host.setCell(cell, at: key(host, 2, 3), undoManager: nil)
        await host.flush()

        _ = try await projectStore.bringBack(researchItemId: copy.id, piece: nil)

        let back = try await store.openFigure(figureId: figure.id)
        XCTAssertEqual(back.state.table[key(back, 1, 2)]?.content, .value(.number(2026)), "the move came back")
        XCTAssertEqual(back.state.table[key(back, 2, 2)]?.content, .value(.number(25)), "the edit came back")
        XCTAssertEqual(back.state.table[key(back, 2, 3)]?.format.number, .percent(decimals: 0),
                       "the format, on 2025's row where the grid set it")
        XCTAssertEqual(back.state.table[key(back, 2, 2)]?.format.number, .general)
        await store.releaseResearchTable(host)
        await store.closeFigure(figureId: figure.id)
    }

    /// **I2 — two grids on one item share one host**: both grids' edits land
    /// in one table and one file; a ⌘Z never takes back what another grid
    /// changed since; and a grid opened while the last one is still leaving
    /// reads its edit.
    func test_twoGridsOnOneItemShareOneHost() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let heard = listen()
        let a = await mount(item, store, projectStore)
        let b = await mount(item, store, projectStore)
        let ca = try XCTUnwrap(a.controller), cb = try XCTUnwrap(b.controller)
        XCTAssertTrue(a.host === b.host, "one host")

        await type("11", at: 2, 2, in: ca)
        await type("2030", at: 1, 2, in: cb)
        ca.undoInGrid()
        await ca.settleWrites()
        let host = try XCTUnwrap(a.host)
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(11)),
                       "A's ⌘Z declined: B changed the table since")
        XCTAssertTrue(heard.notices.contains { $0.hasPrefix("Couldn’t undo") })

        a.leave()
        await a.finishing?.value
        XCTAssertFalse(host.isClosed, "B still has it")
        b.leave()
        // C opens while B is still leaving: it reads after B's last save.
        let c = await mount(item, store, projectStore)
        await b.finishing?.value
        let fresh = try XCTUnwrap(c.host)
        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2030", "11"]])
        XCTAssertEqual(fresh.state.table[key(fresh, 1, 2)]?.content, .value(.number(2030)))
        XCTAssertEqual(fresh.state.table[key(fresh, 2, 2)]?.content, .value(.number(11)))
    }

    /// **I3 — an outside change to a clean grid is read again and said**,
    /// through the window's file presenter; the grid's own save is no
    /// outside change.
    func test_anOutsideChangeToACleanGridIsReadAgain() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let heard = listen()
        let host = try await store.openResearchTable(itemId: item.id)
        try await host.setCell(Cell(content: .value(.number(12))), at: key(host, 2, 2), undoManager: nil)
        await host.flush()
        await host.fileMayHaveChanged()
        XCTAssertTrue(heard.notices.filter { $0.hasPrefix("Reloaded") }.isEmpty, "control: its own save is no outside change")

        let url = file(try XCTUnwrap(item.path))
        try Data("Year,Revenue\n2025,40\n".utf8).write(to: url)
        store.presenterDidChangeSubitem(at: url)
        let reread = await RunLoopPump.until(deadline: 5) {
            host.state.table[self.key(host, 2, 2)]?.content == .value(.number(40))
        }
        XCTAssertTrue(reread, "the outside version was read")
        XCTAssertTrue(heard.notices.contains { $0.hasPrefix("Reloaded “\(item.title)”") })
        await store.releaseResearchTable(host)
        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2025", "40"]],
                       "and nothing wrote over it")
    }

    /// **I3 — an outside change under a pending edit is kept, then the
    /// grid's version written**: the outside bytes as a conflict backup under
    /// `.maugham/conflicts/`, named in the notice.
    func test_anOutsideChangeUnderAPendingEditIsKeptAsABackup() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let heard = listen()
        let host = try await store.openResearchTable(itemId: item.id)
        try await host.setCell(Cell(content: .value(.number(12))), at: key(host, 2, 2), undoManager: nil)
        let outside = "Year,Revenue\n2025,40\n"
        try Data(outside.utf8).write(to: file(try XCTUnwrap(item.path)))

        await host.flush()

        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2025", "12"]], "the grid's version")
        let conflicts = file(".maugham/conflicts")
        let backups = try FileManager.default.contentsOfDirectory(atPath: conflicts.path).filter { $0.contains(item.id) }
        XCTAssertEqual(backups.count, 1)
        let backup = try XCTUnwrap(backups.first)
        XCTAssertEqual(try String(contentsOf: conflicts.appendingPathComponent(backup), encoding: .utf8), outside)
        XCTAssertTrue(heard.notices.contains { $0.contains(backup) }, "the notice names the backup: \(heard.notices)")
        await store.releaseResearchTable(host)
    }

    /// **I5 — a table past the grid's ceiling is shown as text**, not as
    /// unreadable; nothing is written.
    func test_aTableTooLargeForTheGridIsShownAsText() async throws {
        let (store, projectStore) = try await openBook()
        let row = Array(repeating: "1", count: 10).joined(separator: ",")
        let csv = Array(repeating: row, count: TableCSV.figureCellLimit / 10 + 1).joined(separator: "\n") + "\n"
        let item = try await researchTable("big.csv", csv, in: projectStore)
        let writes = countWrites()
        let mount = await mount(item, store, projectStore)
        guard case .tooLarge(let line) = mount.phase else { return XCTFail("opened as \(mount.phase)") }
        XCTAssertTrue(line.contains("shown as text"), line)
        XCTAssertNil(mount.controller)
        XCTAssertEqual(writes(), 0)
    }

    /// **⌘S commits what is typed** (the store's flush, as ⌘S asks it),
    /// leaving the grid open.
    func test_theStoresFlushCommitsAnOpenCell_andTheGridStaysOpen() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        c.handle(.click(key(c.host, 2, 2), extend: false))
        c.handle(.type("4"))
        c.handle(.editTextChanged("42"))

        try await store.flushPendingSave(commitOpenEdits: true)

        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2025", "42"]])
        XCTAssertEqual(mount.phase, .open)
        guard case .idle = c.model.edit else { return XCTFail("the edit was committed where it was") }
    }

    /// **N1 — a background flush leaves the cell being typed alone** (MCP's
    /// add_note, the search debounce, a promotion, the typed mover): the edit
    /// stays open and uncommitted, nothing is written, and Return still
    /// commits the whole entry.
    func test_aBackgroundFlushLeavesTheCellBeingTypedOpen() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let before = try bytes(of: item)
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        c.handle(.click(key(c.host, 2, 2), extend: false))
        c.handle(.type("2"))
        c.handle(.editTextChanged("20"))

        try await store.flushPendingSave()   // as add_note asks it

        guard case .editing(let edit) = c.model.edit else { return XCTFail("the edit was closed: \(c.model.edit)") }
        XCTAssertEqual(edit.text, "20", "still open, as typed")
        XCTAssertEqual(c.host.state.table[key(c.host, 2, 2)]?.content, .value(.number(10)), "uncommitted")
        XCTAssertEqual(try bytes(of: item), before, "nothing written")
        c.handle(.editTextChanged("2030"))
        c.handle(.returnKey(backward: false))
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table[key(c.host, 2, 2)]?.content, .value(.number(2030)), "the whole entry")
    }

    /// **N2 — an edit typed while a reload reads the file is kept**: the
    /// reload stands down (no "Reloaded"), and the save keeps the outside
    /// version as a backup before writing the grid's.
    func test_anEditTypedWhileAReloadReadsTheFileIsKept() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let heard = listen()
        let host = try await store.openResearchTable(itemId: item.id)
        let outside = "Year,Revenue\n2025,40\n"
        try Data(outside.utf8).write(to: file(try XCTUnwrap(item.path)))
        let cell = key(host, 2, 2)
        ResearchTableHost.duringReloadForTesting = { host in
            try? await host.setCell(Cell(content: .value(.number(12))), at: cell, undoManager: nil)
        }
        defer { ResearchTableHost.duringReloadForTesting = nil }

        await host.fileMayHaveChanged()

        XCTAssertEqual(host.state.table[cell]?.content, .value(.number(12)), "the edit stands")
        XCTAssertTrue(heard.notices.filter { $0.hasPrefix("Reloaded") }.isEmpty, "the reload stood down")
        await host.flush()
        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2025", "12"]])
        let conflicts = file(".maugham/conflicts")
        let backups = try FileManager.default.contentsOfDirectory(atPath: conflicts.path).filter { $0.contains(item.id) }
        XCTAssertEqual(backups.count, 1, "the outside version was kept")
        await store.releaseResearchTable(host)
    }

    /// **A file's byte-order mark and CRLF rows are kept** by a save.
    func test_aSaveKeepsTheFilesByteOrderMarkAndCRLF() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("excel.csv", "\u{FEFF}Year;Revenue\r\n2025;10\r\n", in: projectStore)
        let host = try await store.openResearchTable(itemId: item.id)
        try await host.setCell(Cell(content: .value(.number(12.5))), at: key(host, 2, 2), undoManager: nil)
        await host.flush()

        let data = try bytes(of: item)
        XCTAssertTrue(data.starts(with: [0xEF, 0xBB, 0xBF]), "the byte-order mark")
        XCTAssertEqual(String(data: data.dropFirst(3), encoding: .utf8), "Year;Revenue\r\n2025;\"12,5\"\r\n",
                       "CRLF rows, still a ';' file")
        await store.releaseResearchTable(host)
    }

    // MARK: - A file that has gone; a table trashed while open (Task 8)

    /// **R2-2 — a save whose file has gone does not make it again** (another
    /// Mac trashed the table and this manifest has not caught up): nothing is
    /// written there. A flush never drops the edits (hardening 11-11 task
    /// 2.2, ruling R-C): they are kept aside under `.maugham/conflicts`, the
    /// notice names the file, and the host stays dirty — a later flush tries
    /// the file again, makes nothing, keeps no second copy and says nothing more.
    func test_aSaveWhoseFileHasGoneDoesNotRecreateIt() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let path = file(try XCTUnwrap(item.path))
        let heard = listen()
        let writes = countWrites()
        let host = try await store.openResearchTable(itemId: item.id)
        try await host.setCell(Cell(content: .value(.number(11))), at: key(host, 2, 2), undoManager: nil)
        try FileManager.default.removeItem(at: path)   // gone elsewhere

        await host.flush()

        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path), "the file was not made again")
        XCTAssertEqual(writes(), 0)
        let backup = try XCTUnwrap(unsavedBackups(of: item).first)
        XCTAssertEqual(unsavedBackups(of: item).count, 1)
        XCTAssertEqual(TableCSV.rows(try String(contentsOf: backup, encoding: .utf8)).rows,
                       [["Year", "Revenue"], ["2025", "11"]])
        XCTAssertEqual(heard.notices, [keptAside("Couldn’t save “model”: it isn’t there any more.", backup)])
        XCTAssertTrue(host.isDirty, "kept aside, still unsaved: a later flush tries the file again")
        await host.flush()
        XCTAssertEqual(writes(), 0, "and a second flush makes nothing either")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        XCTAssertEqual(unsavedBackups(of: item).count, 1, "nor a second copy")
        XCTAssertEqual(heard.notices.count, 1, "nor a second notice: \(heard.notices)")
        await store.releaseResearchTable(host)
    }

    // MARK: - Hardening 11-11 task 2.2: the grid's leave and the close never drop the edits

    /// The unsaved-edits backups kept for `item`, oldest first.
    private func unsavedBackups(of item: ResearchItem) -> [URL] {
        let folder = file(".maugham/conflicts")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.contains("-\(item.id)-unsaved-") }.sorted().map { folder.appendingPathComponent($0) }
    }

    private func keptAside(_ couldNot: String, _ backup: URL) -> String {
        "\(couldNot) Your edits were kept in the project’s .maugham/conflicts folder as “\(backup.lastPathComponent)”."
    }

    /// A file where the versions' folder goes: no version can be kept.
    private func plantVersionsBlocker() throws {
        try FileManager.default.createDirectory(at: file(".maugham"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file(ResearchVersionStore.folder))
    }

    /// **A mounted grid's leave, then its release** (the window closing on
    /// it): one backup, one notice, though the leave flushes and the release's
    /// close flushes again.
    func test_aGridsLeaveThenItsReleaseKeepOneBackupAndSayItOnce() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let path = file(try XCTUnwrap(item.path))
        let heard = listen()
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        let host = try XCTUnwrap(mount.host)
        host.saveDelay = .seconds(600)
        await type("11", at: 2, 2, in: c)
        try FileManager.default.removeItem(at: path)

        mount.leave()
        await mount.finishing?.value

        XCTAssertTrue(host.isClosed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path), "the file was not made again")
        let backups = unsavedBackups(of: item)
        XCTAssertEqual(backups.count, 1, "\(backups)")
        let backup = try XCTUnwrap(backups.first)
        XCTAssertEqual(TableCSV.rows(try String(contentsOf: backup, encoding: .utf8)).rows,
                       [["Year", "Revenue"], ["2025", "11"]])
        XCTAssertEqual(heard.notices, [keptAside("Couldn’t save “model”: it isn’t there any more.", backup)])
    }

    /// **Review Focus 3 — the store's flush commits the cell being typed
    /// first**, so a backup kept because the save failed holds the open edit.
    func test_theStoresFlushKeepsTheOpenEditInTheBackupWhenTheSaveFails() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let before = try bytes(of: item)
        let heard = listen()
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        c.handle(.click(key(c.host, 2, 2), extend: false))
        c.handle(.type("4"))
        c.handle(.editTextChanged("42"))
        let folder = file(try XCTUnwrap(item.path)).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        try await store.flushPendingSave(commitOpenEdits: true)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertEqual(try bytes(of: item), before, "nothing written over the file")
        let backup = try XCTUnwrap(unsavedBackups(of: item).first)
        XCTAssertEqual(unsavedBackups(of: item).count, 1)
        XCTAssertEqual(TableCSV.rows(try String(contentsOf: backup, encoding: .utf8)).rows,
                       [["Year", "Revenue"], ["2025", "42"]], "the open edit, committed and kept")
        XCTAssertEqual(heard.notices.count, 1, "\(heard.notices)")
        XCTAssertTrue(heard.notices[0].hasPrefix("Couldn’t save “model”: "), heard.notices[0])
        XCTAssertTrue(heard.notices[0].hasSuffix("as “\(backup.lastPathComponent)”."), heard.notices[0])
    }

    /// **The grid's leave saves anyway** where the version cannot be kept.
    func test_aGridsLeaveSavesAnywayWhenTheVersionCannotBeKept() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let heard = listen()
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        try XCTUnwrap(mount.host).saveDelay = .seconds(600)
        try plantVersionsBlocker()
        await type("11", at: 2, 2, in: c)

        mount.leave()
        await mount.finishing?.value

        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2025", "11"]], "saved anyway")
        XCTAssertEqual(heard.notices, ["“model”’s previous version couldn’t be kept; your edits were saved anyway."])
        XCTAssertTrue(unsavedBackups(of: item).isEmpty)
    }

    /// **The close (`releaseResearchTable` → `close()`) saves anyway** where
    /// the version cannot be kept.
    func test_theCloseSavesAnywayWhenTheVersionCannotBeKept() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let heard = listen()
        let host = try await store.openResearchTable(itemId: item.id)
        host.saveDelay = .seconds(600)
        try plantVersionsBlocker()
        try await host.setCell(Cell(content: .value(.number(11))), at: key(host, 2, 2), undoManager: nil)

        await store.releaseResearchTable(host)

        XCTAssertTrue(host.isClosed)
        XCTAssertFalse(host.isDirty)
        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2025", "11"]], "saved anyway")
        XCTAssertEqual(heard.notices, ["“model”’s previous version couldn’t be kept; your edits were saved anyway."])
    }

    /// **R2-1 — trashing a table open in a grid commits the open cell
    /// first**: the delete is the writer's own verb, so the copy in the Trash
    /// holds what was being typed. Control: a table elsewhere keeps its open
    /// cell open — only the trashed path is settled.
    func test_trashingATableOpenInAGridCommitsItsOpenCellFirst() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let other = try await researchTable("other.csv", "A,B\n1,2\n", in: projectStore)
        let mount = await mount(item, store, projectStore)
        let c = try XCTUnwrap(mount.controller)
        c.handle(.click(key(c.host, 2, 2), extend: false))
        c.handle(.type("4"))
        c.handle(.editTextChanged("42"))
        let otherMount = await self.mount(other, store, projectStore)
        let o = try XCTUnwrap(otherMount.controller)
        o.handle(.click(key(o.host, 2, 2), extend: false))
        o.handle(.type("9"))
        o.handle(.editTextChanged("9"))

        try await projectStore.deleteResearchItem(id: item.id)

        let entry = try XCTUnwrap(projectStore.trashEntries.first { $0.displayTitle == "model" })
        let trashed = try XCTUnwrap(projectStore.trashStore.entryFileURL(trashId: entry.id))
        XCTAssertEqual(TableCSV.rows(try String(contentsOf: trashed, encoding: .utf8)).rows,
                       [["Year", "Revenue"], ["2025", "42"]], "the trashed copy holds the typed cell")
        guard case .editing = o.model.edit else { return XCTFail("the other grid's cell was closed") }
    }

    /// **Final review M8 — moving a table open in a grid**: a committed edit
    /// still waiting on its debounce is saved by the typed mover's flush
    /// before it moves the file, so it lands at the new path and nothing is left (or made
    /// again) at the old one; a later edit saves at the new path too (the
    /// path is asked of the manifest at each save).
    func test_movingATableWithAnUnsavedEditSavesItAtTheNewPathOnly() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let group = try await projectStore.addResearchItem(parentId: nil, title: "Sources", kind: nil)
        let oldFile = file(try XCTUnwrap(item.path))
        let host = try await store.openResearchTable(itemId: item.id)
        host.saveDelay = .seconds(60)   // the edit is committed, its save still pending
        try await host.setCell(Cell(content: .value(.number(11))), at: key(host, 2, 2), undoManager: nil)
        XCTAssertTrue(host.isDirty, "precondition: an unsaved committed edit")
        XCTAssertEqual(TableCSV.rows(try text(of: item)).rows, [["Year", "Revenue"], ["2025", "10"]],
                       "precondition: not yet written")

        try await projectStore.moveResearchItems(ids: [item.id], to: .group(group.id))

        // No debounce waited out: the mover's flush wrote the edit before the file moved.
        XCTAssertFalse(host.isDirty, "the move saved the pending edit")
        let moved = try XCTUnwrap(projectStore.findResearchItem(id: item.id, in: projectStore.manifest.research))
        XCTAssertNotEqual(moved.path, item.path, "precondition: the file moved")
        XCTAssertEqual(TableCSV.rows(try text(of: moved)).rows, [["Year", "Revenue"], ["2025", "11"]],
                       "the edit is at the new path")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path), "nothing at the old path")

        host.saveDelay = .milliseconds(20)
        try await host.setCell(Cell(content: .value(.number(12))), at: key(host, 2, 2), undoManager: nil)
        await awaitTheSave(host)
        XCTAssertEqual(TableCSV.rows(try text(of: moved)).rows, [["Year", "Revenue"], ["2025", "12"]],
                       "a later edit saves at the new path")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path), "and makes nothing at the old one")
        await store.releaseResearchTable(host)
    }

    // MARK: - The route

    /// **The centre mounts the grid** for a Research table subject, through
    /// production's `ResearchSubjectCentre` (the route's `.table` arm).
    func test_theCentreMountsTheGridForAResearchTable() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        XCTAssertEqual(ProjectWindow.researchCentreRoute(id: item.id, in: projectStore.manifest),
                       .table(item: item, path: try XCTUnwrap(item.path)))
        let window = TestWindow.mount(
            ResearchCentreFixture.centre(store: projectStore, documentStore: store, itemID: item.id),
            size: CGSize(width: 640, height: 420))
        windows.append(window)
        let up = await RunLoopPump.until(deadline: 5) { Self.gridView(in: window.contentView) != nil }
        XCTAssertTrue(up, "the centre's grid mounted")
        let c = try XCTUnwrap(Self.gridView(in: window.contentView)?.delegate as? FigureGridController)
        XCTAssertTrue(c.host is ResearchTableHost)
    }

    /// **The right column shows the same grid** for a table beside the canvas
    /// (`ResearchSubjectInspector`'s preview, through the same route).
    func test_aTableBesideTheCanvasPreviewsInTheSameGrid() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n", in: projectStore)
        let placement = ProjectWindow.researchSubjectPlacement(
            subject: WindowSubject(open: .canvas, faces: .canvas, beside: .research(item.id)))
        XCTAssertTrue(placement.previewsInTheRightColumn, "precondition: a table beside previews in the right column")
        let window = TestWindow.mount(
            ResearchSubjectInspector(store: projectStore, itemID: item.id,
                                     showsPreview: placement.previewsInTheRightColumn,
                                     documentStore: store, readOnly: false, readThrough: nil),
            size: CGSize(width: 420, height: 640))
        windows.append(window)
        let up = await RunLoopPump.until(deadline: 5) { Self.gridView(in: window.contentView) != nil }
        XCTAssertTrue(up, "the right column's grid mounted")
        let c = try XCTUnwrap(Self.gridView(in: window.contentView)?.delegate as? FigureGridController)
        XCTAssertTrue(c.host is ResearchTableHost)
        XCTAssertEqual(c.mode, .editable, "Plan edits Research")
    }

    private static func gridView(in view: NSView?) -> FigureGridView? {
        guard let view else { return nil }
        if let grid = view as? FigureGridView { return grid }
        for sub in view.subviews { if let grid = gridView(in: sub) { return grid } }
        return nil
    }

    // MARK: - An outside change reaches the figure cards (#131, sweep 11-01 S1/S2)

    /// A figure whose formula pins `item` (`research:model!B2*2`), and a
    /// window's card cache over the store, filled: its card says unchanged.
    private func pinnedCard(_ item: ResearchItem, _ store: DocumentStore,
                            _ projectStore: ProjectStore) async throws -> (figure: FigureRecord, cache: FigureCardCache) {
        let summary = try await projectStore.createFigure(kind: .table, name: "summary", piece: nil)
        let figure = try await store.openFigure(figureId: summary.id)
        guard case .success(let f) = FormulaParser.parse(
            "research:model!B2*2", in: figure.state.table, names: FormulaNames(research: [(item.id, item.title)]))
        else { XCTFail("the formula did not parse"); return (summary, FigureCardCache()) }
        try await figure.setCell(Cell(content: .formula(f)), at: key(figure, 1, 1))
        await store.closeFigure(figureId: summary.id)
        let cache = FigureCardCache()
        cache.attach(.init(read: { [weak store] in await store?.figureCardInputs() }))
        store.attachFigureCardCache(cache)
        await cache.idle()
        XCTAssertEqual(cache.model(forFigureId: summary.id)?.pinChanged, false, "control: the card says unchanged")
        return (summary, cache)
    }

    private func letGo(_ cache: FigureCardCache, _ store: DocumentStore) {
        store.detachFigureCardCache(cache)
        cache.attach(nil)
    }

    /// **S1 — a Research table changed outside Maugham, with no grid open on
    /// it, refills the cards**: the presenter's `.otherProjectFile` arm tells
    /// them, so the pinning figure's card says "changed" without waiting for
    /// an unrelated fill.
    func test_anOutsideChangeToAPinnedTable_refillsTheCards_withNoGridOpen() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n2026,20\n", in: projectStore)
        let (summary, cache) = try await pinnedCard(item, store, projectStore)
        XCTAssertTrue(store.researchTables.isEmpty, "precondition: no grid open")
        let fills = cache.fills

        let url = file(try XCTUnwrap(item.path))
        try Data("Year,Revenue\n2025,15\n2026,20\n".utf8).write(to: url)
        store.presenterDidChangeSubitem(at: url)
        await cache.idle()

        XCTAssertGreaterThan(cache.fills, fills, "the outside change refilled the cards")
        XCTAssertEqual(cache.model(forFigureId: summary.id)?.pinChanged, true, "the pinning figure's card says changed")
        letGo(cache, store)
    }

    /// **S1 with a grid open** — the same outside change, the table open in a
    /// grid: the grid reads it again and the card says "changed".
    func test_anOutsideChangeToAPinnedTable_refillsTheCards_withTheGridOpen() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n2026,20\n", in: projectStore)
        let (summary, cache) = try await pinnedCard(item, store, projectStore)
        let host = try await store.openResearchTable(itemId: item.id)
        let fills = cache.fills

        let url = file(try XCTUnwrap(item.path))
        try Data("Year,Revenue\n2025,15\n2026,20\n".utf8).write(to: url)
        store.presenterDidChangeSubitem(at: url)
        let reread = await RunLoopPump.until(deadline: 5) {
            host.state.table[self.key(host, 2, 2)]?.content == .value(.number(15))
        }
        XCTAssertTrue(reread, "the grid read the outside version")
        await cache.idle()

        XCTAssertGreaterThan(cache.fills, fills, "the outside change refilled the cards")
        XCTAssertEqual(cache.model(forFigureId: summary.id)?.pinChanged, true, "the pinning figure's card says changed")
        await store.releaseResearchTable(host)
        letGo(cache, store)
    }

    /// **S2 — an open grid's reload of an outside change refills the cards**
    /// on its own (the grid's window coming front asks
    /// `fileMayHaveChanged` with no presenter call), so table and figure
    /// agree on screen.
    func test_anOpenGridsReloadOfAnOutsideChange_refillsTheCards() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n2026,20\n", in: projectStore)
        let (summary, cache) = try await pinnedCard(item, store, projectStore)
        let host = try await store.openResearchTable(itemId: item.id)
        let fills = cache.fills
        let revision = store.figureRevision

        try Data("Year,Revenue\n2025,15\n2026,20\n".utf8).write(to: file(try XCTUnwrap(item.path)))
        await host.fileMayHaveChanged()
        XCTAssertEqual(host.state.table[key(host, 2, 2)]?.content, .value(.number(15)), "the grid read it again")
        await cache.idle()

        XCTAssertGreaterThan(store.figureRevision, revision, "the reload told the cards")
        XCTAssertGreaterThan(cache.fills, fills)
        XCTAssertEqual(cache.model(forFigureId: summary.id)?.pinChanged, true, "the pinning figure's card says changed")
        await store.releaseResearchTable(host)
        letGo(cache, store)
    }

    /// **A project file that is no Research asset a figure could read leaves
    /// the cards alone**: a loose file, a chapter's `.md` and a Research note
    /// changing outside fill nothing — only a Research table, picture or PDF
    /// does (the control, last).
    func test_anOutsideChangeToAFileNoFigureCanRead_leavesTheCardsAlone() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await researchTable("model.csv", "Year,Revenue\n2025,10\n2026,20\n", in: projectStore)
        let note = try await projectStore.createResearchNote(scope: .shared, title: "Notes")
        let (_, cache) = try await pinnedCard(item, store, projectStore)
        let fills = cache.fills
        let revision = store.figureRevision

        let loose = file("loose.csv")
        try Data("a,b\n1,2\n".utf8).write(to: loose)
        store.presenterDidChangeSubitem(at: loose)
        try "Other words.\n".write(to: file("manuscript/a.md"), atomically: true, encoding: .utf8)
        store.presenterDidChangeSubitem(at: file("manuscript/a.md"))
        let noteURL = file(try XCTUnwrap(note.path))
        try "Changed elsewhere.\n".write(to: noteURL, atomically: true, encoding: .utf8)
        store.presenterDidChangeSubitem(at: noteURL)
        await cache.idle()

        XCTAssertEqual(store.figureRevision, revision, "no Research table, picture or PDF changed")
        XCTAssertEqual(cache.fills, fills, "so the cards did not refill")

        let url = file(try XCTUnwrap(item.path))
        try Data("Year,Revenue\n2025,15\n2026,20\n".utf8).write(to: url)
        store.presenterDidChangeSubitem(at: url)
        await cache.idle()
        XCTAssertGreaterThan(store.figureRevision, revision, "control: the table's change does")
        letGo(cache, store)
    }
}
