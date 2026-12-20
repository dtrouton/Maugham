import Foundation
import MaughamCore

/// **Scribe's run: a notebook's pages, a page at a time** (handwritten pages
/// plan 2, D1–D3, D7, D8, S1, S2). Each page is read in a fresh session, its
/// text landed in the notebook's `Transcription` note, then checked in another
/// fresh session, and its doubts recorded; then the next page.
///
/// `TranslatorOrchestrator`'s rails: a closure `Environment` (so a run is
/// driven with no project on disk), generations checked after every
/// suspension, `cancel`/`shutdown`/`detach`, a roster member. What differs:
///
/// - **A fresh BRIDGED session per turn** (S1), ended when its result
///   arrives, and **one user line per session** (S2): the read of page k, the
///   check of page k, each in its own process. The check therefore never sees
///   the read's conversation (D2). The session is held in `runner`, one at a
///   time and never a collection, so the roster census sees it.
/// - **Ingest is `Environment.land`, reached from one arm**: a read that
///   parsed. A failed turn, an unreadable reply and a cancelled turn reach
///   only `recordFailure` (the record, never the note): D8, a failed page
///   writes nothing.
/// - **The writer's words are never overwritten** (D7): `mayReplace` is the
///   one rule, asked before a page's session is spent and again by `land`
///   just before it writes.
///
/// **Cancel kills the turn in flight**, as the translator's does: the page in
/// flight is left as it was (not marked failed: the writer stopped it), every
/// page that landed stays, and the run ends `.finished` with `stopped`. A
/// Cancel while a page is landing lets that page land, then stops.
///
/// **The owner must call `shutdown()`.** `ClaudeCLISession`'s contract, as
/// for every roster member: a released session is a live, billing process.
@Observable @MainActor
final class ScribeOrchestrator {

    // MARK: - What Task 4 reads

    /// What Scribe is doing. A run's states name their notebook, so a row
    /// draws only its own. `page` is 1-based within THIS run's pages and `of`
    /// their count; `pageId` names the page itself.
    enum RunState: Equatable {
        case idle
        case reading(notebookId: String, page: Int, of: Int, pageId: String)
        case checking(notebookId: String, page: Int, of: Int, pageId: String)
        /// The run ended with at least one page read, blank or kept, or was
        /// stopped. Each page's result is in the summary; the record says
        /// the rest at rest.
        case finished(Summary)
        case failed(notebookId: String, failure: Failure)
    }

    /// Why a run ended without reading anything.
    enum Failure: Equatable {
        /// Nothing about any page: no CLI, Claude turned off mid-run, the
        /// bridge config could not be written. No page was marked.
        case run(CompilerRunFailure)
        /// Every page the run tried failed (D8); each is `failed` in the
        /// record with its reason.
        case everyPageFailed(Summary)
    }

    /// One run's account.
    struct Summary: Equatable {
        let notebookId: String
        /// The pages this run took, in page order.
        let pages: [PageResult]
        /// Cancelled by the writer; the pages listed are the ones it reached.
        let stopped: Bool
        let at: Date

        var readCount: Int { pages.filter(\.outcome.landed).count }
        var failedCount: Int { pages.filter { if case .failed = $0.outcome { return true }; return false }.count }
    }

    struct PageResult: Equatable {
        let pageId: String
        let pageTitle: String
        let outcome: PageOutcome
    }

    enum PageOutcome: Equatable {
        /// Landed and checked; `checkFailure` is the check's failure, if it
        /// had one (the page stays read).
        case read(checkFailure: String?)
        /// The page holds no writing: landed as an empty section.
        case blank
        /// Nothing landed; the record holds this reason.
        case failed(String)
        /// The page's section is the writer's (D7) and nobody consented: not
        /// read, nothing written.
        case keptWritersText

        var landed: Bool {
            switch self {
            case .read, .blank: return true
            case .failed, .keptWritersText: return false
            }
        }
    }

