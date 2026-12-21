import SwiftUI
import MaughamCore

/// **A notebook beside the manuscript** (handwritten pages plan 3, D8, Task
/// 7): its pages as the desk shows them, the chosen page's photograph over
/// the strip, each page's check under it, and Insert Checked Pages at Cursor.
/// It reads; it changes nothing in the notebook. The desk is a click away
/// (the beside header's Open in Centre).
///
/// The pages, their states and the strip are the desk's own derivation
/// (`NotebookDeskModel`, through an environment that cannot write:
/// `Environment.readOnly`), read when shown and again whenever what they are
/// derived from moves: the notebook, the note's reload signal (a write
/// behind an editor), the record (`.maughamNotebookRecordChanged`, and the
/// tree's cache, which the desk's own checks and typing reach in-process),
/// and before the insert composes. Nothing is read in `body` (tripwire 4).
struct NotebookPagesBeside: View {
    let store: ProjectStore
    let documentStore: DocumentStore
    let notebook: ResearchItem
    /// Why an insert at the editor's cursor is refused (`InsertMenuGate.refusal`,
    /// through `EditorControl.insertRefusal`), or nil.
    let insertRefusal: String?
    /// The tree's cache (`BinderTreeSectionsState.notebookReading`): what the
    /// desk tells in-process. Nil leaves the re-reads to the events.
    var reading: NotebookReading? = nil
    var window: NSWindow? = nil

    @State private var model = NotebookDeskModel()
    @State private var failure: String?
    /// What the last insert left out, in the Place… sheet's words.
    @State private var leftOutLine: String?

    private var noteId: String? {
        (notebook.children ?? []).first { NotebookReading.isTranscriptionNote($0) }?.id
    }

    private var checked: Int { model.states.values.filter { $0 == .checked }.count }

    var body: some View {
        VStack(spacing: 0) {
            if model.pages.isEmpty {
                ContentUnavailableView("This notebook has no pages", systemImage: "book.pages",
                                       description: Text("Add photographs to it in Research."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PhotographView(source: model.selectedPage?.path.map { RowThumbnails.Source(path: $0, root: store.url) },
                               label: model.selectedPage.map { "Photograph of \($0.title)" } ?? "")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                PageThumbnailStrip(pages: model.thumbnails, selected: model.selectedPageId,
                                   select: { model.select($0) })
                    .frame(height: PageThumbnailStrip.side + 56)
                Divider()
                insertRow
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            model.environment = NotebookDeskModel.Environment.production(
                store: store, documentStore: documentStore, reading: nil).readOnly()
            show()
        }
        .onChange(of: notebook) { _, _ in show() }
        .onChange(of: noteId.map { documentStore.researchNoteReloadCount(itemId: $0) }) { _, _ in show() }
        .onChange(of: reading?.records[notebook.id]) { _, _ in show() }
        .onChange(of: reading?.lines[notebook.id]) { _, _ in show() }
        .onProjectEvent(.maughamNotebookRecordChanged, url: store.url, window: window) { _ in show() }
    }

    private var insertRow: some View {
        let refusal = Self.insertRefusal(gate: insertRefusal, checked: checked,
                                         titles: NotebookReading.titleRefusal(notebook))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Self.checkedLine(checked: checked, of: model.pages.count))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button(Self.insertTitle) { insert() }
                    .disabled(refusal != nil)
                    .help(refusal ?? "Put the checked pages into the text at its cursor, as their own paragraphs")
                    .accessibilityHint(refusal ?? "")
            }
            if let line = refusal ?? failure ?? leftOutLine {
                Text(line).font(.callout).foregroundStyle(failure != nil && refusal == nil ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// The notebook, its record and its note read again. A failure said
    /// stays until the next press.
    private func show() {
        model.show(notebook: notebook, noteId: noteId,
                   record: NotebookRecord.load(forNotebook: notebook.id, in: store.url), root: store.url)
        model.reload()
    }

    /// The checked pages as saved, composed, handed to the manuscript editor,
    /// which writes them at its caret as one undo step. Said: no editor took
    /// them, and which pages were left out.
    private func insert() {
        Task { @MainActor in
            failure = nil
            leftOutLine = nil
            let outcome = await Self.insert(notebookId: notebook.id, store: store)
            show()
            switch outcome {
            case .inserted(let leftOut): leftOutLine = leftOut
            case .failed(let why): failure = why
            }
        }
    }

    /// What a press on Insert Checked Pages at Cursor came to.
    enum InsertOutcome: Equatable {
        /// The pages went in; the sentence naming those left out, or nil.
        case inserted(leftOut: String?)
        /// Nothing went in, for this reason.
        case failed(String)
    }

    /// **The insert, as pressed**: the checked pages as saved, composed and
    /// posted to the key window's manuscript editor; its receipt says
    /// whether one took them. `post` is the event; a test hands its own.
    static func insert(notebookId: String, store: ProjectStore,
                       post: @MainActor (String) -> Bool = { MaughamEvent.postInsertCheckedPages($0) })
        async -> InsertOutcome {
        guard let composition = await NotebookPlacing.composition(of: notebookId, store: store) else {
            return .failed(NotebookPlacing.unreadable)
        }
        guard !composition.text.isEmpty else {
            return .failed(composition.placed.isEmpty ? NotebookPlacing.nothingChecked
                                                      : NotebookPlacing.checkedPagesAreBlank)
        }
        guard post(composition.text) else { return .failed(notInserted) }
        return .inserted(leftOut: NotebookPlacing.leftOutSentence(composition.leftOut))
    }

    static let notInserted =
        "Nothing was inserted: no open text took the pages. Open the piece in the centre, then try again."

    // MARK: - The words (pure)

    static let insertTitle = "Insert Checked Pages at Cursor"

    /// Why Insert Checked Pages at Cursor is drawn disabled, or nil: the
    /// Insert menu's own answer first, then a notebook with nothing checked.
    static func insertRefusal(gate: String?, checked: Int, titles: String?) -> String? {
        if let gate { return gate }
        if let titles { return titles }
        if checked == 0 { return NotebookPlacing.nothingChecked }
        return nil
    }

    /// "2 of 4 pages checked".
    static func checkedLine(checked: Int, of pages: Int) -> String {
        "\(checked) of \(pages) \(pages == 1 ? "page" : "pages") checked"
    }
}
