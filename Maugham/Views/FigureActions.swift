import SwiftUI
import AppKit
import MaughamCore

/// **What can be done to a figure from outside its grid** (report plan 8a
/// Tasks 4 and 7): the ONE helper the tree row's context menu and the figure
/// inspector both call, so the two never drift — Open in Window, Send to
/// Research, Rename, and the inspector's Import from CSV and Refresh from
/// Research. A failure reaches `report` (the tree's alert, the inspector's
/// line).
///
/// - **Who may write** is the posture's one door (tripwires 47, 51:
///   `.editFigure`), the window's own refusal (`windowRefusesWrites`: a
///   view-only share) and the figure's read-through (`readThrough`, the
///   gate's one rule for a figure's pieces): any one offers Open in Window
///   alone (Review Focus 5). Read-through refuses only the figure's own
///   writes; making a figure from Research is creation, refused by nothing.
/// - **Import and Refresh act through the grid open on the figure**
///   (`FigureWindows.gridController(on:)`) — the centre's, an editor's in
///   place, or a figure window's — so their writes are that grid's own
///   steps, one ⌘Z each on its stack. With no grid open neither is offered:
///   nothing is written, so there is no ⌘Z to answer for. **This window's
///   grid only** (final review M7): a grid open in another window is not
///   acted through from here — that window comes front and the line says
///   to do it there, so its refusal and its stack are where the writer is.
@MainActor
struct FigureActions {
    let store: ProjectStore
    let figureWindows: FigureWindows?
    /// The editor's typography, handed to a window this opens.
    let typography: TypographySettings
    /// Whether the window refuses figure writes — a view-only share — asked
    /// when a menu is built.
    let windowRefusesWrites: () -> Bool
    /// The window's read-through gate, asked when a menu is built
    /// (`refusesWrites(to:)`).
    let readThrough: () -> ReadThroughGate
    let report: (String) -> Void
    /// The window this helper acts for (the inspector's project window); nil
    /// takes the grid wherever it is open.
    var window: NSWindow? = nil
    /// Where a success with something to say goes (*Use in Document*'s cells
    /// kept as text) — not an error; nil sends it to `report`.
    var notice: ((String) -> Void)? = nil

    // MARK: Who may write

    /// **Does this window refuse writes to this figure?** A view-only share,
    /// or one of the figure's pieces in read-through
    /// (`ReadThroughGate.refusesEdits(.figure(id))`) — what the centre grid
    /// opens read-only for (`FigureSubjectSurface`). ONE answer for the
    /// tree's row (`FigureSectionVerbs`), the inspector and what is pulled up.
    func refusesWrites(to figureId: String) -> Bool {
        windowRefusesWrites() || readThrough().refusesEdits(.figure(figureId))
    }

    /// **Which piece's read-through refuses this figure**, named
    /// (`ReadThroughGate.refusal`) — what every refusing surface says.
    func readThroughRefusal(of figureId: String) -> ReadThroughRefusal? {
        readThrough().refusal(.figure(figureId))
    }

    /// The posture's one door and the window's refusal: Send to Research,
    /// Rename and Import are offered only when this answers true.
    func mayEdit(_ figureId: String) -> Bool {
        Self.mayEdit(windowRefusesWrites: refusesWrites(to: figureId),
                     posture: store.documentStore?.posture(forDocId: figureId))
    }

    /// The same answer, pure: the window's refusal (the share, read-through)
    /// AND the posture's door — neither can stand in for the other, and no
    /// posture (no session) refuses.
    static func mayEdit(windowRefusesWrites: Bool, posture: Posture?) -> Bool {
        guard !windowRefusesWrites else { return false }
        return posture?.allows(.editFigure) ?? false
    }

    /// The piece holding the figure's line, else the piece it was made in.
    func piece(of row: FigureListing.Row) -> String? {
        row.pieceOfLine ?? store.manifest.figures?.first { $0.id == row.figureId }?.piece
    }

    /// Where Send to Research may put the figure: the piece's Research when
    /// there is a piece, and Shared.
    func sendDestinations(for row: FigureListing.Row) -> [FigureResearchDestination] {
        piece(of: row) == nil ? [.shared] : [.piece, .shared]
    }

    /// A scope's title, in the project's word for the row's piece.
    func sendTitle(_ destination: FigureResearchDestination, for row: FigureListing.Row) -> String {
        destination.title(PieceNoun.of(piece(of: row).flatMap { TreeWalk.find(id: $0, in: store.manifest.structure) },
                                       in: store.manifest))
    }

