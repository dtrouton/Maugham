import SwiftUI
import MaughamCore

/// **What the writer is offered on a notebook or one of its pages** (handwritten
/// pages plan 2, D12, D14): Transcribe (or Transcribe Remaining Pages), Stop
/// Reading while the notebook is being read, Read Again on a page that was
/// read or failed. Drawn disabled, with its reason as help, while Claude is
/// off or another run holds Scribe.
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

/// **Read Again over the writer's own edit, asked** (D7): the page named, and
/// Replace calls the verb again with the writer's consent.
struct ReadAgainAsk: Equatable {
    let notebookId: String
    let pageId: String
    let pageTitle: String

    var title: String {
        "\(pageTitle)\u{2019}s text has been edited. Read it again and replace your edits?"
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
    /// Each notebook's record, by notebook id.
    private(set) var records: [String: NotebookRecord] = [:]
    /// Each notebook row's line, by notebook id; absent says nothing.
    private(set) var lines: [String: String] = [:]
    @ObservationIgnored private var notebooks: [ResearchItem] = []

    /// Every notebook's record read again, and the lines with them.
    func reload(research: [ResearchItem], projectURL: URL) {
        notebooks = TreeWalk.collect(in: research) { $0.isNotebook }
        var next: [String: NotebookRecord] = [:]
        for notebook in notebooks {
            next[notebook.id] = NotebookRecord.load(forNotebook: notebook.id, in: projectURL)
        }
        if next != records { records = next }
        recompute()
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
        for notebook in notebooks {
            if let line = Self.statusLine(notebook: notebook, record: records[notebook.id] ?? NotebookRecord(),
                                          runState: runState) {
                next[notebook.id] = line
            }
        }
        if next != lines { lines = next }
    }

    /// The offer on `item` (a notebook, or a page of one) in `research`; nil
    /// where none is. `mayChange` false (read-through, the posture) hides it.
    func offer(for item: ResearchItem, in research: [ResearchItem], mayChange: Bool = true)
        -> NotebookReadingOffer? {
        guard mayChange else { return nil }
        let notebook: ResearchItem?
        if item.isNotebook {
            notebook = nil
        } else if item.type == .asset, item.kind == .image {
            notebook = TreeWalk.first(in: research) { ($0.children ?? []).contains { $0.id == item.id } }
            guard notebook?.isNotebook == true else { return nil }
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
    /// Again only on a page that was read or failed.
    static func offer(for item: ResearchItem, notebook: ResearchItem?, record: NotebookRecord,
                      liveNotebookId: String?, claudeIsOn: Bool) -> NotebookReadingOffer? {
        if let notebook {
            guard notebook.isNotebook, record.page(item.id).state != .unread else { return nil }
            return NotebookReadingOffer(
                verb: .readAgain(notebookId: notebook.id, pageId: item.id),
                title: NotebookReadingOffer.readAgainTitle,
                refusal: refusal(liveNotebookId: liveNotebookId, claudeIsOn: claudeIsOn, notebookId: notebook.id))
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
            refusal: refusal(liveNotebookId: liveNotebookId, claudeIsOn: claudeIsOn, notebookId: item.id))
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
    static func statusLine(notebook: ResearchItem, record: NotebookRecord,
                           runState: ScribeOrchestrator.RunState) -> String? {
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
        switch failed.count {
        case 0: break
        case 1: parts.append("\(failed[0].title) couldn\u{2019}t be read")
        default: parts.append("\(failed.count) pages couldn\u{2019}t be read")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// **A refused verb, said** — nil for `.writerEdited`, which is asked
    /// (`ReadAgainAsk`), never said.
    static func sentence(for refusal: ScribeOrchestrator.Refusal) -> String? {
        switch refusal {
        case .notWired: return notWired
        case .claudeIsOff: return claudeIsOff
        case .busy: return anotherNotebookIsBeingRead
        case .notANotebook: return "This notebook has no pages to read."
        case .noSuchPage: return "That page is no longer in the notebook."
        case .nothingToRead: return "Every page of this notebook has been read."
        case .writerEdited: return nil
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
            case .blank: blank.append(page.pageTitle)
            case .read(let checkFailure?) where checkFailure != ScribeOrchestrator.checkStopped:
                add(page.pageTitle, checkFailure, to: &unchecked)
            case .read: break
            }
        }
        var out = failed.map { "\(listed($0.titles)) couldn\u{2019}t be read \u{2014} \($0.reason)" }
        if !kept.isEmpty { out.append("Your edits to \(listed(kept)) were kept.") }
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
