import SwiftUI
import MaughamCore

/// **What the writer is offered on a notebook or one of its pages** (handwritten
/// pages plan 2, D12, D14): Transcribe (or Transcribe Remaining Pages), Stop
/// Reading while the notebook is being read, Read Again on any page of a
/// notebook. Drawn disabled, with its reason as help, while Claude is off,
/// another run holds Scribe, or two pages share a title.
struct NotebookReadingOffer: Equatable {
    enum Verb: Equatable {
        case transcribe(notebookId: String)
        case stopReading
        case readAgain(notebookId: String, pageId: String)
    }

    let verb: Verb
    let title: String
    /// Why it is drawn disabled; nil when it may be pressed.
    let refusal: String?

    static let transcribeTitle = "Transcribe"
    static let transcribeRemainingTitle = "Transcribe Remaining Pages"
    static let stopReadingTitle = "Stop Reading"
    static let readAgainTitle = "Read Again"
}

/// **Read Again over text that is not Scribe's to replace, asked** (D7;
/// plan 3, D4): the page named, and Replace calls the verb again consenting to
/// replace exactly the text the writer was asked about (`consentedHash`), so
/// an edit made after they answered is still kept.
struct ReadAgainAsk: Equatable {
    let notebookId: String
    let pageId: String
    let pageTitle: String
    /// The hash of the section's text when the writer was asked.
    let consentedHash: String
    /// Why it asks (`ScribeOrchestrator.standing`): the writer's edit, text
    /// Scribe holds no record of, or a page the writer checked.
    let standing: ScribeOrchestrator.Standing

    var title: String {
        switch standing {
        case .checked:
            return "\(pageTitle) is checked. Read it again and replace its text?"
        case .writersEdit:
            return "\(pageTitle)\u{2019}s text has been edited. Read it again and replace your edits?"
        case .notRecorded, .mayReplace:
            return "\(pageTitle) already has text. Read it again and replace that text?"
        }
    }
    static let confirmTitle = "Replace"
}

/// **What a finished run tells the writer once** (the banner), and which
/// notebook Show goes to.
struct NotebookReadingNotice: Equatable {
    let notebookId: String
    let message: String
}

/// **The window's account of Scribe, cached for the tree** (tripwire 4): each
/// notebook's record and its row's line, read off the disk when the research
/// changes, a run moves, or a record arrives from another Mac
/// (`NotebookReadingModifier`), never in a row's body. The offers and the
/// lines are pure functions below, of (notebook, record, run, AI toggle).
@Observable @MainActor
final class NotebookReading {

    /// The roster's Scribe, set by the window's wiring; nil before it.
    @ObservationIgnored weak var scribe: ScribeOrchestrator?
    private(set) var claudeIsOn = false
    private(set) var liveNotebookId: String?
    private(set) var runState: ScribeOrchestrator.RunState = .idle
    /// Each notebook's record, by notebook id, as the writer sees it: a
    /// page recorded read whose section is gone from the note reads unread
    /// (`asShown`).
    private(set) var records: [String: NotebookRecord] = [:]
    /// Each notebook row's line, by notebook id; absent says nothing.
    private(set) var lines: [String: String] = [:]
    /// Each notebook's `Transcription` note's mark (plan 3, D10), by the
    /// note's id, while any page is unchecked; absent says nothing.
    private(set) var noteLines: [String: String] = [:]
    /// Each notebook's page, by page id → its notebook: a page row's offer
    /// finds its notebook here, never by walking the tree in a row's body
    /// (tripwire 4).
    private(set) var notebookOfPage: [String: ResearchItem] = [:]
    @ObservationIgnored private var notebooks: [ResearchItem] = []
    /// Each notebook's record as it reads on disk, before `asShown`.
    @ObservationIgnored private var stored: [String: NotebookRecord] = [:]
    /// Each notebook's `Transcription` note, parsed, as last read or typed.
    @ObservationIgnored private var transcriptions: [String: TranscriptionSections] = [:]
    /// Each notebook's `Transcription` note's id, where it has one.
    @ObservationIgnored private var notes: [String: String] = [:]
    /// Pages the desk keeps checked while its typing settles (D3), by
    /// notebook id: page id → the hash its section is kept checked at.
    @ObservationIgnored private var kept: [String: [String: String]] = [:]

