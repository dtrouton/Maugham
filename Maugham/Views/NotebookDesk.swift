import SwiftUI
import AppKit
import MaughamCore

/// **The desk's state: a notebook's pages, its `Transcription` note's text,
/// and the page the writer is checking** (handwritten pages plan 3, D2 (B),
/// Task 3). The text side edits ONE page's section; every keystroke composes
/// the whole note body (`TranscriptionSections.replacingSection`) and hands
/// it to the note door's own debounce (`DocumentStore.scheduleNoteSave`), the
/// save the note editor makes. So there is one save path and one pending
/// text per note: anyone else's write (Scribe's landing, a marker rename,
/// `update_note`) flushes the desk's edit first, through the door, and moves
/// the note's reload signal, which re-reads the file here (`reload`).
///
/// **A typed word is never lost**: the pending text lives in the door, not in
/// the view, so a page switch, the desk unmounting or the window closing
/// lose nothing (the desk settles the door as it goes; the store's close
/// flushes it). A write behind the desk that lands while the writer is
/// still typing is merged: the file's other sections, this page's typed text.
@Observable @MainActor
final class NotebookDeskModel {

    /// What the model needs from the project: the note's file and the door.
    struct Environment {
        /// Note `noteId`'s file read now, and its bytes.
        var read: @MainActor (_ noteId: String) -> (load: ResearchNoteLoad, bytes: Data?)
        /// The door is told the bytes the desk read (`researchNoteWasRead`).
        var wasRead: @MainActor (_ noteId: String, _ bytes: Data) -> Void
        /// The note door's debounced save of the whole body (`scheduleNoteSave`).
        var schedule: @MainActor (_ noteId: String, _ body: String) -> Void
        /// Whether the door still holds an edit of the note not saved yet.
        var hasPending: @MainActor (_ noteId: String) -> Bool
        /// The note's body changed here: the tree's cache re-derives its lines
        /// from it (`NotebookReading.transcriptionChanged`). A note save posts
        /// no event and moves no manifest, so the desk tells it.
        var bodyChanged: @MainActor (_ notebookId: String, _ sections: TranscriptionSections) -> Void
    }

    /// One page of the notebook, as the desk draws it.
    struct Page: Equatable, Identifiable {
        let id: String
        let title: String
        /// The photograph's project-relative path.
        let path: String?
    }

    /// What the text side shows, and when the MODEL last replaced it: the
    /// view replaces its text only when `generation` moves (a page chosen,
    /// the file read again), never when the writer's own typing comes back.
    struct EditorText: Equatable {
        var pageId: String?
        var text: String
        var generation: Int
    }

    var environment: Environment?

    private(set) var notebookId = ""
    private(set) var pages: [Page] = []
    private(set) var noteId: String?
    private(set) var selectedPageId: String?
    private(set) var sections = TranscriptionSections(parsing: "")
    private(set) var record = NotebookRecord()
    /// Each page's check (`NotebookReview.state`), derived when the text or
    /// the record changes, never in a view's body (tripwire 4).
    private(set) var states: [String: NotebookReview.PageState] = [:]
    /// Why the note's file would not read. Non-nil keeps the editor locked:
    /// a blank over unreadable bytes is one keystroke from replacing them
    /// (RULING-7).
    private(set) var loadFailure: String?
    private(set) var editor = EditorText(pageId: nil, text: "", generation: 0)
    /// The strip's pages, derived with `states`.
    private(set) var thumbnails: [PageThumbnail] = []
    /// The body the door holds or will (the last composed or read).
    @ObservationIgnored private var body = ""
    /// What the text view holds now, the writer's typing included. Not
    /// observed: a keystroke redraws nothing through it.
    @ObservationIgnored private var shown = ""
    @ObservationIgnored private var root: URL?

    var selectedPage: Page? { pages.first { $0.id == selectedPageId } }
    var pageOrder: [String] { pages.map(\.title) }