    // MARK: The verbs

    /// **Open in Window**: a window already open on the figure, or an
    /// editor's grid in place, comes front; else a window opens on it, handed
    /// the number and caption the listing gives — and the centre's hold,
    /// which gives way to a window, yields at once (plan 8a Task 6).
    func openInWindow(_ row: FigureListing.Row) {
        if let windows = figureWindows {
            if windows.focus(row.figureId, passingOverAYieldingHold: true) { return }
            windows.handOff(row.figureId, .init(number: row.number, caption: row.caption,
                                                piece: piece(of: row), typography: typography))
        }
        MaughamEvent.postOpenFigureWindow(figureId: row.figureId)
    }

    /// **Send to Research** (R7d-7): every grid on the figure folds and its
    /// writes land, then the park, which removes the figure's line from its
    /// piece. Not undoable (ruling P-8); a refusal is reported, and the
    /// centre's grid, folded for it, takes the figure again
    /// (`FigureWindows.sendRefused`). Answers the
    /// work, which a test awaits; nil when the piece destination has no piece.
    @discardableResult
    func sendToResearch(_ row: FigureListing.Row,
                        to destination: FigureResearchDestination) -> Task<Void, Never>? {
        let scope: ResearchScope
        switch destination {
        case .piece:
            guard let piece = piece(of: row) else { return nil }
            scope = .document(piece)
        case .shared:
            scope = .shared
        }
        return park(row.figureId, scope: scope, then: nil)
    }

    /// **Send to Research by a drop** (report plan 8b Task 5): into `scope`,
    /// then — when the drop named a group — into `group` through the typed
    /// mover. A move that fails leaves the copy at the scope's root and says
    /// so, calling the figure `called` and the group `groupTitle` — its title
    /// at the drop, since a group that has gone has none to look up.
    @discardableResult
    func sendToResearch(figureId: String, scope: ResearchScope, intoGroup group: String?,
                        groupTitle: String?, called: String) -> Task<Void, Never> {
        let store = store
        return park(figureId, scope: scope, then: group.map { group in { copy in
            do { try await store.moveResearchItems(ids: [copy.id], to: .group(group)) } catch {
                let title = TreeWalk.find(id: group, in: store.manifest.research)?.title
                    ?? groupTitle ?? "its group"
                throw FigureGroupMoveFailed(called: called, group: title,
                                            reason: error.localizedDescription)
            }
        } })
    }

    /// The send itself: every grid on the figure folds, then the park; a
    /// refusal brings a folded grid back. `then` follows a park that landed.
    private func park(_ figureId: String, scope: ResearchScope,
                      then: (@MainActor (ResearchItem) async throws -> Void)?) -> Task<Void, Never> {
        let windows = figureWindows, store = store
        return run {
            await windows?.foldGrids(on: figureId)
            let copy: ResearchItem
            do { copy = try await store.sendToResearch(figureId: figureId, scope: scope) } catch {
                // Refused: the figure stays, and a grid folded for it comes back.
                windows?.sendRefused(figureId)
                throw error
            }
            try await then?(copy)
        }
    }

    /// The figure reached Research, but not the group it was dropped on.
    struct FigureGroupMoveFailed: LocalizedError {
        let called: String, group: String, reason: String
        var errorDescription: String? {
            "\(called) is in Research, but it couldn’t go into “\(group)”, so it is at the top: \(reason)"
        }
    }

    /// Rename the figure (its registry name; formulas follow — the store's
    /// verb, which refuses a name another figure has). A refusal is reported.
    @discardableResult
    func rename(_ figureId: String, to name: String) -> Task<Void, Never> {
        let store = store
        return run { _ = try await store.renameFigure(id: figureId, to: name) }
    }

    /// The grid open on the figure, whose stack Import and Refresh write on.
    func openGrid(_ figureId: String) -> FigureGridController? {
        figureWindows?.gridController(on: figureId)
    }

    /// Whether a grid's visit is open on the figure — observed
    /// (`FigureWindows.hasGrid`), so a view offering Import or Refresh is
    /// redrawn when the grid mounts or goes.
    func hasGrid(_ figureId: String) -> Bool {
        figureWindows?.hasGrid(on: figureId) ?? false
    }

