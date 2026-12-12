import SwiftUI
import AppKit
import MaughamCore

// MARK: - Reads from Research

/// **One source a figure's pins read** (spec §4.3, §7): a Research table, or
/// a figure parked in Research — its title, the cells read ("B2:C9", the
/// rectangle every pin on it covers), the latest pin's date, and where it
/// stands (`PinStatus`). A value the inspector's model holds; never read in
/// a body.
struct FigurePinSourceRow: Equatable, Identifiable {
    let id: String
    let title: String
    /// The cells read, nil when no pin on it is recorded yet (`unpinned`).
    let range: String?
    /// The latest pin's date, nil with none.
    let pinnedAt: Date?
    let status: PinStatus

    /// The tag beside it; nil while every pin is current.
    var statusText: String? {
        switch status {
        case .current: nil
        case .sourceChanged: "changed"
        case .sourceMissing: "missing"
        case .unpinned: "not pinned"
        }
    }

    /// The figure's pins by source: every source `status` names (what the
    /// host's `pinStatus` answered), with the cells and dates its pins hold.
    /// Ordered by title, then id. Pure.
    static func build(status: [String: PinStatus], pins: [CellKey: [FigureResearchPin]],
                      title: (String) -> String) -> [FigurePinSourceRow] {
        var bySource: [String: [FigureResearchPin]] = [:]
        for pin in pins.values.joined() { bySource[pin.research, default: []].append(pin) }
        return status.map { source, status in
            let held = bySource[source] ?? []
            return FigurePinSourceRow(id: source, title: title(source), range: range(of: held),
                                      pinnedAt: held.map(\.at).max(), status: status)
        }.sorted { ($0.title, $0.id) < ($1.title, $1.id) }
    }

    /// The rectangle `pins` cover in their source, in A1 ("B2", "B2:C9").
    static func range(of pins: [FigureResearchPin]) -> String? {
        guard let first = pins.first else { return nil }
        var top = first.row, bottom = first.row, left = first.column, right = first.column
        for pin in pins {
            top = min(top, pin.row); bottom = max(bottom, pin.row)
            left = min(left, pin.column); right = max(right, pin.column)
        }
        let start = A1.columnLetters(left) + String(top + 1)
        guard top != bottom || left != right else { return start }
        return start + ":" + A1.columnLetters(right) + String(bottom + 1)
    }
}

// MARK: - Used in: travel to a line

/// **A "Used in" link, followed** (spec §7): the piece is selected and the
/// caret lands on the line — through the window's one path that selects a
/// piece, waits for its document and then scrolls (`TranslationReveal`'s
/// source reveal, as a publish problem's row uses it), at the line's offset
/// in the paragraph holding it (`TranslationReveal.offset`). A line the op
/// log cannot place selects the piece alone.
enum FigureUseTravel {

    enum Destination: Equatable {
        /// Select the piece, then land on the line in the paragraph holding it.
        case paragraph(TranslationReveal)
        /// The piece alone: no paragraph holds the line (the text moved on).
        case piece(BinderSubject)
    }

    /// A line's place in the op log's text: its paragraph, and where the line
    /// starts in it (UTF-16 units of the paragraph's display text).
    struct Place: Equatable {
        let paragraphId: String
        let offset: Int
    }

    /// Where `line` (from 0) sits in the display text `sequence` joins with a
    /// blank line between paragraphs (`Document.displayText`'s shape, task
    /// anchors stripped). A line in the blank between two paragraphs is the
    /// next one's start; past the end, nil. Pure.
    static func place(atLine line: Int, paragraphs: [String: String],
                      sequence: [String]) -> Place? {
        guard line >= 0 else { return nil }
        var start = 0
        for id in sequence {
            guard let text = paragraphs[id] else { continue }
            let lines = MarkdownDisplayFilter.stripTaskAnchorsInline(text)
                .split(separator: "\n", omittingEmptySubsequences: false)
            if line < start + lines.count {
                let within = max(0, line - start)
                let offset = lines.prefix(within).reduce(0) { $0 + $1.utf16.count + 1 }
                return Place(paragraphId: id, offset: offset)
            }
            start += lines.count + 1
        }
        return nil
    }

