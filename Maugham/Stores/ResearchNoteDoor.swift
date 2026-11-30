import Foundation
import MaughamCore
import Observation
import os

private let researchNoteLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham", category: "ResearchNoteDoor")

/// **What a Research text document is** — the one predicate, asked by the
/// centre column's router (`ProjectWindow.researchCentreRoute`), the
/// Versions section, the note door, `researchNoteItem(atPath:)` and
/// `update_note`. A text document (`type == .asset`, `kind == .document`, a
/// path) inside a research root (`isInsideAResearchRoot`) is a palette card
/// when it is one of the palette group's cards (`PaletteLookup.paletteCards`,
/// role-first, so a renamed group keeps its cards: #141 N1, RULING-61), or,
/// in a manifest with no palette group at all, when its path is inside the
/// palette folder; and a note otherwise.
/// Anything else (a table, a picture, a PDF, audio, a link, a group, a
/// pathless item, and a text item whose path is anywhere else) is neither:
/// nil, and nothing writes it as Research text. A note and a card both keep
/// versions through the note door (RULING-24 as amended 2026-11-11); the
/// roles stay distinct for what edits them (`ResearchNoteEditor`,
/// `PaletteCardEditor`) and for the assistant, which writes notes only
/// (`update_note`, ADR 0034). Pure: views call it.
enum ResearchTextRole: Equatable {
    case note(path: String)
    case paletteCard

    /// `structure` says which `pieces/…` folders are loose pieces, whose
    /// `research/` folders are research roots; `research` is the manifest's
    /// Research tree, whose palette group says which items are cards.
    static func of(_ item: ResearchItem, structure: [StructureItem],
                   research: [ResearchItem]) -> ResearchTextRole? {
        guard item.type == .asset, item.kind == .document, let path = item.path,
              isInsideAResearchRoot(path, structure: structure) else { return nil }
        // **The group's role first** — the wall's own question, Core's
        // `PaletteLookup` (tripwire 19): after the writer renames "Palette"
        // its folder moves, and its cards are still cards.
        if PaletteLookup.paletteGroup(in: research) != nil {
            return PaletteLookup.paletteCards(in: research).contains(where: { $0.id == item.id })
                ? .paletteCard : .note(path: path)
        }
        // **No palette group: the folder decides**, by a path prefix ending in
        // the SEPARATOR, not a name test and not a bare `hasPrefix`: a research
        // group called "Palette research" gives its notes paths that start
        // with the palette folder's characters and are not inside it, and
        // calling one of those a card shows "Card unavailable" over a note the
        // writer can see in their tree
        // (`test_aNoteBesideThePaletteFolderIsStillANote`).
        if path.hasPrefix(ProjectStore.paletteFolderPath + "/") { return .paletteCard }
        return .note(path: path)
    }

    /// **Whether `path` sits inside a research root** — the shared
    /// `research/` folder, or a loose piece's own research folder (asked of
    /// `ProjectStore.researchScopePieceId(ofPath:structure:)`, that root's one
    /// spelling) — with no component that is empty or starts with "." (so
    /// nothing under `.maugham/` or `.trash/`, no dotfile, no `..`). Compared
    /// by component, so `research-old/x.md` is not inside `research/`; case
    /// as written, as every research path Maugham mints is. The manifest is
    /// synced, untrusted input (tripwire 58's reason): a `.document` item
    /// naming the manuscript or the op log is never Research text.
    static func isInsideAResearchRoot(_ path: String, structure: [StructureItem]) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 2,
              components.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return false }
        if components[0] == "research" { return true }
        return ProjectStore.researchScopePieceId(ofPath: path, structure: structure) != nil
    }

    /// **The path of the Research table `item` is, nil when it is not one
    /// Maugham may open or write as a table** — a table asset (`type ==
    /// .asset`, `kind == .table`) whose path sits inside a research root
    /// (`isInsideAResearchRoot`, the one spelling of the roots). The table
    /// door asks it at every read and every write
    /// (`ResearchTableHost.readFile`, `.write`), and so do the centre
    /// column's router and `write_research_cells` / `read_research_table`:
    /// a synced manifest's `.table` naming the manuscript or the op log is
    /// never opened in the grid, never written, and keeps no version.
    static func tablePath(of item: ResearchItem, structure: [StructureItem]) -> String? {
        guard item.type == .asset, item.kind == .table, let path = item.path,
              isInsideAResearchRoot(path, structure: structure) else { return nil }
        return path
    }
}

/// What one save through the note door did.
enum ResearchNoteSave: Equatable {
    /// The text is on disk; `keptAVersion` when the bytes it replaced were
    /// kept as a version first.
    case saved(keptAVersion: Bool)
    /// Nothing was written, and the door said why.
    case notSaved
    /// Nothing was written and the door said nothing (only logged): the
    /// item is not a note, its path is refused, or the door has gone. A
    /// caller that speaks for its writer names it (#154 R4, Replace).
    case notSavedSilently
    /// Nothing was written or kept, and nothing said: the file no longer
    /// holds the bytes the caller made its text from (`ResearchNoteExpectation`,
    /// #147 R2). The caller answers for it (Replace: `staleSearchMatch`).
    case changedSinceTheCallerRead
}

/// **A refusal the note door has already said** (`ResearchNoteSave.notSaved`:
/// its notice is posted). A writer outside the door that stops on it throws
/// this rather than a sentence of its own, and every surface that shows a
/// caught error to the writer shows nothing for it (`wasSaid`), so the
/// refusal is said once. `.notSavedSilently` is not this: the door said
/// nothing, so the caller's own sentence stands. The description is for a
/// reader who never saw the notice (an MCP tool's answer).
struct ResearchTextRefusedAndSaid: LocalizedError, Equatable {
    let title: String
    var errorDescription: String? { ProjectStoreError.couldNotSave(title) + ", so it is as it was." }

    /// Whether `error` is a refusal the door has already said.
    static func wasSaid(_ error: Error) -> Bool { error is ResearchTextRefusedAndSaid }
}

/// **What a caller found in a note's file when it made its text** — the
/// door's compare-and-swap (#147 R2, #154 R4): the door writes only over
/// what the caller read, and answers `.changedSinceTheCallerRead` otherwise.
/// A read-modify-write caller passes `.of(bytesItRead)`.
enum ResearchNoteExpectation: Equatable, Sendable {
    /// The file held bytes with this `ContentHash.of` when the caller read it.
    case bytesHashing(String)
    /// The caller found no file (a note it has just created).
    case noFile

    /// The expectation for `bytes` read from the file (nil: no file was there).
    static func of(_ bytes: Data?) -> ResearchNoteExpectation {
        bytes.map { .bytesHashing(ContentHash.of($0)) } ?? .noFile
    }
}

/// **The note door's memory** (note versions plan 2): the table door
/// (`ResearchTableHost.write`) keeps its run state per host; a note has no
/// host, so this keeps it per note id for the store's life. Owned by
/// `DocumentStore` (`researchNoteDoor`), never observed: a save invalidates
/// no view (each note's reload signal is its own observed object). Saves of
/// one note run one after another (`inFlight`); saves of different notes do
/// not wait for each other. The editor's debounced edits wait here too, one
/// pending text per note (`pending`).
@MainActor
final class ResearchNoteDoor {

