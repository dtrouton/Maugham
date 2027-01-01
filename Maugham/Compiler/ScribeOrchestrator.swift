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
/// - **The writer's words are never overwritten** (D7): `standing` is the
///   one rule, asked before a page's session is spent and again by `land`
///   just before it writes. The writer's consent is the HASH of the text
///   they were asked about, so text changed after they agreed is still kept.
/// - **A refusal is asked before any session is spent** (`Environment.refusal`,
///   before each page's turn): the notebook gone, the note door's refusal, an
///   unreadable note end the run, told once, with no page marked.
///
/// - **A page is its id, and the notebook is asked for it afresh** (#176 S1):
///   a run takes minutes and the writer goes on renaming, moving and deleting
///   pages. Its title, its place and the page before it are read from
///   `Environment.notebook` before its session, and again by `land` with
///   nothing suspending before the write. A page that has gone is passed
///   over: nothing is written for it and the summary does not name it.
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
        /// Nothing about any page either: the notebook can no longer be
        /// written to (gone, no longer a notebook, the note door's refusal,
        /// the note unreadable), found before a session was spent. The
        /// sentence is the writer's. No page was marked.
        case refused(String)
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
        /// The page holds no writing, and the check did not find any (or
        /// could not run: `checkFailure`): landed as an empty section.
        case blank(checkFailure: String?)
        /// The text landed in the note, but the record of it could not be
        /// written: the section reads as text Scribe did not record.
        case writtenNotRecorded
        /// Nothing landed; the record holds this reason.
        case failed(String)
        /// The writer changed the text Scribe wrote (D7) and nobody
        /// consented: not read, nothing written.
        case keptWritersText
        /// The page already has text in the note that Scribe holds no record
        /// of writing (record lost, written by a conversation): kept, as the
        /// writer's, until Read Again asks.
        case keptUnrecordedText
        /// The writer checked the page's text against its photograph (plan 3,
        /// D4): kept, whoever wrote it, until Read Again asks.
        case keptCheckedText

        var landed: Bool {
            switch self {
            case .read, .blank, .writtenNotRecorded: return true
            case .failed, .keptWritersText, .keptUnrecordedText, .keptCheckedText: return false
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
        /// Two pages share a title, so their sections in the note could not
        /// be told apart.
        case duplicatePageTitle(String)
        /// A page's title cannot head its section in the note (it holds
        /// `[[`, `]]` or a line break: `TranscriptionSections.canBeMarker`),
        /// so its text could never be found again (plan 3 review, F1).
        case unmarkablePageTitle(String)
        /// Read Again on a page whose section is not Scribe's to replace
        /// (D7; plan 3, D4): asked, then called again with
        /// `consentedHash: sectionHash`. `standing` says why: the writer's
        /// edit, text Scribe holds no record of, or a checked page.
        case asksBeforeReplacing(pageTitle: String, sectionHash: String, standing: Standing)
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

        /// Where a page stands in the notebook now.
        struct Place: Equatable {
            let page: Page
            /// 1-based.
            let number: Int
            let previous: Page?
        }

        /// Page `id`'s place, or nil when the notebook does not hold it.
        func place(of id: String) -> Place? {
            guard let index = pages.firstIndex(where: { $0.id == id }) else { return nil }
            return Place(page: pages[index], number: index + 1, previous: index > 0 ? pages[index - 1] : nil)
        }
    }

    /// One parsed read, handed to `land`, which asks the notebook for the
    /// page's title and place itself: neither is carried here.
    struct Landing {
        let notebookId: String
        let pageId: String
        let read: ScribeReport.Read
        /// The page before this one when it was read, nil for the first: its
        /// `continues_from_previous` is kept only while that page still is.
        let previousPageId: String?
        /// The hash of the text the writer agreed to replace (D7); nil
        /// without consent.
        let consentedHash: String?
        /// False once the run was abandoned: `land` asks before its first
        /// write and writes nothing after a no.
        let stillWanted: @MainActor () -> Bool
    }

    enum Landed: Equatable {
        /// The section and the record hold this read.
        case landed
        /// The section holds this read; the record could not be written.
        case landedNotRecorded
        /// Nothing written; the reason the record should hold.
        case failed(String)
        /// Nothing written, and nothing about this page: the run ends, told
        /// with this sentence (`Failure.refused`).
        case refused(String)
        /// D7: the section is the writer's edit. Nothing written.
        case keptWritersText
        /// D7: the section is text Scribe holds no record of. Nothing written.
        case keptUnrecordedText
        /// Plan 3, D4: the section is checked. Nothing written.
        case keptCheckedText
        /// The notebook no longer holds the page. Nothing written.
        case pageGone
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
        /// Why nothing can be written to this notebook's note now, said for
        /// the writer, or nil: the same refusals `land` meets, asked before
        /// each page's session is spent.
        var refusal: @MainActor (String) async -> String? = { _ in nil }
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

    /// Whose a page's section is, for a read about to replace it.
    enum Standing: Equatable {
        /// Absent, still exactly what Scribe last wrote (and not checked), or
        /// exactly what the writer agreed to replace.
        case mayReplace
        /// Scribe's record names other text: the writer edited it.
        case writersEdit
        /// Scribe holds no record of writing it.
        case notRecorded
        /// The writer checked it against the photograph (plan 3, D4),
        /// whoever wrote it.
        case checked
    }

    /// **The one rule for replacing a page's text** (D7; plan 3, D4): an
    /// absent section, or exactly the text the writer consented to replace
    /// (`consentedHash`), so an edit made after they agreed is kept; else a
    /// CHECKED section (`NotebookReview.state`) is kept whoever wrote it;
    /// else a section still holding exactly what Scribe last wrote. `page`
    /// is the page's record. Asked when Transcribe picks its pages, before a
    /// page's session is spent, and by `land` just before it writes;
    /// replacing writes a fresh record, which clears the check.
    static func standing(section: TranscriptionSections.Section?, page: NotebookRecord.Page,
                         consentedHash: String?) -> Standing {
        guard let section else { return .mayReplace }
        let hash = section.contentHash
        if hash == consentedHash { return .mayReplace }
        if NotebookReview.state(confirmedHash: page.confirmedHash, section: section) == .checked {
            return .checked
        }
        if hash == page.scribeHash { return .mayReplace }
        return page.scribeHash == nil ? .notRecorded : .writersEdit
    }

    /// The title two of `pages` share, or nil.
    static func duplicateTitle(in titles: [String]) -> String? {
        var seen = Set<String>()
        return titles.first { !seen.insert($0).inserted }
    }

    /// The first of `titles` that cannot head a section, or nil.
    static func unmarkableTitle(in titles: [String]) -> String? {
        titles.first { !TranscriptionSections.canBeMarker($0) }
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

    /// **Transcribe**: read every page not read yet, in page order: unread,
    /// failed, or recorded read but with no section in the note (the note or
    /// its section was deleted). A checked page is never taken (plan 3, D4).
    /// Returns when the run ends.
    func transcribe(notebookId: String) async -> Outcome {
        let environment: Environment
        switch admit(notebookId) {
        case .failure(let refusal): return .refused(refusal)
        case .success(let admitted): environment = admitted
        }
        let generation = claim(notebookId)
        let body = await environment.transcription(notebookId)
        guard runGeneration == generation else { return .abandoned }
        guard let notebook = environment.notebook(notebookId) else {
            release()
            return .refused(.notANotebook)
        }
        let sections = TranscriptionSections(parsing: body ?? "")
        let record = environment.record(notebookId)
        let pages = notebook.pages.filter {
            let section = sections.section(forPage: $0.title)
            guard Self.standing(section: section, page: record.page($0.id), consentedHash: nil) != .checked else {
                return false
            }
            return record.page($0.id).state != .read || section == nil
        }
        guard !pages.isEmpty else {
            release()
            return .refused(.nothingToRead)
        }
        return await run(notebookId, pages: pages, consentedHash: nil, generation: generation)
    }

    /// **Read Again** on one page, whatever its state. Refused with
    /// `.asksBeforeReplacing` when its section is not what Scribe last wrote
    /// and is not the text the writer consented to replace (D7); nothing is
    /// spent. `consentedHash` is the `sectionHash` that refusal named.
    func readAgain(notebookId: String, pageId: String, consentedHash: String?) async -> Outcome {
        let environment: Environment
        switch admit(notebookId) {
        case .failure(let refusal): return .refused(refusal)
        case .success(let admitted): environment = admitted
        }
        guard environment.notebook(notebookId)?.place(of: pageId) != nil else {
            return .refused(.noSuchPage)
        }
        let generation = claim(notebookId)
        let body = await environment.transcription(notebookId)
        guard runGeneration == generation else { return .abandoned }
        guard let page = environment.notebook(notebookId)?.place(of: pageId)?.page else {
            release()
            return .refused(.noSuchPage)
        }
        if let section = TranscriptionSections(parsing: body ?? "").section(forPage: page.title) {
            let standing = Self.standing(section: section, page: environment.record(notebookId).page(pageId),
                                         consentedHash: consentedHash)
            guard standing == .mayReplace else {
                release()
                return .refused(.asksBeforeReplacing(pageTitle: page.title, sectionHash: section.contentHash,
                                                     standing: standing))
            }
        }
        return await run(notebookId, pages: [page], consentedHash: consentedHash, generation: generation)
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

    private func admit(_ notebookId: String) -> Result<Environment, Refusal> {
        guard let environment else { return .failure(.notWired) }
        if let active { return .failure(.busy(notebookId: active.notebookId)) }
        guard environment.isEnabled() else { return .failure(.claudeIsOff) }
        guard let notebook = environment.notebook(notebookId), !notebook.pages.isEmpty else {
            return .failure(.notANotebook)
        }
        if let title = Self.duplicateTitle(in: notebook.pages.map(\.title)) {
            return .failure(.duplicatePageTitle(title))
        }
        if let title = Self.unmarkableTitle(in: notebook.pages.map(\.title)) {
            return .failure(.unmarkablePageTitle(title))
        }
        return .success(environment)
    }

    /// A claimed run that ends before its first page.
    private func release() {
        active = nil
        stopRequested = nil
    }

    /// Claimed synchronously, before the verb's first suspension, so a
    /// second request is refused as busy.
    private func claim(_ notebookId: String) -> Int {
        runGeneration &+= 1
        active = (runGeneration, notebookId)
        stopRequested = nil
        return runGeneration
    }

    /// `pages` as they stood when the run began: their ids are the run, their
    /// titles only the last ones known for a page that goes meanwhile.
    private func run(_ notebookId: String, pages: [Notebook.Page], consentedHash: String?,
                     generation: Int) async -> Outcome {
        var results: [(pageId: String, outcome: PageOutcome)] = []
        var titles = Dictionary(pages.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        func learnTitles() {
            for page in environment?.notebook(notebookId)?.pages ?? [] { titles[page.id] = page.title }
        }
        for (index, page) in pages.enumerated() {
            guard runGeneration == generation, let environment else { return .abandoned }
            if stopRequested == generation { break }
            let step = index + 1
            runState = .reading(notebookId: notebookId, page: step, of: pages.count, pageId: page.id)
            let outcome = await readPage(page.id, in: notebookId, step: step, of: pages.count,
                                         consentedHash: consentedHash, environment: environment,
                                         generation: generation)
            learnTitles()
            switch outcome {
            case .abandoned: return .abandoned
            case .stopped: stopRequested = generation
            case .gone: continue
            case .runFailed(let failure):
                return end(.failed(notebookId: notebookId, failure: .run(failure)))
            case .refused(let sentence):
                return end(.failed(notebookId: notebookId, failure: .refused(sentence)))
            case .page(let result):
                results.append((page.id, result))
            }
        }
        guard runGeneration == generation else { return .abandoned }
        let summary = Summary(
            notebookId: notebookId,
            // Each page by the title it has now.
            pages: results.map { PageResult(pageId: $0.pageId, pageTitle: titles[$0.pageId] ?? "", outcome: $0.outcome) },
            stopped: stopRequested == generation, at: Date())
        if !summary.stopped, !results.isEmpty, results.allSatisfy({
            if case .failed = $0.outcome { return true }; return false
        }) {
            return end(.failed(notebookId: notebookId, failure: .everyPageFailed(summary)))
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
        /// Nothing can be written to the notebook: the run cannot go on.
        case refused(String)
        /// The notebook no longer holds the page: nothing written for it.
        case gone
        case abandoned
    }

    /// Where page `pageId` is now, or how its turn ends because it is
    /// nowhere. Nothing suspends before a `.here`.
    private enum Whereabouts {
        case here(Notebook.Place, of: Int)
        case nowhere(PageRun)
    }

    private func whereabouts(of pageId: String, in notebookId: String, environment: Environment,
                             generation: Int) async -> Whereabouts {
        if let notebook = environment.notebook(notebookId) {
            return notebook.place(of: pageId).map { .here($0, of: notebook.pages.count) } ?? .nowhere(.gone)
        }
        let refusal = await environment.refusal(notebookId)
        guard runGeneration == generation else { return .nowhere(.abandoned) }
        return .nowhere(refusal.map { .refused($0) } ?? .gone)
    }

    /// One page: the refusal and D7 asked first, the read, the landing, the
    /// check. A page read as blank is checked BEFORE it lands, so a check
    /// that finds writing leaves it failed with nothing written.
    private func readPage(_ pageId: String, in notebookId: String,
                          step: Int, of count: Int, consentedHash: String?,
                          environment: Environment, generation: Int) async -> PageRun {
        let refusal = await environment.refusal(notebookId)
        guard runGeneration == generation else { return .abandoned }
        if let refusal { return .refused(refusal) }
        let body = await environment.transcription(notebookId)
        guard runGeneration == generation else { return .abandoned }
        if stopRequested == generation { return .stopped }
        let page: Notebook.Page, pageNumber: Int, previous: Notebook.Page?, pageCount: Int
        switch await whereabouts(of: pageId, in: notebookId, environment: environment, generation: generation) {
        case .nowhere(let ended): return ended
        case .here(let place, let of):
            (page, pageNumber, previous, pageCount) = (place.page, place.number, place.previous, of)
        }
        func failPage(_ reason: String) async -> PageRun {
            switch await whereabouts(of: pageId, in: notebookId, environment: environment, generation: generation) {
            case .nowhere(let ended): return ended
            case .here:
                environment.recordFailure(notebookId, pageId, reason)
                return .page(.failed(reason))
            }
        }
        let sections = TranscriptionSections(parsing: body ?? "")
        switch Self.standing(section: sections.section(forPage: page.title),
                             page: environment.record(notebookId).page(pageId), consentedHash: consentedHash) {
        case .mayReplace: break
        case .writersEdit: return .page(.keptWritersText)
        case .notRecorded: return .page(.keptUnrecordedText)
        case .checked: return .page(.keptCheckedText)
        }
        // The previous page's ending, from the note (never a model's memory).
        let ending = previous.flatMap { sections.section(forPage: $0.title) }
            .map { ScribeBriefing.ending(of: $0.text) }
        let crossedOut = environment.crossedOut()
        let message = ScribeBriefing.read(inputs: .init(
            projectId: environment.projectId, documentId: page.id, pageTitle: page.title,
            pageNumber: pageNumber, pageCount: pageCount,
            previousPageEnding: ending, crossedOut: crossedOut))

        guard let event = await turn(message, environment: environment) else {
            return .runFailed(Self.bridgeConfigFailure)
        }
        guard runGeneration == generation else { return .abandoned }

        let read: ScribeReport.Read
        switch event {
        case .failed(let failure):
            if let ended = Self.endsTheRun(failure) { return ended }
            return await failPage(RoundNarrative.failureCopy(failure, session: .transcription))
        case .started:
            return await failPage(RoundNarrative.failureCopy(.unusableOutput, session: .transcription))
        case .resultText(let text):
            guard let parsed = ScribeReport.parseRead(text) else {
                return await failPage(RoundNarrative.failureCopy(.unusableOutput, session: .transcription))
            }
            read = parsed
        }
        if read.unseen { return await failPage(Self.pageUnseen) }

        // A blank page: is there really no writing on it? Asked before it
        // lands, so a "yes" writes nothing.
        var blankCheck: Result<[NotebookRecord.Doubt], CheckFailure>?
        if read.blank {
            if stopRequested == generation {
                blankCheck = .failure(CheckFailure(reason: Self.checkStopped))
            } else {
                let now: Notebook.Page
                switch await whereabouts(of: pageId, in: notebookId, environment: environment,
                                         generation: generation) {
                case .nowhere(let ended): return ended
                case .here(let place, _): now = place.page
                }
                runState = .checking(notebookId: notebookId, page: step, of: count, pageId: pageId)
                let answer = await checkTurn(
                    ScribeBriefing.blankCheck(inputs: .init(
                        projectId: environment.projectId, documentId: pageId, pageTitle: now.title)),
                    parse: ScribeReport.parseBlankCheck, environment: environment)
                guard runGeneration == generation else { return .abandoned }
                switch answer {
                case .success(true):
                    return await failPage(Self.blankDisputed)
                case .success(false): blankCheck = .success([])
                case .failure(let failure): blankCheck = .failure(failure)
                }
            }
        }

        // The one arm that lands words.
        let landed = await environment.land(Landing(
            notebookId: notebookId, pageId: pageId, read: read,
            previousPageId: previous?.id, consentedHash: consentedHash,
            stillWanted: { [weak self] in self?.runGeneration == generation }))
        guard runGeneration == generation else { return .abandoned }
        switch landed {
        case .abandoned: return .abandoned
        case .pageGone: return .gone
        case .refused(let sentence): return .refused(sentence)
        case .keptWritersText: return .page(.keptWritersText)
        case .keptUnrecordedText: return .page(.keptUnrecordedText)
        case .keptCheckedText: return .page(.keptCheckedText)
        case .failed(let reason): return await failPage(reason)
        // No record to hold a check's doubts: not checked.
        case .landedNotRecorded: return .page(.writtenNotRecorded)
        case .landed: break
        }
        if let blankCheck {
            environment.recordCheck(notebookId, pageId, blankCheck)
            if case .failure(let failure) = blankCheck { return .page(.blank(checkFailure: failure.reason)) }
            return .page(.blank(checkFailure: nil))
        }
        // Stopped, or the page went once it had landed: nothing to check.
        let landedPage = environment.notebook(notebookId)?.place(of: pageId)?.page
        guard stopRequested != generation, let landedPage else {
            environment.recordCheck(notebookId, pageId, .failure(CheckFailure(reason: Self.checkStopped)))
            return .page(.read(checkFailure: Self.checkStopped))
        }

        runState = .checking(notebookId: notebookId, page: step, of: count, pageId: pageId)
        let result = await checkTurn(
            ScribeBriefing.check(inputs: .init(
                projectId: environment.projectId, documentId: pageId, pageTitle: landedPage.title,
                text: read.text, crossedOut: crossedOut)),
            parse: ScribeReport.parseCheck, environment: environment)
        guard runGeneration == generation else { return .abandoned }
        environment.recordCheck(notebookId, pageId, result)
        if case .failure(let failure) = result { return .page(.read(checkFailure: failure.reason)) }
        return .page(.read(checkFailure: nil))
    }

    /// One check turn, its reply parsed by `parse`; any way it fails is a
    /// `CheckFailure` with its sentence (the page it checks stays as it is).
    private func checkTurn<Answer>(_ message: String, parse: (String) -> Answer?,
                                   environment: Environment) async -> Result<Answer, CheckFailure> {
        let unusable = CheckFailure(reason: RoundNarrative.failureCopy(.unusableOutput, session: .transcription))
        switch await turn(message, environment: environment) {
        case nil:
            return .failure(CheckFailure(reason: RoundNarrative.failureCopy(Self.bridgeConfigFailure,
                                                                            session: .transcription)))
        case .resultText(let text)?:
            return parse(text).map { .success($0) } ?? .failure(unusable)
        case .failed(let failure)? where failure.isTheWritersOwnDoing:
            return .failure(CheckFailure(reason: Self.checkStopped))
        case .failed(let failure)?:
            return .failure(CheckFailure(reason: RoundNarrative.failureCopy(failure, session: .transcription)))
        case .started?:
            return .failure(unusable)
        }
    }

    /// The record's sentence for a page whose photograph the reader could
    /// not see (it says so rather than reporting the page blank).
    static let pageUnseen = "Claude couldn\u{2019}t see the page\u{2019}s photograph, so nothing was written."
    /// The record's sentence for a page read as blank that the check found
    /// writing on.
    static let blankDisputed =
        "It was read as blank, but the check found writing on it, so nothing was written."
    /// What a bridge config that could not be written is, as a run failure.
    static let bridgeConfigFailure = CompilerRunFailure.sessionDied(
        detail: "Scribe\u{2019}s bridge config could not be written")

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

    // MARK: - The session

    /// One turn in a fresh session, ended when it answers (S1, S2): one
    /// message per session, the session never reused. Nil when the bridge
    /// config could not be written: nothing was spawned.
    private func turn(_ message: String, environment: Environment) async -> CompilerRunEvent? {
        guard let url = try? environment.writeMCPConfig() else { return nil }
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
