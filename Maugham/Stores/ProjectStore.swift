import AppKit
import MaughamCore
import Foundation
import SwiftUI
import os

// Subsystem from the running bundle id so dev/stable logs separate without
// hardcoding "com.maugham" (tripwire 13 spirit).
// `internal` (not `private`) so the `ProjectStore+*.swift` peer extensions can
// log source-of-truth op-append failures through the same facility.
internal let projectStoreLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "ProjectStore")

public enum StructureItemKind: Equatable, Sendable {
    case document(DocumentFormat)
    case group
}

public enum ProjectStoreError: Error, Equatable {
    case manifestNotFound
    /// `project.maugham.json` is an iCloud placeholder still coming down
    /// (`.project.maugham.json.icloud` beside it). Refused rather than
    /// restored from the shadow, which may be older than the file on its way.
    case manifestStillDownloading
    case manifestUnreadable(String)
    case manifestUnwritable(String)
    /// The on-disk manifest declares a `schemaVersion` newer than this build
    /// supports. Refused rather than degraded — see ADR 0015.
    case manifestSchemaTooNew(found: Int, supported: Int)
    case structureMissing
    /// The `(kind, scope)` pair has no row in the statement storage table
    /// (M1A spec §2.2) — visual language is project-scope only, and a `kind` or
    /// `scope` written by a newer build (ADR 0015's `.unknown`) is retained and
    /// ignored, never given a file. Refused rather than redirected to project
    /// scope: a chapter's intent written into the book's file is a loss.
    case statementHasNoStorage(kind: String, scope: String)
    case parentNotFound(String)
    case fileSystemError(String)
    case cycle
    /// RULING-40: one delete gesture is restored whole or refused with its
    /// reason. Thrown before anything is moved, so a refusal restores nothing.
    case deletionNotRestorableWhole(label: String, reason: String)
    /// RULING-43: a trash entry whose wiring cannot be put back is refused
    /// rather than "restored" into a success message that means nothing.
    case trashEntryNotRewirable(title: String, reason: String)
    /// RULING-7: "Empty Trash" could not destroy everything it was asked to.
    /// Reported rather than swallowed — a failed destruction must never read as
    /// a completed one — and what survived is still in the pane.
    case trashNotEmptied(undestroyed: Int, total: Int)
    /// Denver's ruling on a recorded collision: a shared-root research group
    /// titled "Palette" mints `research/palette`, the same path as the
    /// role-bearing Palette folder — its children then route to
    /// `PaletteCardEditor` by the path-prefix rule and show "Card
    /// unavailable". Refused at creation AND rename, never adopted or
    /// redirected — matches `statementHasNoStorage`'s refuse-don't-redirect
    /// precedent. `name` is the reserved title, for the message.
    case researchNameReserved(name: String)
    /// A translator was asked for with a blank language tag. Refused rather than
    /// minted: `Role.translator(language: "")` encodes as `"translator:"`, which
    /// decodes back as `.unknown` — the row would stop matching its own language
    /// on the next load and every later ask would mint another one.
    case productionRoleLanguageEmpty
    /// A rename whose name is empty once trimmed. `ProductionRole.effectiveName`
    /// promises never-empty; a blank byline reads as a bug, not as an unnamed
    /// person.
    case productionRoleNameEmpty
    /// A rename naming a role this project does not have. Refused rather than
    /// no-opped — a rename that silently changes nothing is the writer typing a
    /// name into a surface that keeps showing the old one.
    case productionRoleMissing(id: String)
    /// A language tag that is not a language tag — `TranslationRecord`
    /// `.isValidLanguageTag`'s rule, the same one the translation files and the
    /// MCP write tools already hold to. Carries the tag **as it arrived**, so a
    /// message can show the writer what was rejected rather than a normalised
    /// echo of it.
    ///
    /// **The two choke points that throw this apply the rule at different
    /// strengths, and the difference is deliberate.**
    /// `translatorRole(for:)` tests the tag *lowercased*: a role is matched
    /// case-insensitively (`storedTranslator(for:)`) and normalised on read
    /// (`EditionStatus.storedTranslatorLanguages`), so `ES` and `es-MX` are
    /// well-formed there and only something no lowercasing could rescue —
    /// `../evil`, `a b` — is refused. `createStatement(.editionBrief(lang))`
    /// tests it *verbatim*, because the tag is spelled into the filename
    /// `editions/<lang>.md` and every reader looks for the lowercase spelling:
    /// an `editions/EN.md` would be a brief the writer wrote and no session
    /// ever found again. A path character is refused at both, which is the
    /// point — the tag would otherwise reach `appendingPathComponent`.
    case languageTagInvalid(String)
    /// A statement's project-relative path did not resolve inside the project
    /// (`SafeRelativePath.PathError`, whose description is carried in `reason`).
    ///
    /// The last gate rather than the first: every kind's path is minted from
    /// the §2.2 table, and the one segment a caller supplies — a document's
    /// slug — is already sanitized by `Slugifier`. This catches the kind that
    /// forgets, and it is refused rather than clamped because a statement
    /// written to a *corrected* path is a file the manifest row would then
    /// point at by luck.
    case statementPathUnsafe(relativePath: String, reason: String)
    /// A path that came from synced data — a manifest row's `path`, a moved
    /// note's new path — did not resolve inside the project
    /// (`SafeRelativePath`; tripwire 58). The verb refuses before any file
    /// call, so nothing outside the project is read, written, moved or
    /// deleted. Thrown by `resolvedProjectPath(_:)`.
    case unsafeProjectPath(relativePath: String, reason: String)
    /// A Research item Maugham writes as Research (a palette card) has a
    /// path inside the project but outside every research root
    /// (`ResearchTextRole.isInsideAResearchRoot`): a synced manifest naming
    /// the manuscript or a `.maugham/` file. Refused before any write.
    case outsideResearch(title: String)
    /// A chapter's Research note this Mac may not change (RULING-65,
    /// `DocumentStore.settledResearchTextRefusal`): refused before anything
    /// moves. Says the line the locked editor shows.
    case researchNotThisMacs(lockLine: String)
    /// Something new was asked into a Research group, or a piece's research
    /// folder, while a move or rename held it (#150,
    /// `refuseAddingToAHeldFolder`). Refused before any file is made. `title`
    /// is the group's, or the piece's.
    case researchBeingMoved(title: String)
    /// The note door wrote nothing for this Research text (a palette card's
    /// save whose earlier version could not be kept, a file that would not
    /// read, a failed write: the door has already said why in a notice; or a
    /// card that changed again after it was read twice, #154 R5, which the
    /// door does not say). The text on disk is as it was.
    case researchTextNotSaved(title: String)
    /// The project carries a profile a newer Maugham wrote (`ProjectProfile
    /// .unknown`, kept verbatim). Refused rather than overwritten: this build
    /// cannot say what it would be replacing. Carries the raw profile.
    case profileFromNewerBuild(String)
    /// RULING-63 (RULING-52's route): a delete gesture that failed partway.
    /// `trashed` is what reached the Trash before `failed` could not be
    /// deleted (`underlying` is that failure's own words) — exactly what ⌘⌥Z
    /// puts back; `removed` is rows taken out with no Trash entry (no file and
    /// no link), named apart and never counted as restorable. The manifest is
    /// saved without both, and ⌘⌥Z is armed with `trashed` alone (left as it
    /// was when that is empty). Never thrown when both are empty: a gesture
    /// whose first item fails changed nothing, and rethrows that item's error.
    case deletedInPart(trashed: [String], removed: [String], failed: String, underlying: String)
    /// #154 R6: a ⌘⌥Z restore that stopped partway. `restored` came back
    /// before `failed` could not (`underlying` is that failure's own words).
    /// `failedCameBack`: its file left the Trash but the restore did not
    /// finish (its save failed), so it is back yet unsaved. ⌘⌥Z is left armed
    /// with the entries still in the Trash (D5); `restArmed` says any are.
    /// Never thrown when nothing changed: the first entry's own error is.
    case restoredInPart(restored: [String], failed: String, underlying: String,
                        failedCameBack: Bool, restArmed: Bool)
    /// A single Replace whose match is no longer what the text holds: its id
    /// is not in the current results (a Replace since has refreshed them),
    /// or its occurrence is gone from the text just read. Refused before
    /// anything is written, never re-aimed at a guessed occurrence.
    case staleSearchMatch
    /// A single Replace in a piece its writer has put into read-through on
    /// this Mac (`readThroughPieceIds`): typing is off there, so Replace is
    /// too. Refused before anything is written.
    case inReadThrough(title: String)
}