    /// The line said where Import or Refresh has no grid to act through.
    static let openTheTableFirst = "Open the table to import or refresh it."
    /// The line said where the figure's grid is open in another window.
    static let openInThatWindow = "The table is open in another window: import or refresh it there."
    /// Under a changed snapshot's verbs, where only Refresh needs the grid
    /// (Keep writes no cell, final review M5): none open, or another window's.
    static let openTheTableToRefresh = "Open the table to refresh it."
    static let refreshInThatWindow = "The table is open in another window: refresh it there."

    /// **Where the grid open on a figure is**, seen from `window`: here
    /// (this window's — the centre's, an editor's in place, or any grid when
    /// the helper has no window), in another window, or nowhere. Observed,
    /// as `hasGrid` is.
    enum GridReach: Equatable { case here, inAnotherWindow, none }

    func gridReach(_ figureId: String) -> GridReach {
        guard let grid = openGrid(figureId) else { return .none }
        guard let window, let gridWindow = grid.gridView.window, gridWindow !== window else { return .here }
        return .inAnotherWindow
    }

    /// This window's grid on the figure; elsewhere, that window comes front
    /// and the line says so; nowhere, the line says to open it when
    /// `sayingNone`. Nil unless here.
    private func gridHere(_ figureId: String, sayingNone: Bool) -> FigureGridController? {
        switch gridReach(figureId) {
        case .here:
            return openGrid(figureId)
        case .inAnotherWindow:
            report(Self.openInThatWindow)
            figureWindows?.focus(figureId)
            return nil
        case .none:
            if sayingNone { report(Self.openTheTableFirst) }
            return nil
        }
    }

    /// **Import from CSV…** through this window's grid on the figure: its
    /// panel, its matching, one ⌘Z on its stack (R7d-8). Answers false — and
    /// asks nothing — with no grid open (`openTheTableFirst`) or one open in
    /// another window (`openInThatWindow`, which comes front).
    @discardableResult
    func importFromCSV(_ figureId: String) -> Bool {
        guard let grid = gridHere(figureId, sayingNone: true) else { return false }
        grid.performTableCommand(.importCSV)
        return true
    }

    /// **Refresh from Research** through this window's grid on the figure:
    /// every pin re-read, one step on that grid's stack. Nil — nothing asked —
    /// with no grid open (Compare offers no Refresh then), with the grid in
    /// another window (said as Import says it), or when the grid refused (its
    /// reason line says why).
    @discardableResult
    func refreshPins(_ figureId: String) -> Task<Void, Never>? {
        gridHere(figureId, sayingNone: false)?.refreshPinsFromResearch()
    }

    // MARK: A changed snapshot (RULING-66, #157 G1)

    /// **Refresh from Source**: the figure re-copied from the Research item
    /// it was made from (`ProjectStore.readFigureSourceToRefresh`, whose
    /// refusals name the figure as `title`). A table acts through this
    /// window's grid on it, one step on that grid's stack, as `refreshPins`
    /// does (none open: `openTheTableFirst`; another window's: that window
    /// comes front); a picture through the figure's host, on the window's
    /// stack. Answers the work, nil when nothing was asked.
    @discardableResult
    func refreshSnapshot(_ figureId: String, title: String) -> Task<Void, Never>? {
        let store = store
        let reading: @MainActor (FigureSource) async throws -> FigureSourceRead = { source in
            try await store.readFigureSourceToRefresh(source, figureTitle: title)
        }
        switch kind(of: figureId) {
        case .table?:
            return gridHere(figureId, sayingNone: true)?.refreshSnapshotFromSource(reading: reading)
        case .image?:
            let undoManager = window?.undoManager
            return run {
                let host = try await self.figureHost(figureId)
                guard let source = host.state.source else {
                    throw FigureEditInvalid(reason: "this figure was not made from a Research item")
                }
                try await host.refreshFromSource(try await reading(source), undoManager: undoManager)
            }
        case .unknown?, nil:
            return nil
        }
    }

