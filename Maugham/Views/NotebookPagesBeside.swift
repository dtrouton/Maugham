import SwiftUI
import MaughamCore

/// **A notebook beside the manuscript** (handwritten pages plan 3, D8, Task
/// 7): its pages as the desk shows them, the chosen page's photograph over
/// the strip, each page's check under it, and Insert Checked Pages at Cursor.
/// It reads; it changes nothing in the notebook. The desk is a click away
/// (the beside header's Open in Centre).
///
/// The pages, their states and the strip are the desk's own derivation
/// (`NotebookDeskModel`), read once when shown and again when the record or
/// the notebook changes: nothing is read in `body` (tripwire 4).
struct NotebookPagesBeside: View {
    let store: ProjectStore
    let documentStore: DocumentStore
    let notebook: ResearchItem
    /// Why an insert at the editor's cursor is refused (`InsertMenuGate.refusal`,
    /// through `EditorControl.insertRefusal`), or nil.
    let insertRefusal: String?
    var window: NSWindow? = nil

    @State private var model = NotebookDeskModel()
    @State private var failure: String?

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
            model.environment = .production(store: store, documentStore: documentStore, reading: nil)
            show()
        }
        .onChange(of: notebook) { _, _ in show() }
        .onProjectEvent(.maughamNotebookRecordChanged, url: store.url, window: window) { _ in show() }
    }

    private var insertRow: some View {
        let refusal = Self.insertRefusal(gate: insertRefusal, checked: checked,
                                         duplicate: NotebookReading.duplicateRefusal(notebook))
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
            if let line = refusal ?? failure {
                Text(line).font(.callout).foregroundStyle(failure != nil && refusal == nil ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func show() {
        failure = nil
        model.show(notebook: notebook, noteId: noteId,
                   record: NotebookRecord.load(forNotebook: notebook.id, in: store.url), root: store.url)
    }

    /// The checked pages as saved, composed, handed to the manuscript editor,
    /// which writes them at its caret as one undo step.
    private func insert() {
        Task { @MainActor in
            guard let composition = await NotebookPlacing.composition(of: notebook.id, store: store) else {
                failure = NotebookPlacing.unreadable
                return
            }
            guard !composition.text.isEmpty else {
                failure = composition.placed.isEmpty ? NotebookPlacing.nothingChecked
                                                     : NotebookPlacing.checkedPagesAreBlank
                return
            }
            failure = nil
            MaughamEvent.postInsertCheckedPages(composition.text)
        }
    }

    // MARK: - The words (pure)

    static let insertTitle = "Insert Checked Pages at Cursor"

    /// Why Insert Checked Pages at Cursor is drawn disabled, or nil: the
    /// Insert menu's own answer first, then a notebook with nothing checked.
    static func insertRefusal(gate: String?, checked: Int, duplicate: String?) -> String? {
        if let gate { return gate }
        if let duplicate { return duplicate }
        if checked == 0 { return NotebookPlacing.nothingChecked }
        return nil
    }

    /// "2 of 4 pages checked".
    static func checkedLine(checked: Int, of pages: Int) -> String {
        "\(checked) of \(pages) \(pages == 1 ? "page" : "pages") checked"
    }
}