    /// Every notebook's record read again, and the lines with them.
    /// `transcription` reads a notebook's `Transcription` note body (nil when
    /// it has none, or it will not read).
    func reload(research: [ResearchItem], projectURL: URL,
                transcription: (ResearchItem) -> String? = { _ in nil }) {
        notebooks = TreeWalk.collect(in: research) { $0.isNotebook }
        var next: [String: NotebookRecord] = [:]
        var pages: [String: ResearchItem] = [:]
        stored = [:]
        transcriptions = [:]
        notes = [:]
        for notebook in notebooks {
            let record = NotebookRecord.load(forNotebook: notebook.id, in: projectURL)
            stored[notebook.id] = record
            let note = (notebook.children ?? []).first { Self.isTranscriptionNote($0) }
            let body = note.map { transcription($0) } ?? ""
            let sections = body.map(TranscriptionSections.init(parsing:))
            if let sections, let note {
                transcriptions[notebook.id] = sections
                notes[notebook.id] = note.id
            }
            next[notebook.id] = sections.map {
                Self.asShown(record, pages: Self.pages(of: notebook), sections: $0)
            } ?? record
            for page in Self.pages(of: notebook) { pages[page.id] = notebook }
        }
        if next != records { records = next }
        if pages != notebookOfPage { notebookOfPage = pages }
        recompute()
    }

    /// **A notebook's `Transcription` note changed here** (the desk's
    /// typing, plan 3 Task 3): its record as shown is derived again from
    /// `sections`, with no disk read. A note save posts no event and moves no
    /// manifest, so the desk, which made the text, says so.
    /// `keptChecked` is the desk's pages it keeps checked while their typing
    /// settles (D3): page id → the section hash kept.
    func transcriptionChanged(notebookId: String, sections: TranscriptionSections,
                              keptChecked: [String: String] = [:]) {
        guard let notebook = notebooks.first(where: { $0.id == notebookId }),
              let record = stored[notebookId] else { return }
        transcriptions[notebookId] = sections
        kept[notebookId] = keptChecked.isEmpty ? nil : keptChecked
        let shown = Self.asShown(record, pages: Self.pages(of: notebook), sections: sections)
        if records[notebookId] != shown { records[notebookId] = shown }
        recompute()
    }

    /// **A notebook's record written here** (the desk's check, plan 3): the
    /// cache takes it with no disk read of the rest, so the desk and the rows
    /// follow at once whether or not the presenter reports the write.
    func recordWritten(notebookId: String, record: NotebookRecord) {
        guard let notebook = notebooks.first(where: { $0.id == notebookId }) else { return }
        stored[notebookId] = record
        let shown = transcriptions[notebookId].map {
            Self.asShown(record, pages: Self.pages(of: notebook), sections: $0)
        } ?? record
        if records[notebookId] != shown { records[notebookId] = shown }
        recompute()
    }

    /// A notebook's `Transcription` note, as Scribe finds it (by its title).
    static func isTranscriptionNote(_ item: ResearchItem) -> Bool {
        item.kind == .document && item.isTheWritersText && item.title == ScribeIngest.noteTitle
    }

    /// **The record as the writer sees it**: a page recorded read whose
    /// section is not in the note (the note or the section deleted) is
    /// unread, as Transcribe treats it.
    static func asShown(_ record: NotebookRecord, pages: [ResearchItem],
                        sections: TranscriptionSections) -> NotebookRecord {
        var shown = record
        for page in pages where record.page(page.id).state == .read
            && sections.section(forPage: page.title) == nil {
            shown.pages[page.id]?.state = .unread
        }
        return shown
    }