    /// Where `use` takes the window: the piece's open `Document` answers the
    /// place when one is open (its live text, the text the index read), else
    /// the op log's derived state (tripwire 20).
    ///
    /// `language` reveals the line read in that edition's language (the
    /// inspector's Translations lines, report plan 9e-1 Task 8); nil, the
    /// source.
    @MainActor
    static func destination(for use: FigureListing.Use, store: ProjectStore,
                            documentStore: DocumentStore?, language: String? = nil) -> Destination {
        let place: Place?
        if let open = documentStore?.document(forDocId: use.docId) {
            place = Self.place(atLine: use.lineIndex, paragraphs: open.paragraphs, sequence: open.sequence)
        } else if let state = try? store.derivedCache.state(forDocId: use.docId, in: store.url) {
            place = Self.place(atLine: use.lineIndex, paragraphs: state.paragraphs, sequence: state.sequence)
        } else {
            place = nil
        }
        guard let place else { return .piece(.item(use.docId)) }
        return .paragraph(TranslationReveal(docId: use.docId, language: language, paragraphId: place.paragraphId,
                                            offset: place.offset == 0 ? nil : place.offset))
    }

    /// **The travel, posted**: the reveal (the window selects the piece and,
    /// once its document is up, navigates to the paragraph at the line's
    /// offset — `TranslationReveal.perform`), then the same navigation at
    /// once, which opens the piece in the centre whatever the centre was
    /// (`ManuscriptNavigation`). An editor already on the piece lands it at
    /// once; otherwise the window holds the place for the editor that loads
    /// the piece (`EditorControl.pendingPlace`), and the reveal's own
    /// navigation lands it too — either way, the same paragraph. A piece alone
    /// is a subject write. `post` is production's
    /// `MaughamEvent.post(_:to: .keyWindow, payload:)`.
    @MainActor
    static func perform(_ destination: Destination, select: (BinderSubject) -> Void,
                        post: (Notification.Name, [String: Any]) -> Void) {
        switch destination {
        case .paragraph(let reveal):
            post(.maughamRevealTranslation, TranslationReveal.payload(reveal))
            post(.maughamNavigateToParagraph, TranslationReveal.navigatePayload(reveal))
        case .piece(let subject):
            select(subject)
        }
    }
}

// MARK: - The model

/// **What the figure inspector shows that costs a read** (report plan 8a
/// Task 7): the figure's pins by source (`FigureDocument.pinStatus` through
/// the window's host — never in a body, loaded on appear and again when the
/// tree's cards move or Research changes, and not at all for a figure that
/// reads nothing from Research), the Compare rows (`comparePins`, when the
/// sheet opens), and the notes and suggestions on the figure's stream — that
/// stream alone, read off the main actor (`ProjectStore.figureNotes`), on
/// appear and when an annotation change names the figure, never on a figure
/// write and never the project walk. Plus the line a refusal is said on.
///
/// **The latest load wins** (final review I2, M2): each load is numbered,
/// and one that a later load (or its task's cancellation) overtook while it
/// awaited lands nothing.
@MainActor
@Observable
final class FigureInspectorModel {
    let figureId: String
    private(set) var sources: [FigurePinSourceRow] = []
    /// Compare's rows, nil until read.
    private(set) var comparisons: [FigurePinComparisonRow]?
    private(set) var notes: [Annotation] = []
    /// A table's cell-translation coverage, a line per language the book is
    /// translated into (report plan 9e-1 Task 8); empty for anything else.
    private(set) var translations: [TranslationCellRows.CoverageLine] = []
    /// A refusal or failure, said under the actions.
    var message: String?
    /// **The name last sent to the store**, so Return and then the focus
    /// leaving do not send it twice. Cleared when the rename's answer lands
    /// (accepted or refused) and when the registry's name moves, so a retry
    /// of the same name is sent again (final review M1).
    @ObservationIgnored private(set) var committedName: String?

    /// The loads, each numbered; only the latest may land.
    enum Load { case pins, notes, comparisons, translations }
    @ObservationIgnored private var generations: [Load: Int] = [:]
    /// How many pin reads went to the figure's host (a test counts them).
    @ObservationIgnored private(set) var pinReads = 0
    /// Test seam: awaited after a load's read and before it lands.
    @ObservationIgnored var beforeLandingForTesting: ((Load) async -> Void)?

