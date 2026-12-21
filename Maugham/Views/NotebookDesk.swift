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
        /// `kept` is the pages the desk keeps checked while their typing
        /// settles (D3): page id → the section hash kept.
        var bodyChanged: @MainActor (_ notebookId: String, _ sections: TranscriptionSections,
                                     _ kept: [String: String]) -> Void
        /// The door lands what it holds for the note now (`settleResearchNoteEdits`).
        var settle: @MainActor (_ noteId: String) async -> Void
        /// One page of the notebook's record changed and written whole
        /// (`ScribeIngest.updatePage`, the record's one writer); the record
        /// as written, or nil when it would not write.
        var updateRecord: @MainActor (_ notebookId: String, _ pageId: String,
                                      _ change: (inout NotebookRecord.Page) -> Void) -> NotebookRecord?
        /// Hands the door's flush (⌘S, a window's close, ⌘Q) work to run once
        /// the note's pending save has landed, keyed by its owner; nil takes
        /// it back (`DocumentStore.followNoteFlush`). The restamp rides it.
        var followFlush: @MainActor (_ owner: ObjectIdentifier,
                                     _ work: (@MainActor () async -> Void)?) -> Void = { _, _ in }

        /// **This environment, unable to write**: the page view beside the
        /// manuscript reads through the desk's model and must never write
        /// the note, clear the door's memory of a write behind an editor
        /// (`wasRead`), write the record, or join a flush; a re-read shows
        /// the file as it is, never merged with typing it does not hold.
        func readOnly() -> Environment {
            var copy = self
            copy.wasRead = { _, _ in }
            copy.schedule = { _, _ in }
            // Nothing pending is ever this model's: a re-read shows the file.
            copy.hasPending = { _ in false }
            copy.bodyChanged = { _, _, _ in }
            copy.updateRecord = { _, _, _ in nil }
            copy.followFlush = { _, _ in }
            return copy
        }
    }

    /// One of the chosen page's open doubts, as the desk shows it.
    struct Doubt: Equatable {
        let doubt: NotebookRecord.Doubt
        /// Where its words are in the page's text; nil when they are there
        /// more than once (which of them Scribe meant is not known, so none is
        /// underlined) or the doubt quotes nothing.
        let range: NSRange?
        /// How many times its words are in the page's text.
        let occurrences: Int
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
    /// The chosen page's open doubts, against the text the editor holds
    /// (Task 4, D5): derived as it changes, never in a body.
    private(set) var doubts: [Doubt] = []
    /// The doubt Next Doubt is on, an index into `doubts`; nil before the
    /// first press on this page.
    private(set) var doubtCursor: Int?
    /// The crossed-out passage the header's line is on.
    private(set) var leftOutCursor: Int?
    /// Asks the text side to select and show a doubt's words (a new ticket each time).
    private(set) var reveal: DeskTextReveal?
    /// Asks the photograph to zoom to a region (a new ticket each time).
    private(set) var focus: PhotographFocus?
    /// Why the last verb wrote nothing, in the writer's words; nil when it did.
    var verbFailure: String?
    /// **Why the text typed on this page is not being saved**, in the
    /// writer's words (plan 3 review, F1); nil while it is. The typed text
    /// stays in the view; nothing reaches the door until it would read back
    /// as typed.
    private(set) var typingRefusal: String?
    @ObservationIgnored private var ticket = 0
    /// The body the door holds or will (the last composed or read).
    @ObservationIgnored private var body = ""
    /// What the text view holds now, the writer's typing included. Not
    /// observed: a keystroke redraws nothing through it.
    @ObservationIgnored private var shown = ""
    @ObservationIgnored private var root: URL?
    /// **Checked pages the writer is typing on at the desk** (D3): page id →
    /// the text typed. Each reads Checked while its section holds exactly
    /// that, and is stamped again against what the door saves
    /// (`restampKept`), never against what was only typed.
    @ObservationIgnored private var keptChecked: [String: String] = [:]
    @ObservationIgnored private var restampTask: Task<Void, Never>?
    /// **The chosen page's texts this desk has shown or typed** since the
    /// page was put in the editor (each as `contentHash(ofText:)`): a re-read
    /// whose section for the page is none of them was changed from outside.
    @ObservationIgnored private var knownPageText: Set<String> = []
    /// How long after the last keystroke the kept check is stamped: past the
    /// door's own debounce, so the save has usually landed by then.
    @ObservationIgnored var restampDelay: Duration = .milliseconds(1500)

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
        if selectedPageId != pageId {
            doubtCursor = nil
            leftOutCursor = nil
            verbFailure = nil
        }
        selectedPageId = pageId
        replaceEditorText()
        recomputeDoubts()
    }

    /// **The writer typed on the chosen page**: the body composed with this
    /// page's section holding `text`, and handed to the door's debounce.
    /// A page with no section yet gains one in page order once it holds
    /// words. Nothing is written while the note does not read.
    ///
    /// **The body is saved only when it reads back as typed** (plan 3 review,
    /// F1): the same sections, this page's holding exactly `text`. Core
    /// escapes a marker-shaped line, so this holds for anything typed on a
    /// page whose title can head a section; a title that cannot is refused
    /// with its own sentence. Otherwise nothing is handed to the door and
    /// `typingRefusal` says so; the typed text stays in the view.
    func typed(_ text: String) {
        guard let noteId, let page = selectedPage, loadFailure == nil, let environment else { return }
        shown = text
        recomputeDoubts()
        knownPageText.insert(TranscriptionSections.contentHash(ofText: text))
        guard TranscriptionSections.canBeMarker(page.title) else {
            typingRefusal = NotebookReading.unmarkableTitle(page.title)
            return
        }
        let hasSection = sections.section(forPage: page.title) != nil
        guard hasSection || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let next = sections.replacingSection(forPage: page.title, with: text, pageOrder: pageOrder)
        guard Self.readsBack(next, page: page.title, text: text,
                             sections: sections.sections.count + (hasSection ? 0 : 1)) else {
            typingRefusal = Self.typingNotSaved
            return
        }
        typingRefusal = nil
        guard next != body else { return }
        // D3: typed beside its photograph, a checked page stays checked.
        if states[page.id] == .checked { keptChecked[page.id] = text }
        adopt(body: next)
        environment.schedule(noteId, next)
        if !keptChecked.isEmpty { scheduleRestamp() }
    }

    /// Whether `body` holds `count` sections, page `title`'s holding `text`.
    static func readsBack(_ body: String, page title: String, text: String, sections count: Int) -> Bool {
        let parsed = TranscriptionSections(parsing: body)
        return parsed.sections.count == count
            && parsed.section(forPage: title)?.contentHash == TranscriptionSections.contentHash(ofText: text)
    }

    static let typingNotSaved =
        "This page\u{2019}s text isn\u{2019}t being saved: the transcription wouldn\u{2019}t read it back as typed. Undo the last change and it saves again."

    /// **The note's file read again** (a write behind the desk moved its
    /// reload signal, or the note is new to it). While the door still holds
    /// an edit typed after that write, the file's sections are kept and this
    /// page's typed text is put back over them, and saved again: nobody's
    /// write is undone but this page's, and the writer's words stand.
    ///
    /// **A write that changed THIS page is not marked read** (plan 3 review):
    /// the door still remembers it was written behind the editor, so the save
    /// that puts the writer's text over it keeps it as a version first and
    /// says so once (`ResearchNoteDoor.typedOverTextWrittenBehind`, or the
    /// outside-change sentence). A write to other pages merges silently.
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
            loadFailure = nil
            if environment.hasPending(noteId), let page = selectedPage, editor.pageId == page.id {
                let incoming = TranscriptionSections(parsing: text)
                if let theirs = incoming.section(forPage: page.title)?.contentHash, knownPageText.contains(theirs) {
                    environment.wasRead(noteId, bytes ?? Data(text.utf8))
                }
                let merged = incoming.replacingSection(forPage: page.title, with: shown, pageOrder: pageOrder)
                adopt(body: merged)
                if merged != text { environment.schedule(noteId, merged) }
                return
            }
            environment.wasRead(noteId, bytes ?? Data(text.utf8))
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
        tellTheTree()
    }

    private func tellTheTree() {
        environment?.bodyChanged(notebookId, sections, keptChecked.mapValues {
            TranscriptionSections.contentHash(ofText: $0)
        })
    }

    /// The chosen page's section text into the editor; the generation moves
    /// only when what the editor shows changes, so a re-read that finds the
    /// writer's own words leaves the caret where it is.
    private func replaceEditorText() {
        let text = selectedPage.flatMap { sections.section(forPage: $0.title)?.text } ?? ""
        guard editor.pageId != selectedPageId || shown != text else { return }
        shown = text
        knownPageText = [TranscriptionSections.contentHash(ofText: text)]
        typingRefusal = nil
        editor = EditorText(pageId: selectedPageId, text: text, generation: editor.generation + 1)
        recomputeDoubts()
    }

    // MARK: - Confirm (Task 5, D3)

    /// **Lands what the desk typed and stamps the pages it keeps checked**:
    /// the door saves, then each kept page whose SAVED section is exactly
    /// what was typed is stamped against it. A page whose saved text is
    /// anything else (a refused save, someone else's write) is let go and
    /// reads Changed since checked. Every verb that reads the saved text
    /// (Confirm, Place…) and the desk going away call it first.
    func settle() async {
        restampTask?.cancel()
        restampTask = nil
        guard let noteId, let environment else { return }
        let asked = keptChecked
        // Nothing kept waits once this is done: the flush need not ask again.
        defer { if keptChecked.isEmpty { environment.followFlush(ObjectIdentifier(self), nil) } }
        await environment.settle(noteId)
        guard !asked.isEmpty else { return }
        let saved: TranscriptionSections?
        if case .text(let text) = environment.read(noteId).load {
            saved = TranscriptionSections(parsing: text)
        } else {
            saved = nil
        }
        var written: NotebookRecord?
        for (pageId, typed) in asked where keptChecked[pageId] == typed {
            // Typed on again while the door saved: the next settle has it.
            keptChecked[pageId] = nil
            guard let page = pages.first(where: { $0.id == pageId }),
                  let section = saved?.section(forPage: page.title),
                  section.contentHash == TranscriptionSections.contentHash(ofText: typed) else { continue }
            let stamped = environment.updateRecord(notebookId, pageId) { stored in
                // Unconfirmed meanwhile: the writer's word stands.
                guard stored.confirmedHash != nil else { return }
                stored.confirmedHash = section.contentHash
                stored.confirmedAt = Date()
            }
            // Not recorded: the text is saved; the page reads Changed since
            // checked, and says so.
            if stamped == nil { verbFailure = Self.checkNotKept(page.title) }
            written = stamped ?? written
        }
        if let written, written != record { record = written }
        recomputeStates()
        tellTheTree()
    }

    /// The restamp after the typing settles: on a timer while the desk is
    /// open, and on the door's own flush (⌘S, the window's close, ⌘Q) if that
    /// comes first, so a check typed on just before quitting is kept.
    private func scheduleRestamp() {
        environment?.followFlush(ObjectIdentifier(self)) { [self] in await self.settle() }
        restampTask?.cancel()
        let delay = restampDelay
        restampTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.settle()
        }
    }

    /// The chosen page's state.
    var selectedState: NotebookReview.PageState? { selectedPage.flatMap { states[$0.id] } }

    /// **Confirm Page** (⌘↩): the page's text, as SAVED, checked against its
    /// photograph. The desk's typing lands first (`settle`), so a check never
    /// covers words it did not see; the stamp is the saved section's hash,
    /// and only when that is exactly the text on the desk. Then the next page
    /// not checked is chosen. False, with `verbFailure` said, when nothing
    /// was stamped. (Open doubts are asked about by the view, before this.)
    @discardableResult
    func confirm() async -> Bool {
        guard let page = selectedPage, let noteId, let environment, loadFailure == nil else { return false }
        await settle()
        guard selectedPageId == page.id else { return false }
        guard case .text(let saved) = environment.read(noteId).load,
              let section = TranscriptionSections(parsing: saved).section(forPage: page.title) else {
            verbFailure = Self.nothingToConfirm(page.title)
            return false
        }
        guard section.contentHash == TranscriptionSections.contentHash(ofText: shown) else {
            // Nothing of the writer's waits: show the saved text, so "look
            // again" looks at it and the next Confirm can stamp it.
            if !environment.hasPending(noteId) { reload() }
            verbFailure = Self.changedAsItWasSaved
            return false
        }
        let written = environment.updateRecord(notebookId, page.id) { stored in
            stored.confirmedHash = section.contentHash
            stored.confirmedAt = Date()
        }
        guard adoptWritten(written) else { return false }
        if let next = Self.nextUnchecked(after: page.id, in: pages.map(\.id), states: states) {
            select(next)
        }
        return true
    }

    /// **Unconfirm**: the page's check taken back; its text is untouched.
    @discardableResult
    func unconfirm() -> Bool {
        guard let page = selectedPage, let environment else { return false }
        keptChecked[page.id] = nil
        let written = environment.updateRecord(notebookId, page.id) { stored in
            stored.confirmedHash = nil
            stored.confirmedAt = nil
        }
        let done = adoptWritten(written)
        tellTheTree()
        return done
    }

    /// The first page after `pageId`, round to the start, that is not
    /// checked; nil when every other page is.
    static func nextUnchecked(after pageId: String, in order: [String],
                              states: [String: NotebookReview.PageState]) -> String? {
        guard let at = order.firstIndex(of: pageId) else { return nil }
        let rest = order[(at + 1)...] + order[..<at]
        return rest.first { states[$0] != .checked }
    }

    static func nothingToConfirm(_ title: String) -> String {
        "\(title) has no text to confirm yet. Type it here, or transcribe it."
    }
    static let changedAsItWasSaved =
        "This page\u{2019}s saved text isn\u{2019}t the text shown here, so it wasn\u{2019}t confirmed. Look again, then confirm."

    /// The question Confirm Page asks over open doubts.
    static func confirmQuestion(title: String, openDoubts: Int) -> String {
        "\(title) has \(openDoubts) open \(openDoubts == 1 ? "doubt" : "doubts"). Confirm it anyway?"
    }

    static let confirmTitle = "Confirm Page"
    static let unconfirmTitle = "Unconfirm"

    // MARK: - Doubts and what was left out (Task 4)

    /// The chosen page's open doubts against the editor's text, the cursor
    /// kept on the same doubt where it still stands.
    private func recomputeDoubts() {
        let next = selectedPage.map { Self.doubts(of: record.page($0.id), inText: shown) } ?? []
        guard next != doubts else { return }
        let current = doubtCursor.flatMap { doubts.indices.contains($0) ? doubts[$0].doubt : nil }
        doubts = next
        doubtCursor = current.flatMap { held in next.firstIndex { $0.doubt == held } }
    }

    /// **Next Doubt** (⌘'): the next open doubt on this page, after the one
    /// the desk is on, round to the first. Its words are selected where they
    /// are known, and the photograph zooms to its region (or fits the page,
    /// with none). Nothing to do with none open.
    func nextDoubt() {
        guard !doubts.isEmpty else { return }
        let next = doubtCursor.map { ($0 + 1) % doubts.count } ?? 0
        doubtCursor = next
        let doubt = doubts[next]
        ticket += 1
        if let range = doubt.range { reveal = DeskTextReveal(ticket: ticket, range: range) }
        focus = PhotographFocus(ticket: ticket, region: doubt.doubt.region)
    }

    /// The doubt Next Doubt is on, while it is still open.
    var currentDoubt: Doubt? {
        doubtCursor.flatMap { doubts.indices.contains($0) ? doubts[$0] : nil }
    }

    /// **Settle the current doubt as it stands** (D5): the words are right as
    /// written. Writes the record, never the note. False, with
    /// `verbFailure` said, when the record would not write.
    @discardableResult
    func settleCurrentDoubt() -> Bool {
        guard let page = selectedPage, let doubt = currentDoubt?.doubt, let environment else { return false }
        let written = environment.updateRecord(notebookId, page.id) { stored in
            for index in stored.doubts.indices
            where stored.doubts[index].quote == doubt.quote && stored.doubts[index].reason == doubt.reason {
                stored.doubts[index].settled = true
            }
        }
        return adoptWritten(written)
    }

    /// The crossed-out passages Scribe left out of the chosen page.
    var leftOut: [NotebookRecord.LeftOut] {
        selectedPage.map { record.page($0.id).leftOut } ?? []
    }

    /// **The header's left-out line, pressed**: the photograph zooms to the
    /// next crossed-out passage that has a place on the page, round to the first.
    func nextLeftOut() {
        let placed = leftOut.indices.filter { leftOut[$0].region != nil }
        guard !placed.isEmpty else { return }
        let next = leftOutCursor.flatMap { at in placed.first { $0 > at } } ?? placed[0]
        leftOutCursor = next
        ticket += 1
        focus = PhotographFocus(ticket: ticket, region: leftOut[next].region)
    }

    /// The outlines over the photograph: each open doubt's and each passage
    /// left out, the one the desk is on drawn strong.
    var regions: [PhotographRegion] {
        var out: [PhotographRegion] = []
        for (index, doubt) in doubts.enumerated() {
            guard let region = doubt.doubt.region else { continue }
            out.append(PhotographRegion(region: region, style: index == doubtCursor ? .current : .plain))
        }
        for (index, passage) in leftOut.enumerated() {
            guard let region = passage.region else { continue }
            out.append(PhotographRegion(region: region, style: index == leftOutCursor ? .current : .plain))
        }
        return out
    }

    /// A record this desk wrote, taken; else the failure said.
    private func adoptWritten(_ written: NotebookRecord?) -> Bool {
        guard let written else {
            verbFailure = Self.recordNotWritten
            return false
        }
        verbFailure = nil
        if written != record { record = written }
        recomputeStates()
        return true
    }

    static let recordNotWritten =
        "Maugham couldn\u{2019}t record that, so nothing changed. Try again in a moment."

    /// A restamp that would not write: the typing was saved; only the check
    /// was not kept.
    static func checkNotKept(_ title: String) -> String {
        "\(title)\u{2019}s text was saved, but its check couldn\u{2019}t be kept, so it reads Changed since checked. Confirm it again."
    }

    private func recomputeStates() {
        var next: [String: NotebookReview.PageState] = [:]
        for page in pages {
            var state = NotebookReview.state(of: NotebookReview.Page(id: page.id, title: page.title),
                                             sections: sections, record: record)
            if let typed = keptChecked[page.id], record.page(page.id).confirmedHash != nil,
               sections.section(forPage: page.title)?.contentHash == TranscriptionSections.contentHash(ofText: typed) {
                state = .checked
            }
            next[page.id] = state
        }
        if next != states { states = next }
        let strip = root.map(thumbnails(root:)) ?? []
        if strip != thumbnails { thumbnails = strip }
        recomputeDoubts()
    }

    // MARK: - Doubts against the text (pure)

    /// **A page's open doubts, each placed in `text` by its quote**
    /// (`NotebookReview.standing` decides open). Words found once are
    /// underlined there; words found more than once are not underlined at
    /// all, since which of them Scribe meant is not recorded and an underline
    /// on the wrong words would send the writer to check the wrong place.
    static func doubts(of page: NotebookRecord.Page, inText text: String) -> [Doubt] {
        page.doubts.compactMap { doubt in
            guard NotebookReview.standing(of: doubt, inText: text) == .open else { return nil }
            // Core's one matcher, the standing's own (plan 3 review).
            let found = NotebookReview.occurrences(of: doubt.quote, in: text)
            return Doubt(doubt: doubt, range: found.count == 1 ? found[0] : nil, occurrences: found.count)
        }
    }

    /// The line under the header for the doubt the desk is on.
    static func doubtLine(_ doubt: Doubt) -> String {
        let words = doubt.doubt.quote.isEmpty ? "" : " \u{201C}\(doubt.doubt.quote)\u{201D}"
        var line = "Scribe wasn\u{2019}t sure of\(words): \(doubt.doubt.reason)"
        if doubt.occurrences > 1 {
            line += " These words are on this page \(doubt.occurrences) times, so none is underlined."
        }
        return line
    }

    /// "1 crossed-out passage left out" / "3 crossed-out passages left out".
    static func leftOutLine(count: Int) -> String {
        "\(count) crossed-out \(count == 1 ? "passage" : "passages") left out"
    }

    static let nextDoubtTitle = "Next Doubt"
    static let keepAsWrittenTitle = "Keep as Written"
    static let noOpenDoubts = "No open doubts on this page."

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
            bodyChanged: { [weak reading] notebookId, sections, kept in
                reading?.transcriptionChanged(notebookId: notebookId, sections: sections, keptChecked: kept)
            },
            settle: { [weak documentStore] noteId in
                await documentStore?.settleResearchNoteEdits(itemId: noteId)
            },
            updateRecord: { [weak store, weak reading] notebookId, pageId, change in
                guard let store,
                      ScribeIngest.updatePage(pageId, of: notebookId, in: store.url, change) else { return nil }
                let record = NotebookRecord.load(forNotebook: notebookId, in: store.url)
                reading?.recordWritten(notebookId: notebookId, record: record)
                return record
            },
            followFlush: { [weak documentStore] owner, work in
                documentStore?.followNoteFlush(owner, work)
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
    /// Place…'s window navigations (Task 6); nil draws Place… without them.
    var placing: NotebookPlacingVerbs? = nil
}