/// Human-readable messages so `error.localizedDescription` in the pane alerts
/// (the binder tree's Research section) renders real text rather than the
/// Foundation fallback "(Maugham.ProjectStoreError error N)". `fileSystemError`
/// carries an already-composed message, so it renders its payload verbatim.
extension ProjectStoreError: LocalizedError {
    /// The lead of `researchTextNotSaved`'s sentence, without the “so it is
    /// as it was” that follows it there: a new note's take-back says what
    /// happened to the note instead (`takeBackUnsavedNewNote`).
    static func couldNotSave(_ title: String) -> String {
        "Maugham couldn’t save “\(title)”"
    }

    public var errorDescription: String? {
        switch self {
        case .manifestNotFound:
            return "The project could not be found."
        case .manifestStillDownloading:
            return "This project's settings file is still downloading from iCloud. "
                + "Try opening the project again in a moment."
        case .manifestUnreadable(let detail):
            return "The project could not be read: \(detail)"
        case .manifestUnwritable(let detail):
            return "The project could not be saved: \(detail)"
        case .manifestSchemaTooNew(let found, let supported):
            return "This project was created by a newer version of Maugham "
                + "(format \(found); this build supports \(supported)). "
                + "Update Maugham to open it."
        case .structureMissing:
            return "That item is no longer in the project."
        case .statementHasNoStorage(let kind, let scope):
            return "A “\(kind)” statement can’t be kept for “\(scope)”."
        case .parentNotFound(let id):
            return "The destination “\(id)” could not be found."
        case .fileSystemError(let message):
            return message
        case .cycle:
            return "An item can’t be moved into one of its own descendants."
        case .deletionNotRestorableWhole(let label, let reason):
            return "“\(label)” can’t be restored: \(reason)"
        case .trashEntryNotRewirable(let title, let reason):
            return "“\(title)” can’t be restored: \(reason)"
        case .trashNotEmptied(let undestroyed, let total):
            return "\(undestroyed) of \(total) item\(total == 1 ? "" : "s") could not be "
                + "permanently deleted. \(undestroyed == 1 ? "It is" : "They are") "
                + "still in the Trash."
        case .researchNameReserved(let name):
            return "“\(name)” is reserved for the Palette section. Choose a different name."
        case .productionRoleLanguageEmpty:
            return "A translator needs a language."
        case .productionRoleNameEmpty:
            return "A name can’t be empty."
        case .productionRoleMissing(let id):
            return "The role “\(id)” could not be found."
        case .languageTagInvalid(let tag):
            return "“\(tag)” isn’t a language tag. Use a code like “es” or “pt-br”."
        case .statementPathUnsafe(let relativePath, let reason),
             .unsafeProjectPath(let relativePath, let reason):
            return "“\(relativePath)” isn’t a place inside this project: \(reason)"
        case .outsideResearch(let title):
            return "“\(title)” isn’t inside Research, so Maugham didn’t write it."
        case .researchNotThisMacs(let lockLine):
            return lockLine
        case .researchBeingMoved(let title):
            return "Couldn’t add to “\(title)”: it was being moved just then. Try again in a moment."
        case .researchTextNotSaved(let title):
            return Self.couldNotSave(title) + ", so it is as it was."
        case .profileFromNewerBuild:
            return "This project’s profile was set by a newer version of Maugham, so it can’t be changed here."
        case .staleSearchMatch:
            return "That match has changed. Search again."
        case .inReadThrough(let title):
            return "Left as it was — “\(title)” is in read-through. Resume writing to replace it."
        case .deletedInPart(let trashed, let removed, let failed, let underlying):
            func quoted(_ titles: [String]) -> String { titles.map { "“\($0)”" }.joined(separator: ", ") }
            var done: [String] = []
            if !trashed.isEmpty { done.append("Moved \(trashed.count) to the Trash (\(quoted(trashed)))") }
            if !removed.isEmpty { done.append((trashed.isEmpty ? "Removed " : "removed ") + quoted(removed)) }
            // The underlying sentence's own full stop would double this one's.
            let reason = underlying.hasSuffix(".") ? String(underlying.dropLast()) : underlying
            let undo = trashed.isEmpty ? ""
                : " ⌘⌥Z puts " + (trashed.count == 1 ? "it" : "the \(trashed.count)") + " back."
            return done.joined(separator: " and ")
                + ", then “\(failed)” could not be deleted: \(reason)." + undo
        case .restoredInPart(let restored, let failed, let underlying, let failedCameBack, let restArmed):
            let titles = restored.map { "“\($0)”" }.joined(separator: ", ")
            // The underlying sentence's own full stop would double this one's.
            let reason = underlying.hasSuffix(".") ? String(underlying.dropLast()) : underlying
            let what = failedCameBack
                ? "“\(failed)” came back but was not saved: \(reason)."
                : "“\(failed)” could not be restored: \(reason)."
            let lead = restored.isEmpty ? what : "Restored \(titles), then " + what
            return lead + (restArmed ? " ⌘⌥Z tries the rest again." : "")
        }
    }
}

/// Manages an open Maugham project: its manifest and structure.
/// The op log (under .maugham/ops/) is the source of truth for manuscript
/// content; .md files on disk are derived. See CLAUDE.md hard invariants.
@MainActor
@Observable
public final class ProjectStore {
    public let url: URL
    public internal(set) var manifest: ProjectManifest
    /// How many times this store has written its manifest — the pin that a
    /// verb is one save (`relinkResearch`). Never drawn.
    @ObservationIgnored var manifestSaveCount = 0
    /// One line for the window when `load` put a missing manifest back from
    /// its shadow (#92); nil otherwise. The banner's dismiss clears it, so it
    /// is said once per open.
    var manifestRestoredNotice: String?