    /// The run-rule clock (as `ResearchTableHost.now`); tests move it.
    var now: @MainActor () -> Date = { Date() }
    /// How long after the last keystroke the editor's edit is saved.
    var saveDelay: Duration = .milliseconds(750)
    /// **The debounce's wait** — the clock a timer sleeps on. A test holds it
    /// shut and opens it, so whether a timer is set is read before it can
    /// fire (shell p4 Task 11: a zero delay let a re-armed timer fire and
    /// leave its save in flight between two reads, neither set nor landed).
    var debounceWait: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// Told (item id, text) after each file write the door makes.
    var wroteForTesting: (@MainActor (String, String) -> Void)?
    /// Called on the main actor just before a keep goes off it.
    var keepWillRunForTesting: (@MainActor () async -> Void)?
    /// Told the item id once a timer-fired save has finished.
    var timerSaveFinishedForTesting: (@MainActor (String) -> Void)?
    /// Told the item id once `fileMayHaveChanged` has answered.
    var heardForTesting: (@MainActor (String) -> Void)?
    /// Awaited between `fileMayHaveChanged`'s read of the file and its resume.
    var outsideReadWillResumeForTesting: (@MainActor () async -> Void)?
    /// Awaited between a save's lookup of the note and its read of the file.
    var willReadForTesting: (@MainActor (String) async -> Void)?
    /// Told the item id as each save is queued.
    var enqueuedForTesting: (@MainActor (String) -> Void)?

    /// Where a save came from: what the keep-failure rule asks.
    enum SaveSource: Equatable {
        /// The editor's edit, its debounce elapsed.
        case editorTimer
        /// The editor's edit, flushed (`flushPendingSave`: a note switch, ⌘S,
        /// the typed mover, the store's close; or a door write about to
        /// replace it): the last moment that text exists. Also a palette
        /// card editor's own debounced save (`saveTyped`), whose draft is the
        /// only other copy of what the writer typed.
        case editorFlush
        /// Anyone else's write (`saveResearchNote`): a restore, the assistant,
        /// a rename, Replace, a promotion. It always keeps what it replaces
        /// and ends the writer's run. `mustLand` when it is saved even if
        /// that version cannot be kept (a move's asset refs: the move has
        /// already happened).
        case direct(mustLand: Bool)
    }

    /// **P3 (Denver, 2026-11-11: as built; RULING-24's amendment): when the
    /// bytes a save replaces cannot be kept, is the save stopped or made
    /// anyway?** By source: a timer-fired edit is stopped and stays pending; a
    /// flushed edit is saved anyway, with a notice (the spec's anti-goal: no
    /// text lost because its previous version could not be kept); anyone
    /// else's write is stopped, as tables, unless it must land (saved anyway,
    /// with the notice). RULING-60's table close inherits it. Changing it is
    /// this one function; `ResearchNoteDoorTests.test_aKeepThatFailsStopsTheSave`,
    /// `test_aTimerSaveWhoseKeepFailsStops_andTheTextIsStillPendingForTheFlush`
    /// and `test_aFlushSavesEvenWhenTheVersionCannotBeKept_andSaysSo` change with it.
    enum WhenTheKeepFails { case stopTheSave, saveAnyway }
    static func whenTheKeepFails(_ source: SaveSource) -> WhenTheKeepFails {
        switch source {
        case .editorTimer: return .stopTheSave
        case .editorFlush: return .saveAnyway
        case .direct(let mustLand): return mustLand ? .saveAnyway : .stopTheSave
        }
    }

    /// What one write did, as the door's callers need it.
    enum Outcome: Equatable {
        case saved(keptAVersion: Bool)
        case notSaved
        /// A timer's save that did not land and whose text must not be lost:
        /// the version could not be kept, the file would not read, or the
        /// write failed. The editor's text stays pending for the next attempt.
        case stoppedTextStaysPending
        /// A caller's expectation failed (`ResearchNoteSave.changedSinceTheCallerRead`).
        case changedSinceTheCallerRead
        /// Nothing written, nothing said (`ResearchNoteSave.notSavedSilently`).
        case notSavedSilently

        var asSave: ResearchNoteSave {
            switch self {
            case .saved(let kept): return .saved(keptAVersion: kept)
            case .notSaved, .stoppedTextStaysPending: return .notSaved
            case .changedSinceTheCallerRead: return .changedSinceTheCallerRead
            case .notSavedSilently: return .notSavedSilently
            }
        }
    }

    private struct NoteState {
        /// The hash of the bytes this store last read or wrote for the note;
        /// nil — it never has. A save over other bytes keeps them.
        var knownHash: String?
        var run = ResearchSaveRun()
        /// A keep of the same bytes again (a retry) keeps nothing.
        var lastKeptHash: String?
        /// The hash of what another writer wrote (`.direct`) that no editor
        /// has read since: the editor's save over them keeps them, run or
        /// not — the writer typed over text they had not seen.
        var writtenBehindTheEditor: String?
        /// Who wrote `writtenBehindTheEditor`'s bytes: what the writer is
        /// told when their save lands over them (#156 N1, D4).
        var writtenBehindBy: ResearchWriter?
        /// Bytes written behind the editor were kept as a version by a save
        /// of the writer's own edit, which typed over them unseen: said once,
        /// when a save of their edit lands, naming who wrote them (#156 N1).
        var behindKeptForTheWriter: ResearchWriter?
        /// The timer-stop notice was posted: said once, not once per typing
        /// pause, until a save of the note lands or the note is read again.
        var timerStopSaid = false
        /// Bytes changed outside Maugham were kept as a version by a save of
        /// the writer's own edit (an editor timer or flush): said once, when
        /// a save of their edit lands — on the first read or on the retry
        /// (RULING-62; the controller's ruling for task 1.7).
        var outsideKeptForTheWriter = false
        /// The hash of outside bytes `fileMayHaveChanged` told an open
        /// editor to reload that no editor has read since: the writer typed
        /// before the reload landed, so the save over them is "while you were
        /// editing it" though the door already knows them.
        var reloadedFromOutside: String?
    }

    /// One note's edit waiting for its debounce.
    private struct Pending {
        var text: String
        var generation: Int
        var timer: Task<Void, Never>?
    }

    private var notes: [String: NoteState] = [:]
    private var inFlight: [String: (token: Int, task: Task<Outcome, Never>)] = [:]
    private var nextToken = 0
    private var pending: [String: Pending] = [:]
    private var nextGeneration = 0
    private var reloadSignals: [String: ResearchNoteReloadSignal] = [:]
    /// How many editors show each note now (`opened` / `letGo`). Plain door
    /// state, observed by nothing.
    private var openCounts: [String: Int] = [:]

    /// An editor (the note editor, the palette card editor) shows `itemId`.
    func opened(_ itemId: String) { openCounts[itemId, default: 0] += 1 }

    /// An editor let `itemId` go (it switched to another, or went away).
    func letGo(_ itemId: String) {
        let left = (openCounts[itemId] ?? 0) - 1
        openCounts[itemId] = left > 0 ? left : nil
    }

    /// Whether an editor shows `itemId` now.
    func isOpen(_ itemId: String) -> Bool { openCounts[itemId] != nil }

    /// The bytes `itemId` holds were read (an editor's load): they are known.
    /// Bytes that are not the ones known end the writer's run, so the next
    /// save keeps what was read (a reload is not this run's).
    func wasRead(itemId: String, bytes: Data) {
        let hash = ContentHash.of(bytes)
        var state = notes[itemId] ?? NoteState()
        if state.knownHash != hash { state.run.end() }
        state.knownHash = hash
        state.writtenBehindTheEditor = nil
        state.writtenBehindBy = nil
        state.behindKeptForTheWriter = nil
        state.timerStopSaid = false
        state.outsideKeptForTheWriter = false
        state.reloadedFromOutside = nil
        notes[itemId] = state
    }

    /// **`bytes` are the blank template a new palette card was just made
    /// with** (`ProjectStore.addPaletteCard`, once its write has landed,
    /// through `DocumentStore.researchCardTemplateWritten` on the project's
    /// `documentStore` — the same door that wrote them, because that write
    /// never passes `through:` another store): text nobody wrote, so the
    /// first save over exactly these bytes keeps nothing (#141 N8). Recorded as already kept (`lastKeptHash`) and as
    /// known; bytes on disk that differ from them — the card edited outside
    /// before its first save — are kept as any others are. Never a
    /// comparison with a re-rendered template: the title is deduped after
    /// rendering, and the renderer and the template disagree on blank lines.
    func wroteATemplate(itemId: String, bytes: Data) {
        let hash = ContentHash.of(bytes)
        notes[itemId, default: NoteState()].knownHash = hash
        notes[itemId, default: NoteState()].lastKeptHash = hash
    }