    /// **The notebook as the manifest has it now**, its note and its record.
    /// A new note (Scribe's first page) is read; a page gone moves the
    /// selection to the first page.
    func show(notebook: ResearchItem, noteId: String?, record: NotebookRecord, root: URL) {
        self.root = root
        notebookId = notebook.id
        let next = NotebookReading.pages(of: notebook).map { Page(id: $0.id, title: $0.title, path: $0.path) }
        if next != pages { pages = next }
        if record != self.record { self.record = record }
        if noteId != self.noteId {
            self.noteId = noteId
            reload()
        }
        if selectedPageId == nil || !pages.contains(where: { $0.id == selectedPageId }) {
            if let first = pages.first { select(first.id) } else { selectedPageId = nil }
        }
        recomputeStates()
    }

    /// The writer chose a page: its section's text replaces the editor's.
    func select(_ pageId: String) {
        guard pages.contains(where: { $0.id == pageId }) else { return }
        selectedPageId = pageId
        replaceEditorText()
    }

    /// **The writer typed on the chosen page**: the body composed with this
    /// page's section holding `text`, and handed to the door's debounce.
    /// A page with no section yet gains one in page order once it holds
    /// words. Nothing is written while the note does not read.
    func typed(_ text: String) {
        guard let noteId, let page = selectedPage, loadFailure == nil, let environment else { return }
        shown = text
        let hasSection = sections.section(forPage: page.title) != nil
        guard hasSection || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let next = sections.replacingSection(forPage: page.title, with: text, pageOrder: pageOrder)
        guard next != body else { return }
        adopt(body: next)
        environment.schedule(noteId, next)
    }

    /// **The note's file read again** (a write behind the desk moved its
    /// reload signal, or the note is new to it). While the door still holds
    /// an edit typed after that write, the file's sections are kept and this
    /// page's typed text is put back over them, and saved again: nobody's
    /// write is undone but this page's, and the writer's words stand.
    func reload() {
        guard let environment else { return }
        guard let noteId else {
            loadFailure = nil
            adopt(body: "")
            replaceEditorText()
            return
        }
        let (load, bytes) = environment.read(noteId)
        switch load {
        case .unreadable(let reason):
            loadFailure = reason
            adopt(body: "")
            replaceEditorText()
        case .text(let text):
            environment.wasRead(noteId, bytes ?? Data(text.utf8))
            loadFailure = nil
            if environment.hasPending(noteId), let page = selectedPage, editor.pageId == page.id {
                let merged = TranscriptionSections(parsing: text)
                    .replacingSection(forPage: page.title, with: shown, pageOrder: pageOrder)
                adopt(body: merged)
                if merged != text { environment.schedule(noteId, merged) }
                return
            }
            adopt(body: text)
            replaceEditorText()
        }
    }

    // MARK: - Derived

    private func adopt(body next: String) {
        body = next
        let parsed = TranscriptionSections(parsing: next)
        if parsed != sections { sections = parsed }
        recomputeStates()
        environment?.bodyChanged(notebookId, parsed)
    }

    /// The chosen page's section text into the editor; the generation moves
    /// only when what the editor shows changes, so a re-read that finds the
    /// writer's own words leaves the caret where it is.
    private func replaceEditorText() {
        let text = selectedPage.flatMap { sections.section(forPage: $0.title)?.text } ?? ""
        guard editor.pageId != selectedPageId || shown != text else { return }
        shown = text
        editor = EditorText(pageId: selectedPageId, text: text, generation: editor.generation + 1)
    }

    private func recomputeStates() {
        var next: [String: NotebookReview.PageState] = [:]
        for page in pages {
            next[page.id] = NotebookReview.state(of: NotebookReview.Page(id: page.id, title: page.title),
                                                 sections: sections, record: record)
        }
        if next != states { states = next }
        let strip = root.map(thumbnails(root:)) ?? []
        if strip != thumbnails { thumbnails = strip }
    }

    // MARK: - What the writer is told (pure)