/// **The desk** (handwritten pages plan 3, D1, Task 3): the centre for a
/// notebook. The chosen page's photograph on the left, its text on the
/// right, the pages beneath. The text is the notebook's `Transcription`
/// note's section for that page, saved through the note door
/// (`NotebookDeskModel`). Locked, as the note editor is, in read-through, where
/// this Mac may not change the notebook's research (RULING-65), on a
/// view-only share, and where two pages share a title or one has a title that cannot head its text.
struct NotebookDesk: View {
    let store: ProjectStore
    let documentStore: DocumentStore
    let notebook: ResearchItem
    /// Read-through or the research posture (the mount's answers).
    let locked: Bool
    /// Why it is locked, in the writer's words (the line over the desk says
    /// it too); nil where nothing locks it.
    var lockReason: String? = nil
    var shareIsReadOnly: Bool = false
    var verbs: NotebookDeskVerbs? = nil

    @State private var model = NotebookDeskModel()
    /// The page Confirm Page asks about, over its open doubts.
    @State private var confirmAsk: NotebookDeskModel.Page?
    /// What Place… places, while its sheet is up.
    @State private var placeComposition: NotebookReview.Composition?
    @Environment(UserPreferences.self) private var userPreferences

    /// The notebook's `Transcription` note, as Scribe finds it.
    private var noteId: String? {
        (notebook.children ?? []).first { NotebookReading.isTranscriptionNote($0) }?.id
    }