    /// Why a verb started nothing. Said plainly; nothing was spawned.
    enum Refusal: Error, Equatable {
        /// No window is wired (before `configure`, after `detach`).
        case notWired
        /// The AI toggle is off.
        case claudeIsOff
        /// A run is going, on this notebook or another (one at a time).
        case busy(notebookId: String)
        /// No such notebook, or it holds no pages.
        case notANotebook
        case noSuchPage
        /// Every page is already read: Transcribe has nothing to do.
        case nothingToRead
        /// Read Again on a page whose section the writer changed (D7): asked
        /// again with `overwritingWritersEdits: true` once they agree.
        case writerEdited(pageTitle: String)
    }

    /// What a verb answers when its run is over.
    enum Outcome: Equatable {
        case refused(Refusal)
        /// The run ended; `runState` says the same.
        case ended(RunState)
        /// A shutdown or detach ended it; nothing after it was written.
        case abandoned
    }

    // MARK: - The environment

    /// A notebook, as a run needs it: its pages in order (its image
    /// children; its notes are not pages).
    struct Notebook: Equatable {
        let id: String
        let pages: [Page]

        struct Page: Equatable {
            let id: String
            let title: String
        }
    }

    /// One parsed read, handed to `land`.
    struct Landing {
        let notebookId: String
        let page: Notebook.Page
        /// Every page's title in order: where an inserted section goes.
        let pageOrder: [String]
        let read: ScribeReport.Read
        /// The first page's `continues_from_previous` is ignored.
        let isFirstPage: Bool
        /// The writer agreed to replace their edit of this page (D7).
        let consent: Bool
        /// False once the run was abandoned: `land` asks before its first
        /// write and writes nothing after a no.
        let stillWanted: @MainActor () -> Bool
    }

    enum Landed: Equatable {
        /// The section and the record hold this read.
        case landed
        /// Nothing written; the reason the record should hold.
        case failed(String)
        /// D7: the section is the writer's. Nothing written.
        case keptWritersText
        /// The run was abandoned before the first write.
        case abandoned
    }

    struct Environment {
        var projectId: String
        var model: String = CompilerOrchestrator.defaultModel
        /// The AI toggle. Asked at every verb; the session asks again at
        /// every spawn.
        var isEnabled: @MainActor () -> Bool
        /// The notebook and its pages, or nil when there is no such notebook.
        var notebook: @MainActor (String) -> Notebook?
        var record: @MainActor (String) -> NotebookRecord
        /// The `Transcription` note's body once its pending edits have
        /// settled, or nil when the notebook has none yet.
        var transcription: @MainActor (String) async -> String?
        /// The book's cross-out setting (D11).
        var crossedOut: @MainActor () -> CrossedOutWriting
        /// The book's names, for the read. Production passes none: the
        /// declared world holds clauses, not a list of names.
        var names: @MainActor () -> [String] = { [] }
        var writeMCPConfig: @MainActor () throws -> URL
        /// `(configPath, model)` → a session that keeps no transcript (S7).
        var makeRunner: @MainActor (URL, String) -> CompilerRunner
        /// **The one ingest**: the note door's refusal, the note made on the
        /// first page that lands, the section replaced under D7, saved by the
        /// assistant, then the record. Reached only from a parsed read.
        var land: @MainActor (Landing) async -> Landed
        /// A page that did not land: `failed` with its reason in the record.
        var recordFailure: @MainActor (_ notebookId: String, _ pageId: String, _ reason: String) -> Void
        /// The check's answer for a page that landed: its doubts merged into
        /// the record, or its failure noted (the page stays read).
        var recordCheck: @MainActor (_ notebookId: String, _ pageId: String,
                                     _ result: Result<[NotebookRecord.Doubt], CheckFailure>) -> Void
    }

    /// Why a check did not answer; the sentence is the record's.
    struct CheckFailure: Error, Equatable {
        let reason: String
    }

    // MARK: - D7

    /// **The one rule for replacing a page's text** (D7): an absent section,
    /// a section still holding exactly what Scribe last wrote, or the
    /// writer's consent. Asked before a page's session is spent and by
    /// `land` just before it writes.
    static func mayReplace(section: TranscriptionSections.Section?, scribeHash: String?,
                           consent: Bool) -> Bool {
        guard let section else { return true }
        return consent || section.contentHash == scribeHash
    }