    /// The run and the toggle as they are now.
    func follow(runState: ScribeOrchestrator.RunState, liveNotebookId: String?, claudeIsOn: Bool) {
        if self.runState != runState { self.runState = runState }
        if self.liveNotebookId != liveNotebookId { self.liveNotebookId = liveNotebookId }
        if self.claudeIsOn != claudeIsOn { self.claudeIsOn = claudeIsOn }
        recompute()
    }

    private func recompute() {
        var next: [String: String] = [:]
        var marks: [String: String] = [:]
        for notebook in notebooks {
            let record = records[notebook.id] ?? NotebookRecord()
            let checked = transcriptions[notebook.id].map {
                Self.checkedCount(notebook: notebook, sections: $0, record: record, kept: kept[notebook.id] ?? [:])
            }
            if let line = Self.statusLine(notebook: notebook, record: record, runState: runState, checked: checked) {
                next[notebook.id] = line
            }
            if let note = notes[notebook.id], let checked,
               let mark = Self.transcriptionMark(checked: checked, of: Self.pages(of: notebook).count) {
                marks[note] = mark
            }
        }
        if next != lines { lines = next }
        if marks != noteLines { noteLines = marks }
    }

    /// **The notebooks that are `piece`'s research** (a piece row's Show
    /// Pages): linked to it or in its research, as the tree's one answer
    /// says (`ResearchHomes`, cached by the tree), in research order.
    func notebooks(of piece: StructureItem, homes: ResearchHomes) -> [ResearchItem] {
        notebooks.filter { homes.homes(of: $0.id).contains(piece.id) }
    }

    /// **A tree row's line**: a notebook's, or its `Transcription` note's mark.
    /// Any other row reads neither, so it is not redrawn as they move.
    func line(for item: ResearchItem) -> String? {
        if item.isNotebook { return lines[item.id] }
        if Self.isTranscriptionNote(item) { return noteLines[item.id] }
        return nil
    }

    /// Whether `id` is a notebook's `Transcription` note this cache follows.
    func isTranscriptionNoteOfANotebook(_ id: String) -> Bool { notes.values.contains(id) }

    /// How many of the notebook's pages are checked (`NotebookReview.state`),
    /// a page the desk keeps checked while its typing settles counting.
    static func checkedCount(notebook: ResearchItem, sections: TranscriptionSections,
                             record: NotebookRecord, kept: [String: String] = [:]) -> Int {
        pages(of: notebook).filter { page in
            let section = sections.section(forPage: page.title)
            if let hash = kept[page.id], section?.contentHash == hash { return true }
            return NotebookReview.state(confirmedHash: record.page(page.id).confirmedHash, section: section) == .checked
        }.count
    }

    /// **The `Transcription` note's mark** (D10): "Unchecked transcription ·
    /// 2 of 4 pages checked" until every page is; then none.
    static func transcriptionMark(checked: Int, of pages: Int) -> String? {
        guard pages > 0, checked < pages else { return nil }
        return "Unchecked transcription \u{00B7} \(checked) of \(pages) \(pages == 1 ? "page" : "pages") checked"
    }

    /// The offer on `item` (a notebook, or a page of one); nil where none
    /// is. `mayChange` false (read-through, the posture) hides it. A row that
    /// is neither reads none of the run's state, so it is not redrawn as a
    /// run moves.
    func offer(for item: ResearchItem, mayChange: Bool = true) -> NotebookReadingOffer? {
        guard mayChange else { return nil }
        let notebook: ResearchItem?
        if item.isNotebook {
            notebook = nil
        } else if item.type == .asset, item.kind == .image {
            guard let found = notebookOfPage[item.id] else { return nil }
            notebook = found
        } else {
            return nil
        }
        let recordId = notebook?.id ?? item.id
        return Self.offer(for: item, notebook: notebook, record: records[recordId] ?? NotebookRecord(),
                          liveNotebookId: liveNotebookId, claudeIsOn: claudeIsOn)
    }

