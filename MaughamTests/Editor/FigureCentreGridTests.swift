import XCTest
import AppKit
import SwiftUI
@testable import MaughamCore
@testable import Maugham

/// **The centre figure view** (report plan 8a Task 6): a table figure's grid
/// mounted in the centre (`FigureSubjectSurface` → `FigureCentreGrid`, the
/// figure window's `FigureWindowGrid` in its centre frame) against the same
/// stores as a project window's editor (`FigureGridMountedTestCase`'s), so a
/// grid in place and the centre's share one figure host and one
/// `FigureWindows`. Keys go down the real path (`window.sendEvent`); ⌘Z is the
/// menu bar's item walked to its responder; the subject moves through the
/// probe's state; no control is pressed and no click synthesised (tripwire 33).
@MainActor
final class FigureCentreGridTests: FigureGridMountedTestCase {

    override func setUp() async throws {
        try await super.setUp()
        // A signed book whose root is this Mac, so another author can be admitted.
        let identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: temp.url.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: temp.url.appendingPathComponent("registry-cache.json"),
            identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: temp.url.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
    }

    override func tearDown() async throws {
        for centre in centres {
            centre.box.figureId = nil
            centre.window.reportsKey = false
            centre.window.close()
            _ = await centre.windows.settle(within: .seconds(5))
        }
        centres = []
        DocumentStore.figureHostAppendedForTesting = nil
        try await super.tearDown()
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
    }

    // MARK: - The probe

    /// What the window hands the figure route: the subject, its read-through
    /// gate and the control plane (the share), moved by a test.
    @Observable
    @MainActor
    final class CentreBox {
        var figureId: String?
        var readThrough = ReadThroughGate.writing
        var control = EditorControl()
    }

    /// The figure route as `CentreColumn` mounts it: production's
    /// `FigureSubjectSurface`, handed the window's presence, figure windows,
    /// listing and the window itself.
    private struct CentreProbe: View {
        let box: CentreBox
        let store: ProjectStore
        let documentStore: DocumentStore
        let windows: FigureWindows
        let presence: FigureGridPresence
        let listing: FigureListingModel
        @State private var window: NSWindow?

        var body: some View {
            ZStack {
                if let id = box.figureId {
                    FigureSubjectSurface(
                        figureID: id, store: store, documentStore: documentStore, figureWindows: windows,
                        presence: presence, listing: listing, control: box.control,
                        readThrough: box.readThrough, window: window)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WindowAccessor(window: $window))
        }
    }

    private struct Centre {
        let window: KeyTestWindow
        let box: CentreBox
        let windows: FigureWindows
        let presence: FigureGridPresence
        let listing: FigureListingModel
    }

    private var centres: [Centre] = []

    /// The centre mounted on `m`'s figure in a second window of the project.
    private func centre(_ m: Mounted, windows: FigureWindows, readThrough: ReadThroughGate = .writing,
                        listing: FigureListingModel? = nil,
                        figureId: String? = nil) throws -> Centre {
        let listing = listing ?? FigureListingModel()
        let box = CentreBox()
        box.readThrough = readThrough
        box.figureId = try figureId ?? XCTUnwrap(m.figure?.id)
        let presence = FigureGridPresence()
        let ds = try XCTUnwrap(m.store.documentStore)
        let window = TestWindow.mount(
            CentreProbe(box: box, store: m.store, documentStore: ds, windows: windows, presence: presence,
                        listing: listing),
            size: CGSize(width: 640, height: 420), as: KeyTestWindow.self)
        let centre = Centre(window: window, box: box, windows: windows, presence: presence, listing: listing)
        centres.append(centre)
        return centre
    }

    private static func gridView(in view: NSView?) -> FigureGridView? {
        guard let view else { return nil }
        if let grid = view as? FigureGridView { return grid }
        for sub in view.subviews { if let grid = gridView(in: sub) { return grid } }
        return nil
    }

    /// The centre's controller, once its visit has opened and mounted.
    private func mounted(_ centre: Centre, file: StaticString = #filePath,
                         line: UInt = #line) async throws -> FigureGridController {
        let up = await RunLoopPump.until(deadline: 5) {
            (Self.gridView(in: centre.window.contentView)?.delegate as? FigureGridController) != nil
        }
        XCTAssertTrue(up, "the centre's grid mounted", file: file, line: line)
        return try XCTUnwrap(Self.gridView(in: centre.window.contentView)?.delegate as? FigureGridController,
                             file: file, line: line)
    }

    private func cell(_ c: FigureGridController, _ column: Int, _ row: Int) -> CellKey {
        let table = c.host.state.table
        return CellKey(row: table.rows[row - 1], column: table.columns[column - 1])
    }