    // MARK: - State

    private(set) var runState: RunState = .idle

    private var environment: Environment?
    /// The one session, for the turn in flight; nil between turns. Never a
    /// collection: the roster census sees a runner held here.
    private var runner: CompilerRunner?
    private var configURL: URL?
    /// The run in flight: its generation and notebook.
    private var active: (generation: Int, notebookId: String)?
    private var runGeneration = 0
    /// The writer pressed Stop Reading during this generation's run.
    private var stopRequested: Int?

    var isRunning: Bool { active != nil }
    /// The notebook a run is claimed for, from the verb's first moment (before
    /// `runState` names it) to its end; nil when nothing runs. What the
    /// surfaces offer Stop Reading on, and refuse a second run beside.
    var liveNotebookId: String? { active?.notebookId }

    func configure(environment: Environment) {
        self.environment = environment
    }

    /// The depth menu's model (S8). Each turn spawns afresh, so the next
    /// turn has it; a turn in flight keeps its own.
    func updateModel(_ model: String) {
        environment?.model = model
    }

    /// The model the next spawn will use, or nil while unwired.
    var configuredModel: String? { environment?.model }

    // MARK: - The verbs

    /// **Transcribe**: read every unread and failed page, in page order.
    /// Returns when the run ends.
    func transcribe(notebookId: String) async -> Outcome {
        let environment: Environment
        let notebook: Notebook
        switch admit(notebookId) {
        case .failure(let refusal): return .refused(refusal)
        case .success(let admitted): (environment, notebook) = admitted
        }
        let record = environment.record(notebookId)
        let pages = notebook.pages.filter { record.page($0.id).state != .read }
        guard !pages.isEmpty else { return .refused(.nothingToRead) }
        let generation = claim(notebookId)
        return await run(notebook, pages: pages, consent: false, generation: generation)
    }

    /// **Read Again** on one page, whatever its state. Refused with
    /// `.writerEdited` when the writer changed its section and
    /// `overwritingWritersEdits` is false (D7); nothing is spent.
    func readAgain(notebookId: String, pageId: String,
                   overwritingWritersEdits consent: Bool) async -> Outcome {
        let environment: Environment
        let notebook: Notebook
        switch admit(notebookId) {
        case .failure(let refusal): return .refused(refusal)
        case .success(let admitted): (environment, notebook) = admitted
        }
        guard let page = notebook.pages.first(where: { $0.id == pageId }) else {
            return .refused(.noSuchPage)
        }
        let generation = claim(notebookId)
        if !consent {
            let body = await environment.transcription(notebookId)
            guard runGeneration == generation else { return .abandoned }
            let section = TranscriptionSections(parsing: body ?? "").section(forPage: page.title)
            let scribeHash = environment.record(notebookId).page(pageId).scribeHash
            guard Self.mayReplace(section: section, scribeHash: scribeHash, consent: false) else {
                active = nil
                return .refused(.writerEdited(pageTitle: page.title))
            }
        }
        return await run(notebook, pages: [page], consent: consent, generation: generation)
    }

    /// **Stop Reading.** Kills the turn in flight (the translator's
    /// semantics); a page landing lands, then the run stops. What landed
    /// stays.
    func cancel() {
        guard let active else { return }
        stopRequested = active.generation
        runner?.cancelCurrentRun()
    }

    /// End everything: the AI toggle, app quit. The run is abandoned at its
    /// next suspension; nothing after it is written. Stays usable.
    func shutdown() {
        runGeneration &+= 1
        retireSession()
        active = nil
        stopRequested = nil
        switch runState {
        case .reading, .checking: runState = .idle
        case .idle, .finished, .failed: break
        }
    }

    /// The window closing: shut down and drop the window's closures.
    func detach() {
        shutdown()
        environment = nil
    }

    // MARK: - The run

    private func admit(_ notebookId: String) -> Result<(Environment, Notebook), Refusal> {
        guard let environment else { return .failure(.notWired) }
        if let active { return .failure(.busy(notebookId: active.notebookId)) }
        guard environment.isEnabled() else { return .failure(.claudeIsOff) }
        guard let notebook = environment.notebook(notebookId), !notebook.pages.isEmpty else {
            return .failure(.notANotebook)
        }
        return .success((environment, notebook))
    }