    /// **The manifest as it last stood level with disk** — loaded, saved, or
    /// adopted from another device (F7, 2026-09-23). Outside a structural verb,
    /// `manifest` differing from it is a change of this window's own that
    /// never reached disk — a verb whose save threw — and an adoption over it
    /// says so in the log (`ManifestAdoption.overUnsavedChange`).
    /// `@ObservationIgnored`: bookkeeping, never something a view draws.
    @ObservationIgnored internal var settledManifest: ProjectManifest

    /// **How many structural verbs are between their first read of the
    /// manifest and the end of their save** (F7 fix round, I1). A verb that
    /// copies part of the structure, awaits file surgery and then writes the
    /// copy back would undo an adoption that landed during the wait, so while
    /// this is above zero a manifest from elsewhere is HELD rather than adopted
    /// (`DocumentStore.structuralVerbsSettled`). Entered by
    /// `beginStructuralVerb()`; `TripwireGrepTests` requires it of every
    /// production function that awaits before its `saveManifest()`.
    @ObservationIgnored internal var structuralVerbDepth = 0

    /// Optional reference to the DocumentStore that owns this project's
    /// coordinated I/O. Set by ProjectWindow at open time. When non-nil,
    /// manifest saves route through DocumentStore.writeManifest. When nil
    /// (e.g., during initial load before DocumentStore exists), saves use
    /// the legacy direct atomic-write path.
    ///
    /// **Assigning one is remembered** (`hadADocumentStore`): a store wired
    /// and then released (the window's teardown, or the referent simply
    /// going) is not a load-only context, and a Research note write must not
    /// fall back to the raw write there (`rawNoteWriteWithNoDoor`, #141 N6).
    /// The `didSet` fires on an assignment, not when the weak referent
    /// deallocates; it needs only the assignment that made it non-nil.
    public weak var documentStore: DocumentStore? {
        didSet { if documentStore != nil { hadADocumentStore = true } }
    }

    /// True once a non-nil `documentStore` has been assigned; never reset.
    /// Production wires one store per `ProjectStore`, once
    /// (`ProjectSession.open`); nil after that is teardown.
    @ObservationIgnored public private(set) var hadADocumentStore = false

    /// Optional reference to the `CanvasModel` this project's window is showing.
    /// Set by ProjectWindow at open time, exactly as `documentStore` above is,
    /// and weak for the same reason: the window owns it and it must not outlive
    /// the window.
    ///
    /// **What it buys is the canvas's version of tripwire 20.** An MCP tool is
    /// handed a `ProjectRegistry.Entry` — an id, a URL and this store — and the
    /// canvas's state lives in SwiftUI `@State` on `ProjectWindow`, which no
    /// store owns. Without this the only reachable canvas is the derived sidecar
    /// on disk, so a tool would write behind the back of the canvas the writer is
    /// looking at and be overwritten by its next save. With it, a tool can tell
    /// the live canvas from the sidecar and address the one that is real.
    ///
    /// **Non-nil is not the same as usable.** The model is created eagerly with
    /// the window and is only attached while the canvas is open in the centre; ask
    /// `CanvasModel.isAttached`, whose doc comment spells out what a write into
    /// an unattached one costs.
    weak var liveCanvas: CanvasModel?

    /// The `Document`s that statement panes currently have open, by statement id
    /// (M1A). Implementation lives in `ProjectStore+Statements.swift`; the
    /// storage must sit on the class body because `@Observable` extensions
    /// cannot synthesize it.
    ///
    /// **This registry exists because a statement is deliberately in NO other
    /// one.** `StatementEditorHost` does not register its `Document` with
    /// `DocumentStore` — that would put it in `allOpenDocuments()`, which the
    /// project Tasks aggregation iterates (spec §8) — so
    /// `DocumentStore.document(forDocId:)` cannot find an open statement, and
    /// anything else that wanted to write into one would open a SECOND
    /// `Document` on the same path, each with its own `PendingBuffer` writing
    /// the same file. `@ObservationIgnored` because it is a lifecycle handle,
    /// never a rendered dependency.
    @ObservationIgnored internal var openStatementDocuments: [String: OpenStatementDocument] = [:]

    /// **Bumped whenever a statement's text may have changed out of a view's
    /// sight** (shell plan 3): after every write through
    /// `withStatementDocument` (rulings, proposals, appends, promotion), and
    /// when a pane forgets its statement `Document` (its typing is flushed by
    /// then). OBSERVED, unlike `derivedCache`, so a view keying a statement
    /// read on it re-reads. Typing in a still-open pane is seen through that
    /// `Document`'s own observable `displayText` (`BriefLine.RefreshKey`).
    internal(set) var statementTextRevision = 0

