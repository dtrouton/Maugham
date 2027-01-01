import Foundation
import MaughamCore
import os

private let scribeLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham", category: "Scribe")

/// **Scribe's production wiring: one project's stores, as the closures a run
/// executes on.** `TranslatorEnvironment+Project.swift`'s peer: separate from
/// `ScribeOrchestrator.swift` so that file names no store, and every capture
/// weak, so a closed window's project is never held by a closure.
extension ScribeOrchestrator.Environment {

    /// - Parameters:
    ///   - preferences: the AI toggle, read at every verb and every spawn.
    ///   - model: the depth menu's (S8), kept current by `updateModel`.
    @MainActor
    static func production(
        store: ProjectStore,
        documentStore: DocumentStore,
        projectURL: URL,
        preferences: UserPreferences,
        model: String = CompilerOrchestrator.defaultModel
    ) -> ScribeOrchestrator.Environment {
        ScribeOrchestrator.Environment(
            projectId: ProjectIdentifier.id(for: projectURL),
            model: model,
            isEnabled: { [weak preferences] in preferences?.mcpEnabled ?? false },
            notebook: { [weak store] id in store.flatMap { ScribeIngest.notebook(id, in: $0) } },
            record: { id in NotebookRecord.load(forNotebook: id, in: projectURL) },
            transcription: { [weak store, weak documentStore] id in
                guard let store, let note = ScribeIngest.transcriptionNote(in: id, store: store) else {
                    return nil
                }
                await documentStore?.settleResearchNoteEdits(itemId: note.id)
                return ScribeIngest.body(of: note, store: store)
                    .map { store.carryingMarkers(in: $0.text, ofNotebook: id) }
            },
            crossedOut: { [weak documentStore] in
                documentStore?.uiState.crossedOutWriting ?? .leaveOut
            },
            refusal: { [weak store, weak documentStore] id in
                guard let store, let documentStore else { return nil }
                return await ScribeIngest.refusal(id, store: store, documentStore: documentStore)
            },
            writeMCPConfig: {
                try ClaudeCLISession.writeMCPConfig(
                    bridgeBinary: ClaudeCLISession.bridgeBinary,
                    socketPath: BuildVariant.current.mcpSocketPath,
                    to: ClaudeCLISession.sessionConfigDirectory)
            },
            makeRunner: { [weak preferences] configURL, model in
                // Bridged (D1: the page is seen through `read_document`), and
                // keeping no transcript (S7).
                ClaudeCLISession(
                    model: model,
                    confinement: .bridged(mcpConfigPath: configURL),
                    transcript: .notKept,
                    cliOverride: nil,
                    isEnabled: { [weak preferences] in preferences?.mcpEnabled ?? false })
            },
            land: { [weak store, weak documentStore] landing in
                guard let store, let documentStore else { return .abandoned }
                return await ScribeIngest.land(landing, store: store, documentStore: documentStore,
                                               projectURL: projectURL)
            },
            recordFailure: { [weak store] notebookId, pageId, reason in
                guard let store else { return }
                ScribeIngest.updatePage(pageId, of: notebookId, in: store) { page in
                    page.state = .failed
                    page.failure = reason
                }
            },
            recordCheck: { [weak store] notebookId, pageId, result in
                guard let store else { return }
                ScribeIngest.updatePage(pageId, of: notebookId, in: store) { page in
                    switch result {
                    case .success(let doubts):
                        page.doubts = ScribeIngest.merged(page.doubts, doubts)
                        page.checkFailure = nil
                    case .failure(let failure):
                        page.checkFailure = failure.reason
                    }
                }
            })
    }
}

/// **Where a page's read lands** (D4–D7): the `Transcription` note in the
/// notebook, and the notebook's record. The orchestrator reaches it through
/// `Environment.land` from its one parsed-read arm.
enum ScribeIngest {

    /// The note's title (D4).
    static let noteTitle = "Transcription"

    /// The notebook's pages: its image children, in order; its notes are not
    /// pages. Nil for anything that is not a notebook.
    @MainActor
    static func notebook(_ id: String, in store: ProjectStore) -> ScribeOrchestrator.Notebook? {
        guard let group = TreeWalk.find(id: id, in: store.manifest.research), group.isNotebook else {
            return nil
        }
        let pages = (group.children ?? [])
            .filter { $0.type == .asset && $0.kind == .image }
            .map { ScribeOrchestrator.Notebook.Page(id: $0.id, title: $0.title) }
        return ScribeOrchestrator.Notebook(id: id, pages: pages)
    }