    /// **A page's line under its thumbnail**: its check once it has text,
    /// else whether it was read. A page that could not be read, or that
    /// changed since it was checked, warns.
    static func caption(hasSection: Bool, state: NotebookReview.PageState?,
                        read: NotebookRecord.State) -> (text: String, warns: Bool) {
        guard hasSection else {
            switch read {
            case .failed: return (couldNotBeRead, true)
            case .unread, .read: return (notReadYet, false)
            }
        }
        switch state ?? .unchecked {
        case .unchecked: return (unchecked, false)
        case .checked: return (checked, false)
        case .changedSinceChecked: return (changedSinceChecked, true)
        }
    }

    static let unchecked = "Unchecked"
    static let checked = "Checked"
    static let changedSinceChecked = "Changed since checked"
    static let notReadYet = "Not read yet"
    static let couldNotBeRead = "Couldn\u{2019}t be read"

    /// **The line over the chosen page's text**, or nil: why it has no text
    /// yet. A page whose read failed says why (the record's sentence).
    static func pageNotice(title: String, hasSection: Bool, page: NotebookRecord.Page) -> String? {
        guard !hasSection else { return nil }
        switch page.state {
        case .failed:
            return "\(title) couldn\u{2019}t be read" + (page.failure.map { " \u{2014} \($0)" } ?? ".")
        case .unread, .read:
            return "\(title) hasn\u{2019}t been read yet. Type its text here, or transcribe it."
        }
    }

    /// The thumbnails, in the notebook's order.
    private func thumbnails(root: URL) -> [PageThumbnail] {
        pages.map { page in
            let caption = Self.caption(hasSection: sections.section(forPage: page.title) != nil,
                                       state: states[page.id], read: record.page(page.id).state)
            return PageThumbnail(id: page.id, title: page.title,
                                 source: page.path.map { RowThumbnails.Source(path: $0, root: root) },
                                 caption: caption.text, warns: caption.warns)
        }
    }
}

extension NotebookDeskModel.Environment {
    /// The project's note door and the tree's cache.
    @MainActor
    static func production(store: ProjectStore, documentStore: DocumentStore,
                           reading: NotebookReading?) -> NotebookDeskModel.Environment {
        NotebookDeskModel.Environment(
            read: { [weak store] noteId in
                guard let store,
                      let note = TreeWalk.find(id: noteId, in: store.manifest.research), let path = note.path else {
                    return (.text(""), nil)
                }
                // A synced path that leaves the project reads as unreadable (tripwire 58).
                do { return ResearchNoteLoad.readWithBytes(try store.resolvedProjectPath(path)) } catch {
                    return (.unreadable(error.localizedDescription), nil)
                }
            },
            wasRead: { [weak documentStore] noteId, bytes in
                documentStore?.researchNoteWasRead(itemId: noteId, bytes: bytes)
            },
            schedule: { [weak documentStore] noteId, body in
                documentStore?.scheduleNoteSave(itemId: noteId, text: body)
            },
            hasPending: { [weak documentStore] noteId in
                documentStore?.researchNoteHasPendingSave(itemId: noteId) ?? false
            },
            bodyChanged: { [weak reading] notebookId, sections in
                reading?.transcriptionChanged(notebookId: notebookId, sections: sections)
            })
    }
}

/// **What the desk may offer on a page, the mount's answer** (D11): Read
/// Again on a page through the tree's own verb, hidden where the row's menu
/// hides it (read-through, the posture). Built in `CentreColumn` from the
/// same read-through answer as the notebook's strip.
struct NotebookDeskVerbs {
    let reading: NotebookReading
    let offer: (ResearchItem) -> NotebookReadingOffer?
    let perform: (NotebookReadingOffer.Verb) -> Void
}

/// **The desk** (handwritten pages plan 3, D1, Task 3): the centre for a
/// notebook. The chosen page's photograph on the left, its text on the
/// right, the pages beneath. The text is the notebook's `Transcription`
/// note's section for that page, saved through the note door
/// (`NotebookDeskModel`). Locked, as the note editor is, in read-through, where
/// this Mac may not change the notebook's research (RULING-65), on a
/// view-only share, and where two pages share a title.
struct NotebookDesk: View {
    let store: ProjectStore
    let documentStore: DocumentStore
    let notebook: ResearchItem
    /// Read-through or the research posture (the mount's answers).
    let locked: Bool
    var shareIsReadOnly: Bool = false
    var verbs: NotebookDeskVerbs? = nil