    /// The statements somebody is currently OPENING a `Document` for, and whoever
    /// is queued behind them. The registry above answers for a `Document` that is
    /// already open; these two cover the window in which one is being opened,
    /// which is a suspension (`await Document.load`) that both openers have and
    /// neither can see. See `lockStatementOpen(_:)`.
    @ObservationIgnored internal var statementOpensInFlight: Set<String> = []
    @ObservationIgnored internal var statementOpenWaiters:
        [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Loads waiting for another host to let go of a statement's `Document`
    /// (`waitForStatementRelease`). Woken on every forget, and on a release
    /// of the open gate that leaves nothing registered; each re-asks.
    @ObservationIgnored internal var statementReleaseWaiters:
        [String: [CheckedContinuation<Void, Never>]] = [:]
    /// A test's view of the gate's order (`StatementGateEvent`); nil in
    /// production.
    @ObservationIgnored internal var onStatementGateEvent: ((StatementGateEvent) -> Void)?
    /// Whether the app is quitting, asked by a statement's close as it
    /// reaches its seal (final review M1). `ProjectSession` hands it its own
    /// answer; the default is the app's.
    @ObservationIgnored var isQuitting: @MainActor () -> Bool = {
        MaughamAppDelegate.quit?.hasBegun ?? false
    }
    /// The statement `Document`s whose close is running, withdrawn from the
    /// registry but not yet closed: the quit's close phase joins them
    /// (`closeStatementsForQuit`), so none is left mid-close at exit.
    @ObservationIgnored internal var closingStatementDocuments: [ObjectIdentifier: Document] = [:]

    /// **The Research items whose files a structural verb is moving now**
    /// (#142 T2), counted, so two verbs over one item each hold it until
    /// their own span ends. Entered only by `withResearchItemsInFlight`, and
    /// read by the note door: a save that finds such a note's file missing
    /// is not written afresh at the old path (tripwire 14) and waits on
    /// nothing — a timer's text stays pending, any other is kept aside or
    /// not made, and said (`ResearchNoteDoor.write`). It holds a renumbered or
    /// renamed piece's own id too, for its research folder, which nothing may
    /// be added to meanwhile (`refuseAddingToAHeldFolder`).
    @ObservationIgnored internal var researchItemsInFlightCounts: [String: Int] = [:]
    /// Renamed notebook pages whose marker line the `Transcription` note does
    /// not name yet, oldest first (`markerCarryBegins`, `carryingMarkers`).
    @ObservationIgnored internal var markerCarries: [MarkerCarry] = []
    /// The piece a promotion is moving now, if any (`promotePieceToProject`):
    /// one promotion at a time per Collection (shell p4 Task 11 fix round 1,
    /// M1).
    @ObservationIgnored internal var promotionInFlight: String?

    /// Per-project cache fronting `DerivedManuscript` for CLOSED docs (F5).
    /// Owned here — not on `DocumentStore` — because every adopter (search,
    /// word counts, wiki-rename pre-check, the link tools) already holds a
    /// `ProjectStore` directly, and word-count population (below) needs the
    /// cache during/just-after `load`, when the weak `documentStore` isn't
    /// wired yet. Content-keyed on op-log file mtimes, so even the fresh
    /// `ProjectStore` the Statistics window loads derives correctly against
    /// its own (cold) instance. `@ObservationIgnored`: the cache is internal
    /// machinery, never an observed SwiftUI dependency.
    @ObservationIgnored public let derivedCache = DerivedManuscriptCache()

    /// Per-document cached word counts. Refreshed by EditorHost on text
    /// change. Aggregate sum is used by SessionTracker for project-wide
    /// net delta calculation.
    private var wordCountCache: [String: Int] = [:]

    public var projectWordCount: Int {
        wordCountCache.values.reduce(0, +)
    }

    public func recordWordCount(forDocumentId id: String, wordCount: Int) {
        wordCountCache[id] = wordCount
    }

    /// A document that left the structure takes its count with it, so the
    /// project total is the structure's (F7: a piece another device trashed).
    func forgetWordCount(forDocumentId id: String) {
        wordCountCache.removeValue(forKey: id)
    }

    /// One document's word count, derived from the op log (ADR 0018) through
    /// the shared `derivedCache`. Nil when the log cannot be read — a piece
    /// whose ops have not synced yet, or an unreadable file. The load-time
    /// population and an adoption's refresh both count through here.
    ///
    /// `trust` is a table already resolved for a walk over several pieces
    /// (`recountFromOpLogs`); nil resolves one per piece.
    func derivedWordCount(of item: StructureItem, trust: TrustTable? = nil) -> Int? {
        guard let path = item.path,
              let state = try? derivedCache.state(forDocId: item.id, in: url, trust: trust)
        else { return nil }
        let text = state.paragraphs.values.joined(separator: " ")
        return WritingModeFactory.mode(for: path).wordCount(text)
    }

    public func cachedWordCount(for id: String) -> Int? {
        wordCountCache[id]
    }

    /// Async word-count population kicked off at the tail of `load(from:)`.
    /// Held so tests can await it (`await store.wordCountPopulationTask?.value`)
    /// and so it's cancelled if the store is torn down mid-sweep.
    /// `@ObservationIgnored`: internal lifecycle handle, not observed.
    @ObservationIgnored public internal(set) var wordCountPopulationTask: Task<Void, Never>?

    /// The tail of `recountFromOpLogs`' chain, so a test can await the counts
    /// an adoption or a trust change handed over.
    @ObservationIgnored internal private(set) var opLogRecountTask: Task<Void, Never>?

    /// How many trust tables `recountFromOpLogs` has resolved — one per pass,
    /// however many pieces it counts. Test-observable.
    @ObservationIgnored internal private(set) var recountTrustResolutions = 0

    static let manifestFilename = ProjectManifest.fileName

    public let trashStore: TrashStore
    public internal(set) var trashEntries: [TrashEntry] = []

    /// The trash entries ONE delete gesture made — a batch of fifty or a single
    /// row — in the order they were made. "Restore Last Deletion" (⌘⌥Z) is
    /// scoped to this action: it returns the whole of it or refuses and says
    /// why, never part of it silently (RULING-40).
    public internal(set) var lastDeletion: TrashDeletion?

    /// Pieces that left the structure WITHOUT going to Trash — derived by
    /// `refreshRemovedElsewhere()` from the op logs, the live structure, Trash
    /// and the archived outlines, never stored (Denver's ruling, 2026-09-24).
    /// See `ProjectStore+RemovedElsewhere.swift`.
    var removedElsewhere: [RemovedElsewherePiece] = []

    // MARK: - Search state

    public internal(set) var currentSearch: SearchResults?
    public internal(set) var searchInProgress: Bool = false
    var searchTask: Task<Void, Never>?
    /// **Which search may land** (`ProjectStore+Search.land`): each search
    /// takes the next number as it starts reading, and lands only when it
    /// is newer than the last one that landed, so a search that started
    /// before a Replace's write never overwrites the fresh results after it.
    @ObservationIgnored var searchGeneration = 0
    @ObservationIgnored var landedSearchGeneration = 0
    /// The query and options the search field last asked for (nil once the
    /// overlay closes): what a Replace's own refresh searches.
    @ObservationIgnored var latestSearchRequest: (query: String, options: SearchOptions)?
    /// The last few results that landed, newest last: what a click whose
    /// id a refresh has since retired came from (`ProjectStore+Search
    /// .listedMatch(for:)`, #147 R1). Emptied by `clearSearch`.
    @ObservationIgnored var recentlyLandedSearches: [SearchResults] = []
    /// The Replace (single or Replace All) in flight, if any: the next one
    /// waits for it and its refresh, so it is judged against fresh results.
    @ObservationIgnored var replaceTail: Task<Void, Never>?
    /// **The pieces in read-through on this Mac** — the session's
    /// `ReadThroughStore`, set by `ProjectSession.open` (a weak capture).
    /// Replace and Replace All leave such a piece as it was, and a recorded
    /// loss's Restore asks it at the press (`ResolveNoteVerbs`). Empty for a store no session opened.
    @ObservationIgnored var readThroughPieceIds: @MainActor () -> Set<String> = { [] }
    /// The manifest this store opened with came from its shadow copy
    /// (missing or unreadable), so it may lag the latest save: the safety
    /// net's prune at open keeps every entry (`UnexplainedLossStore
    /// .keptDocumentIds`).
    @ObservationIgnored var manifestCameFromShadow = false
    /// Test seam: awaited by every search after it has read the text and
    /// before its results land, with the search's query. Nil in production.
    @ObservationIgnored var searchWillLandForTesting: (@MainActor (String) async -> Void)?

    // MARK: - Project-scope task state (milestone-tasks)
    //
    // Cross-project task aggregation cache + the sync mirror of
    // `.maugham/ops/__project__.jsonl`. Implementation lives in
    // `ProjectStore+Tasks.swift`; stored properties must live on the class
    // body because `@Observable` extensions can't synthesize storage.
    // See `docs/superpowers/specs/2026-05-23-tasks-design.md` §9.

    /// Sync mirror of the project-scope op log. Read-after-write within the
    /// same actor sees the latest state; the disk append is fire-and-forget
    /// (mirrors the per-doc task append pattern from Task 3).
    internal var _projectOpLogMirror: [Op] = []

    /// Set to true once the project op log has been loaded from disk (or
    /// the first append fires, whichever comes first). Lazy load on first
    /// `listTasksAcrossProject` / `projectTasksOpLog` call.
    internal var _projectOpLogLoaded: Bool = false

    /// The ONE `OpLogStore` the project stream appends through, for this
    /// store's lifetime (the whole-branch review's I5).
    ///
    /// `OpLogStore.append` seals every `chainSealInterval` lines, and the
    /// counter that drives it lives on the store INSTANCE — deliberately, as a
    /// cadence rather than a fact. `appendProjectTaskOp` used to construct a
    /// fresh store per append, so the counter started empty every time and
    /// `__project__.jsonl` was the one op log nothing ever sealed: chained
    /// forever, and re-verified in full before every write. Holding one store
    /// makes the interval trigger work. (Its growth is bounded separately —
    /// the tail rotates into a segment at `segmentSealThreshold` like every
    /// other tail, swept at project open; see `DocumentStore.open`.)
    /// `@ObservationIgnored`: a lifecycle handle, never a rendered dependency.
    @ObservationIgnored internal var _projectOpLogStore: OpLogStore?

    /// Version counter for the project op log. Bumped on every append.
    /// Part of the cross-project cache key per spec §9.5.
    internal var _projectLogVersion: Int = 0

    /// Cross-project task derivation cache. Invalidated when the cache key
    /// changes (per-doc tasksVersion sum + closed-doc op-log mtime hash sum
    /// + project log version).
    internal var _projectTasksCache: [WriterTask] = []
    internal var _projectTasksCacheKey: ProjectTasksCacheKey? = nil

    /// SwiftUI-observable version token. Bumped on every append and on every
    /// rebuild. The pane in Task 8 binds to this. Mutation is only via
    /// `bumpProjectTasksVersion()` so the set surface is auditable.
    public internal(set) var projectTasksVersion: Int = 0

    internal func bumpProjectTasksVersion() {
        projectTasksVersion &+= 1
    }

    /// Stable device + session identifiers for project-scope ops. The
    /// per-Document `device` / `session` are not visible here, and project
    /// ops live in a separate log anyway, so we mint our own per-instance.
    /// `@ObservationIgnored` because these are computed-once internal
    /// identifiers, never observed by SwiftUI.
    @ObservationIgnored internal var projectOpDevice: String = DeviceIdentity.author.deviceId
    @ObservationIgnored internal var projectOpSession: String = UUID().uuidString

    /// Handle to the async op-log append triggered by the last project-task
    /// undo/redo hop. Mirror of `Document._lastUndoWorkTask` — tests await it
    /// to know the compensating op has landed before asserting. Not observable.
    @ObservationIgnored internal var _lastUndoWorkTask: Task<Void, Never>?

    #if DEBUG
    /// Debug counter for cache-rebuild tests. Increments every time the
    /// cross-project derivation actually runs. A hit on the cache key leaves
    /// this unchanged.
    internal var _debugTasksRebuildCount: Int = 0

    /// Debug counter for the craft-intent adoption gate (M1A). Increments once
    /// per `load` that actually SCANS the research tree. A gated-out open leaves
    /// it at zero — which is the only difference a test can observe between "the
    /// schema gate held" and "the scan ran and found nothing", and so the only
    /// way the once-and-never-again contract can be falsified.
    internal var _debugAdoptionScanCount: Int = 0

    /// What a failed promotion's rollback could NOT put back (M1A Task 13),
    /// one entry per staged path left in the staging tree. Empty is the normal
    /// state, including after a rollback that succeeded.
    ///
    /// The compensation reports through `projectStoreLog` because the writer
    /// must see why the promotion failed, not why its cleanup did — and a log
    /// line is not assertable, so "it was not silent" would be untestable
    /// without this. Mirrors `_debugAdoptionScanCount`: the only observable
    /// difference between "nothing was stranded" and "something was stranded
    /// quietly".
    internal var _debugPromotionStrandedMoveBacks: [String] = []
    #endif

    /// Cache-key struct kept on the class so the extension can read/write it.
    /// Two keys with identical fields compare equal; that's how the cache
    /// short-circuits.
    public struct ProjectTasksCacheKey: Equatable {
        let perDocVersionSum: Int
        let projectLogVersion: Int
    }

    // MARK: - Project-wide annotation state (M3 P2)
    //
    // Behaviour lives in `ProjectStore+Annotations.swift`; only the storage is
    // here, for the `@Observable` reason above.
    //
    // `@ObservationIgnored` deliberately, where the task cache is not: these
    // are written from inside a READ (`listAnnotationsAcrossProject`), and a
    // read that publishes is a view-update loop waiting to happen in the board
    // and the queue, which call it from a body. What tells SwiftUI a note
    // changed is the annotation event, not this cache.

    @ObservationIgnored
    internal var _projectAnnotationsCache: ProjectAnnotationsSnapshot? = nil
    @ObservationIgnored
    internal var _projectAnnotationsCacheKey: ProjectAnnotationsCacheKey? = nil

    /// Cache key for the project-wide annotation walk: open documents'
    /// `annotationsVersion` sum plus closed documents' op-log mtimes, and the
    /// number of documents the manifest holds.
    public struct ProjectAnnotationsCacheKey: Equatable {
        let perDocVersionSum: Int
        let documentCount: Int
    }

    // MARK: - Closed pieces' reads, held per piece
    //
    // Both project-wide walks (notes and to-dos) read every closed piece off
    // its op log, and both walks' keys move whenever a piece opens or closes:
    // flipping from one piece to another re-read the whole book twice, on the
    // main actor. A closed piece's read is held here against the fingerprint
    // of its op-log files, so a walk re-reads only a piece whose files moved.
    // Behaviour is in `ProjectStore+Annotations.swift` (`closedPiece`).

    /// One closed piece as the walks read it: its paragraph order, its notes
    /// in every status, Maugham's notes and its to-dos in every status, from one read of its
    /// log, and the fingerprint of the files that read was taken from.
    struct ClosedPieceRead {
        let token: DerivedManuscriptCache.Token
        let sequence: [String]
        let notes: [Annotation]
        /// Maugham's notes in every status, from the same read (they derive
        /// from the same ops, so the same fingerprint holds them).
        let maughamNotes: [MaughamNote]
        let tasks: [WriterTask]
    }

    @ObservationIgnored
    internal var _closedPieceReads: [String: ClosedPieceRead] = [:]
    /// The trust table and manifest facts the held reads were judged under. A
    /// walk under any other drops them all: who may write what decides which
    /// lines a read counts.
    @ObservationIgnored
    internal var _closedPieceReadsJudgedBy: (trust: TrustTable, facts: DocumentClass.Facts)?

    #if DEBUG
    /// How many closed pieces have actually been read off their logs: what
    /// tells a held read from a fresh one that gives the same answer.
    @ObservationIgnored
    internal var _debugClosedPieceReadCount: Int = 0

    /// Debug counter for the annotation-cache tests, mirroring
    /// `_debugTasksRebuildCount`. A hit on the cache key leaves it unchanged —
    /// the only observable difference between a cache hit and a re-derive that
    /// happens to produce the same answer.
    @ObservationIgnored
    internal var _debugAnnotationsRebuildCount: Int = 0
    #endif

    private init(
        url: URL,
        manifest: ProjectManifest,
        trashStore: TrashStore,
        trashEntries: [TrashEntry]
    ) {
        self.url = url
        self.manifest = manifest
        self.settledManifest = manifest
        self.trashStore = trashStore
        self.trashEntries = trashEntries
    }

    /// The window's one line when `load` put a missing `project.maugham.json`
    /// back from its shadow (Denver's #92 ruling, verbatim).
    static let manifestRestoredSentence =
        "This project's settings file was missing, so Maugham put it back from its safety copy."

    /// Writes the verified shadow to the missing manifest's place, but only if
    /// the shadow decodes under this build's schema gate and nothing is at
    /// `manifestURL`. Returns whether the file was put back.
    static func restoreMissingManifest(at manifestURL: URL, projectURL: URL) -> Bool {
        guard !hasICloudPlaceholder(for: manifestURL),
              let shadow = ManifestShadow.recover(in: projectURL),
              (try? ProjectManifest.decodeGuardingSchema(shadow)) != nil else { return false }
        do {
            try shadow.write(to: manifestURL, options: [.withoutOverwriting])
        } catch {
            return false
        }
        projectStoreLog.error(
            "Restored missing project manifest from shadow for \(projectURL.path, privacy: .public)")
        return true
    }

    /// The old-style iCloud placeholder: the real file is gone and
    /// `.<name>.icloud` stands beside it — the shape
    /// `StreamPositions.nameBehindICloudPlaceholder` reads (Core-internal,
    /// hence spelled here from the other direction, as `CanvasStore` does).
    static func hasICloudPlaceholder(for url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent()
            .appendingPathComponent("." + url.lastPathComponent + ".icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    /// **A synced project-relative path as a URL inside this project, to
    /// read** — the way a verb turns a manifest row's `path` (or a path derived
    /// from one) into a URL it reads, opens or lists (tripwire 58). Lexical
    /// (`SafeRelativePath.resolve`), so a writer's own symlinked chapter or
    /// research folder still opens. Throws `.unsafeProjectPath` for an
    /// absolute or empty path, one netting outside, and any `.` or `..`
    /// component at all: the apps never mint one, and a verb that takes the
    /// path's last component (a rename's old file name) must not be handed `..`.
    /// A path the verb will WRITE, copy, move, rename or delete asks
    /// `resolvedProjectPathToChange(_:)`.
    nonisolated func resolvedProjectPath(_ relative: String, isDirectory: Bool = false) throws -> URL {
        try Self.resolvedProjectPath(relative, under: url, isDirectory: isDirectory)
    }

    /// `resolvedProjectPath(_:)`, plus its folder chain checked on disk
    /// (`SafeRelativePath.resolveForChange`): the URL a write, copy, move,
    /// rename or delete changes. A folder linked out of the project is
    /// refused; the leaf is never followed, so a link entry renames, moves
    /// and trashes as a link.
    nonisolated func resolvedProjectPathToChange(_ relative: String, isDirectory: Bool = false) throws -> URL {
        try Self.resolvedProjectPathToChange(relative, under: url, isDirectory: isDirectory)
    }

    /// `resolvedProjectPath(_:)` for a caller holding only the root.
    nonisolated static func resolvedProjectPath(
        _ relative: String, under root: URL, isDirectory: Bool = false
    ) throws -> URL {
        try checked(relative, isDirectory: isDirectory) {
            try SafeRelativePath.resolve(relative, under: root)
        }
    }

    /// `resolvedProjectPathToChange(_:)` for a caller holding only the root.
    nonisolated static func resolvedProjectPathToChange(
        _ relative: String, under root: URL, isDirectory: Bool = false
    ) throws -> URL {
        try checked(relative, isDirectory: isDirectory) {
            try SafeRelativePath.resolveForChange(relative, under: root)
        }
    }

    private nonisolated static func checked(
        _ relative: String, isDirectory: Bool, _ resolve: () throws -> URL
    ) throws -> URL {
        do {
            if relative.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) {
                throw SafeRelativePath.PathError.escapesRoot(relative)
            }
            let resolved = try resolve()
            return isDirectory
                ? URL(fileURLWithPath: resolved.path, isDirectory: true) : resolved
        } catch let error as SafeRelativePath.PathError {
            throw ProjectStoreError.unsafeProjectPath(
                relativePath: relative, reason: error.localizedDescription)
        }
    }

    /// Load a project from disk by URL.
    public static func load(from url: URL) async throws -> ProjectStore {
        let manifestURL = url.appendingPathComponent(manifestFilename) // local-path: the manifest's own fixed name
        let fm = FileManager.default

        // **A MISSING manifest comes back from its safety copy** (#92, Denver's
        // ruling) — the corrupt case below already did. Only when the file is
        // ABSENT and the shadow verifies and decodes; never over a present file,
        // whatever its state (`.withoutOverwriting` holds that even against a
        // file that arrived between the check and the write).
        var restoredFromShadow = false
        if !fm.fileExists(atPath: manifestURL.path) {
            // An EVICTED manifest is not a missing one: writing a possibly
            // older shadow under the real name would make an iCloud conflict
            // that can beat the newer file on its way down (#92 review).
            if hasICloudPlaceholder(for: manifestURL) {
                try? fm.startDownloadingUbiquitousItem(at: manifestURL)
                throw ProjectStoreError.manifestStillDownloading
            }
            restoredFromShadow = restoreMissingManifest(at: manifestURL, projectURL: url)
            // A file that arrived meanwhile is read below like any other.
            guard restoredFromShadow || fm.fileExists(atPath: manifestURL.path) else {
                throw ProjectStoreError.manifestNotFound
            }
        }

        var manifest: ProjectManifest
        var recoveredFromShadow = false  // a corrupt manifest's, below
        do {
            let data = try Data(contentsOf: manifestURL) // adr-0018-ok: project manifest JSON read, not manuscript
            // Schema-version gate (ADR 0015): refuse a project written by a
            // NEWER Maugham rather than degrade-and-resave it (which would
            // overwrite values this build can't represent). The per-enum
            // safe-default decoders only handle same-schema unexpected values.
            manifest = try ProjectManifest.decodeGuardingSchema(data)
        } catch let e as ProjectManifest.SchemaTooNewError {
            throw ProjectStoreError.manifestSchemaTooNew(
                found: e.found, supported: e.supported)
        } catch {
            // The live manifest is unreadable (corrupt / truncated). Recover from the
            // verified shadow if one exists, and repair the live file from it — so a
            // damaged `project.maugham.json` no longer means "can't open the project."
            guard let shadow = ManifestShadow.recover(in: url),
                  let recovered = try? ProjectManifest.makeDecoder()
                      .decode(ProjectManifest.self, from: shadow) else {
                throw ProjectStoreError.manifestUnreadable(error.localizedDescription)
            }
            manifest = recovered
            recoveredFromShadow = true
            try? shadow.write(to: manifestURL, options: [.atomic])
            projectStoreLog.error(
                "Recovered project manifest from shadow for \(url.path, privacy: .public)")
        }

        // Backfill a stable project id for pre-`id` manifests (one-time, on open).
        // New projects are written by ProjectFactory with id == nil and acquire
        // theirs here on first load; existing projects acquire one the next time
        // they're opened. The phone keys capture-target selection + recents on
        // this id, so it must reach disk — persist it before the store is built.
        // `modified` is intentionally left untouched: backfilling an identifier
        // is not a content edit, and the milestone-1a whole-second ISO8601
        // round-trip on `modified` must not shift just because we added a field.
        if manifest.id == nil {
            manifest.id = ULID.generate()
            do {
                let data = try ProjectManifest.encodeForDisk(manifest)
                try data.write(to: manifestURL, options: [.atomic])
            } catch {
                projectStoreLog.error("Project id backfill failed for \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        let trashStore = TrashStore(projectURL: url)
        try? await trashStore.sweep()
        let trashEntries = (try? await trashStore.list()) ?? []

        let store = ProjectStore(
            url: url,
            manifest: manifest,
            trashStore: trashStore,
            trashEntries: trashEntries)
        if restoredFromShadow {
            store.manifestRestoredNotice = manifestRestoredSentence
        }
        store.manifestCameFromShadow = restoredFromShadow || recoveredFromShadow
        // S1: eagerly stamp the durable `role` on legacy (role == nil) palette /
        // craft-intent items BEFORE the window (and any rename affordance) is
        // reachable, so a rename made before the palette wall is ever opened
        // can't orphan the cards. Idempotent + zero-write once healed; awaited
        // so identity is durable before `load` returns. documentStore isn't
        // wired yet, so the stamp's manifest save uses the direct-write path
        // (same as the project-id backfill above).
        await store.healPaletteRolesEagerly()
        // Research versions of items deleted for good (the Trash's 30-day
        // expiry above included) leave with them — never over a manifest
        // restored from its shadow, which can lag the latest save.
        if !restoredFromShadow, !recoveredFromShadow { await store.sweepResearchVersions() }
        // M1A: adopt legacy craft-intent research notes into the intent
        // `Statement`, once, gated on the on-disk schema version. Runs AFTER the
        // role heal above (which is what makes the role-first detection see a
        // legacy note) and awaited, so the store handed back is already past its
        // migration. Never throws — a project that cannot be adopted still
        // opens, with its note untouched (spec §5).
        await store.adoptLegacyCraftIntentIfNeeded()
        // F5: word counts move OFF the blocking load path. `load` returns as
        // soon as the manifest is ready so the window appears immediately; the
        // per-doc derive sweep (the JSONL-decode cost, ~tens of ms/doc on a
        // month-old project × 50–100 docs) runs async afterward, publishing
        // counts as they land. Trade-off: `projectWordCount` is partial until
        // the sweep finishes, so a session started by typing in the first
        // instant captures a partial baseline — accepted (a transient live-
        // counter skew, self-corrects as counts land). See `Stores/AREA.md`.
        store.beginWordCountPopulation(from: manifest, at: url)
        return store
    }

    /// Walk every document in `manifest.structure`, derive its word count from
    /// the op-log-materialised text (ADR 0018) via the shared `derivedCache`,
    /// and record it. Runs asynchronously off `load`'s blocking path with a
    /// `Task.yield()` between docs so a big project doesn't monopolise the main
    /// actor; each `recordWordCount` publishes through `@Observable`, so
    /// consumers (goal indicator, Statistics window, binder) render counts
    /// incrementally as they populate.
    func beginWordCountPopulation(
        from manifest: ProjectManifest,
        at projectURL: URL
    ) {
        wordCountPopulationTask?.cancel()
        wordCountPopulationTask = Task { @MainActor [weak self] in
            for item in Self.collectDocuments(in: manifest.structure) {
                if Task.isCancelled { return }
                guard item.path != nil else { continue }
                // **`self` is bound inside a scope that ENDS before the
                // suspension below.** A `guard let self` at the top of the loop
                // body binds a strong reference for the whole iteration, and
                // the yield is inside it — so while this pass is parked, which
                // is most of its life, it holds the entire project alive. A
                // window closed mid-pass then survives until the last chapter
                // is counted. `DesignerEnvironmentTests
                // .test_theClosuresLetTheProjectWindowGo` measures exactly
                // that, and this pass was what it caught: the weak capture on
                // the Task is not enough on its own if the binding outlives an
                // await.
                //
                // A nil `self` ENDS the pass rather than skipping one document:
                // the store is gone, and there is nobody left to count for.
                let storeIsStillHere: Bool = {
                    guard let self else { return false }
                    // ADR 0018: derive from the op log, never the .md file.
                    // RULING-54 lenient, reason recorded: a background stats
                    // pass skips an unreadable doc; opening it refuses loudly.
                    // A piece that left the structure since this pass began —
                    // another device trashed it and the adoption forgot its
                    // count — stays forgotten (F7 second fix round, m3).
                    guard TreeWalk.contains(id: item.id, in: self.manifest.structure),
                          let count = self.derivedWordCount(of: item) else { return true }
                    // A pending burst is counted before `prior` is read, or
                    // its words would be shifted out as arrived ones.
                    self.documentStore?.settleWordCount()
                    let prior = self.cachedWordCount(for: item.id) ?? 0
                    self.recordWordCount(forDocumentId: item.id, wordCount: count)
                    // Counting what is already on disk is not the writer
                    // typing: a session already under way does not gain it.
                    self.documentStore?.excludeForeignWords(count - prior)
                    return true
                }()
                guard storeIsStillHere else { return }
                await Task.yield()
            }
        }
    }

    /// **Count pieces from their op logs, off the path that learned they
    /// changed** (F7 final round, I2 and I1's closed half).
    ///
    /// Two callers learn that a CLOSED piece's words are not what the cache
    /// says without anyone typing: an adoption (another device's pieces
    /// arrived) and a trust change (an admission, a revocation, *Theirs*, a
    /// record syncing in — the same op log now derives to different words).
    /// Deriving inside either would be a verified registry read plus a full
    /// derive per piece on the main actor, inside a presenter callback or a
    /// permit verb's gate. So the caller hands the pieces over and returns; the
    /// counting runs here, in the open-time population's yielding shape:
    ///
    /// - ONE trust table for the whole pass, resolved off the main actor —
    ///   not one per piece;
    /// - a `Task.yield()` between pieces;
    /// - a piece that has left the structure since it was handed over is not
    ///   revived by a late count (F7's guard), and an OPEN piece is skipped —
    ///   its live `Document` is fresher than the op log, and `register` and
    ///   `DocumentStore.reReadAfterExternalChange` count it;
    /// - none of it reaches the writer's session: the baseline moves with the
    ///   count (`excludeForeignWords`).
    ///
    /// Passes are chained rather than cancelled, so pieces handed over by two
    /// adoptions in a row are all counted. `opLogRecountTask` is the tail of
    /// the chain, for a test to await.
    func recountFromOpLogs(_ items: [StructureItem]) {
        let wanted = items.filter { $0.type == .document && $0.path != nil }
        guard !wanted.isEmpty else { return }
        let previous = opLogRecountTask
        let projectURL = url
        let identities = Document.loadIdentities
        let cache = Document.loadRegistryCache
        opLogRecountTask = Task { @MainActor [weak self] in
            await previous?.value
            let trust: TrustTable
            do {
                trust = try await Task.detached(priority: .utility) {
                    try TrustResolution.resolve(
                        projectURL: projectURL, identities: identities, cache: cache)
                }.value
            } catch {
                projectStoreLog.error(
                    "word counts for \(wanted.count, privacy: .public) piece(s) in \(projectURL.lastPathComponent, privacy: .public) were not refreshed: the registry would not read: \(error.localizedDescription, privacy: .public)")
                return
            }
            // `self` is bound only inside scopes that end before a suspension,
            // for `beginWordCountPopulation`'s reason: a pass parked on a yield
            // must not hold the project alive.
            let stillHere: Bool = {
                guard let self else { return false }
                self.recountTrustResolutions += 1
                return true
            }()
            guard stillHere else { return }
            for item in wanted {
                if Task.isCancelled { return }
                let storeIsStillHere: Bool = {
                    guard let self else { return false }
                    guard TreeWalk.contains(id: item.id, in: self.manifest.structure),
                          self.documentStore?.document(forDocId: item.id) == nil,
                          let count = self.derivedWordCount(of: item, trust: trust)
                    else { return true }
                    self.documentStore?.settleWordCount()
                    let prior = self.cachedWordCount(for: item.id) ?? 0
                    self.recordWordCount(forDocumentId: item.id, wordCount: count)
                    self.documentStore?.excludeForeignWords(count - prior)
                    return true
                }()
                guard storeIsStillHere else { return }
                await Task.yield()
            }
        }
    }

    nonisolated static func collectDocuments(
        in items: [StructureItem]
    ) -> [StructureItem] {
        var out: [StructureItem] = []
        for item in items {
            if item.type == .document { out.append(item) }
            if let children = item.children {
                out.append(contentsOf: collectDocuments(in: children))
            }
        }
        return out
    }

    nonisolated static func newId(prefix: String) -> String {
        let suffix = UUID().uuidString.prefix(8).lowercased()
        return "\(prefix)-\(suffix)"
    }

    /// Returns `base` when `isTaken(base)` is false, otherwise tries
    /// `"\(base)-2"`, `"\(base)-3"`, ... until `isTaken` returns false.
    ///
    /// Used throughout ProjectStore+* to dedup slugs and folder names against
    /// either a `Set<String>` or a filesystem-existence check.  Pass the
    /// appropriate closure for each call site.
    ///
    /// - Note: Extension-qualified filenames (e.g. `"\(slug)-2.md"`) are NOT
    ///   handled here — those sites build the final filename outside the helper
    ///   and pass a closure that checks the full path.
    nonisolated static func dedupedName(
        _ base: String,
        isTaken: (String) -> Bool
    ) -> String {
        guard isTaken(base) else { return base }
        var n = 2
        while isTaken("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }

}

// MARK: - No raw note write behind a door that was there (#141 N6)

/// Whether a Research note's or palette card's text may be written raw
/// (straight to the file, keeping no version) where no `DocumentStore` is
/// wired to take it through the note door.
public enum RawNoteWrite: Equatable {
    /// This store was never given a `DocumentStore`: a load-only context
    /// (many unit suites build one). The raw write is the only write there is.
    case allowed
    /// This store had a `DocumentStore` and has none now (teardown): the raw
    /// write would silently replace the door's and keep nothing. Refused.
    case refused
}

extension ProjectStoreError {
    /// What a writer throws when `rawNoteWriteWithNoDoor()` is `.refused`.
    static var noteWriteRefusedAsTheProjectCloses: ProjectStoreError {
        .fileSystemError("The project is closing; the note was not written.")
    }
}

extension ProjectStore {
    /// **The one question every no-door fallback asks** before writing a
    /// Research note's text raw: `.allowed` only when this store never had a
    /// `DocumentStore`. A writer that may throw throws
    /// `ProjectStoreError.noteWriteRefusedAsTheProjectCloses` on `.refused`;
    /// one that cannot returns without writing and logs once.
    /// `TripwireGrepTests.rawResearchTextWrites` counts the raw writes.
    public func rawNoteWriteWithNoDoor() -> RawNoteWrite {
        hadADocumentStore ? .refused : .allowed
    }

    /// **What a no-door write is for** (`writeResearchTextWithoutDoor`).
    enum NoDoorWrite {
        /// A note's or card's text in a store with no `DocumentStore`: a
        /// store that had one and lost it (teardown) refuses.
        case noteText
        /// Replace in a file no item names: no door by nature, so it writes
        /// with a `DocumentStore` present too.
        case unnamedFile
    }

    /// **The one raw write of Research text with no door** (#156 N4; the
    /// only `// raw-research-text: no-door fallback` line). Asks, in order:
    /// for `.noteText`, `rawNoteWriteWithNoDoor()` (teardown refuses,
    /// `noteWriteRefusedAsTheProjectCloses`); the Core research-root rule
    /// (`ProjectStoreError.fileSystemError` naming the path, outside it);
    /// `resolvedProjectPathToChange` (tripwire 58); then writes atomically.
    ///
    /// It does not ask the chapter's posture (RULING-65): that question is
    /// the `DocumentStore`'s. For `.noteText` it is never reached in a
    /// narrowed book (no `DocumentStore`, no permit). `.unnamedFile` runs
    /// WITH a store, so its one caller (Replace) asks
    /// `settledResearchTextRefusal(forUnnamedFileAt:)` first.
    func writeResearchTextWithoutDoor(_ text: String, toPath path: String, kind: NoDoorWrite,
                                      writing write: ((String, URL) throws -> Void)? = nil) throws {
        if kind == .noteText, rawNoteWriteWithNoDoor() == .refused {
            throw ProjectStoreError.noteWriteRefusedAsTheProjectCloses
        }
        guard ResearchRoots.isInsideAResearchRoot(path, structure: manifest.structure) else {
            throw ProjectStoreError.fileSystemError("\(path) is not inside a research folder; nothing was written.")
        }
        let target = try resolvedProjectPathToChange(path)
        // `write` is a test seam standing in for the disk write, after the checks.
        if let write {
            try write(text, target)
        } else {
            try text.write(to: target, atomically: true, encoding: .utf8)  // raw-research-text: no-door fallback
        }
    }
}