    /// **Keep This Copy**: the writer has seen the source change and keeps
    /// the figure as it is; the "changed" mark clears until the source
    /// changes again. It records `shownHash`, the hash the card was judged
    /// against (`FigureCardCache.shownSourceHash`, nil: gone); a source
    /// that moved since is refused, named as `title`
    /// (`sourceMovedSinceShown`), and nothing is kept. Keep writes no cell,
    /// so a table needs no grid (Task 7 fix I1, the controller's ruling):
    /// this window's grid takes it when one is open here, one step on that
    /// grid's stack; otherwise — no grid, or one in another window — the
    /// figure's host does, on this window's stack, as a picture always does
    /// (final review M5: another window is neither brought front nor asked).
    @discardableResult
    func keepSnapshot(_ figureId: String, title: String, shownHash: String?) -> Task<Void, Never>? {
        let store = store
        let currentHash: @MainActor (FigureSource) async throws -> String? = { source in
            let now = await store.snapshotSourceHashNow(source)
            guard now == shownHash else { throw SourceMovedSinceShown(title: title) }
            return now
        }
        switch kind(of: figureId) {
        case .table? where gridReach(figureId) == .here:
            return openGrid(figureId)?.keepSnapshotCopy(currentHash: currentHash)
        case .table?, .image?:
            let undoManager = window?.undoManager
            return run {
                let host = try await self.figureHost(figureId)
                guard let source = host.state.source else {
                    throw FigureEditInvalid(reason: "this figure was not made from a Research item")
                }
                try await host.keepThisCopy(currentHash: try await currentHash(source), undoManager: undoManager)
            }
        case .unknown?, nil:
            return nil
        }
    }

    /// What Keep This Copy says when the source moved after it was shown.
    nonisolated static func sourceMovedSinceShown(_ title: String) -> String {
        "\u{201C}\(title)\u{201D}\u{2019}s source data changed again since it was shown, so nothing was kept. Look at it again first."
    }

    struct SourceMovedSinceShown: LocalizedError {
        let title: String
        var errorDescription: String? { FigureActions.sourceMovedSinceShown(title) }
    }

    /// The registry's kind for `figureId`.
    private func kind(of figureId: String) -> FigureKind? {
        store.manifest.figures?.first(where: { $0.id == figureId })?.kind
    }

    /// A figure's host, held open by this window
    /// (`DocumentStore.openFigure`: the open one, else one loaded and kept),
    /// so the step registered on the window's stack has a host to undo
    /// through.
    private func figureHost(_ figureId: String) async throws -> FigureDocument {
        guard let documentStore = store.documentStore else {
            throw FigureEditInvalid(reason: "a figure is changed only in a window that holds it")
        }
        return try await documentStore.openFigure(figureId: figureId)
    }

    // MARK: From Research (report plan 8b Task 4)

    /// **What a Research item offers toward the Figures section**: *Use in
    /// Document* makes a new, unused figure from it (D8b-1: Insert ▸ Existing
    /// Figure places its line); a parked figure's working copy, which this
    /// Mac may edit, reads *Bring Back to Figures* — the same store verb,
    /// which routes it (`ProjectStore.figureToBringBack`).
    enum ResearchVerb: Equatable {
        case use
        case bringBack(figureId: String)

        var title: String {
            switch self {
            case .use: return "Use in Document"
            case .bringBack: return "Bring Back to Figures"
            }
        }
    }

    /// Whether a figure can be made from `item`: a table, picture or PDF —
    /// what the row menu offers the verb on and a drop on Figures accepts.
    nonisolated static func makesAFigure(_ item: ResearchItem) -> Bool {
        item.type == .asset && [.table, .image, .pdf].contains(item.kind)
    }

    /// The verb a Research item's row menu and inspector offer, or none: only
    /// a picture, table or PDF, in a project whose manuscript holds figures,
    /// in a window that does not refuse figure writes. `returning` is the
    /// store's cached answer (`BinderTreeSectionsState.figureReturns`).
    func researchVerb(for item: ResearchItem, returning figureId: String?) -> ResearchVerb? {
        guard Self.makesAFigure(item), store.manifest.type.holdsFigures,
              !windowRefusesWrites() else { return nil }
        // Bringing a figure back rewrites it: refused, as sending it is,
        // while one of its pieces is in read-through (`bringBackRefusal`).
        if let figureId { return readThroughRefusal(of: figureId) == nil ? .bringBack(figureId: figureId) : nil }
        return .use
    }

    /// **Why Bring Back to Figures is refused** for `item`: the figure it
    /// would overwrite has a piece in read-through, named; nil otherwise.
    func bringBackRefusal(returning figureId: String?) -> String? {
        guard let figureId, let refusal = readThroughRefusal(of: figureId) else { return nil }
        return refusal.because("the figure it would bring back")
    }