    // MARK: The reload signal

    /// **Moves when the door wrote `itemId` for anyone but the editor**: an
    /// open editor on the note re-reads it. Reading it observes this note's
    /// signal only, so a save of another note invalidates nothing here.
    func reloadCount(_ itemId: String) -> Int { signal(itemId).count }

    private func signal(_ itemId: String) -> ResearchNoteReloadSignal {
        if let existing = reloadSignals[itemId] { return existing }
        let made = ResearchNoteReloadSignal()
        reloadSignals[itemId] = made
        return made
    }

    // MARK: An outside change

    /// **`itemId`'s file may have changed outside Maugham** (another device
    /// syncing, an external editor), heard by the window's file presenter
    /// (`DocumentStore.researchFileMayHaveChanged`) — the note twin of
    /// `ResearchTableHost.fileMayHaveChanged()` (#141 N3, RULING-62):
    /// - a note no editor shows (`isOpen`; the editors hold it through
    ///   `holdResearchNoteOpen`), or bytes nobody here has read (`knownHash`
    ///   nil): nothing is on screen to be stale, and nothing is said.
    ///   `knownHash` is left as it was, so the next save still finds bytes
    ///   that are not the door's own and keeps them as a version;
    /// - the bytes the door last read or wrote (its own save coming back):
    ///   nothing;
    /// - other bytes with an edit pending: the edit is left alone — its save
    ///   keeps those bytes as a version and says so once it lands
    ///   (`outsideKeptForTheWriter`);
    /// - other bytes with nothing pending: they are known now, the writer's
    ///   run ends (their next save keeps them), an open editor re-reads the
    ///   file (the reload signal), and it is said. If the writer typed before
    ///   the editor re-read (`reloadedFromOutside`), the save that covers
    ///   those bytes says "while you were editing it" too.
    /// A save in flight is waited for and the file asked about again: its
    /// own write is no outside change, and bytes that came after it are. So
    /// is a save (or a read) that began and ended during the door's own read:
    /// the bytes read predate it.
    func fileMayHaveChanged(itemId: String, in store: DocumentStore) async {
        defer { heardForTesting?(itemId) }
        while true {
            guard isOpen(itemId), notes[itemId]?.knownHash != nil, pending[itemId] == nil else { return }
            if let saving = inFlight[itemId]?.task {
                _ = await saving.value
                continue
            }
            guard case .note(let item, let path) = noteLookup(itemId, owner: nil, in: store),
                  let fileURL = resolved(path, in: store) else { return }
            let (saves, known) = (nextToken, notes[itemId]?.knownHash)
            let onDisk: PriorBytes = await Task.detached { PriorBytes.read(fileURL) }.value
            await outsideReadWillResumeForTesting?()
            // An edit, a save or a read begun during the read — even a save
            // that has already ended (`finished` cleared `inFlight`), whose
            // bytes the ones read predate: asked again.
            guard pending[itemId] == nil, inFlight[itemId] == nil, nextToken == saves,
                  notes[itemId]?.knownHash == known else { continue }
            guard case .bytes(let bytes) = onDisk else { return }
            let hash = ContentHash.of(bytes)
            guard let known = notes[itemId]?.knownHash, hash != known else { return }
            notes[itemId]?.knownHash = hash
            notes[itemId]?.reloadedFromOutside = hash
            notes[itemId]?.run.end()
            signal(itemId).count += 1
            MaughamEvent.postNotice("Reloaded “\(item.title)” — the file changed outside Maugham.",
                                    projectURL: store.projectURL)
            return
        }
    }

    // MARK: The editor's pending edits

    /// The editor's edit of `itemId`, saved `saveDelay` after the last one.
    /// Each note has its own slot: a schedule for another note never drops
    /// this one.
    func schedule(_ itemId: String, text: String, in store: DocumentStore) {
        pending[itemId]?.timer?.cancel()
        nextGeneration += 1
        let generation = nextGeneration
        let delay = saveDelay
        let wait = debounceWait
        let timer = Task { @MainActor [weak self, weak store] in
            await wait(delay)
            guard !Task.isCancelled, let self, let store else { return }
            await self.fire(itemId, generation: generation, in: store)
        }
        pending[itemId] = Pending(text: text, generation: generation, timer: timer)
    }

    /// Whether the editor's edit of `itemId` is waiting to be saved.
    func hasPending(_ itemId: String) -> Bool { pending[itemId] != nil }

    /// Whether that edit's debounce timer is set now (not spent or stopped).
    func timerIsSetForTesting(_ itemId: String) -> Bool { pending[itemId]?.timer != nil }

    /// The debounce elapsed. The edit stays pending until it lands: a save
    /// stopped at the keep, at a file that will not read, or at a failed
    /// write leaves it for the next attempt (a keystroke's timer, or a
    /// flush), and a newer keystroke's edit replaces it.
    private func fire(_ itemId: String, generation: Int, in store: DocumentStore) async {
        guard let entry = pending[itemId], entry.generation == generation else { return }
        pending[itemId]?.timer = nil
        let outcome = await enqueue(itemId, text: entry.text, by: .writer, restoring: nil,
                                    source: .editorTimer, in: store)
        if outcome != .stoppedTextStaysPending, pending[itemId]?.generation == generation {
            pending[itemId] = nil
        }
        timerSaveFinishedForTesting?(itemId)
    }

    /// Every note's pending edit, saved now as a flush.
    /// One note at a time, each taken out of `pending` only as its own save
    /// begins: a note still waiting its turn stays pending, so a door write
    /// meanwhile flushes it first and the editor does not reload under it.
    func flushPending(in store: DocumentStore) async {
        while let itemId = pending.keys.min(), let entry = pending.removeValue(forKey: itemId) {
            entry.timer?.cancel()
            _ = await enqueue(itemId, text: entry.text, by: .writer, restoring: nil,
                              source: .editorFlush, in: store)
        }
    }

    /// **A verb's span over `itemId` ended** (`ProjectStore.withResearchItemsInFlight`):
    /// a timer's save it stopped (its text still pending, its timer spent)
    /// is scheduled again through `schedule`, so it lands where the note now
    /// is without another keystroke. A pending edit whose timer is still
    /// running is left alone.
    func rearmStoppedTimer(_ itemId: String, in store: DocumentStore) {
        guard let entry = pending[itemId], entry.timer == nil else { return }
        schedule(itemId, text: entry.text, in: store)
    }

    // MARK: Saves

    /// **A palette card editor's own save** (`PaletteCardEditor`, through
    /// `ProjectStore.updatePaletteCard(typed: true)`): the writer's typing,
    /// so it keeps a version once per editing run, as a note's typed save
    /// does, and moves no reload signal. The card editor debounces its own
    /// draft, so this arrives as a flush: when the version cannot be kept it
    /// is saved anyway and said (the draft is the only other copy).
    /// `expecting`: as `save`'s (the card editor's rename reads the card,
    /// then writes it back typed).
    func saveTyped(_ itemId: String, text: String, expecting: ResearchNoteExpectation? = nil,
                   owner: ProjectStore? = nil,
                   in store: DocumentStore) async -> ResearchNoteSave {
        if let entry = pending.removeValue(forKey: itemId) {
            entry.timer?.cancel()
            _ = await enqueue(itemId, text: entry.text, by: .writer, restoring: nil,
                              source: .editorFlush, owner: owner, in: store)
        }
        return await enqueue(itemId, text: text, by: .writer, restoring: nil,
                             source: .editorFlush, expecting: expecting, owner: owner, in: store).asSave
    }