    /// Why the inbox's Transcribe… is drawn disabled, or nil.
    var inboxRefusal: String? {
        if scribe == nil { return Self.notWired }
        return Self.refusal(liveNotebookId: liveNotebookId, claudeIsOn: claudeIsOn, notebookId: nil)
    }

    // MARK: - The pure answers

    /// A notebook's pages: its photographs, in order (its notes are not pages).
    static func pages(of notebook: ResearchItem) -> [ResearchItem] {
        (notebook.children ?? []).filter { $0.type == .asset && $0.kind == .image }
    }

    /// **The offer** on a notebook (`notebook` nil) or on a page of
    /// `notebook`. Transcribe is not offered once every page is read; Read
    /// Again on any page, whatever its state (text Scribe holds no record of
    /// is replaced only after asking, D7).
    static func offer(for item: ResearchItem, notebook: ResearchItem?, record: NotebookRecord,
                      liveNotebookId: String?, claudeIsOn: Bool) -> NotebookReadingOffer? {
        if let notebook {
            guard notebook.isNotebook else { return nil }
            return NotebookReadingOffer(
                verb: .readAgain(notebookId: notebook.id, pageId: item.id),
                title: NotebookReadingOffer.readAgainTitle,
                refusal: refusal(liveNotebookId: liveNotebookId, claudeIsOn: claudeIsOn, notebookId: notebook.id)
                    ?? titleRefusal(notebook))
        }
        guard item.isNotebook else { return nil }
        let pages = pages(of: item)
        guard !pages.isEmpty else { return nil }
        if liveNotebookId == item.id {
            return NotebookReadingOffer(verb: .stopReading, title: NotebookReadingOffer.stopReadingTitle,
                                        refusal: nil)
        }
        let read = pages.filter { record.page($0.id).state == .read }.count
        guard read < pages.count else { return nil }
        return NotebookReadingOffer(
            verb: .transcribe(notebookId: item.id),
            title: read == 0 ? NotebookReadingOffer.transcribeTitle : NotebookReadingOffer.transcribeRemainingTitle,
            refusal: refusal(liveNotebookId: liveNotebookId, claudeIsOn: claudeIsOn, notebookId: item.id)
                ?? titleRefusal(item))
    }

    /// **Why a notebook's pages cannot be told apart in its note**, said:
    /// two pages sharing a title, or a title that cannot head a section
    /// (`TranscriptionSections.canBeMarker`); nil when every title is its own
    /// and can. Scribe refuses with the same (`ScribeOrchestrator.admit`).
    static func titleRefusal(_ notebook: ResearchItem) -> String? {
        let titles = pages(of: notebook).map(\.title)
        if let title = ScribeOrchestrator.duplicateTitle(in: titles) { return duplicateTitle(title) }
        return ScribeOrchestrator.unmarkableTitle(in: titles).map(unmarkableTitle)
    }

    static func duplicateTitle(_ title: String) -> String {
        "Two pages are both called \u{201C}\(title)\u{201D}. Rename one, then transcribe."
    }

    static func unmarkableTitle(_ title: String) -> String {
        "A page called \u{201C}\(title)\u{201D} can\u{2019}t head its text in the transcription. Rename it, then transcribe."
    }

    /// Claude off first (the toggle's own sentence, D14), then a run that
    /// holds Scribe: this notebook's or another's.
    static func refusal(liveNotebookId: String?, claudeIsOn: Bool, notebookId: String?) -> String? {
        if !claudeIsOn { return claudeIsOff }
        guard let liveNotebookId else { return nil }
        return liveNotebookId == notebookId ? thisNotebookIsBeingRead : anotherNotebookIsBeingRead
    }