    /// The notebook's transcription note: its first text note titled
    /// `Transcription`, or nil.
    @MainActor
    static func transcriptionNote(in notebookId: String, store: ProjectStore) -> ResearchItem? {
        TreeWalk.find(id: notebookId, in: store.manifest.research)?.children?.first {
            $0.kind == .document && $0.isTheWritersText && $0.title == noteTitle
        }
    }

    /// **Why nothing can be written to `notebookId`'s note now**, in the
    /// writer's words, or nil (review wave F5): asked before each page's
    /// session is spent, and again by `land` before it writes. The notebook
    /// gone or no longer a notebook, in read-through, titles that cannot be told
    /// apart, the note door's refusal (RULING-65), the note's file unreadable.
    @MainActor
    static func refusal(_ notebookId: String, store: ProjectStore,
                        documentStore: DocumentStore) async -> String? {
        if let refusal = standingRefusal(notebookId, store: store) { return refusal }
        if let refusal = await documentStore.settledResearchTextRefusal(forANewNoteIn: notebookId, in: store) {
            return ProjectStoreError.couldNotSave(noteTitle) + ": \(refusal.reason)."
        }
        if let note = transcriptionNote(in: notebookId, store: store) {
            await documentStore.settleResearchNoteEdits(itemId: note.id)
            if body(of: note, store: store) == nil { return noteUnreadable }
        }
        return nil
    }

    /// The part of `refusal` the manifest answers, so nothing suspends: also
    /// asked by `land` after its last suspension. A read-through that starts
    /// while the run goes on stops it in the tree's own words (#176 S6). Two
    /// pages sharing a title, or one that cannot head a section, end the run
    /// as they stop one starting (`NotebookReading.titleRefusal`).
    @MainActor
    static func standingRefusal(_ notebookId: String, store: ProjectStore) -> String? {
        guard let group = TreeWalk.find(id: notebookId, in: store.manifest.research) else {
            return notebookGone
        }
        guard group.isNotebook else { return noLongerANotebook }
        if let reading = store.readThroughGate().refusal(.research(notebookId)) {
            return reading.because("\u{201C}\(group.title)\u{201D}")
        }
        return NotebookReading.titleRefusal(group)
    }

    static let notebookGone = "The notebook is no longer in Research, so reading stopped."
    static let noLongerANotebook = "It is no longer a notebook, so reading stopped."
    static let noteUnreadable =
        "The \u{201C}Transcription\u{201D} note couldn\u{2019}t be read, so reading stopped."