    /// **Anyone else's write** of `itemId`. The editor's pending edit of the
    /// note is saved first (a flush), and is then the version this write
    /// replaces; once written, an editor open on the note reloads.
    /// `owner` is the project store asking, when it is one (a palette card's
    /// funnel, a rename sweep, Replace, a promotion): the item is looked up
    /// in it, so a store whose `DocumentStore` was wired one way only (a
    /// load-only test context) still finds what it is writing.
    /// `expecting`: what the caller read when it made `text`
    /// (`ResearchNoteExpectation`, #147 R2, #154 R4); when the door finds
    /// anything else it writes nothing and answers
    /// `.changedSinceTheCallerRead`. Nil — no expectation, as before.
    /// `notesOnly`: a palette card is refused at every lookup (the
    /// assistant's `update_note`, ADR 0034; #156 N7).
    func save(_ itemId: String, text: String, by writer: ResearchWriter, restoring: String?,
              mustLand: Bool, expecting: ResearchNoteExpectation? = nil, notesOnly: Bool = false,
              owner: ProjectStore? = nil,
              in store: DocumentStore) async -> ResearchNoteSave {
        if let entry = pending.removeValue(forKey: itemId) {
            entry.timer?.cancel()
            _ = await enqueue(itemId, text: entry.text, by: .writer, restoring: nil,
                              source: .editorFlush, owner: owner, in: store)
        }
        return await enqueue(itemId, text: text, by: writer, restoring: restoring,
                             source: .direct(mustLand: mustLand), expecting: expecting,
                             notesOnly: notesOnly, owner: owner, in: store).asSave
    }

    /// One save, queued behind any save of the same note already in flight.
    private func enqueue(_ itemId: String, text: String, by writer: ResearchWriter, restoring: String?,
                         source: SaveSource, expecting: ResearchNoteExpectation? = nil, notesOnly: Bool = false,
                         owner: ProjectStore? = nil,
                         in store: DocumentStore) async -> Outcome {
        enqueuedForTesting?(itemId)
        let before = inFlight[itemId]?.task
        nextToken += 1
        let token = nextToken
        // Unstructured, so a caller's cancellation (the debounce task a new
        // schedule cancels) never cuts a save in half.
        let task = Task { @MainActor [weak self, weak store] () -> Outcome in
            // Cleared on every way out, so `settle` never waits on a save that ended.
            defer { self?.finished(itemId, token: token) }
            _ = await before?.value
            guard let self, let store else { return .notSavedSilently }
            return await self.write(itemId, text: text, by: writer, restoring: restoring,
                                    source: source, expecting: expecting, notesOnly: notesOnly,
                                    owner: owner, in: store)
        }
        inFlight[itemId] = (token, task)
        return await task.value
    }

    private func finished(_ itemId: String, token: Int) {
        if inFlight[itemId]?.token == token { inFlight[itemId] = nil }
    }

    /// **Returns once `itemId` (nil: every note) has no edit pending and no
    /// save in flight** — the one loop for the store's flush (and so its
    /// close) and for a writer about to read one note's file. Waiting only
    /// for pending edits is not enough: a flush takes an edit out of
    /// `pending` as its save begins, so while that save is in its keep a
    /// writer that saw nothing pending would read the bytes before it, and
    /// its own save, queued behind the flush, would write them back over the
    /// edit (`test_aWriterThatReadsTheNoteWaitsForAFlushAlreadyInFlight`).
    /// Never called from inside a door save (its task would wait on itself).
    func settle(_ itemId: String? = nil, in store: DocumentStore) async {
        while true {
            if itemId.map({ pending[$0] != nil }) ?? !pending.isEmpty {
                await flushPending(in: store)
                continue
            }
            let saving: Task<Outcome, Never>?
            if let itemId { saving = inFlight[itemId]?.task } else { saving = inFlight.values.first?.task }
            guard let saving else { return }
            _ = await saving.value
        }
    }

    // MARK: The door

