import XCTest
import AppKit
import SwiftUI
@testable import Maugham
@testable import MaughamCore

/// **The grid's controller and its bars** (report plan 7c Task 5): the one
/// grid file that calls figure mutators. Driven through its verbs — the keys
/// it hands its model (`handle`) and the bars' acts (`perform`) — over a real
/// store, host and mounted `FigureGridView`; no button is pressed (tripwire 33).
@MainActor
final class FigureGridControllerTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        FontWarmup.ensure()
    }

    private var projectURL: URL!
    /// The window's project store, held: the window holds it weakly.
    private var projectStore: ProjectStore?
    private var renders: [String] = []
    private var window: NSWindow?
    private var controllers: [FigureGridController] = []
    /// The window's document store, held: the store and the hosts hold it weakly.
    private var stores: [DocumentStore] = []
    /// The visit's own undo stack (plan 7d Task 6): the first grid opened.
    private var um: UndoManager { controllers[0].gridUndo }

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("gridcontroller-\(UUID().uuidString)")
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
        renders = []
        otherMac = nil
        DocumentStore.figureHostAppendedForTesting = { [weak self] id in self?.renders.append(id) }
    }

    override func tearDown() async throws {
        for c in controllers {
            await c.settleWrites()
            c.close()
        }
        controllers = []
        for store in stores { await store.close() }
        stores = []
        window?.close()
        window = nil
        DocumentStore.figureHostAppendedForTesting = nil
        FigureGridController.writeTurnForTesting = nil
        projectStore = nil
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        try? FileManager.default.removeItem(at: projectURL)
    }

    // MARK: - Fixture

    /// A book with one chapter, a window, a 10×4 table figure `t` and a 3×3 `other`.
    private func openBook() async throws -> (DocumentStore, ProjectStore, FigureRecord) {
        try "Words.\n".write(to: file("manuscript/a.md"), atomically: true, encoding: .utf8)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-a", title: "A", type: .document, path: "manuscript/a.md")],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
        let store = try await DocumentStore.open(url: projectURL)
        let doc = try await Document.load(
            url: file("manuscript/a.md"), actor: .author, session: "boot", presenter: nil)
        await doc.close()
        let projectStore = try await ProjectStore.load(from: projectURL)
        projectStore.documentStore = store
        store.projectStore = projectStore
        self.projectStore = projectStore
        stores.append(store)
        let record = try await projectStore.createFigure(kind: .table, name: "t", piece: nil, rows: 10, columns: 4)
        _ = try await projectStore.createFigure(kind: .table, name: "other", piece: nil)
        return (store, projectStore, record)
    }

    /// The visit on `t`, its grid mounted in a key window.
    private func openGrid(
        commitCaption: @escaping @MainActor (String) -> Bool = { _ in true }
    ) async throws -> (DocumentStore, FigureGridController) {
        let (store, projectStore, record) = try await openBook()
        let controller = try await FigureGridController.open(
            figureId: record.id, store: store, projectStore: projectStore, typography: .defaults,
            line: .init(number: "Table 1", caption: "Old caption", commitCaption: commitCaption))
        controllers.append(controller)
        await store.awaitOpenFigureRenderForTesting()
        let grid = controller.gridView
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 520, height: 360))
        grid.frame = CGRect(x: 0, y: 0, width: 520,
                            height: FigureGridLayout.viewportHeight(rows: 10, rowHeight: grid.rowHeight))
        container.addSubview(grid)
        window = TestWindow.make(KeyTestWindow.self, contentRect: container.frame, contentView: container)
        grid.reloadData()
        renders = []
        return (store, controller)
    }

    private func file(_ relative: String) -> URL { projectURL.appendingPathComponent(relative) }

    private func key(_ c: FigureGridController, _ a1: String) -> CellKey {
        let p = A1.parse(a1)!
        let table = c.host.state.table
        return CellKey(row: table.rows[p.row], column: table.columns[p.column])
    }

    private func ops(of figureId: String) throws -> Int {
        try OpLogStore.opLogFileURLs(forDocId: figureId, in: projectURL).reduce(0) { n, url in
            n + (try Data(contentsOf: url)).split(separator: UInt8(0x0A)).filter { !OpLogChain.isSealLine(Data($0)) }.count
        }
    }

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

    private func number(_ x: Double) -> Cell { Cell(content: .value(.number(x))) }

    // MARK: - Review Focus 4: a format over a range, one ⌘Z

    /// **Select B2:D9, choose Currency, ⌘Z** (Review Focus 4): all 24 cells
    /// take the format in one visit — one render, one ⌘Z — and one ⌘Z gives
    /// every one back, itself one render.
    func test_aFormatOverB2toD9IsOneRender_andOneUndoRestoresAll24Cells() async throws {
        let (_, c) = try await openGrid()
        try await c.host.setCell(number(5), at: key(c, "C4"))
        await c.settleWrites()
        let before = c.host.state.table
        renders = []

        c.handle(.click(key(c, "B2"), extend: false))
        c.handle(.click(key(c, "D9"), extend: true))
        XCTAssertEqual(c.bars.addressLabel.stringValue, "B2:D9")
        c.perform(.format(.currency))
        await c.settleWrites()

        let cells = try XCTUnwrap(c.model.selection).cells(in: c.host.state.table)
        XCTAssertEqual(cells.count, 24)
        for k in cells {
            XCTAssertEqual(c.host.state.table[k]?.format.number, .currency(symbol: nil, decimals: 2))
        }
        XCTAssertEqual(c.host.state.table[key(c, "C4")]?.content, .value(.number(5)), "the value is kept")
        XCTAssertEqual(renders, [c.figureId], "one render for 24 cells")
        XCTAssertEqual(um.undoActionName, "Format Cells")
        XCTAssertEqual(c.bars.formatPopUp.titleOfSelectedItem, "Currency", "the menu shows the active cell's format")
        XCTAssertTrue(c.figureGridDisplay(at: key(c, "C4")).hasSuffix("5.00"),
                      "the grid's cached string follows the host: \(c.figureGridDisplay(at: key(c, "C4")))")

        renders = []
        um.undo()
        await c.host.awaitPendingUndoWork()
        XCTAssertEqual(c.host.state.table, before, "one ⌘Z restores all 24 cells")
        XCTAssertEqual(renders, [c.figureId], "in one render")
        XCTAssertFalse(um.canUndo, "one step")
    }

    // MARK: - The cell editor and the formula bar

    /// Typing in the cell commits through the host on Return and moves down;
    /// the formula bar follows the typing.
    func test_typingInTheCellCommitsOnReturnAndTheBarFollows() async throws {
        let (_, c) = try await openGrid()
        c.handle(.click(key(c, "B2"), extend: false))
        c.handle(.type("4"))
        XCTAssertTrue(c.gridView.window?.firstResponder === c.gridView.cellEditor.currentEditor(),
                      "the cell editor has the keys")
        c.handle(.editTextChanged("42"))
        XCTAssertEqual(c.bars.formulaField.stringValue, "42")
        c.handle(.returnKey(backward: false))
        await c.settleWrites()

        XCTAssertEqual(c.host.state.table[key(c, "B2")]?.content, .value(.number(42)))
        XCTAssertEqual(c.bars.addressLabel.stringValue, "B3", "Return moved down")
        XCTAssertTrue(c.gridView.window?.firstResponder === c.gridView, "the grid has the keys back")
        XCTAssertTrue(um.canUndo, "on the grid's own undo stack (plan 7d Task 6)")
    }

    /// **Editing in the formula bar is editing the cell**: the bar's text is
    /// committed to the active cell on Return, which moves down.
    func test_aFormulaBarEditCommitsToTheActiveCell() async throws {
        let (_, c) = try await openGrid()
        c.handle(.click(key(c, "B2"), extend: false))
        c.perform(.formulaTextChanged("1"))
        c.perform(.formulaTextChanged("12"))
        c.perform(.formulaTextChanged("=12*2"))
        XCTAssertTrue(c.perform(.formulaCommand(.returnKey(backward: false))))
        await c.settleWrites()

        guard case .formula? = c.host.state.table[key(c, "B2")]?.content else {
            return XCTFail("the bar's formula was not written: \(String(describing: c.host.state.table[key(c, "B2")]))")
        }
        XCTAssertEqual(c.figureGridValue(at: key(c, "B2")), .number(24))
        XCTAssertEqual(c.bars.addressLabel.stringValue, "B3")
        c.handle(.click(key(c, "B2"), extend: false))
        XCTAssertEqual(c.bars.formulaField.stringValue, "=12*2", "the bar shows the formula")
    }

    /// **A formula that will not read writes nothing**: the message is shown,
    /// the edit stays open on its cell holding the text, the move after the
    /// commit does not happen, and the caret sits at the error's offset —
    /// counted in UTF-16 as the field counts, not in Characters.
    func test_aFormulaThatWillNotReadWritesNothing_andShowsTheErrorAtItsOffset() async throws {
        let (_, c) = try await openGrid()
        c.handle(.click(key(c, "B2"), extend: false))
        let text = "=\"😀\"+"
        c.handle(.type("="))
        c.handle(.editTextChanged(text))
        let count = try ops(of: c.figureId)

        c.handle(.returnKey(backward: false))
        await c.settleWrites()

        XCTAssertEqual(try ops(of: c.figureId), count, "nothing written")
        XCTAssertNotNil(c.bars.errorMessage)
        XCTAssertEqual(c.bars.addressLabel.stringValue, "B2", "the move after the refused commit did not run")
        XCTAssertEqual(c.model.edit, .composing(FigureGridEdit(cell: key(c, "B2"), text: text, inCell: true), reference: nil))
        guard case .failure(let error) = FigureCellEntry.cell(
            from: text, prior: nil, table: c.host.state.table, names: .empty, locale: TableLocale(languageTag: "en-GB", fallbackRegion: "GB"))
        else { return XCTFail("the fixture's formula reads") }
        XCTAssertGreaterThan(error.offset, 2, "the error is past the emoji, so the units differ")
        let caret = try XCTUnwrap(c.gridView.cellEditor.currentEditor()).selectedRange
        XCTAssertEqual(caret.location, FigureGridFormatting.utf16Offset(ofCharacter: error.offset, in: text))
        XCTAssertNotEqual(caret.location, error.offset)

        c.handle(.escape)
        XCTAssertNil(c.bars.errorMessage, "Esc discards the edit and its message")
        XCTAssertEqual(try ops(of: c.figureId), count)
    }

    /// Committing text that is what the cell already shows writes nothing (a
    /// date in General would come back formatted as a date).
    func test_committingUnchangedTextWritesNothing() async throws {
        let (_, c) = try await openGrid()
        try await c.host.setCell(Cell(content: .value(.date(45_000))), at: key(c, "B2"))
        await c.settleWrites()
        let before = c.host.state.table
        let count = try ops(of: c.figureId)

        c.handle(.click(key(c, "B2"), extend: false))
        c.handle(.editInPlace)
        c.handle(.returnKey(backward: false))
        await c.settleWrites()

        XCTAssertEqual(c.host.state.table, before)
        XCTAssertEqual(try ops(of: c.figureId), count)
    }

    // MARK: - The toolbar

    /// **Σ**: each cell of the selection's bottom row sums its column above
    /// it, from under the header row — one ⌘Z, one render.
    func test_sumAddsUpTheColumnAboveTheSelectionUnderTheHeader() async throws {
        let (_, c) = try await openGrid()
        c.perform(.headerRow(true))
        try await c.host.setCell(Cell(content: .value(.text("Qty"))), at: key(c, "B1"))
        for (row, n) in [(2, 1.0), (3, 2), (4, 3)] {
            try await c.host.setCell(number(n), at: key(c, "B\(row)"))
            try await c.host.setCell(number(n * 10), at: key(c, "C\(row)"))
        }
        await c.settleWrites()
        renders = []

        c.handle(.click(key(c, "B5"), extend: false))
        c.handle(.click(key(c, "C5"), extend: true))
        c.perform(.sum)
        await c.settleWrites()

        XCTAssertEqual(c.figureGridValue(at: key(c, "B5")), .number(6))
        XCTAssertEqual(c.figureGridValue(at: key(c, "C5")), .number(60))
        c.handle(.click(key(c, "B5"), extend: false))
        XCTAssertEqual(c.bars.formulaField.stringValue, "=SUM(B2:B4)")
        XCTAssertEqual(renders, [c.figureId])
        XCTAssertEqual(um.undoActionName, "Sum")
        XCTAssertTrue(c.bars.headerRow.state == .on, "the toolbar shows the header row")
    }

    /// Decimals, alignment and ⌫ over a range are one ⌘Z each; a cleared
    /// cell keeps its chosen format.
    func test_decimalsAlignAndClearActOnTheSelection() async throws {
        let (_, c) = try await openGrid()
        try await c.host.setCell(number(1.5), at: key(c, "A1"))
        try await c.host.setCell(number(2.5), at: key(c, "A2"))
        await c.settleWrites()
        c.handle(.click(key(c, "A1"), extend: false))
        c.handle(.click(key(c, "A2"), extend: true))

        c.perform(.format(.number))
        c.perform(.decimals(1))
        c.perform(.align(.right))
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table[key(c, "A2")]?.format.number, .number(decimals: 3, grouping: true))
        XCTAssertEqual(c.host.state.table[key(c, "A1")]?.alignment, .right)
        XCTAssertEqual(c.bars.alignment.selectedSegment, 2)

        c.handle(.deleteBackward)
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table[key(c, "A1")]?.content, .value(.empty))
        XCTAssertEqual(c.host.state.table[key(c, "A1")]?.format.number, .number(decimals: 3, grouping: true))
        XCTAssertEqual(um.undoActionName, "Clear Cells")
        um.undo()
        await c.host.awaitPendingUndoWork()
        XCTAssertEqual(c.host.state.table[key(c, "A1")]?.content, .value(.number(1.5)), "one ⌘Z gives both back")
        XCTAssertEqual(c.host.state.table[key(c, "A2")]?.content, .value(.number(2.5)))
    }

    /// A column letter selects the column; ⌘⌥↓ inserts a row under the
    /// active cell and selects it.
    func test_aLetterSelectsItsColumn_andAnInsertedRowIsSelected() async throws {
        let (_, c) = try await openGrid()
        c.handle(.selectColumn(key(c, "B1").column))
        XCTAssertEqual(c.bars.addressLabel.stringValue, "B1:B10")

        c.handle(.click(key(c, "C3"), extend: false))
        c.handle(.insert(.down))
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table.rows.count, 11)
        XCTAssertEqual(c.bars.addressLabel.stringValue, "C4", "the new row, beside the active cell")
        XCTAssertEqual(c.host.state.table.rowIndex(of: try XCTUnwrap(c.model.selection).anchor.row), 3)
    }

    /// A change the host makes outside the controller (another window, an
    /// undo) reaches the grid's values through the observation.
    func test_aHostChangeElsewhereReachesTheGrid() async throws {
        let (_, c) = try await openGrid()
        c.handle(.click(key(c, "A1"), extend: false))
        try await c.host.setCell(number(7), at: key(c, "A1"))
        await c.hostSync?.value   // the catch-up the observation scheduled
        XCTAssertEqual(c.figureGridValue(at: key(c, "A1")), .number(7))
        XCTAssertEqual(c.bars.formulaField.stringValue, "7")
    }

    // MARK: - The bottom bar

    /// **The name commits through `renameFigure`; a refusal is said and the
    /// field shows the name again.**
    func test_aRefusedNameIsSaidAndTheFieldReverts_anAcceptedOneSticks() async throws {
        let (_, c) = try await openGrid()
        XCTAssertEqual(c.bars.nameField.stringValue, "t")
        XCTAssertEqual(c.bars.numberLabel.stringValue, "Table 1")

        let said = await notices {
            c.bars.nameField.stringValue = "other"
            c.perform(.name("other"))
            await c.settleWrites()
        }
        XCTAssertEqual(said, ["Another figure is already called other."])
        XCTAssertEqual(c.bars.nameField.stringValue, "t", "the field reverts")
        XCTAssertEqual(c.name, "t")

        c.perform(.name("cash"))
        await c.settleWrites()
        XCTAssertEqual(c.name, "cash")
        XCTAssertEqual(projectStore?.manifest.figures?.first { $0.id == c.figureId }?.name, "cash")
        XCTAssertEqual(c.bars.nameField.stringValue, "cash")
    }

    /// Done folds, committing an open edit first (R7c-8).
    func test_doneCommitsTheOpenEditAndFolds() async throws {
        let (_, c) = try await openGrid()
        var folded = 0
        c.onFold = { folded += 1 }
        c.handle(.click(key(c, "A1"), extend: false))
        c.handle(.type("9"))
        c.perform(.done)
        await c.settleWrites()
        XCTAssertEqual(folded, 1)
        XCTAssertEqual(c.host.state.table[key(c, "A1")]?.content, .value(.number(9)))
    }

    /// **A commit the table changed under is never dropped** (review I1,
    /// R7c-8): `=D1*2` read when Return was pressed; column A is deleted
    /// elsewhere before the write's turn, so D1 is past the table. Nothing is
    /// written, and the edit opens again on its cell with the text and the
    /// message, as a fresh parse error would.
    func test_aCommitThatNoLongerReadsAtItsTurnReopensWithTheText() async throws {
        let (_, c) = try await openGrid()
        let b2 = key(c, "B2"), columnA = key(c, "A1").column
        FigureGridController.writeTurnForTesting = { try? await c.host.deleteColumn(columnA) }
        c.handle(.click(b2, extend: false))
        c.handle(.type("="))
        c.handle(.editTextChanged("=D1*2"))
        let said = await notices {
            c.handle(.returnKey(backward: false))
            await c.settleWrites()
        }
        XCTAssertEqual(c.host.state.table.columns.count, 3, "precondition: the column went")
        XCTAssertNil(c.host.state.table[b2], "nothing written")
        XCTAssertEqual(c.model.edit, .composing(FigureGridEdit(cell: b2, text: "=D1*2", inCell: true), reference: nil))
        XCTAssertEqual(c.gridView.cellEditor.stringValue, "=D1*2", "the typing is back in the cell")
        XCTAssertNotNil(c.bars.errorMessage)
        XCTAssertEqual(said, [])
    }

    /// The same drift while the writer is already editing another cell: the
    /// open edit is left alone, and a notice carries the text.
    func test_aDriftedCommitWhileEditingElsewhereIsSaidWithItsText() async throws {
        let (_, c) = try await openGrid()
        let columnA = key(c, "A1").column
        FigureGridController.writeTurnForTesting = {
            try? await c.host.deleteColumn(columnA)
            let table = c.host.state.table
            c.handle(.click(CellKey(row: table.rows[4], column: table.columns[0]), extend: false))
            c.handle(.type("5"))
        }
        c.handle(.click(key(c, "B2"), extend: false))
        c.handle(.type("="))
        c.handle(.editTextChanged("=D1*2"))
        let said = await notices {
            c.handle(.returnKey(backward: false))
            await c.settleWrites()
        }
        XCTAssertEqual(said.count, 1)
        XCTAssertTrue(said.first?.contains("=D1*2") == true, "the notice carries the text: \(said)")
        guard case .editing(let e) = c.model.edit else { return XCTFail("the writer's edit was taken: \(c.model.edit)") }
        XCTAssertEqual(e.text, "5")
    }

    private struct DiskFull: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }

    /// **A write that throws after the edit closed never drops the typing**
    /// (#157 G2): the grid is idle, so the edit opens again on its cell
    /// holding "12", the error's sentence shown, and no notice is posted.
    func test_aThrownWriteReopensTheEditHoldingTheText() async throws {
        let (_, c) = try await openGrid()
        let b3 = key(c, "B3")
        FigureDocument.beforeCommitAppendForTesting = { _ in throw DiskFull() }
        defer { FigureDocument.beforeCommitAppendForTesting = nil }
        c.handle(.click(b3, extend: false))
        c.handle(.type("1"))
        c.handle(.editTextChanged("12"))
        let said = await notices {
            c.handle(.returnKey(backward: false))
            await c.settleWrites()
        }
        XCTAssertNil(c.host.state.table[b3], "nothing written")
        XCTAssertEqual(c.model.edit, .editing(FigureGridEdit(cell: b3, text: "12", inCell: true)))
        XCTAssertEqual(c.gridView.cellEditor.stringValue, "12")
        XCTAssertEqual(c.bars.errorMessage, "The disk is full")
        XCTAssertEqual(said, [])
    }

    /// The same throw while the writer is already editing another cell: the
    /// open edit is left alone and exactly one notice carries the text and
    /// its address.
    func test_aThrownWriteWhileEditingElsewhereIsOneNoticeWithTheText() async throws {
        let (_, c) = try await openGrid()
        FigureDocument.beforeCommitAppendForTesting = { _ in throw DiskFull() }
        defer { FigureDocument.beforeCommitAppendForTesting = nil }
        FigureGridController.writeTurnForTesting = {
            c.handle(.click(self.key(c, "A5"), extend: false))
            c.handle(.type("5"))
        }
        c.handle(.click(key(c, "B3"), extend: false))
        c.handle(.type("1"))
        c.handle(.editTextChanged("12"))
        let said = await notices {
            c.handle(.returnKey(backward: false))
            await c.settleWrites()
        }
        XCTAssertEqual(said, ["Couldn't write “12” in B3 — The disk is full."])
        guard case .editing(let e) = c.model.edit else { return XCTFail("the writer's edit was taken: \(c.model.edit)") }
        XCTAssertEqual(e.text, "5")
    }

    /// **A door's refusal after the await** (the figure parked): said once,
    /// by the unwritten notice carrying the text, and the gate is asked again.
    func test_aDoorRefusalIsOneNoticeCarryingTheText_andAsksTheGateAgain() async throws {
        let (_, c) = try await openGrid()
        let figureId = c.figureId
        let store = try XCTUnwrap(projectStore)
        var asked = 0
        c.onAccessMayHaveChanged = { asked += 1 }
        FigureGridController.writeTurnForTesting = {
            _ = try? await store.sendToResearch(figureId: figureId, scope: .shared)
        }
        c.handle(.click(key(c, "B3"), extend: false))
        c.handle(.type("1"))
        c.handle(.editTextChanged("12"))
        let said = await notices {
            c.handle(.returnKey(backward: false))
            await c.settleWrites()
        }
        XCTAssertEqual(said.count, 1, "said once: \(said)")
        XCTAssertTrue(said.first?.contains("“12”") == true && said.first?.contains("B3") == true, "\(said)")
        XCTAssertGreaterThanOrEqual(asked, 1)
    }

    /// **A drift while the grid turned read-only** (final review M5): the
    /// commit is not reopened in a grid that may not be changed; a notice
    /// carries the text.
    func test_aDriftedCommitInAGridTurnedReadOnlyIsSaid_notReopened() async throws {
        let (_, c) = try await openGrid()
        let columnA = key(c, "A1").column
        FigureGridController.writeTurnForTesting = {
            try? await c.host.deleteColumn(columnA)
            c.setAccess(.readOnly(.readThrough(nil)), captionMayEdit: false)
        }
        c.handle(.click(key(c, "B2"), extend: false))
        c.handle(.type("="))
        c.handle(.editTextChanged("=D1*2"))
        let said = await notices {
            c.handle(.returnKey(backward: false))
            await c.settleWrites()
        }
        XCTAssertTrue(said.contains { $0.contains("=D1*2") }, "the notice carries the text: \(said)")
        XCTAssertEqual(c.model.edit, .idle, "no edit reopened in a read-only grid")
        XCTAssertTrue(c.gridView.cellEditor.isHidden)
    }

    /// **An open edit whose row is deleted under it** (another window, a
    /// sync, an undo) is closed by the model — and its typing is said, with
    /// its address, never lost silently (final review I3).
    func test_anOpenEditWhoseRowIsDeletedElsewhereIsSaid() async throws {
        let (_, c) = try await openGrid()
        let b2 = key(c, "B2")
        c.handle(.click(b2, extend: false))
        c.handle(.type("9"))
        let said = try await notices {
            try await c.host.deleteRow(b2.row)
            await c.hostSync?.value
        }
        XCTAssertEqual(c.model.edit, .idle, "the edit's cell is gone")
        XCTAssertEqual(said.count, 1, "\(said)")
        XCTAssertTrue(said.first?.contains("“9” in B2") == true, "the text and its address: \(said)")
    }

    /// An open edit left unchanged when its row goes is closed quietly.
    func test_anUnchangedEditWhoseRowIsDeletedSaysNothing() async throws {
        let (_, c) = try await openGrid()
        let b2 = key(c, "B2")
        c.handle(.click(b2, extend: false))
        c.handle(.editInPlace)
        let said = try await notices {
            try await c.host.deleteRow(b2.row)
            await c.hostSync?.value
        }
        XCTAssertEqual(c.model.edit, .idle)
        XCTAssertEqual(said, [])
    }

    /// **A delete of several rows is one ⌘Z** (report plan 7d Task 2, the
    /// 7c carry): A2:A4's rows go as one `applyChanges` visit, and one ⌘Z
    /// brings all three back with their cells, in their places.
    func test_aMultiRowDeleteIsOneUndoStep() async throws {
        let (_, c) = try await openGrid()
        let rows = Array(c.host.state.table.rows[1...3])
        for (i, row) in rows.enumerated() {
            try await c.host.setCell(Cell(content: .value(.number(Double(i)))),
                                     at: CellKey(row: row, column: c.host.state.table.columns[0]))
        }
        await c.hostSync?.value
        let before = c.host.state.table
        c.handle(.click(key(c, "A2"), extend: false))
        c.handle(.click(key(c, "A4"), extend: true))
        renders = []
        c.performTableCommand(.deleteRows)
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table.rows.count, before.rows.count - 3)
        XCTAssertEqual(renders.count, 1, "one render for the three")
        XCTAssertEqual(um.undoActionName, "Delete Rows")

        um.undo()
        await c.host.awaitPendingUndoWork()
        XCTAssertEqual(c.host.state.table.rows, before.rows, "one ⌘Z brings all three back")
        XCTAssertEqual(c.host.state.table.cells, before.cells, "with their cells")
    }

    // MARK: - The grid's delete revives the merged stream's slice (#157 G5, D7)

    /// The other Mac `theirOp` writes as, admitted once per test.
    private var otherMac: LocalIdentities?

    /// Another Mac's op on `figureId`, appended and sealed under its own
    /// identity, that Mac admitted as a whole-book author first (so its line
    /// is honoured, not held); the host has not read it until it reloads.
    @discardableResult
    private func theirOp(_ store: DocumentStore, _ figureId: String, _ kind: OpKind,
                         _ payload: FigureOpPayload) async throws -> Op {
        let other: LocalIdentities
        if let otherMac { other = otherMac } else {
            other = LocalIdentities.softwareForTesting()
            _ = try await store.admit(device: other.author.fingerprint, label: "Ada", ownName: "Ada\u{2019}s Mac",
                                      permit: .author(.book))
            await store.postureSettled()
            otherMac = other
        }
        let theirs = OpLogStore(
            projectURL: projectURL, identities: other,
            state: OpLogDeviceState(fileURL: projectURL.appendingPathComponent("other-\(UUID().uuidString).json")))
        let op = Op(
            opId: ULID.generate(), docId: figureId, at: Date(), device: other.author.deviceId,
            session: "x", kind: kind, changes: [], figure: payload)
        try await theirs.append(op)
        _ = try await theirs.sealChain(docId: figureId)
        return op
    }

    /// The newest op in `figureId`'s stream that `match` picks.
    private func lastOp(_ figureId: String, _ match: (Op) -> Bool) throws -> Op? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        return try OpLogStore.opLogFileURLs(forDocId: figureId, in: projectURL).flatMap { url in
            try Data(contentsOf: url).split(separator: UInt8(0x0A)).compactMap { line -> Op? in
                let data = Data(line)
                return OpLogChain.isSealLine(data) ? nil : try? dec.decode(Op.self, from: data)
            }
        }.sorted { $0.opId < $1.opId }.last(where: match)
    }

    private func text(_ s: String) -> Cell { Cell(content: .value(.text(s))) }

    /// **D7 on the path a writer deletes by** (final review C1): the grid's
    /// Delete Row and its ⌘Z. Another device's write into the row that sorts
    /// BEFORE the delete, not read here when the writer deleted, comes back
    /// with the row: the merged stream's slice, not this Mac's older one.
    func test_theGridsRowDeleteUndo_putsBackAnotherDevicesWriteThatSortsBeforeTheDelete() async throws {
        let (store, c) = try await openGrid()
        let host = try XCTUnwrap(c.host as? FigureDocument)
        let c2 = key(c, "C2")
        try await host.setCell(text("mine"), at: c2, undoManager: nil)
        await c.hostSync?.value
        let theirs = try await theirOp(
            store, c.figureId, .figureCellSet, FigureOpPayload(cell: c2, next: text("theirs"), prior: text("mine")))
        c.handle(.click(c2, extend: false))
        c.performTableCommand(.deleteRows)
        await c.settleWrites()
        XCTAssertNil(host.state.table.rowIndex(of: c2.row), "premise: the grid deleted the row")
        XCTAssertEqual(um.undoActionName, "Delete Row")
        let delete = try XCTUnwrap(try lastOp(c.figureId) { $0.figure?.structure == .deleteRow(c2.row) })
        XCTAssertLessThan(theirs.opId, delete.opId, "premise: their write sorts before the delete")
        XCTAssertEqual(delete.figure?.removed, FigureRemovedSlice(cells: [.init(at: c2.column.raw, cell: text("mine"))]),
                       "premise: the delete carries this Mac's older slice")
        try await host.reload()
        await c.hostSync?.value

        let said = await notices { um.undo(); await host.awaitPendingUndoWork() }
        XCTAssertEqual(said, [])
        XCTAssertNotNil(host.state.table.rowIndex(of: c2.row), "revived")
        XCTAssertEqual(host.state.table[c2], text("theirs"), "the other device's words, not this Mac's older ones")
        let revive = try XCTUnwrap(try lastOp(c.figureId) { $0.figure?.structure == .reviveRow(c2.row) })
        XCTAssertEqual(revive.figure?.removed, FigureRemovedSlice(cells: [.init(at: c2.column.raw, cell: text("theirs"))]),
                       "the revive carries what it really put back")
    }

    /// The control: a write sorting AFTER the grid's delete stays dropped
    /// (delete beats edit, spec §11.5), and ⌘Z revives this Mac's slice.
    func test_theGridsRowDeleteUndo_leavesAWriteThatSortsAfterTheDeleteDropped() async throws {
        let (store, c) = try await openGrid()
        let host = try XCTUnwrap(c.host as? FigureDocument)
        let c2 = key(c, "C2")
        try await host.setCell(text("mine"), at: c2, undoManager: nil)
        await c.hostSync?.value
        c.handle(.click(c2, extend: false))
        c.performTableCommand(.deleteRows)
        await c.settleWrites()
        let late = try await theirOp(
            store, c.figureId, .figureCellSet, FigureOpPayload(cell: c2, next: text("theirs"), prior: text("mine")))
        let delete = try XCTUnwrap(try lastOp(c.figureId) { $0.figure?.structure == .deleteRow(c2.row) })
        XCTAssertGreaterThan(late.opId, delete.opId, "premise: their write sorts after the delete")
        try await host.reload()
        await c.hostSync?.value

        let said = await notices { um.undo(); await host.awaitPendingUndoWork() }
        XCTAssertEqual(said, [])
        XCTAssertEqual(host.state.table[c2], text("mine"), "this Mac's slice; the late write stays dropped")
    }

    /// The grid's redo deletes the row the undo put back again, and declines
    /// once the row holds anything the undo did not put back.
    func test_theGridsRowDeleteRedo_followsTheMergedSlice_andDeclinesAfterAFurtherEdit() async throws {
        let (store, c) = try await openGrid()
        let host = try XCTUnwrap(c.host as? FigureDocument)
        let a2 = key(c, "A2"), c2 = key(c, "C2")
        try await host.setCell(text("mine"), at: c2, undoManager: nil)
        await c.hostSync?.value
        try await theirOp(
            store, c.figureId, .figureCellSet, FigureOpPayload(cell: c2, next: text("theirs"), prior: text("mine")))
        c.handle(.click(c2, extend: false))
        c.performTableCommand(.deleteRows)
        await c.settleWrites()
        try await host.reload()
        um.undo()
        await host.awaitPendingUndoWork()
        XCTAssertEqual(host.state.table[c2], text("theirs"), "premise: the undo put back the merged slice")

        var said = await notices { um.redo(); await host.awaitPendingUndoWork() }
        XCTAssertEqual(said, [])
        XCTAssertNil(host.state.table.rowIndex(of: c2.row), "the redo deletes it again")

        um.undo()
        await host.awaitPendingUndoWork()
        XCTAssertEqual(host.state.table[c2], text("theirs"), "premise: back again")
        try await host.setCell(text("later"), at: a2, undoManager: nil)
        let count = try ops(of: c.figureId)
        said = await notices { um.redo(); await host.awaitPendingUndoWork() }
        XCTAssertEqual(said, ["Couldn't undo the change to the figure — it has changed since."])
        XCTAssertNotNil(host.state.table.rowIndex(of: c2.row), "the row stands")
        XCTAssertEqual(host.state.table[a2], text("later"), "with the later edit")
        XCTAssertEqual(try ops(of: c.figureId), count, "nothing was appended")
    }

    /// The column's twin, through the grid's Delete Column: another device's
    /// cell and width, both sorting before the delete, come back with ⌘Z.
    func test_theGridsColumnDeleteUndo_putsBackAnotherDevicesWriteAndWidthThatSortBeforeTheDelete() async throws {
        let (store, c) = try await openGrid()
        let host = try XCTUnwrap(c.host as? FigureDocument)
        let b1 = key(c, "B1")
        try await host.setCell(text("mine"), at: b1, undoManager: nil)
        await c.hostSync?.value
        try await theirOp(
            store, c.figureId, .figureCellSet, FigureOpPayload(cell: b1, next: text("theirs"), prior: text("mine")))
        try await theirOp(
            store, c.figureId, .figureSettings, FigureOpPayload(settings: .columnWidth(b1.column, 90, prior: nil)))
        c.handle(.click(b1, extend: false))
        c.performTableCommand(.deleteColumns)
        await c.settleWrites()
        XCTAssertNil(host.state.table.columnIndex(of: b1.column), "premise: the grid deleted the column")
        XCTAssertEqual(um.undoActionName, "Delete Column")
        let delete = try XCTUnwrap(try lastOp(c.figureId) { $0.figure?.structure == .deleteColumn(b1.column) })
        XCTAssertEqual(delete.figure?.removed, FigureRemovedSlice(cells: [.init(at: b1.row.raw, cell: text("mine"))]),
                       "premise: the delete carries this Mac's older slice, no width")
        try await host.reload()
        await c.hostSync?.value

        let said = await notices { um.undo(); await host.awaitPendingUndoWork() }
        XCTAssertEqual(said, [])
        XCTAssertEqual(host.state.table[b1], text("theirs"))
        XCTAssertEqual(host.state.table.columnWidths[b1.column], 90, "their width comes back with it")
    }

    /// **A delete of several rows whose append fails part way** says what
    /// landed (T9 review); what landed is one ⌘Z.
    func test_aMultiRowDeleteRefusedPartWaySaysWhatLanded() async throws {
        let (_, c) = try await openGrid()
        struct DiskFull: Error {}
        var structures = 0
        FigureDocument.beforeCommitAppendForTesting = { op in
            guard op.kind == .figureStructure else { return }
            structures += 1
            if structures == 2 { throw DiskFull() }
        }
        defer { FigureDocument.beforeCommitAppendForTesting = nil }
        c.handle(.click(key(c, "A2"), extend: false))
        c.handle(.click(key(c, "A4"), extend: true))
        let said = await notices {
            c.performTableCommand(.deleteRows)
            await c.settleWrites()
        }
        XCTAssertEqual(c.host.state.table.rows.count, 9, "one of the three went")
        XCTAssertTrue(said.contains("Only 1 of the 3 rows were deleted."), "\(said)")
    }

    /// **A right-click while a cell edit is open** leaves the selection on
    /// the edit's cell (a click there composes rather than selects), so the
    /// menu acts on it (T9 review).
    func test_aRightClickDuringAnEditActsOnTheEditsCell() async throws {
        let (_, c) = try await openGrid()
        let b2 = key(c, "B2")
        c.handle(.click(b2, extend: false))
        c.handle(.type("7"))
        _ = c.contextMenu(at: key(c, "D5"))
        XCTAssertEqual(c.model.selection?.anchor, b2)
        guard case .editing(let e) = c.model.edit else { return XCTFail("the edit was closed: \(c.model.edit)") }
        XCTAssertEqual(e.cell, b2)
    }

    /// **An empty text value round-trips by writing nothing** (T3 review): a
    /// `.text("")` cell shows "" in the bar, and an edit left as it opened
    /// commits nothing — it never turns into an empty cell.
    func test_anEmptyTextCellLeftAsItWasWritesNothing() async throws {
        let (_, c) = try await openGrid()
        let a1 = key(c, "A1")
        try await c.host.setCell(Cell(content: .value(.text(""))), at: a1)
        await c.hostSync?.value
        let before = try ops(of: c.figureId)
        c.handle(.click(a1, extend: false))
        XCTAssertEqual(c.bars.formulaField.stringValue, "")
        c.handle(.editInPlace)
        c.handle(.returnKey(backward: false))
        await c.settleWrites()
        XCTAssertEqual(try ops(of: c.figureId), before, "nothing written")
        XCTAssertEqual(c.host.state.table[a1]?.content, .value(.text("")))
    }

    /// **Done with a formula that will not read keeps the grid open** (R7c-8):
    /// the refused commit ends the effect list, so the fold after it never runs.
    func test_doneWithAFormulaThatWillNotReadKeepsTheGridOpen() async throws {
        let (_, c) = try await openGrid()
        var folded = 0
        c.onFold = { folded += 1 }
        c.handle(.click(key(c, "A1"), extend: false))
        c.handle(.type("="))
        c.handle(.editTextChanged("=SUM("))
        c.perform(.done)
        await c.settleWrites()
        XCTAssertEqual(folded, 0, "the grid stays open")
        XCTAssertNotNil(c.bars.errorMessage)
        XCTAssertNil(c.host.state.table[key(c, "A1")])
    }

    // MARK: - The caption, through Route A

    final class Box {
        var text: String
        init(_ text: String) { self.text = text }
    }

    private func mountText(_ text: String, locked: Bool) throws -> (MaughamTextView, EditorCoordinator) {
        let box = Box(text)
        let control = EditorControl()
        control.lockEditing = locked
        let configuration = EditorSurfaceConfiguration(
            presentation: .init(theme: .light, typography: .defaults, mode: ProseMode(),
                                typewriterScroll: false, sentenceFocus: false,
                                paragraphFocus: false, showElementGutter: false),
            control: control)
        let window = TestWindow.mount(EditorSurface(text: Binding(get: { box.text }, set: { box.text = $0 }),
                                                    configuration: configuration),
                                      size: CGSize(width: 600, height: 400), as: KeyTestWindow.self)
        addTeardownBlock { @MainActor in
            window.reportsKey = false
            window.close()
        }
        let textView = try XCTUnwrap(Self.textView(in: window.contentView))
        return (textView, try XCTUnwrap(textView.delegate as? EditorCoordinator))
    }

    private static func textView(in view: NSView?) -> MaughamTextView? {
        guard let view else { return nil }
        if let tv = view as? MaughamTextView { return tv }
        for sub in view.subviews { if let tv = textView(in: sub) { return tv } }
        return nil
    }

    /// **The caption commits through the coordinator's Route A**: one
    /// replace of the caption range, one ⌘Z named for it, the caption kept on
    /// one line with its `](` opened, the rest of the line untouched.
    func test_theCaptionCommitsThroughRouteA() async throws {
        let text = "Intro.\n\n![Old caption](figures/t.csv){#tbl:t}\n\nAfter.\n"
        let (textView, coordinator) = try mountText(text, locked: false)
        let line = (text as NSString).range(of: "![").location
        let (_, c) = try await openGrid { coordinator.replaceFigureCaption(ofLineAt: line, with: $0) }

        c.perform(.caption("Cash](by\nmonth"))

        XCTAssertEqual(textView.string, "Intro.\n\n![Cash] (by month](figures/t.csv){#tbl:t}\n\nAfter.\n")
        XCTAssertEqual(textView.undoManager?.undoActionName, "Edit Caption")
        XCTAssertEqual(c.bars.committedCaption, "Cash] (by month", "the bar holds what the line holds")
        XCTAssertEqual(c.bars.captionField.stringValue, "Cash] (by month")
        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, text, "one ⌘Z")
    }

    /// **The membrane refuses the caption**: the text is untouched and the
    /// field shows the caption again.
    func test_aCaptionTheMembraneRefusesLeavesTheTextAndRevertsTheField() async throws {
        let text = "![Old caption](figures/t.csv){#tbl:t}\n"
        let (textView, coordinator) = try mountText(text, locked: true)
        let (_, c) = try await openGrid { coordinator.replaceFigureCaption(ofLineAt: 0, with: $0) }

        c.bars.captionField.stringValue = "New"
        c.perform(.caption("New"))

        XCTAssertEqual(textView.string, text)
        XCTAssertEqual(c.bars.captionField.stringValue, "Old caption")
        XCTAssertEqual(c.bars.committedCaption, "Old caption")
    }

    func test_theCaptionRangeIsTheFigureLinesAlone() {
        XCTAssertEqual(FigureIngest.captionRange(inLine: "![Cash](figures/c.csv){#tbl:c}\n"), NSRange(location: 2, length: 4))
        XCTAssertEqual(FigureIngest.captionRange(inLine: "  ![😀 a](figures/c.csv)"), NSRange(location: 4, length: 4))
        XCTAssertEqual(FigureIngest.captionRange(inLine: "![](figures/c.csv)"), NSRange(location: 2, length: 0))
        XCTAssertNil(FigureIngest.captionRange(inLine: "Words ![Cash](figures/c.csv)"))
        XCTAssertNil(FigureIngest.captionRange(inLine: "| a | b |"))
    }

    // MARK: - Pure: the toolbar's arithmetic

    func test_formatChoicesKeepDecimals_andDecimalsStepWithinBounds() {
        XCTAssertEqual(FigureGridFormatChoice.currency.applied(to: .number(decimals: 3, grouping: true)),
                       .currency(symbol: nil, decimals: 3))
        XCTAssertEqual(FigureGridFormatChoice.currency.applied(to: .general), .currency(symbol: nil, decimals: 2))
        XCTAssertEqual(FigureGridFormatChoice.currency.applied(to: .currency(symbol: "$", decimals: 0)),
                       .currency(symbol: "$", decimals: 0), "the same kind is left as it is")
        XCTAssertEqual(FigureGridFormatChoice.percent.applied(to: .date(.iso)), .percent(decimals: 0))
        XCTAssertEqual(FigureGridFormatChoice.choice(of: .compact(decimals: 1)), .compact)

        XCTAssertEqual(FigureGridFormatting.decimals(.general, by: 1), .number(decimals: 1, grouping: false))
        XCTAssertEqual(FigureGridFormatting.decimals(.general, by: -1), .number(decimals: 0, grouping: false))
        XCTAssertEqual(FigureGridFormatting.decimals(.percent(decimals: 0), by: -1), .percent(decimals: 0))
        XCTAssertEqual(FigureGridFormatting.decimals(.currency(symbol: nil, decimals: 10), by: 1),
                       .currency(symbol: nil, decimals: 10))
        XCTAssertEqual(FigureGridFormatting.decimals(.date(.day), by: 1), .date(.day))
    }

    func test_aCharacterOffsetBecomesTheFieldsUTF16Offset() {
        XCTAssertEqual(FigureGridFormatting.utf16Offset(ofCharacter: 2, in: "=😀+x"), 3)
        XCTAssertEqual(FigureGridFormatting.utf16Offset(ofCharacter: 1, in: "=1+"), 1)
        XCTAssertEqual(FigureGridFormatting.utf16Offset(ofCharacter: 9, in: "=😀"), 3, "past the end is the end")
        XCTAssertEqual(FigureGridFormatting.utf16Offset(ofCharacter: 1, in: "=e\u{301}+"), 1)
        XCTAssertEqual(FigureGridFormatting.utf16Offset(ofCharacter: 2, in: "=e\u{301}+"), 3)
    }
}