    /// The app's existing sentence for Claude being off, in Scribe's words.
    static var claudeIsOff: String {
        RoundNarrative.failureCopy(.disabledByToggle, session: .transcription)
    }
    static let thisNotebookIsBeingRead = "This notebook is being read."
    static let anotherNotebookIsBeingRead =
        "Another notebook is being read. Stop it, or wait for it to finish."
    static let notWired = "Reading isn\u{2019}t ready in this window yet. Try again in a moment."

    /// **A notebook row's line**: live from the run ("Reading page 3 of 6",
    /// the NOTEBOOK's page, found by id), else from the record ("3 of 6 pages
    /// read", "Page 4 couldn't be read"). A blank page was read. Nothing read
    /// and nothing failed says nothing.
    /// `checked`, where the note was read, adds the checked count (D10).
    static func statusLine(notebook: ResearchItem, record: NotebookRecord,
                           runState: ScribeOrchestrator.RunState, checked: Int? = nil) -> String? {
        let pages = pages(of: notebook)
        guard !pages.isEmpty else { return nil }
        switch runState {
        case .reading(let id, _, _, let pageId) where id == notebook.id:
            if let index = pages.firstIndex(where: { $0.id == pageId }) {
                return "Reading page \(index + 1) of \(pages.count)"
            }
        case .checking(let id, _, _, let pageId) where id == notebook.id:
            if let index = pages.firstIndex(where: { $0.id == pageId }) {
                return "Checking page \(index + 1) of \(pages.count)"
            }
        default:
            break
        }
        let read = pages.filter { record.page($0.id).state == .read }.count
        let failed = pages.filter { record.page($0.id).state == .failed }
        var parts: [String] = []
        if read > 0 || !failed.isEmpty {
            parts.append("\(read) of \(pages.count) \(pages.count == 1 ? "page" : "pages") read")
        }
        if let checked, checked > 0 { parts.append("\(checked) of \(pages.count) checked") }
        switch failed.count {
        case 0: break
        case 1: parts.append("\(failed[0].title) couldn\u{2019}t be read")
        default: parts.append("\(failed.count) pages couldn\u{2019}t be read")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// **A refused verb, said** — nil for `.asksBeforeReplacing`, which is
    /// asked (`ReadAgainAsk`), never said.
    static func sentence(for refusal: ScribeOrchestrator.Refusal) -> String? {
        switch refusal {
        case .notWired: return notWired
        case .claudeIsOff: return claudeIsOff
        case .busy: return anotherNotebookIsBeingRead
        case .notANotebook: return "This notebook has no pages to read."
        case .noSuchPage: return "That page is no longer in the notebook."
        case .nothingToRead: return "Every page of this notebook has been read."
        case .duplicatePageTitle(let title): return duplicateTitle(title)
        case .unmarkablePageTitle(let title): return unmarkableTitle(title)
        case .asksBeforeReplacing: return nil
        }
    }

    /// **What a run that just ended tells the writer, once** — nil when there
    /// is nothing beyond the row's line: pages that failed (with the reason),
    /// pages whose edits were kept, pages that are blank, checks that did not
    /// run (not one the writer stopped), and a run that could not start.
    static func notice(for state: ScribeOrchestrator.RunState,
                       notebookTitle: (String) -> String?) -> NotebookReadingNotice? {
        let notebookId: String
        let sentences: [String]
        switch state {
        case .idle, .reading, .checking:
            return nil
        case .finished(let summary):
            notebookId = summary.notebookId
            sentences = Self.sentences(summary)
        case .failed(let id, .run(let failure)):
            notebookId = id
            sentences = [RoundNarrative.failureCopy(failure, session: .transcription)]
        case .failed(let id, .refused(let sentence)):
            notebookId = id
            sentences = [sentence]
        case .failed(let id, .everyPageFailed(let summary)):
            notebookId = id
            sentences = Self.sentences(summary)
        }
        guard !sentences.isEmpty else { return nil }
        let title = notebookTitle(notebookId).map { "\u{201C}\($0)\u{201D}: " } ?? ""
        return NotebookReadingNotice(notebookId: notebookId,
                                     message: title + sentences.joined(separator: " "))
    }

    private static func sentences(_ summary: ScribeOrchestrator.Summary) -> [String] {
        var failed: [(reason: String, titles: [String])] = []
        var unchecked: [(reason: String, titles: [String])] = []
        var kept: [String] = []
        var unrecorded: [String] = []
        var checked: [String] = []
        var notRecorded: [String] = []
        var blank: [String] = []
        func add(_ title: String, _ reason: String, to groups: inout [(reason: String, titles: [String])]) {
            if let at = groups.firstIndex(where: { $0.reason == reason }) {
                groups[at].titles.append(title)
            } else {
                groups.append((reason, [title]))
            }
        }
        for page in summary.pages {
            switch page.outcome {
            case .failed(let reason): add(page.pageTitle, reason, to: &failed)
            case .keptWritersText: kept.append(page.pageTitle)
            case .keptUnrecordedText: unrecorded.append(page.pageTitle)
            case .keptCheckedText: checked.append(page.pageTitle)
            case .writtenNotRecorded: notRecorded.append(page.pageTitle)
            case .blank(let checkFailure):
                blank.append(page.pageTitle)
                if let checkFailure, checkFailure != ScribeOrchestrator.checkStopped {
                    add(page.pageTitle, checkFailure, to: &unchecked)
                }
            case .read(let checkFailure?) where checkFailure != ScribeOrchestrator.checkStopped:
                add(page.pageTitle, checkFailure, to: &unchecked)
            case .read: break
            }
        }
        var out = failed.map { "\(listed($0.titles)) couldn\u{2019}t be read \u{2014} \($0.reason)" }
        if !kept.isEmpty { out.append("Your edits to \(listed(kept)) were kept.") }
        if !unrecorded.isEmpty {
            out.append("\(listed(unrecorded)) already \(unrecorded.count == 1 ? "has" : "have") text in "
                       + "Transcription. Use Read Again to replace it.")
        }
        if !checked.isEmpty {
            out.append("\(listed(checked)) \(checked.count == 1 ? "is" : "are") checked, so "
                       + "\(checked.count == 1 ? "it was" : "they were") not read again.")
        }
        if !notRecorded.isEmpty {
            out.append("\(listed(notRecorded))\u{2019}s text was written to Transcription, but Maugham "
                       + "couldn\u{2019}t record reading it, so Read Again will ask before replacing it.")
        }
        out += unchecked.map { "\(listed($0.titles)) couldn\u{2019}t be checked \u{2014} \($0.reason)" }
        if !blank.isEmpty { out.append("\(listed(blank)) \(blank.count == 1 ? "is" : "are") blank.") }
        return out
    }

    /// "Page 1", "Page 1 and Page 3", "Page 1, Page 2 and Page 3".
    static func listed(_ titles: [String]) -> String {
        guard titles.count > 1 else { return titles.first ?? "" }
        return titles.dropLast().joined(separator: ", ") + " and " + titles[titles.count - 1]
    }
}

/// **A notebook or a page, as the centre shows it** (D12): its line and its
/// verb, drawn as a visible control beside the row menu's.
struct NotebookReadingStrip: View {
    let line: String?
    let offer: NotebookReadingOffer?
    let perform: (NotebookReadingOffer.Verb) -> Void

    var body: some View {
        if line != nil || offer != nil {
            HStack(spacing: 8) {
                Image(systemName: "book.pages")
                    .foregroundStyle(.secondary)
                if let line {
                    Text(line)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let offer {
                    Button(offer.title) { perform(offer.verb) }
                        .disabled(offer.refusal != nil)
                        .help(offer.refusal ?? "")
                        .accessibilityHint(offer.refusal ?? "")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
        }
    }
}