    /// Claimed synchronously, before the verb's first suspension, so a
    /// second request is refused as busy.
    private func claim(_ notebookId: String) -> Int {
        runGeneration &+= 1
        active = (runGeneration, notebookId)
        stopRequested = nil
        return runGeneration
    }

    private func run(_ notebook: Notebook, pages: [Notebook.Page], consent: Bool,
                     generation: Int) async -> Outcome {
        var results: [PageResult] = []
        let order = notebook.pages.map(\.title)
        for (index, page) in pages.enumerated() {
            guard runGeneration == generation, let environment else { return .abandoned }
            if stopRequested == generation { break }
            let step = index + 1
            runState = .reading(notebookId: notebook.id, page: step, of: pages.count, pageId: page.id)
            let outcome = await readPage(page, in: notebook, order: order, step: step, of: pages.count,
                                         consent: consent, environment: environment,
                                         generation: generation)
            switch outcome {
            case .abandoned: return .abandoned
            case .stopped: stopRequested = generation
            case .runFailed(let failure):
                return end(.failed(notebookId: notebook.id, failure: .run(failure)))
            case .page(let result):
                results.append(PageResult(pageId: page.id, pageTitle: page.title, outcome: result))
            }
        }
        guard runGeneration == generation else { return .abandoned }
        let summary = Summary(notebookId: notebook.id, pages: results,
                              stopped: stopRequested == generation, at: Date())
        if !summary.stopped, !results.isEmpty, results.allSatisfy({
            if case .failed = $0.outcome { return true }; return false
        }) {
            return end(.failed(notebookId: notebook.id, failure: .everyPageFailed(summary)))
        }
        return end(.finished(summary))
    }

    private func end(_ state: RunState) -> Outcome {
        active = nil
        stopRequested = nil
        runState = state
        return .ended(state)
    }

    private enum PageRun {
        case page(PageOutcome)
        /// The writer stopped the turn in flight; this page is as it was.
        case stopped
        /// Nothing about this page: the run cannot go on.
        case runFailed(CompilerRunFailure)
        case abandoned
    }