    private func key(_ window: NSWindow, _ characters: String, code: UInt16 = 0,
                     _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                         timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func type(_ window: NSWindow, _ text: String) {
        for character in text { window.sendEvent(key(window, String(character))) }
    }

    /// The grid takes the keys as another surface asks it to (the tree's
    /// Open in Window, a card's double-click: `FigureWindows.focus`), and
    /// `text` is typed into `cell` and left open.
    private func typeOpen(_ centre: Centre, _ c: FigureGridController, _ cell: CellKey, _ text: String,
                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(centre.windows.focus(c.figureId), file: file, line: line)
        XCTAssertTrue(centre.window.firstResponder === c.gridView, "the grid has the keys", file: file, line: line)
        c.handle(.click(cell, extend: false))
        type(centre.window, text)
        XCTAssertNotNil(c.gridView.editingCell, "premise: an edit is open", file: file, line: line)
    }

    /// **⌘Z (⇧⌘Z) as the keyboard delivers it**: no view in the window's walk
    /// claims the chord; the menu bar's Edit item binds it; its action goes to
    /// the first responder in the window's chain answering it.
    @discardableResult
    private func pressUndo(_ window: NSWindow, redo: Bool = false,
                           file: StaticString = #filePath, line: UInt = #line) throws -> NSResponder {
        let chord = key(window, redo ? "Z" : "z", code: 6, redo ? [.command, .shift] : .command)
        XCTAssertFalse(window.performKeyEquivalent(with: chord), "no view claims ⌘Z", file: file, line: line)
        let action = Selector(redo ? "redo:" : "undo:")
        func find(_ menu: NSMenu?) -> NSMenuItem? {
            for item in menu?.items ?? [] {
                if item.action == action { return item }
                if let found = find(item.submenu) { return found }
            }
            return nil
        }
        let bound = try XCTUnwrap(find(NSApp.mainMenu), "premise: the menu bar has Edit ▸ Undo/Redo",
                                  file: file, line: line)
        XCTAssertEqual(bound.keyEquivalent.lowercased(), "z", file: file, line: line)
        // Who the item's target-less action reaches, validated as the menu
        // validates it, then sent up the chain by AppKit's own walk.
        var responder = window.firstResponder
        while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
        let target = try XCTUnwrap(responder, "something answers \(action)", file: file, line: line)
        // A copy, so the app's own item is never retitled by a test.
        let item = NSMenuItem(title: bound.title, action: action, keyEquivalent: bound.keyEquivalent)
        let enabled = (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item)
            ?? (target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
        XCTAssertTrue(enabled, "\(item.title) is enabled at \(target)", file: file, line: line)
        let first = try XCTUnwrap(window.firstResponder, file: file, line: line)
        XCTAssertTrue(first.tryToPerform(action, with: item), "the responder chain answers", file: file, line: line)
        return target
    }

    /// Sam is admitted as the author of the chapter, so this root yields on
    /// it — its text and its figures (a figure is its piece's).
    private func samWritesTheChapter(_ m: Mounted) async throws {
        let ds = try XCTUnwrap(m.store.documentStore)
        let sam = LocalIdentities.softwareForTesting()
        _ = try await ds.admit(device: sam.author.fingerprint, label: "Sam", ownName: "Sam’s Mac",
                               permit: .author(.pieces([try XCTUnwrap(m.store.manifest.structure.first?.id)])))
        await ds.postureSettled()
    }

    // MARK: - The surface, the keys and the stack

    /// The centre mounts the grid holding the figure in place, the window's
    /// presence enabled for Format ▸ Table, no Done, the caption locked, an
    /// unused figure's "—" and its name — and leaves the keys where they were
    /// until asked. Asked (`focus`), the grid has them at once; typing down
    /// the real key path writes the cell on the grid's own stack (nothing
    /// collapses into a text step), and ⌘Z there takes it back.
    func test_theCentreMountsTheGrid_typesThroughTheKeyPath_andKeepsItsOwnStack() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        let figureId = try XCTUnwrap(m.figure?.id)

        XCTAssertNotNil(windows.inPlaceHolds[figureId], "the centre holds the figure in place")
        XCTAssertFalse(centre.presence.holdsTheKeys, "Format ▸ Table is not armed while the keys are elsewhere")
        XCTAssertNil(centre.presence.menu)
        XCTAssertTrue(c.bars.doneButton.isHidden, "the centre has nothing to close")
        XCTAssertTrue(c.bars.openInWindow.isHidden)
        XCTAssertFalse(c.bars.captionField.isEditable, "the caption is the text's (R7d-6)")
        XCTAssertTrue(c.bars.nameField.isEditable)
        XCTAssertEqual(c.bars.numberLabel.stringValue, "—", "an unused figure")
        XCTAssertEqual(c.bars.nameField.stringValue, "t", "shows its name")
        XCTAssertEqual(c.mode, .editable)
        XCTAssertFalse(centre.window.firstResponder === c.gridView, "the keys stay where the writer had them")

        let a1 = cell(c, 1, 1)
        typeOpen(centre, c, a1, "42")
        XCTAssertTrue(centre.window.firstResponder === c.gridView.cellEditor.currentEditor(), "typing in the cell")
        XCTAssertTrue(centre.presence.holdsTheKeys, "with the keys, Format ▸ Table reads the centre's grid")
        XCTAssertEqual(centre.presence.menu, c.menuState)
        centre.window.sendEvent(key(centre.window, "\r", code: 36))
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table[a1]?.content, .value(.number(42)))
        XCTAssertTrue(c.gridUndo.canUndo, "on the grid's own stack")
        XCTAssertFalse(c.host.visitHasRecorded, "no visit recorded: nothing collapses into a text step")
        XCTAssertFalse(centre.window.undoManager?.canUndo ?? false, "nothing on the window's stack")

        let target = try pressUndo(centre.window)
        XCTAssertTrue(target === c.gridView, "the grid answers ⌘Z")
        await c.settleWrites()
        XCTAssertNil(c.host.state.table[a1], "⌘Z took the cell back")
        try pressUndo(centre.window, redo: true)
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table[a1]?.content, .value(.number(42)), "⇧⌘Z put it back")
    }

