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
        /// The new piece, made and linked.
        case placed(StructureItem)
        /// The start-a-piece door refused, and said so in the window's notice.
        case refusedAndTold
        /// Nothing was made, for this reason.
        case failed(String)
    }

    /// **The text the notebook's checked pages place, as saved**: the note
    /// door lands what it holds for the note first. Nil when the note will
    /// not read, or two pages share a title (which section is whose is not
    /// known).
    @MainActor
    static func composition(of notebookId: String, store: ProjectStore) async -> NotebookReview.Composition? {
        guard let notebook = TreeWalk.find(id: notebookId, in: store.manifest.research), notebook.isNotebook,
              NotebookReading.duplicateRefusal(notebook) == nil else { return nil }
        let pages = NotebookReading.pages(of: notebook).map { NotebookReview.Page(id: $0.id, title: $0.title) }
        let record = NotebookRecord.load(forNotebook: notebookId, in: store.url)
        guard let note = ScribeIngest.transcriptionNote(in: notebookId, store: store) else {
            return NotebookReview.compose(pages: pages, sections: TranscriptionSections(parsing: ""), record: record)
        }
        await store.documentStore?.settleResearchNoteEdits(itemId: note.id)
        guard let body = ScribeIngest.body(of: note, store: store) else { return nil }
        return NotebookReview.compose(pages: pages, sections: TranscriptionSections(parsing: body.text), record: record)
    }

    /// **Place… → New Chapter / New Story** (D7): the settled `.startAPiece`
    /// posture first, exactly as File ▸ New does (`StartAPieceDoor.admits`,
    /// which tells a refusal), then the checked pages as saved, then the
    /// piece by Duplicate's route (`ProjectStore.addPieceHolding`), linked
    /// to the notebook. `admits` is the door; a test hands its own.
    @MainActor
    static func placeAsNewPiece(notebookId: String, store: ProjectStore,
                                admits: (ProjectStore) async -> Bool = StartAPieceDoor.admits(store:))
        async -> Outcome {
        guard newPieceTitle(store.manifest) != nil else { return .failed(oneDocument) }
        guard await admits(store) else { return .refusedAndTold }
        guard let notebook = TreeWalk.find(id: notebookId, in: store.manifest.research) else {
            return .failed(notebookGone)
        }
        guard let composition = await composition(of: notebookId, store: store) else {
            return .failed(NotebookReading.duplicateRefusal(notebook) ?? unreadable)
        }
        guard !composition.placed.isEmpty else { return .failed(nothingChecked) }
        guard !composition.text.isEmpty else { return .failed(checkedPagesAreBlank) }
        let title = pieceTitle(notebookTitle: notebook.title, manifest: store.manifest)
        do {
            return .placed(try await store.addPieceHolding(composition.text, title: title, linkedTo: notebookId))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// **Place… → Copy Text**: the same text on the general pasteboard.
    @MainActor
    static func copy(_ composition: NotebookReview.Composition) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(composition.text, forType: .string)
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
        if !composition.leftOut.isEmpty {
            let many = composition.leftOut.count > 1
            out += " \(NotebookReading.listed(composition.leftOut)) \(many ? "aren\u{2019}t" : "isn\u{2019}t") "
                + "checked, so \(many ? "they are" : "it is") left out."
        }
        return out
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

    /// **The piece At the Cursor returns to**: the last piece open in this
    /// window's centre, while it is still a document in the manuscript.
    static func returnPiece(_ id: String?, in structure: [StructureItem]) -> StructureItem? {
        guard let id, let item = TreeWalk.find(id: id, in: structure), item.type == .document else { return nil }
        return item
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
    /// At the Cursor's navigation (`NotebookPlacing.atTheCursor`).
    let atTheCursor: (_ pieceId: String, _ notebookId: String) -> Void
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
    @State private var failure: String?

    private var newPieceTitle: String? { NotebookPlacing.newPieceTitle(store.manifest) }
    private var mayStart: Bool { StartAPieceDoor.drawn(store: store) == true }
    private var nothing: Bool { composition.placed.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(NotebookPlacing.sheetTitle).font(.headline)
            Text(NotebookPlacing.summary(composition))
                .fixedSize(horizontal: false, vertical: true)
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let newPieceTitle {
                    Button(newPieceTitle) { placeAsNewPiece() }
                        .disabled(nothing || working || !mayStart)
                        .help(mayStart ? "" : StartAPieceDoor.refusal)
                }
                Button(NotebookPlacing.atTheCursorTitle) {
                    guard let piece = placing?.returnPiece else { return }
                    placing?.atTheCursor(piece.id, notebookId)
                    onDone()
                }
                .disabled(nothing || placing?.returnPiece == nil)
                .help(placing?.returnPiece.map { "Back to \u{201C}\($0.title)\u{201D}, with the notebook beside it" }
                      ?? NotebookPlacing.noPieceToReturnTo)
                Button(NotebookPlacing.copyTitle) {
                    NotebookPlacing.copy(composition)
                    onDone()
                }
                .disabled(nothing)
                Spacer()
                Button("Cancel", role: .cancel) { onDone() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func placeAsNewPiece() {
        working = true
        Task { @MainActor in
            defer { working = false }
            switch await NotebookPlacing.placeAsNewPiece(notebookId: notebookId, store: store) {
            case .placed(let piece):
                placing?.open(piece.id)
                onDone()
            case .refusedAndTold:
                onDone()
            case .failed(let why):
                failure = why
            }
        }
    }
}