    /// **The one door for an existing note's text**, step for step the table
    /// door's: the item and its path asked now; the prior bytes read off the
    /// main actor; the version kept (off it) when the run, a restore, or bytes
    /// this store did not write say so; then the file; then the record of who
    /// wrote it. **The file is written only if it still holds what was read
    /// here** (#138 R3, `FileExpectation`): bytes put there after the read
    /// make the door run again from its read, once (`secondRead`), so they
    /// are kept as a version first; a second change takes the save-failure
    /// arm for `source`.
    ///
    /// **A note a verb is moving is never written afresh at its old path,
    /// and never waits on the verb** (#142 T2, tripwire 14; the
    /// coordinator's ruling, fix round 1): a file found missing while the
    /// note is in `ProjectStore.researchItemsInFlight` was moved (or
    /// trashed) and the manifest does not name its new place yet. A timer's
    /// save stops, its text pending (the span's end sets its timer again,
    /// `rearmStoppedTimer`); any other save is `unreachable` (`.beingMoved`):
    /// a flush's text is kept as a conflict backup, anyone else's write is
    /// not made, and each is said. The verb's own saves (its mover's flush,
    /// `ResearchItemsMoving.byThisTask`) are written as before. A file
    /// missing with no verb moving it is written afresh, as before.
    ///
    /// **A caller's expectation is compare-and-swap, tested first** (#147
    /// R2, #154 R4): with `expecting`, a lookup that finds the note gone, or
    /// a read (the first, or the retry's) that finds other bytes, no file
    /// where bytes were read, or a file where none was (`.noFile`), writes
    /// nothing, keeps nothing and says nothing (`.changedSinceTheCallerRead`)
    /// — before the move arm, so a note a verb is moving is the caller's one
    /// refusal, never a notice too.
    private func write(_ itemId: String, text: String, by writer: ResearchWriter, restoring: String?,
                       source: SaveSource, expecting: ResearchNoteExpectation? = nil, notesOnly: Bool,
                       owner: ProjectStore?, in store: DocumentStore,
                       secondRead: Bool = false) async -> Outcome {
        let projectURL = store.projectURL
        let item: ResearchItem, path: String
        switch noteLookup(itemId, notesOnly: notesOnly, owner: owner, in: store) {
        case .note(let found, let foundPath): (item, path) = (found, foundPath)
        case .gone where expecting != nil: return .changedSinceTheCallerRead
        case let missed: return unreachable(itemId, missed, text: text, source: source, in: store)
        }
        guard let fileURL = resolved(path, in: store) else {
            return unreachable(itemId, .refusedPath(item, path), text: text, source: source, in: store)
        }
        // A chapter's note this Mac may not change (RULING-65): asked of
        // every home's settled posture before anything is read, kept or
        // written, on every route; never silent.
        if let projectStore = owner ?? store.projectStore,
           let refusal = await store.settledResearchTextRefusal(itemId: itemId, in: projectStore) {
            return unreachable(itemId, .notThisMacs(item, fileURL, refusal), text: text, source: source, in: store)
        }

        await willReadForTesting?(itemId)
        let prior: PriorBytes = await Task.detached { PriorBytes.read(fileURL) }.value
        // The caller's expectation first (#154 R4): a note moved, gone or
        // changed since the caller read it is the caller's one refusal, never
        // a move notice on top of it.
        if let expecting, !prior.meets(expecting) { return .changedSinceTheCallerRead }
        if case .missing = prior,
           (owner ?? store.projectStore)?.researchItemIsInFlightElsewhere(itemId) == true {
            // Silent: the span's end sets the timer again, and it lands then.
            if source == .editorTimer { return .stoppedTextStaysPending }
            return unreachable(itemId, .beingMoved(item, fileURL), text: text, source: source, in: store)
        }
        let onDisk: Data?
        let found: FileExpectation
        switch prior {
        case .missing: (onDisk, found) = (nil, .absent)
        case .bytes(let data): (onDisk, found) = (data, .bytesHashing(ContentHash.of(data)))
        case .unreadable:
            // A file that is there but will not read cannot be kept: nothing
            // is written over it (RULING-7), whatever the source.
            return refusedOverAnUnreadableFile(itemId, item, fileURL, text: text, by: writer,
                                               restoring: restoring != nil, source: source, projectURL: projectURL)
        }
        let newBytes = Data(text.utf8)
        let at = now()
        // The file already holds this text (the same save arriving twice):
        // nothing to keep and nothing to write.
        if let onDisk, onDisk == newBytes {
            notes[itemId, default: NoteState()].knownHash = ContentHash.of(newBytes)
            notes[itemId]?.timerStopSaid = false
            counted(itemId, by: writer, source: source, at: at)
            wroteBehindTheEditor(itemId, newBytes, by: writer, source: source)
            return .saved(keptAVersion: false)
        }

        var kept = false
        // A keep that failed on a save that goes ahead anyway is said once
        // the write has landed (as the table door's `savedAnyway`): a retry
        // (`secondRead`) or a failed write never hears it falsely or twice.
        var savedAnywaySentence: String?
        if let onDisk, !onDisk.isEmpty {
            let state = notes[itemId] ?? NoteState()
            let onDiskHash = ContentHash.of(onDisk)
            let overOwnBytes = onDiskHash == state.knownHash
            if restoring != nil || Self.keepsRegardlessOfTheRun(source, onDiskHash: onDiskHash, state.writtenBehindTheEditor)
                || state.run.keepsAVersion(by: writer, at: at, overOwnBytes: overOwnBytes),
               onDiskHash != state.lastKeptHash {
                if let failure = await keepThePriorVersion(onDisk, of: itemId, at: at, by: writer, sparing: restoring, in: store) {
                    researchNoteLog.error(
                        "\(item.title, privacy: .public)'s previous version was not kept: \(failure.localizedDescription, privacy: .public)")
                    switch Self.whenTheKeepFails(source) {
                    case .stopTheSave where source == .editorTimer:
                        sayOnceForTheTimer(itemId,
                            "“\(item.title)”’s previous version couldn’t be kept, so your edits aren’t saved yet. They stay in the editor and are saved when you leave the note.",
                            projectURL: projectURL)
                        return .stoppedTextStaysPending
                    case .stopTheSave:
                        MaughamEvent.postNotice(
                            "“\(item.title)”’s previous version couldn’t be kept, so \(Self.whose(writer, restoring: restoring != nil)) saved over it.",
                            projectURL: projectURL)
                        return .notSaved
                    case .saveAnyway where source == .direct(mustLand: true):
                        // Not the writer's edits: the text a move's refs
                        // were rewritten in (the only write that must land).
                        savedAnywaySentence =
                            "“\(item.title)”’s previous version couldn’t be kept; its picture links were updated anyway."
                    case .saveAnyway:
                        savedAnywaySentence =
                            "“\(item.title)”’s previous version couldn’t be kept; \(Self.saved(writer, restoring: restoring != nil)) anyway."
                    }
                } else {
                    // Written to the live entry, not a copy taken before the
                    // await: a read recorded meanwhile is not undone.
                    notes[itemId, default: NoteState()].lastKeptHash = onDiskHash
                    if Self.isTheWritersEdit(source), state.knownHash != nil,
                       !overOwnBytes || onDiskHash == state.reloadedFromOutside {
                        notes[itemId]?.outsideKeptForTheWriter = true
                    }
                    // The writer typed over text written behind the editor
                    // that it never showed (#156 N1, D4): theirs is saved,
                    // the other is this version, and they are told once it lands.
                    // The live entry, not `state` (taken before the keep's
                    // await): an editor that reloaded meanwhile showed them.
                    if Self.isTheWritersEdit(source), let live = notes[itemId],
                       onDiskHash == live.writtenBehindTheEditor {
                        notes[itemId]?.behindKeptForTheWriter = live.writtenBehindBy ?? .writer
                    }
                    kept = true
                    store.researchVersionsRevision += 1
                }
            }
        }
        counted(itemId, by: writer, source: source, at: at)

        // The keep was awaited: the note may have moved (written where it now
        // is) or left Research meanwhile (written nowhere, so a trashed note's
        // file is not made again).
        let pathNow: String
        switch noteLookup(itemId, notesOnly: notesOnly, owner: owner, in: store) {
        case .note(_, let foundPath): pathNow = foundPath
        case .gone where expecting != nil: return .changedSinceTheCallerRead
        case let missed: return unreachable(itemId, missed, text: text, source: source, in: store)
        }
        do {
            try await store.performFileSave(path: pathNow, text: text, expecting: found)
        } catch FileSaveError.changedSinceRead where !secondRead {
            // Written outside after the read above: nothing was written over
            // it. The door runs again from its read, so those bytes are kept
            // as a version before the note is saved.
            researchNoteLog.error("\(pathNow, privacy: .public) changed after it was read; reading it again")
            return await write(itemId, text: text, by: writer, restoring: restoring, source: source,
                               expecting: expecting, notesOnly: notesOnly, owner: owner, in: store,
                               secondRead: true)
        } catch ProjectStoreError.unsafeProjectPath(let refused, let reason) {
            store.logRefusedSave(path: refused, reason: reason)
            return unreachable(itemId, .refusedPath(item, pathNow), text: text, source: source, in: store)
        } catch {
            researchNoteLog.error(
                "\(pathNow, privacy: .public) was not saved: \(error.localizedDescription, privacy: .public)")
            // A timer's text stays pending (the next keystroke's timer, or
            // the flush, tries again); a flush's text — the last copy there
            // is — is kept as a conflict backup; anyone else's write is not made.
            let couldNot = "Couldn’t save “\(item.title)”: \(error.localizedDescription)"
            switch source {
            case .editorTimer:
                sayOnceForTheTimer(itemId,
                    "Couldn’t save “\(item.title)” yet: \(error.localizedDescription) Your edits stay in the editor and are saved when you leave the note.",
                    projectURL: projectURL)
                return .stoppedTextStaysPending
            case .editorFlush:
                return keepTheFlushedText(itemId, fileURL, text: text, couldNot: couldNot, projectURL: projectURL)
            case .direct:
                MaughamEvent.postNotice(couldNot, projectURL: projectURL)
                return .notSaved
            }
        }
        let writtenHash = ContentHash.of(newBytes)
        notes[itemId]?.knownHash = writtenHash
        notes[itemId]?.timerStopSaid = false
        if let savedAnywaySentence { MaughamEvent.postNotice(savedAnywaySentence, projectURL: projectURL) }
        if Self.isTheWritersEdit(source) { notes[itemId]?.reloadedFromOutside = nil }
        if notes[itemId]?.outsideKeptForTheWriter == true {
            notes[itemId]?.outsideKeptForTheWriter = false
            if Self.isTheWritersEdit(source) {
                MaughamEvent.postNotice(
                    "“\(item.title)” changed outside Maugham while you were editing it. That version is kept in its Versions; yours was saved.",
                    projectURL: projectURL)
            }
        }
        if let behindBy = notes[itemId]?.behindKeptForTheWriter, Self.isTheWritersEdit(source) {
            notes[itemId]?.behindKeptForTheWriter = nil
            let projectStore = owner ?? store.projectStore
            let isCard = projectStore.map {
                ResearchTextRole.of(item, structure: $0.manifest.structure, research: $0.manifest.research)
                    == .paletteCard
            } ?? false
            MaughamEvent.postNotice(Self.typedOverTextWrittenBehind(item.title, by: behindBy, isCard: isCard),
                                    projectURL: projectURL)
        }
        wroteForTesting?(itemId, text)
        do {
            try ResearchNoteRecord.write(ResearchNoteRecord(contentHash: writtenHash, writtenBy: writer),
                                         forItem: itemId, in: projectURL)
        } catch {
            // A label, not the text: the next save writes it again.
            researchNoteLog.error(
                "\(itemId, privacy: .public)'s note record was not written: \(error.localizedDescription, privacy: .public)")
        }
        wroteBehindTheEditor(itemId, newBytes, by: writer, source: source)
        return .saved(keptAVersion: kept)
    }