    init(figureId: String) { self.figureId = figureId }

    /// A new load of `kind`: its number.
    private func begin(_ kind: Load) -> Int {
        let next = (generations[kind] ?? 0) &+ 1
        generations[kind] = next
        return next
    }

    /// May the load numbered `generation` land? Only if no later load began
    /// and its task was not cancelled.
    private func lands(_ kind: Load, _ generation: Int) async -> Bool {
        await beforeLandingForTesting?(kind)
        return generations[kind] == generation && !Task.isCancelled
    }

    /// The pins (through the figure's host, opened for the read when no grid
    /// holds it). A figure that will not open shows none. `readsFromResearch`
    /// is the tree's cards' answer (`FigureCardCache.readsFromResearch`):
    /// false — nothing it reads is in Research — shows none without a read.
    func loadPins(store: ProjectStore, documentStore: DocumentStore, readsFromResearch: Bool? = nil) async {
        let generation = begin(.pins)
        guard readsFromResearch != false else {
            if !sources.isEmpty { sources = [] }
            return
        }
        pinReads += 1
        let read = try? await documentStore.withFigureHost(figureId) { host in
            (await host.pinStatus(), host.state.pins)
        }
        guard await lands(.pins, generation) else { return }
        sources = FigurePinSourceRow.build(status: read?.0 ?? [:], pins: read?.1 ?? [:],
                                           title: { Self.sourceTitle($0, in: store) })
    }

    /// The notes on the figure's own stream, read off the main actor.
    func loadNotes(store: ProjectStore) async {
        let generation = begin(.notes)
        let read = await store.figureNotes(figureId)
        guard await lands(.notes, generation) else { return }
        notes = Self.ordered(read)
    }

    /// **The table's cell-translation coverage** (report plan 9e-1 Task 8):
    /// one line per language the book has a layer in, derived over the
    /// figure's state off the main actor. None for a removed figure (inert,
    /// R4), a parked one, an image, or a translation file that will not read
    /// (the Translation pane says why).
    func loadTranslations(documentStore: DocumentStore) async {
        let generation = begin(.translations)
        let projectURL = documentStore.projectURL
        guard let manifest = documentStore.projectStore?.manifest else { return }
        let languages = await Task.detached {
            DocumentStore.bookTranslationLanguages(in: projectURL, manifest: manifest)
        }.value
        let reads = try? await documentStore.figureCellTranslations(figureId: figureId, languages: languages)
        guard await lands(.translations, generation) else { return }
        translations = TranslationCellRows.coverage((reads ?? [:]).mapValues(\.derived))
    }

    /// Compare: each pinned cell a refresh would change, old beside new.
    func loadComparisons(store: ProjectStore, documentStore: DocumentStore) async {
        let generation = begin(.comparisons)
        let read = try? await documentStore.withFigureHost(figureId) { host in
            (await host.comparePins(), host.state.table)
        }
        guard await lands(.comparisons, generation) else { return }
        comparisons = FigurePinComparisonRow.build(
            read?.0 ?? [], table: read?.1 ?? FigureTable(rows: 0, columns: 0),
            sourceTitle: { Self.sourceTitle($0, in: store) })
    }

    /// **Send `name`?** False when it is the one already sent and not yet
    /// answered (Return, then the focus leaving); else it is remembered.
    func takesTheName(_ name: String) -> Bool {
        guard name != committedName else { return false }
        committedName = name
        return true
    }

    /// The rename's answer landed, or the registry's name moved: the next
    /// commit of any name is sent.
    func forgetTheCommittedName() { committedName = nil }