    private var record: NotebookRecord { verbs?.reading.records[notebook.id] ?? NotebookRecord() }

    private var titleRefusal: String? { NotebookReading.titleRefusal(notebook) }

    var body: some View {
        VStack(spacing: 0) {
            if model.pages.isEmpty {
                ContentUnavailableView("This notebook has no pages", systemImage: "book.pages",
                                       description: Text("Add photographs to it in Research."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    PhotographView(source: model.selectedPage?.path.map { RowThumbnails.Source(path: $0, root: store.url) },
                                   regions: model.regions, focus: model.focus,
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
        .confirmationDialog(
            confirmAsk.map { NotebookDeskModel.confirmQuestion(title: $0.title, openDoubts: model.doubts.count) } ?? "",
            isPresented: Binding(get: { confirmAsk != nil }, set: { if !$0 { confirmAsk = nil } })
        ) {
            Button(NotebookDeskModel.confirmTitle) {
                confirmAsk = nil
                Task { await model.confirm() }
            }
            Button("Cancel", role: .cancel) { confirmAsk = nil }
        }
        .sheet(isPresented: Binding(get: { placeComposition != nil },
                                    set: { if !$0 { placeComposition = nil } })) {
            if let placeComposition {
                NotebookPlaceSheet(store: store, notebookId: notebook.id, composition: placeComposition,
                                   placing: verbs?.placing, onDone: { self.placeComposition = nil })
            }
        }
        // The desk going away lands what is pending now, not at the timer,
        // and stamps the checked pages typed on (D3).
        .onDisappear {
            Task { [model] in await model.settle() }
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
                             editable: !locked && !shareIsReadOnly && titleRefusal == nil && model.selectedPage != nil,
                             underlines: model.doubts.compactMap { doubt in
                                 doubt.range.map { DeskTextUnderline(range: $0, note: doubt.doubt.reason) }
                             },
                             reveal: model.reveal,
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
                if hasSection { nextDoubtButton }
                if let item = (notebook.children ?? []).first(where: { $0.id == page.id }),
                   let offer = verbs?.offer(item) {
                    Button(offer.title) { verbs?.perform(offer.verb) }
                        .disabled(offer.refusal != nil)
                        .help(offer.refusal ?? "")
                        .accessibilityHint(offer.refusal ?? "")
                }
                if model.record.page(page.id).confirmedHash != nil {
                    Button(NotebookDeskModel.unconfirmTitle) { model.unconfirm() }
                        .disabled(changeRefusal != nil)
                        .help(changeRefusal ?? "Take back this page\u{2019}s check. Its text is not changed.")
                        .accessibilityHint(changeRefusal ?? "")
                }
                if model.selectedState != .checked {
                    let refusal = confirmRefusal(hasSection: hasSection)
                    Button(NotebookDeskModel.confirmTitle) { askToConfirm(page) }
                        .keyboardShortcut(Self.confirmKey, modifiers: .command)
                        .disabled(refusal != nil)
                        .help(refusal ?? "This page\u{2019}s text says what its photograph says (\u{2318}\u{21A9})")
                        .accessibilityHint(refusal ?? "")
                }
                // Place… reads the notebook and writes no research; what it
                // writes (a new piece) asks its own door.
                Button(NotebookPlacing.placeTitle) { openPlace() }
                    .disabled(titleRefusal != nil || model.loadFailure != nil)
                    .help(titleRefusal ?? "Put the checked pages into the manuscript")
            }
            if let titleRefusal {
                Text(titleRefusal).font(.callout).foregroundStyle(.secondary)
            } else if noteId != nil, let notice = NotebookDeskModel.pageNotice(
                title: page.title, hasSection: hasSection, page: model.record.page(page.id)) {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            reviewLines
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// **Why the desk's verbs that change something are drawn disabled**
    /// (D11), the mount's answer: read-through, the research posture, a
    /// view-only share; nil when they may act.
    private var changeRefusal: String? {
        if let lockReason, locked { return lockReason }
        if locked { return Self.lockedFallback }
        if shareIsReadOnly { return Self.shareRefusal }
        return nil
    }

    static let lockedFallback = "This notebook can\u{2019}t be changed here."
    static let shareRefusal = "This book is shared with you to read, so its notebook can\u{2019}t be changed."

    /// The page's doubts and what Scribe left out (Task 4), under its header.
    @ViewBuilder
    private var reviewLines: some View {
        let leftOut = model.leftOut
        if !leftOut.isEmpty {
            let line = NotebookDeskModel.leftOutLine(count: leftOut.count)
            if leftOut.contains(where: { $0.region != nil }) {
                Button(line) { model.nextLeftOut() }
                    .buttonStyle(.link)
                    .font(.callout)
                    .help("Show each one on the photograph")
            } else {
                Text(line).font(.callout).foregroundStyle(.secondary)
            }
        }
        if let doubt = model.currentDoubt {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(NotebookDeskModel.doubtLine(doubt))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(NotebookDeskModel.keepAsWrittenTitle) { model.settleCurrentDoubt() }
                    .disabled(changeRefusal != nil)
                    .help(changeRefusal ?? "The words are right as written: settle this doubt.")
                    .accessibilityHint(changeRefusal ?? "")
            }
        }
        if let refusal = model.typingRefusal {
            Text(refusal).font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let failure = model.verbFailure {
            Text(failure).font(.callout).foregroundStyle(.orange)
        }
    }

    /// **Next Doubt (⌘')**: drawn while the page has text; disabled, saying
    /// so, when none of its doubts is open. It moves nothing but the view, so
    /// read-through and the posture do not refuse it.
    @ViewBuilder
    private var nextDoubtButton: some View {
        Button(NotebookDeskModel.nextDoubtTitle) { model.nextDoubt() }
            .keyboardShortcut(NotebookDesk.nextDoubtKey, modifiers: .command)
            .disabled(model.doubts.isEmpty)
            .help(model.doubts.isEmpty ? NotebookDeskModel.noOpenDoubts
                  : "Go to the next words Scribe wasn\u{2019}t sure of (\u{2318}')")
            .accessibilityHint(model.doubts.isEmpty ? NotebookDeskModel.noOpenDoubts : "")
    }

    /// ⌘' (Next Doubt), the desk's own key, listed in `KeyboardShortcuts`.
    static let nextDoubtKey: KeyEquivalent = "'"
    /// ⌘↩ (Confirm Page), likewise.
    static let confirmKey: KeyEquivalent = .return

    /// Why Confirm Page is drawn disabled, or nil: what locks the desk, two
    /// pages with one title, a note that will not read, no text on the page.
    private func confirmRefusal(hasSection: Bool) -> String? {
        if let changeRefusal { return changeRefusal }
        if let titleRefusal { return titleRefusal }
        if model.loadFailure != nil { return "The transcription can\u{2019}t be read." }
        if !hasSection, let page = model.selectedPage { return NotebookDeskModel.nothingToConfirm(page.title) }
        return nil
    }

    /// Place…: the desk's typing lands, then the checked pages as saved.
    private func openPlace() {
        Task { @MainActor in
            await model.settle()
            placeComposition = await NotebookPlacing.composition(of: notebook.id, store: store)
            if placeComposition == nil { model.verbFailure = NotebookPlacing.unreadable }
        }
    }

    /// Confirm Page, asked first over open doubts (D5).
    private func askToConfirm(_ page: NotebookDeskModel.Page) {
        if model.doubts.isEmpty {
            Task { await model.confirm() }
        } else {
            confirmAsk = page
        }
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