    /// **A file that is there but will not read is never saved over**
    /// (RULING-7; Review Focus 4). A timer's text stays pending, said once.
    /// A flush is the last moment the editor's text exists, so it is kept as
    /// a conflict backup under `.maugham/conflicts/` (the helper the table
    /// door keeps an outside version with) and the notice names it; anyone
    /// else's write is refused and said.
    private func refusedOverAnUnreadableFile(_ itemId: String, _ item: ResearchItem, _ fileURL: URL,
                                             text: String, by writer: ResearchWriter, restoring: Bool,
                                             source: SaveSource, projectURL: URL) -> Outcome {
        let unread = "Maugham couldn’t read “\(item.title)” to keep its previous version"
        switch source {
        case .editorTimer:
            sayOnceForTheTimer(itemId,
                "\(unread), so your edits aren’t saved over it. They stay in the editor, and when you leave the note they are kept as a conflict backup.",
                projectURL: projectURL)
            return .stoppedTextStaysPending
        case .editorFlush:
            if let backup = keptAsAConflictBackup(itemId, fileURL, text: text) {
                MaughamEvent.postNotice(
                    "\(unread), so your edits weren’t saved over it. They were kept in the project’s .maugham/conflicts folder as “\(backup.lastPathComponent)”.",
                    projectURL: projectURL)
            } else {
                MaughamEvent.postNotice(
                    "\(unread), so your edits weren’t saved over it, and they couldn’t be kept anywhere else.",
                    projectURL: projectURL)
            }
            return .notSaved
        case .direct:
            MaughamEvent.postNotice(
                "\(unread), so \(Self.whose(writer, restoring: restoring)) saved over it.",
                projectURL: projectURL)
            return .notSaved
        }
    }

    /// A flushed text that did not land, kept as a conflict backup and said:
    /// `couldNot` (a sentence) and where the text is, or that it is nowhere.
    private func keepTheFlushedText(_ itemId: String, _ fileURL: URL, text: String, couldNot: String,
                                    projectURL: URL) -> Outcome {
        if let backup = keptAsAConflictBackup(itemId, fileURL, text: text) {
            MaughamEvent.postNotice(
                "\(couldNot) Your edits were kept in the project’s .maugham/conflicts folder as “\(backup.lastPathComponent)”.",
                projectURL: projectURL)
        } else {
            MaughamEvent.postNotice(
                "\(couldNot) Your edits weren’t saved, and they couldn’t be kept anywhere else.",
                projectURL: projectURL)
        }
        return .notSaved
    }

    /// **A save that cannot reach the note's file**: the item left Research,
    /// is no longer a note, or its path is refused. The editor's text is not
    /// dropped — a timer's stays pending (said once) and a flush's is kept as
    /// a conflict backup and named; anyone else's write is refused as before
    /// (a gone note said, a non-note logged, a refused path logged).
    private func unreachable(_ itemId: String, _ why: NoteLookup, text: String, source: SaveSource,
                             in store: DocumentStore) -> Outcome {
        let projectURL = store.projectURL
        let reason: String, title: String, anchor: URL?
        switch why {
        case .note: return .notSavedSilently
        case .gone:
            (reason, title, anchor) = ("it is no longer in Research", "a Research note", nil)
        case .notANote(let item):
            (reason, title, anchor) = ("it is no longer a Research note", "“\(item.title)”",
                                       item.path.flatMap { try? store.resolvedProjectPath($0) })
        case .refusedPath(let item, _):
            (reason, title, anchor) = ("its path isn’t a place inside this project", "“\(item.title)”", nil)
        case .beingMoved(let item, let fileURL):
            (reason, title, anchor) = ("it was being moved or deleted just then", "“\(item.title)”", fileURL)
        case .notThisMacs(let item, let fileURL, let refusal):
            // Its own sentences: nothing is held for a later save, since
            // the next one is refused the same way.
            let couldNot = "Couldn’t save “\(item.title)”: \(refusal.reason)."
            switch source {
            case .editorTimer:
                sayOnceForTheTimer(itemId, "\(couldNot) Your edits stay in the editor.", projectURL: projectURL)
                return .stoppedTextStaysPending
            case .editorFlush:
                return keepTheFlushedText(itemId, fileURL, text: text, couldNot: couldNot, projectURL: projectURL)
            case .direct:
                MaughamEvent.postNotice(couldNot, projectURL: projectURL)
                return .notSaved
            }
        }
        switch source {
        case .editorTimer:
            sayOnceForTheTimer(itemId,
                "Couldn’t save \(title): \(reason). Maugham is holding your edits and keeps them as a conflict backup at the next save — leaving the note, ⌘S, or closing the project.",
                projectURL: projectURL)
            return .stoppedTextStaysPending
        case .editorFlush:
            // With no file to name the backup after, it is named as a note
            // in Research would be; the project root is found from it.
            let named = anchor ?? projectURL.appendingPathComponent("research/note.md") // local-path: only names the backup under .maugham/conflicts/
            return keepTheFlushedText(itemId, named, text: text, couldNot: "Couldn’t save \(title): \(reason).",
                                      projectURL: projectURL)
        case .direct:
            switch why {
            case .gone:
                MaughamEvent.postNotice("A Research note’s edits couldn’t be saved: it is no longer in Research.",
                                        projectURL: projectURL)
            case .notANote:
                researchNoteLog.error("\(itemId, privacy: .public) is not a Research note; the note door wrote nothing")
                return .notSavedSilently
            case .beingMoved:
                MaughamEvent.postNotice("Couldn’t save \(title): \(reason).", projectURL: projectURL)
            case .notThisMacs:
                return .notSaved  // said above
            case .note, .refusedPath:
                // Logged where it was refused; nothing said.
                return .notSavedSilently
            }
            return .notSaved
        }
    }