    /// Notes oldest first.
    static func ordered(_ notes: [Annotation]) -> [Annotation] {
        notes.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Does an annotations-changed post name this figure? (Its notes reload.)
    static func names(_ figureId: String, _ note: Notification) -> Bool {
        note.userInfo?[MaughamEvent.annotationDocIdKey] as? String == figureId
    }

    /// A source's name: the Research item's title, a parked figure's name,
    /// else its id.
    static func sourceTitle(_ id: String, in store: ProjectStore) -> String {
        TreeWalk.find(id: id, in: store.manifest.research)?.title
            ?? store.manifest.figures?.first { $0.id == id }?.name
            ?? id
    }
}

// MARK: - The view

/// **The figure inspector** (report plan 8a Task 7, spec §7): the right
/// column's inspector arm for a figure subject — name (renamed through
/// `FigureActions.rename`, a refusal said and the field put back), number and
/// section, Used in (each line and each cross-reference, a link that selects
/// the piece and lands on the line), Reads from Research (each source, its
/// cells and pin date, with Compare), the notes and suggestions on the
/// figure's stream, and the actions — Open in Window, Send to Research,
/// Import from CSV — through the helper the tree's row menu calls. The
/// actions that write are absent where the posture or the share forbids
/// them (Review Focus 5). Mount it with `.id(figureId)`.
struct FigureInspector: View {
    let figureId: String
    let store: ProjectStore
    let documentStore: DocumentStore
    let listing: FigureListingModel
    let figureWindows: FigureWindows?
    /// The window's tree, whose cards' version and Research answer pace the
    /// pins' reload (nil: a window with no tree, which keys on the store's
    /// figure revision instead).
    let figureTree: BinderTreeSectionsState?
    let control: EditorControl
    /// The window's read-through gate, asked of this figure beside the share
    /// (`FigureActions.refusesWrites(to:)`).
    let readThrough: ReadThroughGate
    /// The project window, whose annotation changes reload the notes.
    let window: NSWindow?
    /// The window's subject-picker, for a Used-in link that can only select its piece.
    let select: (BinderSubject) -> Void
    /// Notes' "Show in Notes": To resolve, on this figure's notes (the figure is
    /// already the faces, so the list is already about it).
    let showNotes: (String) -> Void

    @State private var model: FigureInspectorModel
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool
    @State private var showsCompare = false

    init(figureId: String, store: ProjectStore, documentStore: DocumentStore, listing: FigureListingModel,
         figureWindows: FigureWindows?, figureTree: BinderTreeSectionsState? = nil,
         control: EditorControl, readThrough: ReadThroughGate, window: NSWindow?,
         select: @escaping (BinderSubject) -> Void, showNotes: @escaping (String) -> Void) {
        self.figureId = figureId
        self.store = store
        self.documentStore = documentStore
        self.listing = listing
        self.figureWindows = figureWindows
        self.figureTree = figureTree
        self.control = control
        self.readThrough = readThrough
        self.window = window
        self.select = select
        self.showNotes = showNotes
        _model = State(initialValue: FigureInspectorModel(figureId: figureId))
    }

    /// The one helper (`FigureActions`), as the inspector hands it what it knows.
    static func actions(store: ProjectStore, figureWindows: FigureWindows?, control: EditorControl,
                        readThrough: ReadThroughGate, model: FigureInspectorModel,
                        window: NSWindow?) -> FigureActions {
        FigureActions(store: store, figureWindows: figureWindows, typography: control.typography,
                      windowRefusesWrites: { control.shareIsReadOnly },
                      readThrough: { readThrough },
                      report: { [weak model] in model?.message = $0 }, window: window)
    }

    private var actions: FigureActions {
        Self.actions(store: store, figureWindows: figureWindows, control: control, readThrough: readThrough,
                     model: model,
                     window: window)
    }
    private var record: FigureRecord? { store.manifest.figures?.first { $0.id == figureId } }
    /// The listing's row, or the registry's figure as an unused one.
    private var row: FigureListing.Row? {
        if let row = listing.row(forFigureId: figureId) { return row }
        guard let record else { return nil }
        return FigureListing.Row(figureId: record.id, kind: record.kind, name: record.name, caption: "",
                                 number: FigureListing.unusedNumber, usedIn: [], referencedFrom: [],
                                 pieceOfLine: nil)
    }
    /// **When the pins reload** (final review I2): the tree's cards moved
    /// (a fill that changed a card — coalesced, never per op of some other
    /// figure's host) or Research changed (a source renamed, added or gone).
    struct LoadKey: Equatable {
        let figureId: String
        let cards: Int
        let research: [ResearchItem]
    }
    private var loadKey: LoadKey {
        LoadKey(figureId: figureId, cards: figureTree?.figureCardsVersion ?? documentStore.figureRevision,
                research: store.manifest.research)
    }