    /// **Use in Document / Bring Back to Figures**: the store's verb, the
    /// figure's piece the one whose Research holds the item
    /// (`researchHomePiece`), else the whole book's. Its id goes to `reveal`;
    /// the cells the read kept as text and the late edits the copy replaced
    /// are said once (`readNotice`) through `notice`, a refusal through
    /// `report` — worded by the route the store takes
    /// (`figureToBringBack`, asked before the verb). A new figure's name
    /// avoids the figure and table labels the book already defines
    /// (`definedLabels`), so Insert ▸ Existing Figure can't place a duplicate.
    @discardableResult
    func useInDocument(_ item: ResearchItem,
                       definedLabels: @escaping @MainActor () -> Set<ManuscriptLabel> = { [] },
                       reveal: @escaping @MainActor (String) -> Void) -> Task<Void, Never> {
        let store = store, say = notice ?? report
        let piece = store.researchHomePiece(ofItemId: item.id)
        return run {
            let bringingBack = (try? await store.figureToBringBack(fromResearchItemId: item.id)) != nil
            let avoiding = Set(definedLabels().filter { $0.kind != .sec }.map(\.name))
            let result: UseInDocumentResult
            do {
                result = try await store.useInDocument(researchItemId: item.id, piece: piece, avoiding: avoiding)
            } catch is FigureEditRefused {
                throw ResearchUseRefused(bringingBack: bringingBack)
            }
            reveal(result.record.id)
            if let notice = Self.readNotice(result) { say(notice) }
        }
    }