    /// A note's text and the bytes it was made from (the door's
    /// compare-and-swap), or nil when the file will not read. A missing file
    /// reads as empty.
    @MainActor
    static func body(of note: ResearchItem, store: ProjectStore)
        -> (text: String, bytes: ResearchNoteExpectation)? {
        guard let path = note.path, let url = try? store.resolvedProjectPath(path) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return ("", .of(nil)) }
        guard let data = try? Data(contentsOf: url), // adr-0018-ok: a research note, not manuscript — no op log to derive from
              let text = String(data: data, encoding: .utf8) else { return nil }
        return (text, .of(data))
    }

    /// **The landing, in D4–D7's order**: `refusal` (the note door's,
    /// RULING-65, among them) before anything is made, which ends the run; the note made on the first page that lands
    /// (taken back if its first body write does not land); the section
    /// replaced only under D7; saved through the note door as the
    /// assistant's, `mustLand`; then the record. Anything that stops it before
    /// the note's text is written writes nothing at all.
    ///
    /// **The page's title and the page order are the manifest's at the write**
    /// (#176 S1): asked after the last suspension, each time round, never
    /// carried from the run, and asked again by the note door just before the
    /// file is written (`stands`), since the save waits too. A rename whose
    /// marker line is not carried into the note yet is read as carried
    /// (`ProjectStore.carryingMarkers`), or the page would get a second section
    /// beside its old one.
    @MainActor
    static func land(_ landing: ScribeOrchestrator.Landing, store: ProjectStore,
                     documentStore: DocumentStore, projectURL: URL) async -> ScribeOrchestrator.Landed {
        if let sentence = await refusal(landing.notebookId, store: store, documentStore: documentStore) {
            return .refused(sentence)
        }
        guard landing.stillWanted() else { return .abandoned }
        let text = landing.read.blank ? "" : landing.read.text

        // Twice over a note that stands; a new one somebody wrote in first is one more.
        for _ in 1...3 {
            guard let note = transcriptionNote(in: landing.notebookId, store: store) else {
                if let landed = await landOnANewNote(landing, text: text, store: store,
                                                     documentStore: documentStore, projectURL: projectURL) {
                    return landed
                }
                continue
            }
            await documentStore.settleResearchNoteEdits(itemId: note.id)
            guard landing.stillWanted() else { return .abandoned }
            // From here to the save nothing suspends.
            let here: Here
            switch present(landing, in: store) {
            case .here(let now): here = now
            case .nowhere(let landed): return landed
            }
            let title = here.place.page.title
            guard let current = body(of: note, store: store) else { return .refused(noteUnreadable) }
            let sections = TranscriptionSections(
                parsing: store.carryingMarkers(in: current.text, ofNotebook: landing.notebookId))
            let page = NotebookRecord.load(forNotebook: landing.notebookId, in: projectURL).page(landing.pageId)
            switch ScribeOrchestrator.standing(section: sections.section(forPage: title),
                                               page: page, consentedHash: landing.consentedHash) {
            case .mayReplace: break
            case .writersEdit: return .keptWritersText
            case .notRecorded: return .keptUnrecordedText
            case .checked: return .keptCheckedText
            }
            let newBody = sections.replacingSection(forPage: title, with: text, pageOrder: here.order)
            switch await documentStore.saveResearchNote(
                itemId: note.id, text: newBody, by: .assistant, mustLand: true,
                expecting: current.bytes, onlyWhile: { stands(here, landing, in: store) },
                notesOnly: true, from: store) {
            case .saved:
                return recordRead(landing, text: text, at: here.place, in: store)
            case .changedSinceTheCallerRead:
                continue
            case .notSaved:
                return .failed(ResearchTextRefusedAndSaid(title: note.title).errorDescription ?? "")
            case .notSavedSilently:
                return .failed(ProjectStoreError.researchTextNotSaved(title: note.title).localizedDescription)
            }
        }
        return .failed(ProjectStoreError.couldNotSave(noteTitle)
                       + ": it changed while the page was being written, so nothing was written.")
    }

    /// The page where the landing finds it: its place, and every page's title
    /// in order (where an inserted section goes).
    private struct Here {
        let place: ScribeOrchestrator.Notebook.Place
        let order: [String]
    }

    private enum Present {
        case here(Here)
        case nowhere(ScribeOrchestrator.Landed)
    }

    @MainActor
    private static func present(_ landing: ScribeOrchestrator.Landing, in store: ProjectStore) -> Present {
        if let sentence = standingRefusal(landing.notebookId, store: store) { return .nowhere(.refused(sentence)) }
        guard let notebook = notebook(landing.notebookId, in: store),
              let place = notebook.place(of: landing.pageId) else { return .nowhere(.pageGone) }
        return .here(Here(place: place, order: notebook.pages.map(\.title)))
    }

    /// Whether what `landing` was written from is still so: the page's title and
    /// the order, the notebook open to writing, and the run wanted.
    @MainActor
    private static func stands(_ here: Here, _ landing: ScribeOrchestrator.Landing, in store: ProjectStore) -> Bool {
        guard landing.stillWanted(), case .here(let now) = present(landing, in: store) else { return false }
        return now.place.page.title == here.place.page.title && now.order == here.order
    }

    /// The first page that lands makes the note (D4), as `add_note` does. The
    /// writer sees it before its text lands, so it is saved over the empty file
    /// only; nil where it is theirs by then, or the notebook changed: `land`
    /// goes round again and finds the note as it stands.
    @MainActor
    private static func landOnANewNote(_ landing: ScribeOrchestrator.Landing, text: String,
                                       store: ProjectStore, documentStore: DocumentStore,
                                       projectURL: URL) async -> ScribeOrchestrator.Landed? {
        if case .nowhere(let landed) = present(landing, in: store) { return landed }
        let created: ResearchItem
        do {
            created = try await store.addResearchTextNote(parentId: landing.notebookId, title: noteTitle, keepingTitle: true)
        } catch {
            return .failed(error.localizedDescription)
        }
        // A queued save for the same path must not land over the body.
        try? await documentStore.flushPendingSave()
        // From here to the save nothing suspends. A page that went while the
        // note was made takes the empty note back with it.
        let here: Here
        switch present(landing, in: store) {
        case .here(let now): here = now
        case .nowhere(let landed):
            return await takeBack(created, after: landed, store: store, documentStore: documentStore)
        }
        let newBody = TranscriptionSections(parsing: "")
            .replacingSection(forPage: here.place.page.title, with: text, pageOrder: here.order)
        let saved = await documentStore.saveResearchNote(
            itemId: created.id, text: newBody, by: .assistant, mustLand: true,
            expecting: .of(Data()), onlyWhile: { stands(here, landing, in: store) }, from: store)
        // A file that will not read is a save that failed, not a note to go back to.
        if saved == .changedSinceTheCallerRead, body(of: created, store: store) != nil {
            guard landing.stillWanted() else {
                return await takeBack(created, after: .abandoned, store: store, documentStore: documentStore)
            }
            if case .nowhere(let landed) = present(landing, in: store) {
                return await takeBack(created, after: landed, store: store, documentStore: documentStore)
            }
            return nil
        }
        guard case .saved = saved else {
            // The empty note goes, so the next read makes one note, not two.
            let error = await store.takeBackUnsavedNewNote(
                created, refusal: saved == .notSaved
                    ? ResearchTextRefusedAndSaid(title: created.title)
                    : ProjectStoreError.researchTextNotSaved(title: created.title))
            return .failed(error.localizedDescription)
        }
        return recordRead(landing, text: text, at: here.place, in: store)
    }

    /// The note made for a page that then landed nowhere goes again, unless the
    /// writer has written in it: then it is theirs, and the next page's. What
    /// the take-back leaves behind is told with the run's own sentence, or in a
    /// notice where the run has none to say.
    @MainActor
    private static func takeBack(_ created: ResearchItem, after landed: ScribeOrchestrator.Landed,
                                 store: ProjectStore, documentStore: DocumentStore) async -> ScribeOrchestrator.Landed {
        await documentStore.settleResearchNoteEdits(itemId: created.id)
        if let written = body(of: created, store: store), !written.text.isEmpty { return landed }
        let why: String
        switch landed {
        case .refused(let sentence): why = sentence
        case .abandoned: why = "Reading stopped."
        default: why = "The page is no longer in the notebook."
        }
        let said = await store.takeBackUnsavedNewNote(created, refusal: NoteNotNeeded(errorDescription: why))
        guard !(said is NoteNotNeeded) else { return landed }
        if case .refused = landed { return .refused(said.localizedDescription) }
        MaughamEvent.postNotice(said.localizedDescription, projectURL: documentStore.projectURL)
        return landed
    }

    /// Why a note that was made is taken back; itself again when it went whole.
    private struct NoteNotNeeded: LocalizedError {
        let errorDescription: String?
    }

    /// The record, after the note's text landed: `read`, the hash of what
    /// Scribe wrote (D7), the read's own doubts and what it left out, and no
    /// check (plan 3, D4: replacing clears it; the page is written whole). A
    /// record that will not write is `.landedNotRecorded`: the words are in
    /// the note, so the page is never told as unread or failed.
    @MainActor
    private static func recordRead(_ landing: ScribeOrchestrator.Landing, text: String,
                                   at place: ScribeOrchestrator.Notebook.Place,
                                   in store: ProjectStore) -> ScribeOrchestrator.Landed {
        let read = landing.read
        let recorded = updatePage(landing.pageId, of: landing.notebookId, in: store) { page in
            page = NotebookRecord.Page(
                state: .read,
                scribeHash: TranscriptionSections.contentHash(ofText: text),
                doubts: merged([], read.doubts),
                leftOut: read.leftOut,
                // Said of the page that stood before it when it was read: the
                // first page had none, and a page moved since has another.
                continuesFromPrevious: landing.previousPageId != nil
                    && place.previous?.id == landing.previousPageId ? read.continuesFromPrevious : nil,
                failure: nil, checkFailure: nil, readAt: Date())
        }
        return recorded ? .landed : .landedNotRecorded
    }

    /// One page of a notebook's record changed and the record written whole.
    /// False (logged) when the write failed.
    ///
    /// **An entry is made only for a page the notebook holds** (#176 S7): a
    /// record destroyed with its notebook while a page was checked is not made
    /// again. An entry that is there is still changed, its page in the Trash
    /// or not: a page put back brings its doubts with it.
    @MainActor
    @discardableResult
    static func updatePage(_ pageId: String, of notebookId: String, in store: ProjectStore,
                           _ change: (inout NotebookRecord.Page) -> Void) -> Bool {
        let projectURL = store.url
        var record = NotebookRecord.load(forNotebook: notebookId, in: projectURL)
        guard record.pages[pageId] != nil
                || notebook(notebookId, in: store)?.place(of: pageId) != nil else { return true }
        var page = record.page(pageId)
        change(&page)
        record.pages[pageId] = page
        do {
            try NotebookRecord.write(record, forNotebook: notebookId, in: projectURL)
            return true
        } catch {
            scribeLog.error("A notebook record was not written: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// `existing` then each of `more` whose quote it does not already hold.
    static func merged(_ existing: [NotebookRecord.Doubt],
                       _ more: [NotebookRecord.Doubt]) -> [NotebookRecord.Doubt] {
        var quotes = Set(existing.map(\.quote))
        var result = existing
        for doubt in more where quotes.insert(doubt.quote).inserted {
            result.append(doubt)
        }
        return result
    }
}