    /// One page: D7 asked first, the read, the landing, the check.
    private func readPage(_ page: Notebook.Page, in notebook: Notebook, order: [String],
                          step: Int, of count: Int, consent: Bool,
                          environment: Environment, generation: Int) async -> PageRun {
        let pageNumber = (notebook.pages.firstIndex(of: page) ?? 0) + 1
        let body = await environment.transcription(notebook.id)
        guard runGeneration == generation else { return .abandoned }
        if stopRequested == generation { return .stopped }
        let sections = TranscriptionSections(parsing: body ?? "")
        let scribeHash = environment.record(notebook.id).page(page.id).scribeHash
        guard Self.mayReplace(section: sections.section(forPage: page.title),
                              scribeHash: scribeHash, consent: consent) else {
            return .page(.keptWritersText)
        }
        // The previous page's ending, from the note (never a model's memory).
        let previous = pageNumber > 1 ? notebook.pages[pageNumber - 2].title : nil
        let ending = previous.flatMap { sections.section(forPage: $0) }
            .map { ScribeBriefing.ending(of: $0.text) }
        let crossedOut = environment.crossedOut()
        let message = ScribeBriefing.read(inputs: .init(
            projectId: environment.projectId, documentId: page.id, pageTitle: page.title,
            pageNumber: pageNumber, pageCount: notebook.pages.count,
            previousPageEnding: ending, names: environment.names(), crossedOut: crossedOut))

        let event = await turn(message, environment: environment)
        guard runGeneration == generation else { return .abandoned }

        let read: ScribeReport.Read
        switch event {
        case .failed(let failure):
            if let ended = Self.endsTheRun(failure) { return ended }
            return failPage(page, notebook, RoundNarrative.failureCopy(failure, session: .transcription),
                            environment: environment)
        case .started:
            return failPage(page, notebook,
                            RoundNarrative.failureCopy(.unusableOutput, session: .transcription),
                            environment: environment)
        case .resultText(let text):
            guard let parsed = ScribeReport.parseRead(text) else {
                return failPage(page, notebook,
                                RoundNarrative.failureCopy(.unusableOutput, session: .transcription),
                                environment: environment)
            }
            read = parsed
        }

        // The one arm that lands words.
        let landed = await environment.land(Landing(
            notebookId: notebook.id, page: page, pageOrder: order, read: read,
            isFirstPage: pageNumber == 1, consent: consent,
            stillWanted: { [weak self] in self?.runGeneration == generation }))
        guard runGeneration == generation else { return .abandoned }
        switch landed {
        case .abandoned: return .abandoned
        case .keptWritersText: return .page(.keptWritersText)
        case .failed(let reason): return failPage(page, notebook, reason, environment: environment)
        case .landed: break
        }
        // A blank page has nothing to check against.
        if read.blank { return .page(.blank) }
        if stopRequested == generation {
            environment.recordCheck(notebook.id, page.id, .failure(CheckFailure(reason: Self.checkStopped)))
            return .page(.read(checkFailure: Self.checkStopped))
        }

        runState = .checking(notebookId: notebook.id, page: step, of: count, pageId: page.id)
        let check = await turn(ScribeBriefing.check(inputs: .init(
            projectId: environment.projectId, documentId: page.id, pageTitle: page.title,
            text: read.text, crossedOut: crossedOut)), environment: environment)
        guard runGeneration == generation else { return .abandoned }
        let result: Result<[NotebookRecord.Doubt], CheckFailure>
        switch check {
        case .resultText(let text):
            result = ScribeReport.parseCheck(text).map { .success($0) }
                ?? .failure(CheckFailure(reason: RoundNarrative.failureCopy(.unusableOutput, session: .transcription)))
        case .failed(let failure) where failure.isTheWritersOwnDoing:
            result = .failure(CheckFailure(reason: Self.checkStopped))
        case .failed(let failure):
            result = .failure(CheckFailure(reason: RoundNarrative.failureCopy(failure, session: .transcription)))
        case .started:
            result = .failure(CheckFailure(reason: RoundNarrative.failureCopy(.unusableOutput, session: .transcription)))
        }
        environment.recordCheck(notebook.id, page.id, result)
        if case .failure(let failure) = result { return .page(.read(checkFailure: failure.reason)) }
        return .page(.read(checkFailure: nil))
    }

    /// The record's sentence for a check the writer stopped.
    static let checkStopped = "Stopped before the check finished."

    /// A failure that says nothing about the page ends the run: the writer's
    /// own Cancel (the page as it was), Claude turned off, no CLI.
    private static func endsTheRun(_ failure: CompilerRunFailure) -> PageRun? {
        if failure.isTheWritersOwnDoing { return .stopped }
        switch failure {
        case .disabledByToggle, .cliNotFound: return .runFailed(failure)
        default: return nil
        }
    }

    private func failPage(_ page: Notebook.Page, _ notebook: Notebook, _ reason: String,
                          environment: Environment) -> PageRun {
        environment.recordFailure(notebook.id, page.id, reason)
        return .page(.failed(reason))
    }

    // MARK: - The session

    /// One turn in a fresh session, ended when it answers (S1, S2): one
    /// message per session, the session never reused.
    private func turn(_ message: String, environment: Environment) async -> CompilerRunEvent {
        guard let url = try? environment.writeMCPConfig() else {
            return .failed(.sessionDied(detail: "Scribe's bridge config could not be written"))
        }
        let made = environment.makeRunner(url, environment.model)
        runner = made
        configURL = url
        let event = await made.send(
            message: message,
            systemPreamble: ScribeBriefing.sessionPreamble(projectId: environment.projectId))
        // A shutdown in the turn already ended this session.
        if runner === made { retireSession() }
        return event
    }

    private func retireSession() {
        runner?.shutdown()
        runner = nil
        if let configURL { try? FileManager.default.removeItem(at: configURL) }
        configURL = nil
    }
}