    /// What *Use in Document* says after it made or brought back a figure:
    /// the formulas the read kept as text, and the cells the copy's change
    /// replaced a late edit in; nil when neither.
    static func readNotice(_ result: UseInDocumentResult) -> String? {
        var parts: [String] = []
        if let problems = FigureIngest.convertedTableProblemsMessage(result.problems) {
            parts.append(problems)
        }
        let count = result.overwritten.count
        if count > 0 {
            let cells = count == 1 ? "One cell" : "\(count) cells"
            parts.append("\(cells) edited after the table was sent to Research "
                + (count == 1 ? "was" : "were") + " replaced by the copy’s change.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The new figure's door refused (`FigureEditRefused`, whose own words
    /// are about an edit): said as what did not happen.
    struct ResearchUseRefused: LocalizedError {
        let bringingBack: Bool
        var errorDescription: String? {
            bringingBack ? "This Mac may not change this figure, so it stays in Research."
                : "This Mac may not make a figure here, so nothing was made."
        }
    }

    // MARK: Lines into Research (report plan 8b Task 9, spec §4.4)

    /// Whether *Move into Figures* is offered on `line`: its path names a
    /// Research item, the window does not refuse figure writes, and the
    /// posture lets this Mac write the line's piece (`.writeText`). The new
    /// figure's own door is the store's, asked as it makes it.
    func mayMove(_ line: FigureListing.LegacyRow) -> Bool {
        guard line.researchItemId != nil, !windowRefusesWrites(), moveRefusal(line) == nil else { return false }
        return store.documentStore?.posture(forDocId: line.docId).allows(.writeText) ?? false
    }

    /// **Why Move into Figures is refused for a piece in read-through**, named:
    /// it rewrites that piece's own line, an edit, not a sweep (ADR 0039 §4).
    func moveRefusal(_ line: FigureListing.LegacyRow) -> String? {
        readThrough().refusal(.piece(line.docId))?.because("its figure line")
    }

    /// **Move into Figures** (spec §4.4): nothing moves until the writer asks.
    ///
    /// 1. **Refused before anything is made** — with the reason, through
    ///    `report` — where the path names no Research item, the window refuses
    ///    figure writes, this Mac may not write the line's piece, the line is no
    ///    longer where it was listed (the retarget dry-run on the piece's
    ///    current text), or the line's label could not be the figure's name:
    ///    another figure already has that name, or the item is a parked
    ///    figure's working copy (which comes back under its own name) and the
    ///    line is labelled otherwise. A label is never changed under the
    ///    cross-references that point at it.
    /// 2. **The figure** — an unused, unparked figure already made from this
    ///    item that this line's own refused Move made (`refusedMove`) — or,
    ///    for a labelled line, named exactly its label — and whose name the
    ///    line can carry is taken as it is (`isUsed` answers from the
    ///    listing); a figure made with *Use in Document* is never taken;
    ///    otherwise `useInDocument` makes one, named by the line's label, or —
    ///    for an unlabelled line — by the item's title, vacant among the
    ///    figures AND the labels the book defines (`definedLabels`, plus the
    ///    piece's current text), so the label the line takes points nowhere
    ///    else. Homed as *Use in Document* homes one (`researchHomePiece`: a
    ///    figure made from shared Research is the whole book's, Denver
    ///    2026-10-30). A parked copy is brought back.
    /// 3. **The line** — `retargetFigureLine` on the line's piece: its path
    ///    becomes the figure's, and it takes `{#tbl:name}`/`{#fig:name}` when
    ///    it had no label, so Send and Rename find it. A labelled line whose
    ///    figure did not get its name (a race) is left as it is.
    ///
    /// A refused third step leaves the figure made and unused, and says so
    /// with whatever the read had to say (`LineNotMoved`); its id goes to
    /// `lineRefused`, which the caller hands back as `refusedMove` so Move
    /// again reuses it (nil once the line moved). The figure's id goes to
    /// `reveal`.
    @discardableResult
    func moveIntoFigures(_ line: FigureListing.LegacyRow,
                         isUsed: @escaping @MainActor (String) -> Bool = { _ in false },
                         definedLabels: @escaping @MainActor () -> Set<ManuscriptLabel> = { [] },
                         refusedMove: String? = nil,
                         lineRefused: @escaping @MainActor (String?) -> Void = { _ in },
                         reveal: @escaping @MainActor (String) -> Void) -> Task<Void, Never>? {
        guard let itemId = line.researchItemId,
              let item = TreeWalk.find(id: itemId, in: store.manifest.research) else {
            report(MoveIntoFiguresRefused(reason: .notInResearch).localizedDescription)
            return nil
        }
        guard !windowRefusesWrites() else {
            report(MoveIntoFiguresRefused(reason: .windowRefuses).localizedDescription)
            return nil
        }
        if let refusal = moveRefusal(line) {
            report(refusal)
            return nil
        }
        let store = store, say = notice ?? report
        let piece = TreeWalk.find(id: line.docId, in: store.manifest.structure)
        let title = piece?.title ?? line.docId
        return run {
            // The acting answer, settled — the menu asked the drawn one.
            guard let piecePath = piece?.path, let documentStore = store.documentStore,
                  await documentStore.settledPosture(forDocId: line.docId).allows(.writeText) else {
                throw MoveIntoFiguresRefused(reason: .pieceNotWritable(title))
            }
            // The line as the retarget will find it, before anything is made.
            guard let pieceLabels = store.labelsIfFigureLineStands(
                piece: line.docId, path: piecePath, lineIndex: line.lineIndex, oldPath: line.path) else {
                throw FigureLineRetargetRefused(reason: .lineNotFound)
            }
            let defined = definedLabels().union(pieceLabels)
            // The label kind a line without one will take: a table's file is a `.csv`.
            let newKind = line.label?.kind ?? (item.kind == .table ? .tbl : .fig)
            func isDefined(_ name: String) -> Bool {
                defined.contains { $0.kind == newKind && $0.name.lowercased() == name.lowercased() }
            }
            @MainActor func record(_ id: String) -> FigureRecord? { store.manifest.figures?.first { $0.id == id } }

            // A retry: the unused figure this line's own refused Move made
            // (`refusedMove`), or — a labelled line — the unused figure from
            // this item named exactly its label. Never any other figure made
            // from the item: one made with Use in Document is the writer's.
            let made = await documentStore.figuresMade(fromResearchItem: item.id).filter { !isUsed($0) }
            let reused = made.compactMap(record).first { candidate in
                if let label = line.label { return candidate.name == label.name }
                return candidate.id == refusedMove && !isDefined(candidate.name)
            }
            let figure: FigureRecord
            var readNotice: String?
            if let reused {
                figure = reused
            } else {
                let returning = try? await store.figureToBringBack(fromResearchItemId: item.id)
                let name: String
                if let returning {
                    let returningName = record(returning)?.name ?? returning
                    if let label = line.label?.name, returningName != label {
                        throw MoveIntoFiguresRefused(reason: .labelIsNotTheFigures(label: label, figure: returningName))
                    }
                    if line.label == nil, isDefined(returningName) {
                        throw MoveIntoFiguresRefused(reason: .labelTaken("\(newKind.rawValue):\(returningName)"))
                    }
                    name = returningName
                } else {
                    let kind: FigureKind = item.kind == .table ? .table : .image
                    if let label = line.label?.name {
                        guard store.vacantFigureName(basedOn: label, kind: kind) == label else {
                            throw MoveIntoFiguresRefused(reason: .nameTaken(label))
                        }
                        name = label
                    } else {
                        name = store.vacantFigureName(
                            basedOn: ProjectStore.labelSafeFigureName(nil, title: item.title), kind: kind,
                            alsoTaken: isDefined)
                    }
                }
                let result: UseInDocumentResult
                do {
                    result = try await store.useInDocument(researchItemId: item.id,
                                                           piece: store.researchHomePiece(ofItemId: item.id),
                                                           name: name)
                } catch is FigureEditRefused {
                    throw ResearchUseRefused(bringingBack: returning != nil)
                }
                figure = result.record
                readNotice = Self.readNotice(result)
            }
            reveal(figure.id)
            if let label = line.label, figure.name != label.name {
                // Another figure took the name between the check and the make:
                // the line's label stays under its cross-references.
                lineRefused(figure.id)
                throw LineNotMoved(name: figure.name, reason: LineNotMoved.labelNotTheName(label.name),
                                   notice: readNotice)
            }
            let newPath = FigureIngest.relativePath(fromDocument: piecePath, toResearch: figure.path)
            do {
                try await store.retargetFigureLine(
                    piece: line.docId, lineIndex: line.lineIndex, oldPath: line.path, newPath: newPath,
                    label: ManuscriptLabel(reference: "\(newKind.rawValue):\(figure.name)"))
            } catch {
                lineRefused(figure.id)
                throw LineNotMoved(name: figure.name, reason: error.localizedDescription, notice: readNotice)
            }
            lineRefused(nil)
            if let readNotice { say(readNotice) }
        }
    }

    /// *Move into Figures* refused before anything was made.
    struct MoveIntoFiguresRefused: LocalizedError, Equatable {
        enum Reason: Equatable {
            case notInResearch
            case windowRefuses
            case pieceNotWritable(String)
            /// Another figure has the line's label name.
            case nameTaken(String)
            /// The item is a parked figure's copy, named otherwise.
            case labelIsNotTheFigures(label: String, figure: String)
            /// The label an unlabelled line would take is another line's.
            case labelTaken(String)
        }
        let reason: Reason

        var errorDescription: String? {
            switch reason {
            case .notInResearch:
                return "The file isn\u{2019}t in Research, so it can\u{2019}t move into Figures."
            case .windowRefuses:
                return FigureSectionVerbs.windowMakesNoFigures
            case .pieceNotWritable(let title):
                return "This Mac may not change the text of \(title), so nothing was made."
            case .nameTaken(let name):
                return "Another figure is already called \u{201C}\(name)\u{201D}, and this line\u{2019}s label "
                    + "can\u{2019}t change under its cross-references. Rename that figure first; nothing was made."
            case .labelIsNotTheFigures(let label, let figure):
                return "This file is \u{201C}\(figure)\u{201D}, a figure sent to Research, but this line is labelled "
                    + "\u{201C}\(label)\u{201D}. Bring it back from Research and place it with "
                    + "Insert \u{25B8} Existing Figure\u{2026}; nothing was made."
            case .labelTaken(let reference):
                return "Another line in the book is labelled \u{201C}\(reference)\u{201D}, the name this figure "
                    + "comes back under, so nothing was made."
            }
        }
    }

    /// The figure was made but its line was left pointing into Research.
    struct LineNotMoved: LocalizedError, Equatable {
        let name: String, reason: String
        /// What the read had to say (`readNotice`), said with it.
        var notice: String? = nil
        var errorDescription: String? {
            "\u{201C}\(name)\u{201D} is in Figures, unused, but its line still points into Research: "
                + "\(reason) Move it again, or place it with Insert \u{25B8} Existing Figure\u{2026}."
                + (notice.map { " " + $0 } ?? "")
        }

        /// Why a labelled line is left when its figure did not get the label's name.
        static func labelNotTheName(_ label: String) -> String {
            "another figure took the name \u{201C}\(label)\u{201D} meanwhile, so the line\u{2019}s label was left as it is."
        }
    }

    /// `BinderTreeVerbs.perform`'s shape — a failure reaches `report` —
    /// answering its task.
    private func run(_ work: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        let report = report
        return Task { @MainActor in
            do { try await work() }
            catch { report(error.localizedDescription) }
        }
    }
}