    /// **Esc with nothing to cancel does nothing**: an open edit is
    /// cancelled; a second Esc leaves the grid mounted, holding the figure,
    /// with the keys.
    func test_escWithNothingToCancelDoesNothing() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        let b2 = cell(c, 2, 2)
        typeOpen(centre, c, b2, "4")
        centre.window.sendEvent(key(centre.window, "\u{1b}", code: 53))
        XCTAssertNil(c.gridView.editingCell, "Esc cancelled the open edit")
        XCTAssertNil(c.host.state.table[b2])
        centre.window.sendEvent(key(centre.window, "\u{1b}", code: 53))
        centre.window.sendEvent(key(centre.window, "\u{1b}", code: 53))
        XCTAssertTrue(centre.window.firstResponder === c.gridView, "the grid keeps the keys")
        XCTAssertTrue(Self.gridView(in: centre.window.contentView) === c.gridView, "still mounted")
        XCTAssertNotNil(windows.inPlaceHolds[c.figureId], "still holding the figure")
    }

    // MARK: - Leaving

    /// **Leaving the subject mid-edit commits**: the open edit is written,
    /// the hold goes, Format ▸ Table stands down, and no step is left on any
    /// stack — and the next grid on the figure begins after the write.
    func test_leavingTheSubjectMidEditCommits_andReleasesTheFigure() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        let figureId = c.figureId
        let b3 = cell(c, 2, 3)
        typeOpen(centre, c, b3, "5")

        centre.box.figureId = nil
        let released = await RunLoopPump.until(deadline: 5) { windows.inPlaceHolds[figureId] == nil }
        XCTAssertTrue(released, "leaving the subject lets the figure go")
        XCTAssertFalse(centre.presence.holdsTheKeys, "Format ▸ Table stands down")
        XCTAssertNil(Self.gridView(in: centre.window.contentView), "the grid unmounted")
        let landed = await windows.settle(within: .seconds(5))
        XCTAssertTrue(landed, "the visit's writes are tracked for the project's close")
        await windows.visitEnded(figureId)
        XCTAssertEqual(c.host.state.table[b3]?.content, .value(.number(5)), "the open edit was committed")
        XCTAssertFalse(centre.window.undoManager?.canUndo ?? false, "no text step")

        // The editor may expand it now.
        XCTAssertTrue(m.coordinator.expandFigureGrid(lineAt: location(m, "![Cash](")))
        XCTAssertNotNil(m.coordinator.figureGrid, "the figure is free for another grid")
    }

    /// **Closing the project window ends the visit as a figure window's
    /// close does**: the open edit is committed and tracked for the
    /// project's close.
    func test_closingTheWindowCommitsTheOpenEdit() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        let a2 = cell(c, 1, 2)
        typeOpen(centre, c, a2, "8")
        centre.window.close()
        XCTAssertNil(windows.inPlaceHolds[c.figureId], "the close let the figure go at once")
        let landed = await windows.settle(within: .seconds(5))
        XCTAssertTrue(landed)
        XCTAssertEqual(c.host.state.table[a2]?.content, .value(.number(8)))
    }

    // MARK: - Review Focus 1

    /// **Review Focus 1, a send from the tree**: `foldGrids(on:)` — what the
    /// row's Send to Research awaits first — folds the centre's grid with no
    /// write, and the figure is free before the park.
    func test_reviewFocus1_aSendFromTheTreeFoldsTheCentreWithoutAWrite() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        var appended = 0
        DocumentStore.figureHostAppendedForTesting = { _ in appended += 1 }

        await windows.foldGrids(on: c.figureId)
        XCTAssertNil(windows.inPlaceHolds[c.figureId], "the centre let the figure go")
        XCTAssertFalse(centre.presence.holdsTheKeys)
        XCTAssertEqual(appended, 0, "folding the centre wrote nothing")
        let unmounted = await RunLoopPump.until(deadline: 5) { Self.gridView(in: centre.window.contentView) == nil }
        XCTAssertTrue(unmounted, "the grid is gone from the centre")
    }

    /// **Review Focus 1, a park from elsewhere** (another Mac's send arrives):
    /// the grid turns read-only with the parked reason at the card edge, and
    /// the subject leaving — the repair to the project row — unmounts it
    /// without a write.
    func test_reviewFocus1_aParkElsewhereTurnsTheCentreReadOnly_andLeavingWritesNothing() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        _ = try await m.store.sendToResearch(figureId: c.figureId, scope: .shared)
        let parked = await RunLoopPump.until(deadline: 5) { c.mode == .readOnly(.parked) }
        XCTAssertTrue(parked, "the parked reason: \(c.mode)")
        XCTAssertEqual(c.bars.reasonMessage, "This table is in Research.")

        var appended = 0
        DocumentStore.figureHostAppendedForTesting = { _ in appended += 1 }
        centre.box.figureId = nil
        let released = await RunLoopPump.until(deadline: 5) { windows.inPlaceHolds[c.figureId] == nil }
        XCTAssertTrue(released)
        _ = await windows.settle(within: .seconds(5))
        XCTAssertEqual(appended, 0, "unmounting wrote nothing")
    }

    // MARK: - Review Focus 2: one grid per host

    /// **The centre first**: the same figure's card in a document does not
    /// expand — it says the figure is being edited in another window and
    /// brings the centre's grid front with the keys.
    func test_reviewFocus2_theCentreHoldsIt_aCardInTheTextFocusesTheCentre() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        XCTAssertEqual(windows.heldElsewhere(c.figureId, besides: nil), .anotherWindow,
                       "a card says \(FigureWindows.Elsewhere.anotherWindow.cardLabel)")
        XCTAssertFalse(centre.window.firstResponder === c.gridView, "premise: the keys are elsewhere")

        XCTAssertTrue(m.coordinator.expandFigureGrid(lineAt: location(m, "![Cash](")))
        XCTAssertNil(m.coordinator.figureGrid, "no second grid on the figure")
        XCTAssertTrue(centre.window.firstResponder === c.gridView, "the centre's grid has the keys")
    }

    /// **The text first**: the centre opens no second grid — it says where
    /// the figure is being edited and brings that grid front; when the text
    /// folds it, the centre takes the figure, after that visit's writes.
    func test_reviewFocus2_theTextHoldsIt_theCentreFocusesTheTextsGrid_thenTakesItWhenLetGo() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        XCTAssertTrue(m.coordinator.expandFigureGrid(lineAt: location(m, "![Cash](")))
        let inPlace = try await opened(m)
        let inPlaceGrid = try XCTUnwrap(inPlace.controller?.gridView)
        m.window.makeFirstResponder(nil)   // the keys elsewhere, not the text (which would fold it)
        XCTAssertNotNil(m.coordinator.figureGrid, "premise: still expanded")
        XCTAssertFalse(m.window.firstResponder === inPlaceGrid, "premise: the grid does not have the keys")
        let figureId = inPlace.figureId

        let centre = try centre(m, windows: windows)
        let focused = await RunLoopPump.until(deadline: 5) { m.window.firstResponder === inPlaceGrid }
        XCTAssertTrue(focused, "the centre brought the text's grid front")
        XCTAssertNil(Self.gridView(in: centre.window.contentView), "no second grid")
        XCTAssertEqual(windows.inPlaceHolds[figureId], inPlace.hold, "the text still holds it")
        XCTAssertFalse(centre.presence.holdsTheKeys)

        m.coordinator.foldFigureGrid(commit: true)
        let c = try await mounted(centre)
        XCTAssertNotNil(windows.inPlaceHolds[figureId], "the centre holds it now")
        XCTAssertNotEqual(windows.inPlaceHolds[figureId], inPlace.hold)
        XCTAssertEqual(c.figureId, figureId)
    }

    /// **I3: a figure window opening takes the figure from the centre
    /// before its own grid opens** — as `FigureWindow.seat()` does it,
    /// `opened` then a real `FigureWindowGrid.open`, in one turn — while the
    /// centre has an edit open whose write is slow to land: the centre's
    /// visit ends and its hold goes synchronously, the window's grid begins
    /// only after that write, the edit lands once, and there is never a
    /// second controller mounted beside the first. The window's close gives
    /// the figure back.
    func test_aFigureWindowOpeningTakesTheFigureFromTheCentreBeforeItsGridOpens() async throws {
        let m = try await mount()
        let ds = try XCTUnwrap(m.store.documentStore)
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        let b2 = cell(c, 2, 2)
        typeOpen(centre, c, b2, "5")
        var appended = 0
        DocumentStore.figureHostAppendedForTesting = { _ in appended += 1 }
        FigureGridController.writeTurnForTesting = { try? await Task.sleep(for: .milliseconds(300)) }
        defer { FigureGridController.writeTurnForTesting = nil }

        let windowGrid = FigureWindowGrid()
        let registration = windows.opened(c.figureId, close: {})
        XCTAssertNil(windows.inPlaceHolds[c.figureId], "the centre let the figure go before the window's grid opens")
        XCTAssertTrue(c.isFolded, "the centre's grid is off screen")
        windowGrid.open(figureId: c.figureId, store: ds, projectStore: m.store, windows: windows, close: {})
        await windowGrid.opening?.value
        let w = try XCTUnwrap(windowGrid.controller, windowGrid.container.message)
        XCTAssertEqual(w.host.state.table[b2]?.content, .value(.number(5)),
                       "the window's grid opened after the centre's write landed")
        XCTAssertEqual(appended, 1, "the edit landed once")
        XCTAssertNil(Self.gridView(in: centre.window.contentView), "one grid on the host")

        windowGrid.finish()
        await windowGrid.finishing?.value
        windows.closed(registration)
        let back = try await mounted(centre)
        XCTAssertNotNil(windows.inPlaceHolds[back.figureId], "the centre takes it again")
    }

    /// **A window asked for that never comes** leaves the centre saying
    /// nothing for ever: once the opening grace lapses, it takes the figure.
    func test_aWindowThatNeverComesGivesTheFigureBackToTheCentre() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let figureId = try XCTUnwrap(m.figure?.id)
        windows.handOff(figureId, .init(number: "—", caption: "", piece: nil, typography: .defaults))
        let centre = try centre(m, windows: windows)
        XCTAssertEqual(windows.heldElsewhere(figureId, besides: nil), .window, "premise: a window is opening")
        let taken = await RunLoopPump.until(deadline: TimeInterval(FigureWindows.openingGrace.components.seconds) + 3) {
            windows.inPlaceHolds[figureId] != nil
        }
        XCTAssertTrue(taken, "the centre took the figure when the window did not come")
        _ = try await mounted(centre)
    }

    /// **⌘Q** (`closeAll`, the project's last window going) ends the
    /// centre's visit too: its open edit is committed and `settle` awaits it.
    func test_closeAllEndsTheCentresVisitAndCommitsItsOpenEdit() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        let a3 = cell(c, 1, 3)
        typeOpen(centre, c, a3, "3")
        windows.closeAll()
        XCTAssertNil(windows.inPlaceHolds[c.figureId], "the centre's hold went with the close")
        let landed = await windows.settle(within: .seconds(5))
        XCTAssertTrue(landed)
        XCTAssertEqual(c.host.state.table[a3]?.content, .value(.number(3)), "the open edit was committed")
        // The centre left for good (M3): a run-loop pass later — the view's
        // holders edge has run — it has not taken the figure back against
        // the store that is closing.
        let retaken = await RunLoopPump.until(deadline: 1) { windows.inPlaceHolds[c.figureId] != nil }
        XCTAssertFalse(retaken, "the centre never re-takes the figure after closeAll")
        XCTAssertNil(Self.gridView(in: centre.window.contentView), "and draws no grid")
    }

    /// **M4: a send from outside the grid, refused, gives the centre its
    /// grid back.** `foldGrids` folds the centre before the store is asked;
    /// the store refuses; the figure is still the subject, so the centre
    /// takes it again rather than drawing nothing. A send that lands leaves
    /// it folded — the control is the tree's send test above.
    func test_aRefusedSendFromOutsideTheGridGivesTheCentreItsGridBack() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        struct Refused: Error {}
        ProjectStore.beforeSendParksForTesting = { _ in throw Refused() }
        defer { ProjectStore.beforeSendParksForTesting = nil }
        var said: String?
        let actions = FigureActions(store: m.store, figureWindows: windows, typography: .defaults,
                                    windowRefusesWrites: { false }, readThrough: { .writing },
                                    report: { said = $0 })
        let row = FigureListing.Row(figureId: c.figureId, kind: .table, name: "t", caption: "",
                                    number: FigureListing.unusedNumber, usedIn: [], referencedFrom: [],
                                    pieceOfLine: nil)
        await actions.sendToResearch(row, to: .shared)?.value
        XCTAssertNotNil(said, "premise: the send was refused")
        XCTAssertNotNil(m.store.manifest.figures?.first { $0.id == c.figureId },
                        "premise: the figure is still registered")
        let back = await RunLoopPump.until(deadline: 5) {
            windows.inPlaceHolds[c.figureId] != nil
                && (Self.gridView(in: centre.window.contentView)?.delegate as? FigureGridController) != nil
        }
        XCTAssertTrue(back, "the centre took the figure again and draws its grid")
    }

    /// **The grid's own Send to Research, refused** (plan 8b Task 2, the 8a
    /// residual): the grid folds the centre before the store is asked; the
    /// store refuses; the refusal is said and the centre — the figure still
    /// its subject — takes the figure again rather than drawing nothing. A
    /// send that lands leaves it folded (the tree's send test above).
    func test_aRefusedSendFromInsideTheGridGivesTheCentreItsGridBack() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        struct Refused: Error {}
        ProjectStore.beforeSendParksForTesting = { _ in throw Refused() }
        defer { ProjectStore.beforeSendParksForTesting = nil }
        var said: [String] = []
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let message = note.userInfo?[MaughamEvent.noticeMessageKey] as? String { said.append(message) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        c.performTableCommand(.sendTo(.shared))
        await c.settleWrites()
        XCTAssertFalse(said.isEmpty, "the refusal is said")
        XCTAssertNotNil(m.store.manifest.figures?.first { $0.id == c.figureId },
                        "premise: the figure is still registered")
        let back = await RunLoopPump.until(deadline: 5) {
            windows.inPlaceHolds[c.figureId] != nil
                && (Self.gridView(in: centre.window.contentView)?.delegate as? FigureGridController) != nil
        }
        XCTAssertTrue(back, "the centre took the figure again and draws its grid")
    }

    // MARK: - Read-only reasons

    /// A figure whose piece is in read-through opens read-only and says so;
    /// a Start or Resume flips an open grid; a view-only share is read-only.
    func test_readThroughAndAViewOnlyShareAreReadOnly() async throws {
        let m = try await mount()
        let windows = FigureWindows()
        let piece = try XCTUnwrap(m.store.manifest.figures?.first { $0.id == m.figure?.id }?.piece,
                                  "premise: the figure is its chapter's")
        let reading = ReadThroughGate(pieces: [piece], structure: m.store.manifest.structure, research: [],
                                      projectType: m.store.manifest.type, figures: m.store.manifest.figures ?? [], figureLines: [])
        let review = try centre(m, windows: windows, readThrough: reading)
        let r = try await mounted(review)
        XCTAssertEqual(r.mode.readOnlyReason?.isReadThrough, true)
        XCTAssertTrue(r.bars.reasonMessage?.contains("is in read-through") == true, "named")
        XCTAssertFalse(r.bars.nameField.isEditable)
        review.box.figureId = nil
        let released = await RunLoopPump.until(deadline: 5) { windows.inPlaceHolds[r.figureId] == nil }
        XCTAssertTrue(released, "premise: the read-only centre let the figure go")

        let author = try centre(m, windows: windows)
        let c = try await mounted(author)
        XCTAssertEqual(c.mode, .editable)
        author.box.readThrough = reading
        let flipped = await RunLoopPump.until(deadline: 5) { c.mode.readOnlyReason?.isReadThrough == true }
        XCTAssertTrue(flipped, "the figure's piece in read-through turns the open grid read-only")
        author.box.readThrough = .writing
        let back = await RunLoopPump.until(deadline: 5) { c.mode == .editable }
        XCTAssertTrue(back)
        author.box.control.shareIsReadOnly = true
        let share = await RunLoopPump.until(deadline: 5) { c.mode == .readOnly(.viewOnlyShare) }
        XCTAssertTrue(share, "a view-only share")
        XCTAssertEqual(c.bars.reasonMessage, FigureGridGate.Reason.viewOnlyShare.sentence)
    }

    /// **Review Focus 5**: a figure in a piece another author holds opens
    /// read-only, typing answered with the reason and written nowhere.
    func test_anotherPersonsPieceOpensReadOnly() async throws {
        let m = try await mount()
        try await samWritesTheChapter(m)
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        XCTAssertEqual(c.mode, .readOnly(.notYours))
        XCTAssertTrue(windows.focus(c.figureId))
        XCTAssertTrue(centre.window.firstResponder === c.gridView)
        let a1 = cell(c, 1, 1)
        c.handle(.click(a1, extend: false))
        type(centre.window, "9")
        await c.settleWrites()
        XCTAssertNil(c.host.state.table[a1], "nothing written")
        XCTAssertEqual(c.bars.reasonMessage, FigureGridGate.Reason.notYours.sentence)
    }

    // MARK: - Format ▸ Table

    /// **Format ▸ Table reaches the centre's grid** while the grid has the
    /// keys and its window is key, and not while its window is not.
    func test_formatTableReachesTheCentreGridWhileItHasTheKeysAndItsWindowIsKey() async throws {
        let m = try await mount()
        m.window.reportsKey = false
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        XCTAssertTrue(windows.focus(c.figureId))
        XCTAssertTrue(centre.window.firstResponder === c.gridView, "the grid has the keys")
        c.handle(.click(cell(c, 1, 1), extend: false))
        let rows = c.host.state.table.rows.count

        MaughamEvent.postFigureTableCommand(.insertRowBelow)
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table.rows.count, rows + 1, "the key window's centre grid took the command")
        XCTAssertTrue(c.gridUndo.canUndo, "on the grid's own stack")

        centre.window.reportsKey = false
        MaughamEvent.postFigureTableCommand(.insertRowBelow)
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table.rows.count, rows + 1, "a centre whose window is not key takes nothing")
    }

    /// **I1: keys in a text field, a Format ▸ Table chord delivered, nothing
    /// written** — the centre sits mounted while the writer types elsewhere
    /// (the tree, a rename field, a scrap), and the menu is not armed for it.
    func test_formatTableWritesNothingWhileTheKeysAreInATextField() async throws {
        let m = try await mount()
        m.window.reportsKey = false
        let windows = FigureWindows()
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        XCTAssertTrue(windows.focus(c.figureId))
        c.handle(.click(cell(c, 1, 1), extend: false))
        XCTAssertTrue(centre.presence.holdsTheKeys, "premise: armed with the keys")
        let field = NSTextField(string: "rename")
        field.frame = CGRect(x: 0, y: 0, width: 120, height: 22)
        try XCTUnwrap(centre.window.contentView).addSubview(field)
        XCTAssertTrue(centre.window.makeFirstResponder(field))
        XCTAssertFalse(centre.presence.holdsTheKeys, "the keys left the grid: the menu stands down")
        XCTAssertNil(centre.presence.menu)
        let rows = c.host.state.table.rows.count, before = c.host.state.table.cells

        MaughamEvent.postFigureTableCommand(.insertRowBelow)
        MaughamEvent.postFigureTableCommand(.fillDown)
        await c.settleWrites()
        XCTAssertEqual(c.host.state.table.rows.count, rows, "no row inserted")
        XCTAssertEqual(c.host.state.table.cells, before, "no cell written")
        XCTAssertFalse(c.gridUndo.canUndo)

        XCTAssertTrue(windows.focus(c.figureId))
        XCTAssertTrue(centre.presence.holdsTheKeys, "the keys back: armed again")
        field.removeFromSuperview()
    }

    // MARK: - The line from the listing

    /// **The bottom bar's number and caption are the window's listing's**:
    /// a figure the chapter uses shows "Table 1" and its caption, locked;
    /// the listing changing reaches the bar.
    func test_theBottomBarShowsTheListingsNumberAndCaption() async throws {
        let m = try await mount()
        let ds = try XCTUnwrap(m.store.documentStore)
        let chapter = try XCTUnwrap(m.store.manifest.structure.first)
        let path = try XCTUnwrap(chapter.path)
        try "Prose.\n\n![Cash flow](../figures/t.csv){#tbl:t}\n".write(
            to: m.store.url.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let doc = try await Document.load(url: m.store.url.appendingPathComponent(path), actor: .author,
                                          session: "s", presenter: nil)
        await doc.close()
        let index = ReferenceIndexHost()
        index.attach(.window(store: m.store, documentStore: ds))
        await index.idle()
        let listing = FigureListingModel()
        listing.refresh(index: index.index, store: m.store)
        let figureId = try XCTUnwrap(m.figure?.id)
        XCTAssertEqual(listing.row(forFigureId: figureId)?.number, "Table 1", "premise: the book uses it")

        let centre = try centre(m, windows: FigureWindows(), listing: listing)
        let c = try await mounted(centre)
        XCTAssertEqual(c.bars.numberLabel.stringValue, "Table 1")
        XCTAssertEqual(c.bars.captionField.stringValue, "Cash flow")
        XCTAssertFalse(c.bars.captionField.isEditable)
        XCTAssertTrue(c.menuState.isEnabled(.sendTo(.piece)), "the piece holding the line")

        listing.clear()
        let followed = await RunLoopPump.until(deadline: 5) { c.bars.numberLabel.stringValue == "—" }
        XCTAssertTrue(followed, "the bar follows the listing")
        index.attach(nil)
    }

    // MARK: - An image figure

    /// **An image figure shows its picture large**, read-only, with its
    /// number and name: no grid, no hold; its file resolved inside the book
    /// (a path that would leave it shows the name and number only).
    func test_anImageFigureShowsItsPictureLargeAndTakesNoGrid() async throws {
        let m = try await mount()
        let png = temp.url.appendingPathComponent("photo.png")
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); image.unlockFocus()
        let data = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        try data.write(to: png)
        let record = try await m.store.createImageFigure(fromURL: png, piece: nil)
        // #157 G4: the picture is the one the op log names, never the record's path.
        let ds = try XCTUnwrap(m.store.documentStore)
        var elsewhere = record
        elsewhere.path = "research/elsewhere.png"
        // The registry names another file; the op log still names the picture.
        let slot = try XCTUnwrap(m.store.manifest.figures?.firstIndex { $0.id == record.id })
        m.store.manifest.figures?[slot].path = elsewhere.path
        let resolved = await ds.figureImageFile(record.id)
        let url = try XCTUnwrap(resolved)
        XCTAssertEqual(url.pathComponents.suffix(2).last, record.path.split(separator: "/").last.map(String.init),
                       "the op log's file, not research/elsewhere.png")
        // A picture changed from another device lands as a stream change on a
        // figure nobody has open: the figure pass bumps `figureRevision`, so
        // the subject's task asks again.
        let before = ds.figureRevision
        ds.figureStreamChanged(record.id)
        await ds.flushFigureChangesForTesting()
        XCTAssertGreaterThan(ds.figureRevision, before, "a merged picture change reaches the subject")
        XCTAssertEqual(url.pathComponents.suffix(2).first, "figures")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the figure's own file")
        XCTAssertEqual(FigureSubjectSurface.shows(record, hasFigureWindows: true, pictureURL: url),
                       .image(url), "an image shows its picture")
        XCTAssertEqual(FigureSubjectSurface.shows(elsewhere, hasFigureWindows: true, pictureURL: url),
                       .image(url), "whatever the record's path says")
        XCTAssertEqual(FigureSubjectSurface.shows(record, hasFigureWindows: true, pictureURL: nil),
                       .nameAndNumber, "no resolved picture shows the name and number")
        var later = record
        later.kind = .unknown("chart")
        XCTAssertEqual(FigureSubjectSurface.shows(later, hasFigureWindows: true, pictureURL: url),
                       .nameAndNumber, "a kind from a later build keeps the name and number")
        XCTAssertEqual(FigureSubjectSurface.shows(m.figure, hasFigureWindows: true, pictureURL: nil), .grid)
        let none = await ds.figureImageFile(try XCTUnwrap(m.figure?.id))
        XCTAssertNil(none, "a table figure has no picture")

        let windows = FigureWindows()
        let centre = try centre(m, windows: windows, figureId: record.id)
        let host = try XCTUnwrap(centre.window.contentView)
        let drawn = await RunLoopPump.until(deadline: 5) { host.fittingSize.height > 0 }
        XCTAssertTrue(drawn)
        XCTAssertNil(Self.gridView(in: host), "an image opens no grid")
        XCTAssertNil(windows.inPlaceHolds[record.id], "and holds nothing")
        XCTAssertFalse(centre.presence.holdsTheKeys)
    }

    // MARK: - Travel to a cell (report plan 9c-2 Task 7)

    /// The assistant comments on `key` of `figureId`; answers the note's id.
    private func comment(on key: CellKey, of figureId: String, in ds: DocumentStore) async throws -> String {
        let op = try FigureAnnotationOps.creation(
            kind: .comment, anchor: FigureCellAnchor(row: key.row, column: key.column),
            body: "Check this", author: AnnotationAuthor(sourceKind: .claude, displayName: "Claude"),
            stamp: .init(figureId: figureId, device: Document.loadIdentities[.assistant].deviceId))
        try await ds.addFigureAnnotation(op)
        return op.opId
    }

    /// The figure's table as its host reads it, and the note on its C2.
    private func noteOnC2(_ m: Mounted) async throws -> (figureId: String, c2: CellKey, noteId: String) {
        let ds = try XCTUnwrap(m.store.documentStore)
        let figureId = try XCTUnwrap(m.figure?.id)
        let table = try await ds.withFigureHost(figureId) { $0.state.table }
        let c2 = CellKey(row: table.rows[1], column: table.columns[2])
        return (figureId, c2, try await comment(on: c2, of: figureId, in: ds))
    }

    /// **The queue's travel lands on the cell**: with no grid on the figure
    /// a reveal answers false (the queue travels) and leaves the cell for the
    /// next grid; the centre the travel mounts selects it at its mount, and
    /// the strip shows the note. Taken once.
    func test_travel_theCentreMountSelectsThePendingCell_andTheStripShowsItsNote() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (figureId, c2, noteId) = try await noteOnC2(m)

        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: true), "no grid holds it: the caller travels")
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)

        XCTAssertEqual(c.figureGridSelection?.anchor, c2, "the mount selected the note's cell")
        XCTAssertEqual(c.stripPlan.entries.map(\.noteId), [noteId], "the strip shows the note")
        XCTAssertNil(windows.takePendingCell(figureId), "the mount took the cell")
        XCTAssertFalse(centre.window.firstResponder === c.gridView, "the centre still takes no keys at its mount")
    }

    /// **A grid already holding the figure selects without travelling**
    /// (plan ruling): the text's grid, expanded in place in another window,
    /// comes front with the keys and selects the cell; the reveal answers
    /// true, so the queue moves no subject, and nothing is left pending.
    func test_travel_aGridElsewhereIsFocusedAndSelects_withNoTravel() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (figureId, c2, noteId) = try await noteOnC2(m)
        XCTAssertTrue(m.coordinator.expandFigureGrid(lineAt: location(m, "![Cash](")))
        let inPlace = try await opened(m)
        let c = try XCTUnwrap(inPlace.controller)
        m.window.makeFirstResponder(nil)   // the keys elsewhere, not the text (which would fold it)
        XCTAssertNotEqual(c.figureGridSelection?.anchor, c2, "premise: another cell is active")
        XCTAssertTrue(c.stripPlan.entries.isEmpty, "premise: the strip shows nothing there")

        XCTAssertTrue(windows.reveal(figureId, cell: c2, pending: true), "selected where it is held: no travel")

        XCTAssertEqual(c.figureGridSelection?.anchor, c2)
        XCTAssertEqual(c.stripPlan.entries.map(\.noteId), [noteId])
        XCTAssertTrue(m.window.firstResponder === c.gridView, "the holding grid came front with the keys")
        XCTAssertTrue(m.coordinator.figureGrid === inPlace, "still the same grid")
        XCTAssertNil(windows.takePendingCell(figureId), "nothing left for a later grid")
    }

    /// The centre holding it is the grid that selects: focused, no travel.
    func test_travel_theCentreHoldingItSelectsAndTakesTheKeys() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (figureId, c2, noteId) = try await noteOnC2(m)
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)

        XCTAssertTrue(windows.reveal(figureId, cell: c2, pending: true))
        XCTAssertEqual(c.figureGridSelection?.anchor, c2)
        XCTAssertEqual(c.stripPlan.entries.map(\.noteId), [noteId])
        XCTAssertTrue(centre.window.firstResponder === c.gridView, "the centre's grid has the keys")
    }

    /// The in-place expansion takes a pending cell too; a reveal that will
    /// not travel (`pending: false`) leaves none.
    func test_travel_anInPlaceExpansionSelectsThePendingCell_andANonTravellingRevealLeavesNone() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (figureId, c2, noteId) = try await noteOnC2(m)

        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: false))
        XCTAssertNil(windows.takePendingCell(figureId), "nothing waits when the caller does not travel")

        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: true))
        XCTAssertTrue(m.coordinator.expandFigureGrid(lineAt: location(m, "![Cash](")))
        let expansion = try await opened(m)
        let c = try XCTUnwrap(expansion.controller)
        XCTAssertEqual(c.figureGridSelection?.anchor, c2, "the expansion selected the note's cell")
        XCTAssertEqual(c.stripPlan.entries.map(\.noteId), [noteId])
        XCTAssertNil(windows.takePendingCell(figureId))
    }

    /// The notices posted while `body` runs.
    private func notices(during body: () async throws -> Void) async rethrows -> [String] {
        var seen: [String] = []
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let message = note.userInfo?[MaughamEvent.noticeMessageKey] as? String { seen.append(message) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try await body()
        return seen
    }

    /// **A stale cell never selects in a later visit** (fix round 1, I2;
    /// final review I2): one slot, replaced or cleared by the next reveal,
    /// cleared by `closeAll`, and dropped when the travel mounts no grid —
    /// here its visit closes before the grid comes — so an unrelated
    /// expansion later selects nothing. No clock is involved.
    func test_travel_aStaleCellIsNeverSelectedByALaterGrid() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (figureId, c2, _) = try await noteOnC2(m)

        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: true))
        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: false))
        XCTAssertNil(windows.takePendingCell(figureId), "the next reveal cleared the slot")

        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: true))
        XCTAssertNil(windows.takePendingCell("fig-other"), "another figure's mount takes nothing")
        windows.closeAll()
        XCTAssertNil(windows.takePendingCell(figureId), "the project's close cleared it")

        // The travel's visit closes before its grid comes: no grid, no cell.
        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: true))
        let ds = try XCTUnwrap(m.store.documentStore)
        let travel = FigureWindowGrid()
        travel.open(figureId: figureId, store: ds, projectStore: m.store, windows: windows, close: {})
        travel.finish()
        await travel.opening?.value
        XCTAssertNil(travel.controller, "premise: the travel mounted no grid")
        XCTAssertFalse(windows.hasPendingCell, "the travel that mounted nothing dropped its cell")

        XCTAssertTrue(m.coordinator.expandFigureGrid(lineAt: location(m, "![Cash](")))
        let expansion = try await opened(m)
        let c = try XCTUnwrap(expansion.controller)
        XCTAssertNotEqual(c.figureGridSelection?.anchor, c2, "a stale cell selects nothing in a later visit")
    }

    /// **A travel whose load fails drops its cell** (final review I2): the
    /// window says the table could not be opened, and nothing waits. The
    /// load fails because the op log's folder cannot be listed (RULING-54:
    /// unreadable is never empty) — the figure is not open in the store yet.
    func test_travel_aFailedOpeningDropsTheCell() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (_, c2, _) = try await noteOnC2(m)
        let ds = try XCTUnwrap(m.store.documentStore)
        let gone = "fig-gone"
        let ops = m.store.url.appendingPathComponent(".maugham/ops", isDirectory: true)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ops.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ops.path) }

        XCTAssertFalse(windows.reveal(gone, cell: c2, pending: true))
        let travel = FigureWindowGrid()
        travel.open(figureId: gone, store: ds, projectStore: m.store, windows: windows, close: {})
        await travel.opening?.value
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ops.path)
        XCTAssertNil(travel.controller, "premise: no grid opened")
        XCTAssertNotNil(travel.container.message, "premise: the failure is said")
        XCTAssertFalse(windows.hasPendingCell, "the failed travel dropped its cell")
        travel.finish()
    }

    /// **A travel to a subject with no grid drops its cell** (final review
    /// I2): the centre shows the figure's name and number (no table record),
    /// so no grid will ever take the cell.
    func test_travel_aSubjectWithNoGridDropsTheCell() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (_, c2, _) = try await noteOnC2(m)
        let gone = "fig-gone"

        XCTAssertFalse(windows.reveal(gone, cell: c2, pending: true))
        XCTAssertTrue(windows.hasPendingCell, "premise: the cell waits")
        _ = try centre(m, windows: windows, figureId: gone)
        let dropped = await RunLoopPump.until(deadline: 5) { !windows.hasPendingCell }
        XCTAssertTrue(dropped, "the subject with no grid dropped the cell")
    }

    /// **A slow load still selects** (final review I2): the cell waits with
    /// no clock, so a grid that mounts long after the travel — past the two
    /// seconds the slot once lapsed after — still selects it.
    func test_travel_aSlowLoadStillSelectsTheCell() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (figureId, c2, _) = try await noteOnC2(m)

        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: true))
        try await Task.sleep(for: .milliseconds(2_200))
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        XCTAssertEqual(c.figureGridSelection?.anchor, c2, "a slow mount still selects the note's cell")
        XCTAssertFalse(windows.hasPendingCell)
    }

    /// **A figure window holding it selects there** (`FigureWindowGrid`'s
    /// registration): focused, no travel; and a window's mount takes a
    /// pending cell as the centre's does.
    func test_travel_aFigureWindowHoldingItIsFocusedAndSelects_andItsMountTakesAPendingCell() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let ds = try XCTUnwrap(m.store.documentStore)
        let (figureId, c2, noteId) = try await noteOnC2(m)

        XCTAssertFalse(windows.reveal(figureId, cell: c2, pending: true))
        let windowGrid = FigureWindowGrid()
        var focused = 0
        let registration = windows.opened(figureId, focus: { focused += 1 },
                                          grid: { [weak windowGrid] in windowGrid?.controller }, close: {})
        windowGrid.open(figureId: figureId, store: ds, projectStore: m.store, windows: windows, close: {})
        await windowGrid.opening?.value
        let w = try XCTUnwrap(windowGrid.controller, windowGrid.container.message)
        XCTAssertEqual(w.figureGridSelection?.anchor, c2, "the window's mount selected the pending cell")
        XCTAssertEqual(w.stripPlan.entries.map(\.noteId), [noteId])

        let table = w.host.state.table
        let a1 = CellKey(row: table.rows[0], column: table.columns[0])
        XCTAssertTrue(windows.reveal(figureId, cell: a1, pending: true), "held by the window: no travel")
        XCTAssertEqual(w.figureGridSelection?.anchor, a1)
        XCTAssertEqual(focused, 1, "the window came front")
        XCTAssertNil(windows.takePendingCell(figureId))

        windowGrid.finish()
        await windowGrid.finishing?.value
        windows.closed(registration)
    }

    /// **A cell the held grid cannot select is said** (fix round 1): the
    /// reveal still answers true (no travel), nothing moves, and the writer
    /// reads why.
    func test_travel_aCellTheGridCannotSelectIsSaid() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (figureId, c2, _) = try await noteOnC2(m)
        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        XCTAssertTrue(windows.reveal(figureId, cell: c2, pending: true))

        let gone = CellKey(row: RowID("rzzzzzzz"), column: c2.column)
        let said = try await notices {
            XCTAssertTrue(windows.reveal(figureId, cell: gone, pending: true), "held: still no travel")
        }
        XCTAssertEqual(said, [FigureGridController.SelectRefusal.noSuchCell.sentence])
        XCTAssertEqual(said.first, "The note\u{2019}s cell is no longer in the table.")
        XCTAssertEqual(c.figureGridSelection?.anchor, c2, "nothing moved")
    }

    /// **The inspector's note line is a button to its cell** when the note
    /// is on a live cell, and its press selects there with nothing left
    /// pending — it travels nowhere.
    func test_travel_theInspectorsNoteLineLeadsToItsCell_andLeavesNothingPending() async throws {
        let windows = FigureWindows()
        let m = try await mount(windows: windows)
        let (figureId, c2, noteId) = try await noteOnC2(m)
        let ds = try XCTUnwrap(m.store.documentStore)
        let note = try await ds.withFigureHost(figureId) { host in
            host.annotations().first { $0.id == noteId }
        }
        XCTAssertEqual(FigureInspector.linkedCell(of: try XCTUnwrap(note)), c2, "the line is a button")
        XCTAssertEqual(FigureInspector.showsTheCell, "Select its cell in the table")

        XCTAssertFalse(FigureInspector.showCell(c2, of: figureId, in: windows), "no grid open")
        XCTAssertNil(windows.takePendingCell(figureId), "the inspector leaves nothing pending")

        let centre = try centre(m, windows: windows)
        let c = try await mounted(centre)
        XCTAssertTrue(FigureInspector.showCell(c2, of: figureId, in: windows))
        XCTAssertEqual(c.figureGridSelection?.anchor, c2)
    }
}
