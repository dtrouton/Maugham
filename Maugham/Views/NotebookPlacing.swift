import SwiftUI
import AppKit
import MaughamCore

/// **Placing a notebook's checked pages** (handwritten pages plan 3, D7):
/// what Place… offers, the text it places, and the new piece. Only checked
/// pages are placed, composed in the notebook's page order with the marker
/// lines stripped (`NotebookReview.compose`); every route reads the SAVED
/// note and record, after the note door has landed what it holds.
///
/// The text goes into the manuscript exactly as the writer checked it. The
/// `Transcription` note is Markdown and the desk shows its characters
/// literally, so a handwritten line beginning `#`, `>` or `-` already reads
/// as a heading, a quotation or a list item in the note: placing the same
/// characters keeps "what the page says" what was confirmed, and the writer
/// edits it in the piece like any other line.
@MainActor
enum NotebookPlacing {

    /// What a press on a destination came to.
    enum Outcome: Equatable {
        /// The new piece, made and linked, and the titles of the pages it
        /// holds (composed at the press, which may be fewer than the sheet
        /// named: a check taken back meanwhile).
        case placed(StructureItem, pages: [String])
        /// The start-a-piece door refused, and said so in the window's notice.
        case refusedAndTold
        /// Nothing was made, for this reason.
        case failed(String)
    }

    /// **The text the notebook's checked pages place, as saved**: the note
    /// door lands what it holds for the note first. Nil when the note will
    /// not read, or the pages' titles cannot be told apart in it
    /// (`NotebookReading.titleRefusal`).
    @MainActor
    static func composition(of notebookId: String, store: ProjectStore) async -> NotebookReview.Composition? {
        await settle(notebookId, store: store)
        return saved(of: notebookId, store: store)
    }

    /// The note door lands what it holds for the notebook's note.
    @MainActor
    private static func settle(_ notebookId: String, store: ProjectStore) async {
        guard let note = ScribeIngest.transcriptionNote(in: notebookId, store: store) else { return }
        await store.documentStore?.settleResearchNoteEdits(itemId: note.id)
    }

    /// `composition` over the files as they are: nothing suspends.
    @MainActor
    private static func saved(of notebookId: String, store: ProjectStore) -> NotebookReview.Composition? {
        guard let notebook = TreeWalk.find(id: notebookId, in: store.manifest.research), notebook.isNotebook,
              NotebookReading.titleRefusal(notebook) == nil else { return nil }
        let pages = NotebookReading.pages(of: notebook).map { NotebookReview.Page(id: $0.id, title: $0.title) }
        let record = NotebookRecord.load(forNotebook: notebookId, in: store.url)
        guard let note = ScribeIngest.transcriptionNote(in: notebookId, store: store) else {
            return NotebookReview.compose(pages: pages, sections: TranscriptionSections(parsing: ""), record: record)
        }
        guard let body = ScribeIngest.body(of: note, store: store) else { return nil }
        let text = store.carryingMarkers(in: body.text, ofNotebook: notebookId)
        return NotebookReview.compose(pages: pages, sections: TranscriptionSections(parsing: text), record: record)
    }