    /// **A flush's text that did not land, kept** — the editor's text is the
    /// last copy there is — as a conflict backup under `.maugham/conflicts/`
    /// (`Document.writeConflictBackup`, the helper the table door keeps an
    /// outside version with). Its URL; nil, logged, when it could not be kept.
    private func keptAsAConflictBackup(_ itemId: String, _ fileURL: URL, text: String) -> URL? {
        do {
            return try Document.writeConflictBackup(forFileAt: fileURL, docId: itemId, text: text, kind: "unsaved")
        } catch {
            researchNoteLog.error(
                "\(itemId, privacy: .public)'s unsaved edits were not kept: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A timer-stop notice, said once — not once per typing pause — until a
    /// save of the note lands or the note is read again.
    private func sayOnceForTheTimer(_ itemId: String, _ sentence: String, projectURL: URL) {
        guard !(notes[itemId]?.timerStopSaid ?? false) else { return }
        notes[itemId, default: NoteState()].timerStopSaid = true
        MaughamEvent.postNotice(sentence, projectURL: projectURL)
    }

    /// A save keeps what it replaces whatever the run says when it is anyone
    /// else's write (a rename, Replace, a promotion, the assistant, a
    /// restore: none has an undo, and the run is the editor's typing), or the
    /// editor's own save over text another writer put there that the editor
    /// never showed (the writer typed before the reload landed). A retry of
    /// the same bytes still keeps once (`lastKeptHash`).
    private static func keepsRegardlessOfTheRun(_ source: SaveSource, onDiskHash: String,
                                                 _ writtenBehind: String?) -> Bool {
        switch source {
        case .direct: return true
        case .editorTimer, .editorFlush: return onDiskHash == writtenBehind
        }
    }

    /// Whether a save is of the writer's own edit (its debounce, or a flush).
    private static func isTheWritersEdit(_ source: SaveSource) -> Bool {
        switch source {
        case .editorTimer, .editorFlush: return true
        case .direct: return false
        }
    }

    /// After anyone else's write: the bytes are marked unread by the editor,
    /// and an editor open on the note is told to re-read it. The editor's
    /// own saves move nothing.
    private func wroteBehindTheEditor(_ itemId: String, _ bytes: Data, by writer: ResearchWriter,
                                      source: SaveSource) {
        guard case .direct = source else { return }
        notes[itemId, default: NoteState()].writtenBehindTheEditor = ContentHash.of(bytes)
        notes[itemId]?.writtenBehindBy = writer
        signal(itemId).count += 1
    }

    /// **What the writer is told when their save landed over text written
    /// behind the editor** (#156 N1, D4): their text was kept, the other is
    /// a version. `writer` is who wrote the text behind them; `isCard` names
    /// a palette card as one (the assistant never writes a card).
    static func typedOverTextWrittenBehind(_ title: String, by writer: ResearchWriter,
                                           isCard: Bool = false) -> String {
        switch writer {
        case .assistant:
            return "The assistant changed “\(title)” while you were typing. Your text was saved; the assistant’s is in the note’s Versions."
        case .writer:
            return "“\(title)” was changed elsewhere in Maugham while you were typing. Your text was saved; the other change is in the \(isCard ? "card" : "note")’s Versions."
        }
    }

    /// Counted once the version is kept, saved or not: a retry after a failed
    /// save is still the run whose start is kept. Anyone else's write (a
    /// restore, the assistant's, a rename, Replace, a promotion) ends it, so
    /// the writer's next typed save keeps again.
    private func counted(_ itemId: String, by writer: ResearchWriter, source: SaveSource, at date: Date) {
        switch source {
        case .direct:
            notes[itemId, default: NoteState()].run.end()
        case .editorTimer, .editorFlush:
            notes[itemId, default: NoteState()].run.saved(by: writer, at: date)
        }
    }

    /// What the manifest says `itemId` is now, for a save.
    private enum NoteLookup {
        /// A note the door takes, and its path.
        case note(ResearchItem, String)
        /// No longer in Research (or pathless).
        case gone
        /// There, but not the door's (`takes`: a table, a picture, a text
        /// item outside a research root).
        case notANote(ResearchItem)
        /// A note whose path the project refuses (`SafeRelativePath`).
        case refusedPath(ResearchItem, String)
        /// A note whose file a structural verb is moving (or trashing) now:
        /// its old file is gone and the manifest does not yet name the new
        /// one (`ProjectStore.researchItemsInFlight`). The file URL names a
        /// flush's conflict backup.
        case beingMoved(ResearchItem, URL)
        /// A chapter's note whose chapter this Mac may not change
        /// (RULING-65, `DocumentStore.settledResearchTextRefusal`); the URL
        /// names a flush's conflict backup. The lookup never returns it:
        /// the door asks it after the lookup.
        case notThisMacs(ResearchItem, URL, ResearchTextRefusal)
    }

    /// The note `itemId` names and its path, asked of the manifest now
    /// (`takes`, so `ResearchTextRole`: nothing outside a research root);
    /// anything else is `unreachable`'s to say. `notesOnly`: a palette card
    /// is `.notANote` too (`update_note`, #156 N7), asked of the palette
    /// group as the manifest has it now.
    private func noteLookup(_ itemId: String, notesOnly: Bool = false, owner: ProjectStore?,
                            in store: DocumentStore) -> NoteLookup {
        let projectStore = owner ?? store.projectStore
        guard let projectStore, let item = projectStore.findResearchItem(id: itemId, in: projectStore.manifest.research),
              let path = item.path else { return .gone }
        let structure = projectStore.manifest.structure
        guard Self.takes(item, structure: structure) else { return .notANote(item) }
        if notesOnly, ResearchTextRole.of(item, structure: structure,
                                          research: projectStore.manifest.research) == .paletteCard {
            return .notANote(item)
        }
        return .note(item, path)
    }

    /// **Whether a write of `item`'s text goes through the door** — the one
    /// question every writer of existing Research text asks. A note and a
    /// palette card both do (Denver, 2026-11-11: cards keep versions as notes
    /// do); `ResearchTextRole` says which of the two it is, and nil is
    /// neither. Every card writer — the card editor, the palette funnel
    /// (`ProjectStore.paletteCoordinatedWrite`), a promotion, the inbox, the
    /// rename's link sweep, Replace, a move's asset refs — comes here.
    ///
    /// A note and a card are both taken, so the palette group is not asked
    /// (`research: []`): which of the two an item is never changes the answer.
    nonisolated static func takes(_ item: ResearchItem, structure: [StructureItem]) -> Bool {
        ResearchTextRole.of(item, structure: structure, research: []) != nil
    }

    private func resolved(_ path: String, in store: DocumentStore) -> URL? {
        do {
            return try store.resolvedProjectPath(path)
        } catch ProjectStoreError.unsafeProjectPath(let refused, let reason) {
            store.logRefusedSave(path: refused, reason: reason)
        } catch {
            researchNoteLog.error("\(path, privacy: .public) did not resolve: \(error.localizedDescription, privacy: .public)")
        }
        return nil
    }

    /// **The bytes about to be replaced, kept as a version** (payload
    /// `.note`), their author when the note's record was written for these
    /// bytes, `writer` as whose save replaces them; then this device's
    /// versions past the retention are pruned, sparing the version just made
    /// and, for a restore, the one being restored (`restoring`, its file
    /// name): a failed write after the prune must not have lost its text.
    /// Off the main actor. The error when it could not be kept.
    private func keepThePriorVersion(_ prior: Data, of itemId: String, at date: Date,
                                     by writer: ResearchWriter, sparing restoring: String?,
                                     in store: DocumentStore) async -> Error? {
        let versions = ResearchVersionStore(projectURL: store.projectURL)
        let projectURL = store.projectURL
        let device = DeviceIdentity.author.slug
        await keepWillRunForTesting?()
        return await Task.detached { () -> Error? in
            let record = (try? ResearchNoteRecord.read(forItem: itemId, in: projectURL)) ?? nil
            let author = record?.contentHash == ContentHash.of(prior) ? record?.writtenBy : nil
            let made: ResearchVersion
            do {
                made = try versions.keep(priorBytes: prior, priorSidecar: nil, writtenBy: author, replacedBy: writer,
                                         payload: .note, itemId: itemId, device: device, at: date)
            } catch {
                return error
            }
            versions.prune(itemId: itemId, device: device,
                           sparing: ResearchVersionStore.sparing(made: made.name, restoring: restoring))
            return nil
        }.value
    }

    /// The words for whose change a refused save did not write.
    private static func whose(_ writer: ResearchWriter, restoring: Bool) -> String {
        if restoring { return "the restored version wasn’t" }
        switch writer {
        case .writer: return "your edits weren’t"
        case .assistant: return "the assistant’s change wasn’t"
        }
    }

    /// The words for whose change was saved without its version kept.
    private static func saved(_ writer: ResearchWriter, restoring: Bool) -> String {
        if restoring { return "the restored version was saved" }
        switch writer {
        case .writer: return "your edits were saved"
        case .assistant: return "the assistant’s change was saved"
        }
    }
}

/// One note's reload signal (`ResearchNoteDoor.reloadCount`): its own
/// observed object, so a view reading it is invalidated by this note's
/// writes only.
@Observable
@MainActor
final class ResearchNoteReloadSignal {
    var count = 0
}

/// A note's file as the door found it, read off the main actor.
private enum PriorBytes: Sendable {
    /// Nothing at the path: nothing to keep, and the save proceeds.
    case missing
    case bytes(Data)
    /// Something at the path that will not read: never saved over.
    case unreadable

    /// Whether this is what a caller expecting `expectation` read: the
    /// same bytes, or (`.noFile`) still no file. A file that will not read
    /// meets neither.
    func meets(_ expectation: ResearchNoteExpectation) -> Bool {
        switch (self, expectation) {
        case (.bytes(let data), .bytesHashing(let hash)): return ContentHash.of(data) == hash
        case (.missing, .noFile): return true
        default: return false
        }
    }

    static func read(_ url: URL) -> PriorBytes {
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unreadable } // adr-0018-ok: a Research note's bytes, kept before a save; not manuscript
        return .bytes(data)
    }
}

/// Why a note's version was not put back; the note is as it was.
struct ResearchNoteRestoreError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

extension DocumentStore {

    /// **Research note `itemId` put back to a kept `version`**, through the
    /// door (`restoring:` names the version, so what it replaces is kept,
    /// restoring again undoes it, and the prune spares the version restored).
    /// Refused under a view-only share (as `restoreResearchTable`), for a
    /// version that is not a note's, and for bytes that are not UTF-8
    /// (nothing is written). A version's bytes are the file's bytes verbatim:
    /// the text is those bytes decoded without normalising (a BOM and CRLF
    /// survive). Restoring the text the note already holds writes and keeps
    /// nothing, and succeeds.
    func restoreResearchNote(itemId: String, to version: ResearchVersion,
                             shareIsReadOnly: Bool) async throws {
        if shareIsReadOnly { throw ResearchTableHost.Refused(reason: .viewOnlyShare, noun: "note") }
        guard version.payload == .note else {
            throw ResearchNoteRestoreError(message: "That version is of a table, not a note.")
        }
        let projectURL = self.projectURL
        let bytes: Data
        do {
            bytes = try await Task.detached {
                try ResearchVersionStore(projectURL: projectURL).read(version).0
            }.value
        } catch {
            throw ResearchNoteRestoreError(message: "That version couldn’t be read, so the note is as it was.")
        }
        guard String(data: bytes, encoding: .utf8) != nil else {
            throw ResearchNoteRestoreError(
                message: "That version isn’t UTF-8 text, so it wasn’t restored and the note is as it was.")
        }
        // `decoding:` keeps a leading BOM, which `String(data:encoding:)` may drop.
        let text = String(decoding: bytes, as: UTF8.self)
        guard case .saved = await saveResearchNote(itemId: itemId, text: text, restoring: version.name) else {
            throw ResearchNoteRestoreError(message: "That version wasn’t restored; the note is as it was.")
        }
    }

    /// **The one door every write of an existing Research note's text goes
    /// through** (`ResearchNoteDoor`) outside the editor: the bytes it
    /// replaces are always kept as a version first (a retry of the same bytes
    /// once), and the writer's typing run ends. `writer` is whose text this is.
    /// Takes a note or a palette card; refuses a table, or an id that names
    /// neither.
    /// `mustLand`: saved even when that version cannot be kept, with a
    /// notice saying so (a write whose reason has already happened, as a
    /// moved note's asset refs).
    /// `expecting`: what the caller read when it made `text`
    /// (`ResearchNoteExpectation.of(bytes)`); the door writes nothing over
    /// anything else and answers `.changedSinceTheCallerRead`
    /// (compare-and-swap, #147 R2, #154 R4).
    /// `notesOnly`: a palette card is refused, at the door's first lookup and
    /// again after its keep (`update_note`, ADR 0034; #156 N7).
    /// `from`: the project store asking, when one is (`ResearchNoteDoor.save`'s `owner`).
    @discardableResult
    func saveResearchNote(itemId: String, text: String, by writer: ResearchWriter = .writer,
                          restoring: String? = nil, mustLand: Bool = false,
                          expecting: ResearchNoteExpectation? = nil,
                          notesOnly: Bool = false,
                          from projectStore: ProjectStore? = nil) async -> ResearchNoteSave {
        await researchNoteDoor.save(itemId, text: text, by: writer, restoring: restoring,
                                    mustLand: mustLand, expecting: expecting, notesOnly: notesOnly,
                                    owner: projectStore, in: self)
    }

    /// **A palette card editor's own save of the card's text** — the writer's
    /// typing (`ResearchNoteDoor.saveTyped`): one version per editing run,
    /// no reload of the editor that wrote it.
    /// `expecting`: as `saveResearchNote`'s.
    @discardableResult
    func saveTypedResearchText(itemId: String, text: String,
                               expecting: ResearchNoteExpectation? = nil,
                               from projectStore: ProjectStore? = nil) async -> ResearchNoteSave {
        await researchNoteDoor.saveTyped(itemId, text: text, expecting: expecting,
                                         owner: projectStore, in: self)
    }

    /// **Moves each time the door writes note `itemId` for anyone but the
    /// editor's own debounced save** (a restore, the assistant, a rename): an
    /// editor open on the note re-reads its file. Observed per note — reading
    /// it invalidates the reader on that note's writes only.
    func researchNoteReloadCount(itemId: String) -> Int {
        researchNoteDoor.reloadCount(itemId)
    }

    /// Whether the editor's edit of note `itemId` is waiting to be saved.
    func researchNoteHasPendingSave(itemId: String) -> Bool {
        researchNoteDoor.hasPending(itemId)
    }

    /// **Returns once note `itemId` has no edit waiting and no save in
    /// flight** (`ResearchNoteDoor.settle`). A writer that reads a note's
    /// file to write a changed copy back (a rename's link sweep, Replace, a
    /// promotion's appended link, a move's asset refs) reads after this, with
    /// no `await` before its `saveResearchNote`: otherwise an edit typed
    /// during its earlier awaits, or one another caller's flush is saving,
    /// is written over by text made from the bytes before it.
    func settleResearchNoteEdits(itemId: String) async {
        await researchNoteDoor.settle(itemId, in: self)
    }

    /// A verb's span over Research item `itemId` ended: a timer's save it
    /// stopped is scheduled again (`ResearchNoteDoor.rearmStoppedTimer`).
    func researchNoteSpanEnded(itemId: String) { researchNoteDoor.rearmStoppedTimer(itemId, in: self) }

    /// An editor shows note or card `itemId` (`ResearchNoteDoor.opened`).
    func researchNoteOpened(itemId: String) { researchNoteDoor.opened(itemId) }

    /// An editor let note or card `itemId` go (`ResearchNoteDoor.letGo`).
    func researchNoteLetGo(itemId: String) { researchNoteDoor.letGo(itemId) }

    /// **Holds note or card `itemId` open until the calling task is
    /// cancelled** — an editor's `.task(id:)`, which SwiftUI cancels when the
    /// editor switches to another item or goes away, so a count never leaks.
    func holdResearchNoteOpen(itemId: String) async {
        researchNoteOpened(itemId: itemId)
        defer { researchNoteLetGo(itemId: itemId) }
        // One suspension, ended by cancellation: a stream nothing yields to
        // or finishes except the cancellation handler. A task cancelled
        // before it gets here runs `onCancel` at once, so the stream is
        // finished before it is iterated and the loop ends at its first
        // `next()`; the open is still raised and lowered once each.
        let (never, finish) = AsyncStream<Void>.makeStream()
        await withTaskCancellationHandler {
            for await _ in never {}
        } onCancel: {
            finish.finish()
        }
    }

    /// The note `itemId`'s `bytes` were read (the editor's load): a later save
    /// over them is over known bytes.
    func researchNoteWasRead(itemId: String, bytes: Data) {
        researchNoteDoor.wasRead(itemId: itemId, bytes: bytes)
    }

    /// A new palette card's blank template `bytes` were written: the first
    /// save over exactly them keeps nothing (`ResearchNoteDoor.wroteATemplate`).
    func researchCardTemplateWritten(itemId: String, bytes: Data) {
        researchNoteDoor.wroteATemplate(itemId: itemId, bytes: bytes)
    }

    /// **The Research note or palette card at `path`**, nil for a path whose
    /// text the door does not take (a table, anything else) — the one path →
    /// door item lookup. Case is not compared, as the table lookup beside its
    /// caller (`researchFileMayHaveChanged`) does not: a presenter path from
    /// a case-insensitive volume may be spelled otherwise than the manifest.
    func researchNoteItem(atPath path: String) -> ResearchItem? {
        guard let projectStore else { return nil }
        let wanted = path.lowercased()
        return TreeWalk.first(in: projectStore.manifest.research) { item in
            item.path?.lowercased() == wanted && ResearchNoteDoor.takes(item, structure: projectStore.manifest.structure)
        }
    }
}