    var body: some View {
        ScrollView {
            if let row {
                VStack(alignment: .leading, spacing: 14) {
                    nameSection(row)
                    LabeledContent("Number") {
                        Text(Self.numberAndSection(row, structure: store.manifest.structure))
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                    usedInSection(row)
                    Divider()
                    researchSection
                    if let snapshot = snapshotChange {
                        Divider()
                        snapshotSection(row, snapshot)
                    }
                    if !model.translations.isEmpty {
                        Divider()
                        translationsSection(row)
                    }
                    Divider()
                    notesSection
                    Divider()
                    actionsSection(row)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ContentUnavailableView("This figure is gone", systemImage: "tablecells")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The pins move with the cards (a write, a park, a trust change, a
        // source moving) and with Research; a figure reading nothing from
        // Research is not read at all.
        .task(id: loadKey) {
            await model.loadPins(store: store, documentStore: documentStore,
                                 readsFromResearch: figureTree?.figureCards.readsFromResearch(figureId: figureId))
        }
        // The notes: the figure's own stream, on appear and when an
        // annotation change names it — not on every figure write.
        .task(id: figureId) { await model.loadNotes(store: store) }
        // A table's cell translations: with the cards (a source edit can turn
        // one stale) and whenever one of this figure's lands.
        .task(id: loadKey) { await model.loadTranslations(documentStore: documentStore) }
        .onProjectEvent(.maughamTranslationDidUpdate, url: store.url, window: window) { note in
            guard note.userInfo?["figure_id"] as? String == figureId else { return }
            Task { await model.loadTranslations(documentStore: documentStore) }
        }
        .onProjectEvent(.maughamAnnotationsChanged, url: store.url, window: window) { note in
            guard FigureInspectorModel.names(figureId, note) else { return }
            Task { await model.loadNotes(store: store) }
        }
        .onChange(of: record?.name, initial: true) { _, name in
            draftName = name ?? ""
            model.forgetTheCommittedName()
        }
        .sheet(isPresented: $showsCompare) {
            FigurePinsCompare(model: model, refusal: refreshRefusal,
                              load: { await model.loadComparisons(store: store, documentStore: documentStore) },
                              refresh: { actions.refreshPins(figureId) },
                              done: { showsCompare = false })
        }
    }

    /// Why Refresh is not offered, nil when it is (this Mac may edit the
    /// figure and a grid has it open, whose stack takes the step).
    private var refreshRefusal: String? {
        Self.refusal(mayEdit: actions.mayEdit(figureId), reach: actions.gridReach(figureId),
                     readThrough: actions.readThroughRefusal(of: figureId))
    }

    // MARK: Sections

    @ViewBuilder
    private func nameSection(_ row: FigureListing.Row) -> some View {
        LabeledContent("Name") {
            if actions.mayEdit(figureId) {
                TextField("", text: $draftName, onCommit: commitName)
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    // Leaving the field commits it, as Return does.
                    .onChange(of: nameFocused) { _, focused in if !focused { commitName() } }
            } else {
                Text(row.name)
            }
        }
    }

    @ViewBuilder
    private func usedInSection(_ row: FigureListing.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Used in").font(.headline)
            if row.usedIn.isEmpty {
                Text("No line uses it").foregroundStyle(.secondary)
            }
            ForEach(Array(row.usedIn.enumerated()), id: \.offset) { _, use in
                useLink(use)
            }
            if !row.referencedFrom.isEmpty {
                Text("Referenced from").font(.subheadline).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(Array(row.referencedFrom.enumerated()), id: \.offset) { _, use in
                    useLink(use)
                }
            }
        }
    }

    private func useLink(_ use: FigureListing.Use) -> some View {
        Button(Self.useTitle(use, structure: store.manifest.structure)) { travel(to: use) }
            .buttonStyle(.link)
    }

    /// A line per language: "es  12 of 14 cells", and Review, which opens
    /// the table's first line read in that edition's language.
    private func translationsSection(_ row: FigureListing.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Translations").font(.headline)
            ForEach(model.translations) { line in
                HStack {
                    Text(line.language).font(.callout.monospaced())
                    Text(line.text).foregroundStyle(.secondary)
                    Spacer()
                    if let use = row.usedIn.first {
                        Button("Review") { review(use, in: line.language) }
                            .buttonStyle(.link)
                            .help("Show this table's line read in \(LanguageName.title(line.language))")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var researchSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Reads from Research").font(.headline)
            if model.sources.isEmpty {
                Text("Nothing").foregroundStyle(.secondary)
            }
            ForEach(model.sources) { source in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(source.range.map { "\(source.title) \($0)" } ?? source.title)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let pinned = source.pinnedAt {
                        Text(pinned, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    if let tag = source.statusText {
                        Text(tag).font(.caption2).padding(.horizontal, 4)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
            if !model.sources.isEmpty {
                Button("Compare\u{2026}") { showsCompare = true }
            }
        }
    }

    /// **The snapshot's own source changed** (RULING-66), as the tree's
    /// cards say it (never read in this body): whether its Research item is
    /// still there to refresh from. Nil while it has not changed.
    struct SnapshotChange: Equatable {
        let sourceInResearch: Bool
    }

    private var snapshotChange: SnapshotChange? {
        guard let cards = figureTree?.figureCards, let card = cards.model(forFigureId: figureId),
              card.kind != .parked, card.sourceChanged else { return nil }
        return SnapshotChange(sourceInResearch: !cards.sourceGone(figureId: figureId))
    }

    /// The changed-source line, and Refresh from Source and Keep This Copy
    /// under it where this Mac may edit the figure; otherwise the refusal.
    @ViewBuilder
    private func snapshotSection(_ row: FigureListing.Row, _ change: SnapshotChange) -> some View {
        let mayEdit = actions.mayEdit(figureId)
        let refusal = Self.snapshotRefusal(kind: row.kind, mayEdit: mayEdit, reach: actions.gridReach(figureId),
                                           readThrough: actions.readThroughRefusal(of: figureId))
        VStack(alignment: .leading, spacing: 4) {
            Text(change.sourceInResearch ? Self.sourceChangedLine : Self.sourceGoneLine)
                .fixedSize(horizontal: false, vertical: true)
            if mayEdit {
                let title = row.caption.isEmpty ? row.name : row.caption
                HStack(spacing: 6) {
                    if change.sourceInResearch {
                        // Refresh re-copies a table through its grid: greyed
                        // until one is open. Keep writes no cell and acts with
                        // none (Task 7 fix I1); the caption names Refresh alone.
                        Button(ResolveFigureSourceRow.refreshTitle) {
                            model.message = nil
                            actions.refreshSnapshot(figureId, title: title)
                        }
                        .disabled(refusal == FigureActions.openTheTableToRefresh)
                    }
                    Button(ResolveFigureSourceRow.keepTitle) {
                        model.message = nil
                        actions.keepSnapshot(figureId, title: title,
                                             shownHash: figureTree?.figureCards.shownSourceHash(figureId: figureId))
                    }
                }
            }
            if let refusal {
                Text(refusal).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// To resolve's own words ("Table 2's source data changed", Task 7 fix m4).
    static let sourceChangedLine = "This figure\u{2019}s source data changed in Research."
    static let sourceGoneLine = "This figure\u{2019}s source data is no longer in Research."

    /// **The caption under Refresh from Source and Keep This Copy**, nil
    /// when both can act (RULING-66). Where this Mac may not edit the figure,
    /// the refusal names it, for both verbs. Otherwise only a table's Refresh
    /// waits, for the table open in this window, and the line names Refresh
    /// alone: Keep writes no cell and acts with no grid (final review M5). A
    /// picture's verbs act on its host, so where a grid is open does not
    /// matter to them.
    static func snapshotRefusal(kind: FigureKind, mayEdit: Bool, reach: FigureActions.GridReach,
                                readThrough: ReadThroughRefusal?) -> String? {
        guard mayEdit else { return refusal(mayEdit: false, reach: reach, readThrough: readThrough) }
        guard kind == .table else { return nil }
        switch reach {
        case .here: return nil
        case .none: return FigureActions.openTheTableToRefresh
        case .inAnotherWindow: return FigureActions.refreshInThatWindow
        }
    }

    @ViewBuilder
    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Notes and suggestions").font(.headline)
            if model.notes.isEmpty {
                Text("None").foregroundStyle(.secondary)
            }
            ForEach(model.notes, id: \.id) { note in
                if let cell = Self.linkedCell(of: note) {
                    // A note on a live cell: the grid selects it, and its
                    // strip shows the note (report plan 9c-2 Task 7).
                    Button { Self.showCell(cell, of: figureId, in: figureWindows) } label: { noteLine(note) }
                        .buttonStyle(.plain)
                        .help(Self.showsTheCell)
                        .accessibilityHint(Self.showsTheCell)
                } else {
                    noteLine(note)
                }
            }
            if !model.notes.isEmpty {
                Button("Show in Notes") { showNotes(figureId) }
            }
        }
    }

    private func noteLine(_ note: Annotation) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Self.noteHeading(note))
                .font(.caption).foregroundStyle(.secondary)
            Text(note.body).lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// A note line's tooltip and accessibility hint, where it leads to its cell.
    static let showsTheCell = "Select its cell in the table"

    /// **The cell a note line is a button to** — a live anchor's
    /// (`FigureRowGate.cell(of:)`); nil draws the line as plain text.
    static func linkedCell(of note: Annotation) -> CellKey? { FigureRowGate.cell(of: note) }

    /// A note line pressed: the grid open on the figure selects the cell.
    /// The inspector travels nowhere, so nothing is left pending for a
    /// later grid (`pending: false`).
    @discardableResult
    static func showCell(_ cell: CellKey, of figureId: String, in windows: FigureWindows?) -> Bool {
        windows?.reveal(figureId, cell: cell, pending: false) ?? false
    }

    @ViewBuilder
    private func actionsSection(_ row: FigureListing.Row) -> some View {
        let mayEdit = actions.mayEdit(figureId)
        let offered = Self.offered(mayEdit: mayEdit, kind: row.kind)
        let reach = actions.gridReach(figureId)
        let readThroughRefusal = actions.readThroughRefusal(of: figureId)
        let importRefusal = Self.refusal(mayEdit: mayEdit, reach: reach, readThrough: readThroughRefusal)
        VStack(alignment: .leading, spacing: 6) {
            // Refused for a piece's read-through: which piece, and its Resume.
            if let readThroughRefusal {
                Text(readThroughRefusal.because("this figure"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let resume = readThroughRefusal.resumeOffer.resumeRequest {
                    Button(ReadThroughLine.resumeTitle) { ReadThrough.post(resume) }
                        .buttonStyle(.link)
                        .help("Resume writing \u{201C}\(readThroughRefusal.title)\u{201D}")
                }
            }
            if offered.contains(.openInWindow) {
                Button("Open in Window") { actions.openInWindow(row) }
            }
            if offered.contains(.sendToResearch) {
                SwiftUI.Menu(FigureTableMenu.sendToResearchTitle) {
                    ForEach(actions.sendDestinations(for: row), id: \.self) { destination in
                        Button(actions.sendTitle(destination, for: row)) { actions.sendToResearch(row, to: destination) }
                    }
                }
                .fixedSize()
            }
            if offered.contains(.importCSV) {
                // Shown while no grid can take it, disabled, with the reason;
                // a grid in another window: pressed, that window comes front.
                Button(FigureTableCommand.importCSV.title(.piece)) { actions.importFromCSV(figureId) }
                    .disabled(reach == .none)
                if let importRefusal {
                    Text(importRefusal).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(.red)
            }
        }
    }

    // MARK: Acts

    private func commitName() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let current = record?.name, !trimmed.isEmpty, trimmed != current else {
            draftName = record?.name ?? ""
            return
        }
        guard model.takesTheName(trimmed) else { return }   // Return, then the focus leaving
        Self.rename(to: trimmed, actions: actions, model: model, current: { record?.name },
                    revert: { draftName = $0 })
    }

    /// **Rename**: the store's verb; a refusal is said (`model.message`) and
    /// the field is put back to the name the registry holds. Once answered,
    /// the name sent is forgotten, so the same name can be tried again.
    /// Answers the work.
    @discardableResult
    static func rename(to name: String, actions: FigureActions, model: FigureInspectorModel,
                       current: @escaping @MainActor () -> String?,
                       revert: @escaping @MainActor (String) -> Void) -> Task<Void, Never> {
        model.message = nil
        let work = actions.rename(model.figureId, to: name)
        return Task { @MainActor in
            await work.value
            model.forgetTheCommittedName()
            revert(current() ?? name)
        }
    }

    private func review(_ use: FigureListing.Use, in language: String) {
        FigureUseTravel.perform(
            FigureUseTravel.destination(for: use, store: store, documentStore: documentStore,
                                        language: language),
            select: select,
            post: { MaughamEvent.post($0, to: .keyWindow, payload: $1) })
    }

    private func travel(to use: FigureListing.Use) {
        FigureUseTravel.perform(
            FigureUseTravel.destination(for: use, store: store, documentStore: documentStore),
            select: select,
            post: { MaughamEvent.post($0, to: .keyWindow, payload: $1) })
    }

    // MARK: Pure

    enum Action: Equatable { case openInWindow, sendToResearch, importCSV }

    /// What the actions row offers: Open in Window always; Send to Research,
    /// and a table's Import, only where this Mac may edit the figure (the
    /// posture and the window's own refusal). Import is enabled only while a
    /// grid is open on it (`refusal`).
    static func offered(mayEdit: Bool, kind: FigureKind) -> [Action] {
        var out: [Action] = [.openInWindow]
        guard mayEdit else { return out }
        out.append(.sendToResearch)
        if kind == .table { out.append(.importCSV) }
        return out
    }

    /// Why Import and Refresh cannot act now, nil when they can: they write
    /// on the open grid's stack, as this Mac's edit.
    static func refusal(mayEdit: Bool, hasGrid: Bool, readThrough: ReadThroughRefusal?) -> String? {
        refusal(mayEdit: mayEdit, reach: hasGrid ? .here : .none, readThrough: readThrough)
    }

    /// The same, where the grid may be open in another window: they act
    /// through this window's grid only (final review M7). A figure refused
    /// for a piece's read-through says which piece.
    static func refusal(mayEdit: Bool, reach: FigureActions.GridReach,
                        readThrough: ReadThroughRefusal?) -> String? {
        guard mayEdit else { return readThrough?.because("this figure") ?? "This figure is read-only here." }
        switch reach {
        case .here: return nil
        case .none: return FigureActions.openTheTableFirst
        case .inAnotherWindow: return FigureActions.openInThatWindow
        }
    }

    /// "Table 2 · Chapter 3"; an unused figure "— · unused".
    static func numberAndSection(_ row: FigureListing.Row, structure: [StructureItem]) -> String {
        guard let piece = row.pieceOfLine else { return "\(row.number) \u{00B7} unused" }
        return "\(row.number) \u{00B7} \(FigureSectionVerbs.pieceTitle(piece, in: structure))"
    }

    /// "Chapter 3, line 12" — the line counted from 1, as the writer reads
    /// it; the link lands on that line (`FigureUseTravel.Place.offset`).
    static func useTitle(_ use: FigureListing.Use, structure: [StructureItem]) -> String {
        "\(FigureSectionVerbs.pieceTitle(use.docId, in: structure)), line \(use.lineIndex + 1)"
    }

    /// **A note's line in the inspector** (report plan 9c-1 Task 7): where it
    /// points first — the live address, "cells deleted" when its row or
    /// column is gone, "waiting for its cells" when its row or column has not
    /// arrived yet (#157 G9), nothing for the whole figure — then its kind
    /// and status.
    static func noteHeading(_ note: Annotation) -> String {
        let where_: String? = note.figureOrphaned ? SuggestionDisplay.cellsDeleted
            : note.figureWaiting ? SuggestionDisplay.cellsWaiting : note.figureAddress
        let kindAndStatus = "\(kindTitle(note.kind)) \u{00B7} \(note.status.rawValue)"
        return where_.map { "\($0) \u{00B7} \(kindAndStatus)" } ?? kindAndStatus
    }

    static func kindTitle(_ kind: AnnotationKind) -> String {
        switch kind {
        case .comment: "Comment"
        case .suggestedChange: "Suggestion"
        case .query: "Query"
        case .craftNote: "Craft note"
        }
    }
}