    @State private var model = NotebookDeskModel()
    @Environment(UserPreferences.self) private var userPreferences

    /// The notebook's `Transcription` note, as Scribe finds it.
    private var noteId: String? {
        (notebook.children ?? []).first { NotebookReading.isTranscriptionNote($0) }?.id
    }

    private var record: NotebookRecord { verbs?.reading.records[notebook.id] ?? NotebookRecord() }

    private var duplicate: String? { NotebookReading.duplicateRefusal(notebook) }

    var body: some View {
        VStack(spacing: 0) {
            if model.pages.isEmpty {
                ContentUnavailableView("This notebook has no pages", systemImage: "book.pages",
                                       description: Text("Add photographs to it in Research."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    PhotographView(source: model.selectedPage?.path.map { RowThumbnails.Source(path: $0, root: store.url) },
                                   label: model.selectedPage.map { "Photograph of \($0.title)" } ?? "")
                        .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
                    textSide
                        .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                PageThumbnailStrip(pages: model.thumbnails, selected: model.selectedPageId,
                                   select: { model.select($0) })
                    .frame(height: PageThumbnailStrip.side + 56)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            model.environment = .production(store: store, documentStore: documentStore, reading: verbs?.reading)
            model.show(notebook: notebook, noteId: noteId, record: record, root: store.url)
        }
        .onChange(of: notebook) { _, next in
            model.show(notebook: next, noteId: noteId, record: record, root: store.url)
        }
        .onChange(of: record) { _, next in
            model.show(notebook: notebook, noteId: noteId, record: next, root: store.url)
        }
        // A write behind the desk (Scribe, a marker rename, the assistant, an
        // outside change): re-read. Observes this note's count only.
        .onChange(of: noteId.map { documentStore.researchNoteReloadCount(itemId: $0) }) { _, _ in model.reload() }
        // The door hears an outside change to the note only while an editor
        // holds it open.
        .task(id: noteId) {
            guard let noteId else { return }
            await documentStore.holdResearchNoteOpen(itemId: noteId)
        }
        // The desk going away lands what is pending now, not at the timer.
        .onDisappear {
            guard let noteId else { return }
            Task { [documentStore] in await documentStore.settleResearchNoteEdits(itemId: noteId) }
        }
    }

    @ViewBuilder
    private var textSide: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let page = model.selectedPage {
                pageHeader(page)
                Divider()
            }
            if noteId == nil {
                ContentUnavailableView("No transcription yet", systemImage: "text.viewfinder",
                                       description: Text("Transcribe reads each page into a note beside its photograph."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure = model.loadFailure {
                ContentUnavailableView {
                    Label("The transcription can\u{2019}t be read", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Maugham couldn\u{2019}t read \u{201C}\(ScribeIngest.noteTitle)\u{201D}. It has not been changed.\n\n\(failure)")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DeskTextView(text: model.editor,
                             font: Self.font(userPreferences.typography),
                             editable: !locked && !shareIsReadOnly && duplicate == nil && model.selectedPage != nil,
                             onEdit: { model.typed($0) })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func pageHeader(_ page: NotebookDeskModel.Page) -> some View {
        let hasSection = model.sections.section(forPage: page.title) != nil
        let caption = NotebookDeskModel.caption(hasSection: hasSection, state: model.states[page.id],
                                                read: model.record.page(page.id).state)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(page.title).font(.headline)
                Text(caption.text)
                    .font(.callout)
                    .foregroundStyle(caption.warns ? Color.orange : Color.secondary)
                Spacer(minLength: 4)
                if let item = (notebook.children ?? []).first(where: { $0.id == page.id }),
                   let offer = verbs?.offer(item) {
                    Button(offer.title) { verbs?.perform(offer.verb) }
                        .disabled(offer.refusal != nil)
                        .help(offer.refusal ?? "")
                        .accessibilityHint(offer.refusal ?? "")
                }
            }
            if let duplicate {
                Text(duplicate).font(.callout).foregroundStyle(.secondary)
            } else if noteId != nil, let notice = NotebookDeskModel.pageNotice(
                title: page.title, hasSection: hasSection, page: model.record.page(page.id)) {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// The writer's own typeface and size, as the note editor uses.
    static func font(_ typography: TypographySettings) -> NSFont {
        NSFont(name: typography.fontFamily, size: CGFloat(typography.fontSize))
            ?? .systemFont(ofSize: CGFloat(typography.fontSize))
    }

    /// The item whose research posture locks the desk: the notebook's
    /// `Transcription` note where it has one (the text the desk writes),
    /// else the notebook. Asked by the mount (`CentreColumn`), once.
    @MainActor
    static func postureItem(for id: String, in store: ProjectStore) -> String {
        ScribeIngest.transcriptionNote(in: id, store: store)?.id ?? id
    }
}

/// An underline the text side draws over a range of the page's text (a
/// doubt, Task 4), with what VoiceOver and the tooltip say of it.
struct DeskTextUnderline: Equatable {
    let range: NSRange
    let note: String
}

/// **A request to select and show a range of the page's text**: each new
/// `ticket` is acted on once (Task 4's Next Doubt).
struct DeskTextReveal: Equatable {
    let ticket: Int
    let range: NSRange
}

/// **The desk's text side: one page's text, plain** (D2 (B)). An
/// `NSTextView` that owns its text while mounted: the model replaces it only
/// when `text.generation` moves, and typing comes back through `onEdit`.
/// Setting the text from here never calls `textDidChange`, so no flag guards
/// the round trip (tripwire 2). Each replacement starts a fresh undo stack:
/// ⌘Z never reaches into another page's text.
struct DeskTextView: NSViewRepresentable {
    let text: NotebookDeskModel.EditorText
    let font: NSFont
    let editable: Bool
    var underlines: [DeskTextUnderline] = []
    var reveal: DeskTextReveal? = nil
    let onEdit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onEdit: onEdit) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = true
        scroll.hasVerticalScroller = true
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = NSSize(width: 14, height: 12)
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel("Transcribed text")
        context.coordinator.apply(self, to: textView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onEdit = onEdit
        guard let textView = scroll.documentView as? NSTextView else { return }
        context.coordinator.apply(self, to: textView)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onEdit: (String) -> Void
        /// The page's own undo stack, never the window's.
        let undo = UndoManager()
        private var generation: Int?
        private var drawn: [DeskTextUnderline] = []
        private var revealTicket: Int?

        init(onEdit: @escaping (String) -> Void) { self.onEdit = onEdit }

        func apply(_ view: DeskTextView, to textView: NSTextView) {
            if textView.font != view.font {
                textView.font = view.font
                textView.typingAttributes[.font] = view.font
            }
            if textView.isEditable != view.editable { textView.isEditable = view.editable }
            if generation != view.text.generation {
                generation = view.text.generation
                undo.removeAllActions()
                textView.string = view.text.text
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.scrollToBeginningOfDocument(nil)
                drawn = []
            }
            if drawn != view.underlines, let layout = textView.layoutManager {
                let whole = NSRange(location: 0, length: (textView.string as NSString).length)
                layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: whole)
                layout.removeTemporaryAttribute(.toolTip, forCharacterRange: whole)
                for underline in view.underlines where NSMaxRange(underline.range) <= whole.length {
                    layout.addTemporaryAttributes([
                        .underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
                        .underlineColor: NSColor.systemOrange,
                        .toolTip: underline.note,
                    ], forCharacterRange: underline.range)
                }
                drawn = view.underlines
            }
            if let reveal = view.reveal, reveal.ticket != revealTicket {
                revealTicket = reveal.ticket
                let length = (textView.string as NSString).length
                if NSMaxRange(reveal.range) <= length {
                    textView.setSelectedRange(reveal.range)
                    textView.scrollRangeToVisible(reveal.range)
                }
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            onEdit(textView.string)
        }
    }
}