    /// **Place… → New Chapter / New Story** (D7): the settled `.startAPiece`
    /// posture first, exactly as File ▸ New does (`StartAPieceDoor.admits`,
    /// which tells a refusal), then the checked pages as saved, then the
    /// piece by Duplicate's route (`ProjectStore.addPieceHolding`), linked
    /// to the notebook. `admits` is the door; a test hands its own. It is asked
    /// after the note has settled, and nothing suspends between its answer and
    /// the piece (#176 S4): the posture written under is the one it gave.
    @MainActor
    static func placeAsNewPiece(notebookId: String, store: ProjectStore,
                                admits: (ProjectStore) async -> Bool = StartAPieceDoor.admits(store:))
        async -> Outcome {
        guard newPieceTitle(store.manifest) != nil else { return .failed(oneDocument) }
        await settle(notebookId, store: store)
        guard await admits(store) else { return .refusedAndTold }
        guard let notebook = TreeWalk.find(id: notebookId, in: store.manifest.research) else {
            return .failed(notebookGone)
        }
        guard let composition = saved(of: notebookId, store: store) else {
            return .failed(whyNoComposition(notebookId, store: store))
        }
        if let nothing = nothingToPlace(composition) { return .failed(nothing) }
        let title = pieceTitle(notebookTitle: notebook.title, manifest: store.manifest)
        do {
            let piece = try await store.addPieceHolding(composition.text, title: title, linkedTo: notebookId)
            return .placed(piece, pages: composition.placed)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Whether Copy Text is offered: only with text to copy (an empty copy
    /// would clear the clipboard and put nothing on it).
    static func offersCopy(_ composition: NotebookReview.Composition) -> Bool {
        !composition.text.isEmpty
    }

    /// What a press on Copy Text came to.
    enum Copied: Equatable {
        /// On the pasteboard; `leftOut` names the pages the sheet named that
        /// are no longer checked.
        case copied(leftOut: String?)
        /// Nothing was copied, and the pasteboard is as it was.
        case failed(String)
    }

    /// **Place… → Copy Text**: the checked pages as they are at the press, not
    /// as they were when the sheet opened naming `named` (#176 S5). `put`
    /// takes the text; a test hands its own.
    @MainActor
    static func copy(notebookId: String, store: ProjectStore, named: [String],
                     put: (String) -> Void = putOnThePasteboard) async -> Copied {
        guard let composition = await composition(of: notebookId, store: store) else {
            return .failed(whyNoComposition(notebookId, store: store))
        }
        if let nothing = nothingToPlace(composition) { return .failed(nothing) }
        put(composition.text)
        return .copied(leftOut: leftOutSincePlaceOpened(named: named, placed: composition.placed))
    }

    static func putOnThePasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Why a composition holds nothing to place or copy; nil when it does.
    private static func nothingToPlace(_ composition: NotebookReview.Composition) -> String? {
        if composition.placed.isEmpty { return nothingChecked }
        return offersCopy(composition) ? nil : checkedPagesAreBlank
    }

    /// Why there is no composition.
    @MainActor
    private static func whyNoComposition(_ notebookId: String, store: ProjectStore) -> String {
        guard let notebook = TreeWalk.find(id: notebookId, in: store.manifest.research) else { return notebookGone }
        return NotebookReading.titleRefusal(notebook) ?? unreadable
    }

    // MARK: - The words (pure)

    /// **The new-piece destination's title** ("New Chapter", "New Story",
    /// "New Piece", "New Section"), from File ▸ New's own answer
    /// (`NewPieceOffer`); nil where the project has one document.
    static func newPieceTitle(_ manifest: ProjectManifest) -> String? {
        switch NewPieceOffer.of(manifest, mayStart: true) {
        case .binder(let piece, _, _): return piece
        case .collection: return BinderView.newPieceTitle(.piece)
        case .none: return nil
        }
    }

    /// **The new piece's title**: the notebook's, unless it is still the
    /// filing's own ("Notebook, 20 December 2026"); then the name the
    /// project's own creation verbs give a new piece.
    static func pieceTitle(notebookTitle: String, manifest: ProjectManifest) -> String {
        let named = notebookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !named.isEmpty, !named.hasPrefix(filingPrefix) { return named }
        return manifest.type.holdsPieces ? untitledPiece : BinderView.newPieceTitle(PieceNoun.of(nil, in: manifest))
    }

    /// The start of a filed notebook's own title (`InboxStore.filingTitle`).
    static let filingPrefix = "Notebook, "
    /// A Collection's new prose piece's name (File ▸ New Piece's).
    static let untitledPiece = "Untitled Piece"

    /// What Place… says it will place, and what it leaves out.
    static func summary(_ composition: NotebookReview.Composition) -> String {
        guard !composition.placed.isEmpty else { return nothingChecked }
        var out = "Places \(NotebookReading.listed(composition.placed))."
        if let leftOut = leftOutSentence(composition.leftOut) { out += " " + leftOut }
        return out
    }

    /// "Page 2 isn’t checked, so it is left out."; nil for none. Said by the
    /// sheet before a press and by Insert Checked Pages after one.
    static func leftOutSentence(_ titles: [String]) -> String? {
        guard !titles.isEmpty else { return nil }
        let many = titles.count > 1
        return "\(NotebookReading.listed(titles)) \(many ? "aren\u{2019}t" : "isn\u{2019}t") "
            + "checked, so \(many ? "they are" : "it is") left out."
    }

    /// **The pages the sheet named that the press did not place** (a check
    /// taken back, or the text changed, after the sheet opened), said; nil
    /// when it placed every one.
    static func leftOutSincePlaceOpened(named: [String], placed: [String]) -> String? {
        let missing = named.filter { !placed.contains($0) }
        guard !missing.isEmpty else { return nil }
        let many = missing.count > 1
        return "\(NotebookReading.listed(missing)) \(many ? "are" : "is") no longer checked, "
            + "so \(many ? "they were" : "it was") left out."
    }

    static let placeTitle = "Place\u{2026}"
    static let sheetTitle = "Place Checked Pages"
    static let atTheCursorTitle = "At the Cursor"
    static let copyTitle = "Copy Text"
    static let nothingChecked =
        "No page is checked yet. Confirm a page against its photograph, then place it."
    static let checkedPagesAreBlank = "The checked pages hold no words."
    static let unreadable =
        "The \u{201C}Transcription\u{201D} note couldn\u{2019}t be read, so nothing was placed."
    static let notebookGone = "The notebook is no longer in Research."
    static let oneDocument = ProjectStore.oneDocumentTakesNoNewPiece
    static let noPieceToReturnTo =
        "Open a piece first: the notebook goes beside it, and Insert Checked Pages puts them at its cursor."

    /// **Place… → At the Cursor** (D8): the centre goes back to `piece`
    /// (`ClickRule.navigate`, a click from outside the tree) and the notebook
    /// is pulled up beside it (`ClickRule.pullUp`), where Insert Checked Pages
    /// is. The navigation inserts nothing: the writer presses Insert there,
    /// at the cursor they choose.
    static func atTheCursor(piece: String, notebook: String, current: WindowSubject,
                            structure: [StructureItem], projectType: ProjectType) -> WindowSubject {
        ClickRule.pullUp(.research(notebook), current: ClickRule.navigate(
            to: .item(piece), current: current, structure: structure, projectType: projectType))
    }

    /// **The window's act for At the Cursor and for a piece row's Show
    /// Pages**: `piece` opened in the centre and `notebook` beside it
    /// (`atTheCursor`), then the one pull-up act, which shows the column on
    /// its pulled-up position (`ProjectWindow.pullUp`). So Insert goes into
    /// the piece the writer chose, never whatever the centre held.
    static func openBeside(piece: String, notebook: String, subject: Binding<WindowSubject>,
                           showInspector: Binding<Bool>, position: Binding<RightColumnPosition>,
                           structure: [StructureItem], projectType: ProjectType,
                           memory: PulledUpMemory?) {
        let next = atTheCursor(piece: piece, notebook: notebook, current: subject.wrappedValue,
                               structure: structure, projectType: projectType)
        if next != subject.wrappedValue { subject.wrappedValue = next }
        ProjectWindow.pullUp(.research(notebook), subject: subject, showInspector: showInspector,
                             position: position, memory: memory)
    }

    /// **The piece At the Cursor returns to**: the last piece open in this
    /// window's centre, while it is still a document in the manuscript that
    /// can take inserted prose (`InsertMenuGate.takesInsertedProse`: not a
    /// screenplay, asked by capability, tripwire 55).
    static func returnPiece(_ id: String?, in structure: [StructureItem]) -> StructureItem? {
        guard let id, let item = TreeWalk.find(id: id, in: structure), item.type == .document,
              InsertMenuGate.takesInsertedProse(DocumentFormat.ofManuscript(path: item.path)) else { return nil }
        return item
    }

    /// **Whether At the Cursor is offered at all**: not where the last piece
    /// open is one that takes no inserted prose (a screenplay). With no piece
    /// open it is offered, disabled with its reason.
    static func offersAtTheCursor(_ id: String?, in structure: [StructureItem]) -> Bool {
        guard let id, let item = TreeWalk.find(id: id, in: structure), item.type == .document else { return true }
        return InsertMenuGate.takesInsertedProse(DocumentFormat.ofManuscript(path: item.path))
    }
}

/// **What placing needs from the window** (the centre's answer): the piece
/// At the Cursor returns to, and the two navigations.
struct NotebookPlacingVerbs {
    /// The piece last open in this window's centre, while it is still a
    /// prose piece; nil where none.
    let returnPiece: StructureItem?
    /// A placed piece opened in the centre.
    let open: (_ pieceId: String) -> Void
    /// At the Cursor's navigation (`NotebookPlacing.openBeside`).
    let atTheCursor: (_ pieceId: String, _ notebookId: String) -> Void
    /// False hides At the Cursor (`NotebookPlacing.offersAtTheCursor`).
    var offersAtTheCursor = true
}

/// **Place…** (D7): the checked pages named, the pages left out named, and
/// the destinations. A press on one is the writer agreeing to place the
/// checked pages only.
struct NotebookPlaceSheet: View {
    let store: ProjectStore
    let notebookId: String
    let composition: NotebookReview.Composition
    let placing: NotebookPlacingVerbs?
    let onDone: () -> Void

    @State private var working = false
    /// What a press has to say, the sheet staying to say it.
    @State private var told: String?
    /// The piece placed with fewer pages than the sheet named, and the
    /// sentence naming those left out: the sheet stays to say it.
    @State private var placedShort: (piece: StructureItem, line: String)?

    private var newPieceTitle: String? { NotebookPlacing.newPieceTitle(store.manifest) }
    private var mayStart: Bool { StartAPieceDoor.drawn(store: store) == true }
    private var nothing: Bool { composition.placed.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(NotebookPlacing.sheetTitle).font(.headline)
            Text(NotebookPlacing.summary(composition))
                .fixedSize(horizontal: false, vertical: true)
            if let told {
                Text(told).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let placedShort {
                Text(placedShort.line).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Open \u{201C}\(placedShort.piece.title)\u{201D}") {
                        placing?.open(placedShort.piece.id)
                        onDone()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            } else {
                destinations
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var destinations: some View {
            HStack {
                if let newPieceTitle {
                    Button(newPieceTitle) { placeAsNewPiece() }
                        .disabled(nothing || working || !mayStart)
                        .help(mayStart ? "" : StartAPieceDoor.refusal)
                }
                if placing?.offersAtTheCursor ?? true {
                    Button(NotebookPlacing.atTheCursorTitle) {
                        guard let piece = placing?.returnPiece else { return }
                        placing?.atTheCursor(piece.id, notebookId)
                        onDone()
                    }
                    .disabled(nothing || placing?.returnPiece == nil)
                    .help(placing?.returnPiece.map { "Back to \u{201C}\($0.title)\u{201D}, with the notebook beside it" }
                          ?? NotebookPlacing.noPieceToReturnTo)
                }
                Button(NotebookPlacing.copyTitle) { copy() }
                    .disabled(working || !NotebookPlacing.offersCopy(composition))
                Spacer()
                Button("Cancel", role: .cancel) { onDone() }
                    .keyboardShortcut(.cancelAction)
            }
    }

    /// The sheet stays to say what was not copied.
    private func copy() {
        working = true
        Task { @MainActor in
            defer { working = false }
            switch await NotebookPlacing.copy(notebookId: notebookId, store: store, named: composition.placed) {
            case .copied(leftOut: nil): onDone()
            case .copied(let line?), .failed(let line): told = line
            }
        }
    }

    private func placeAsNewPiece() {
        working = true
        Task { @MainActor in
            defer { working = false }
            switch await NotebookPlacing.placeAsNewPiece(notebookId: notebookId, store: store) {
            case .placed(let piece, let pages):
                if let line = NotebookPlacing.leftOutSincePlaceOpened(named: composition.placed, placed: pages) {
                    placedShort = (piece, line)
                } else {
                    placing?.open(piece.id)
                    onDone()
                }
            case .refusedAndTold:
                onDone()
            case .failed(let why):
                told = why
            }
        }
    }
}
