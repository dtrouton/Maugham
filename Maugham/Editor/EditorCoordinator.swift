import Foundation
import MaughamCore
import AppKit
import SwiftUI

/// NSTextViewDelegate that mediates between SwiftUI's @Binding and NSTextView.
/// Handles the isApplyingExternalUpdate guard so that external state changes
/// don't clobber the user's editing context.
@MainActor
final class EditorCoordinator: NSObject, NSTextViewDelegate {
    private var binding: Binding<String>
    let mode: any WritingMode
    var theme: Theme
    var typography: TypographySettings
    private(set) var typewriterScroll: Bool
    var sentenceFocus: Bool
    var paragraphFocus: Bool

    private(set) var isApplyingExternalUpdate = false
    weak var textView: NSTextView?

    /// Review posture (WF1): when true the manuscript text is read-only —
    /// `textView(_:shouldChangeTextIn:)` rejects every mutation (typing, paste,
    /// delete) via `EditorEditPolicy`, and focus-dim + typewriter centering are
    /// suppressed. Selection, scrolling, and copy are unaffected (they don't go
    /// through shouldChangeTextIn). Plain stored property, no observers, so it
    /// can't drive a SwiftUI↔AppKit loop (tripwire 2). Threaded ONE-WAY down
    /// from ProjectWindow → EditorHost → EditorSurface; nothing reads it back.
    /// Use `setReviewMode(_:)` to flip it so the posture re-applies immediately.
    private(set) var isReviewMode = false

    /// Hard editing lock (WF1 iCloud role): when true the manuscript text is
    /// read-only because the current user is NOT an author of it (an iCloud
    /// reviewer, or the still-resolving `.unknown` role). Distinct from
    /// `isReviewMode`, the review render (forced by the posture, or a piece in
    /// read-through); this is the floor the membrane ANDs in, so nothing that
    /// flips the render can ever unlock text mutation. Threaded
    /// ONE-WAY from ProjectWindow → EditorHost → EditorSurface (tripwires 2 & 6);
    /// nothing reads it back. Use `setLockEditing(_:)` to flip it.
    private(set) var lockEditing = false

    /// A read-only iCloud share, apart from `lockEditing` (which it is one
    /// input of): the figure grid's gate asks it on its own (report plan 7c
    /// Task 8). Use `setShareIsReadOnly(_:)`.
    private(set) var shareIsReadOnly = false

    /// Translation-review posture (Task 11): when true the editor is displaying a
    /// DERIVED translated surface (`translatedText ?? sourceText`, joined) instead
    /// of the source manuscript, so the buffer is read-only — `shouldChangeTextIn`
    /// rejects every mutation via `EditorEditPolicy`, guaranteeing the translated
    /// view produces zero ops. Independent of `isReviewMode`/`lockEditing`: a
    /// reader can inspect a translation of a manuscript they authored. Plain
    /// stored property, no observers (tripwire 2), threaded ONE-WAY from
    /// ProjectWindow → EditorHost → EditorSurface; nothing reads it back. Use
    /// `setReadingTranslation(_:)` to flip it so the membrane sees it immediately.
    ///
    /// **Two facts, either refuses** (shell p4 Task 8 fix I1): a translation
    /// is ASKED FOR (`translationRequested`, the control's language), or the
    /// BUFFER still holds one (`bufferHoldsTranslation`). Leaving a
    /// translation clears the first at once and the second only once the
    /// source has landed in the text view, so a keystroke in between meets a
    /// refusing membrane, a non-editable view and a binding that will not
    /// write — never a manuscript write of the translated surface.
    var isReadingTranslation: Bool { translationRequested || bufferHoldsTranslation }
    /// The control's language is set (`setReadingTranslation`).
    private(set) var translationRequested = false
    /// **The text view holds a translated surface** (shell p4 Task 8 fix I1):
    /// set before a translated buffer is swapped in, cleared only after the
    /// source has landed (`EditorSurface.reconcileTextBuffer`, and the mount).
    /// While set the view is not editable (AppKit refuses every route —
    /// typing, paste, drops, Services, Writing Tools, spelling, text
    /// replacement, input methods, find-bar Replace), the binding is never
    /// written (`textDidChange`), and the view's undo manager is a throwaway
    /// (`undoManager(for:)`, fix I5) so ⌘Z cannot spend the writer's history
    /// on a surface it cannot change.
    private(set) var bufferHoldsTranslation = false
    /// The source text the buffer held when a translation came in: leaving
    /// to the same text keeps the window's undo stack (fix I5); leaving to a
    /// changed text drops it (ADR 0023 D1 — its ranges are stale).
    private var sourceTextBeforeTranslation: String?
    /// **The piece this buffer holds is in read-through** (shell read-through
    /// Task 2): typing off, decisions on. Asked of the coordinator's own
    /// `documentId`, never of the window's subject, and flipped only through
    /// `setReadThrough(_:in:)`. While set the view is not editable, so AppKit
    /// refuses every typing route; an op-driven change still lands through
    /// the one `applyExternalText` site, and the window's undo manager stays
    /// the view's (no `ReadingUndoGuard`), so a decision is undoable.
    private(set) var isInReadThrough = false
    /// A read-only recovery view (`EditorSurfaceConfiguration.readOnlyRecovery`),
    /// set at the mount: it stays read-only whatever else flips.
    var readOnlyRecovery = false
    /// The control's read-through set as `applyControl` last reconciled it;
    /// nil before the first apply.
    private var appliedReadThroughDocIds: Set<String>?
    /// The reading surface's own undo manager: nothing registers on it (the
    /// view is not editable) and ⌘Z on it does nothing.
    let readingUndoManager = UndoManager()
    /// **The ranges that describe the text the view holds NOW** (fix round
    /// (c)): set where the buffer is swapped, so a place read off the outgoing
    /// surface is read against that surface, whatever the control's model
    /// has moved on to. Empty over the source.
    var bufferBadges: [TranslationBadgeLayout.BadgeRange] = []

    /// Weak handle to the floating selection toolbar overlay so the
    /// selection-change callback can position/show/hide it. Lives in the scroll
    /// view's superview (see EditorSurface), NOT a subview of the clipped
    /// content view, so it can float above the text near the selection. Only
    /// shown while `isReviewMode` is on.
    weak var selectionToolbar: SelectionToolbarView?

    /// Cursor location to restore after the next attach. Set by EditorSurface
    /// when the user revisits a previously-open document.
    var initialCursorLocation: Int?

    /// The id of the document this editor shows (`ParagraphProviders.documentId`,
    /// `EditorHost`'s alone; fixed for the mount). A pending place lands only
    /// on it (`landPendingPlace(from:)`), and a paragraph navigation naming
    /// another document is left to that document's editor. Nil on every
    /// other surface.
    var documentId: String?

    /// Fired on every selection change with the new caret location, so the
    /// host can persist per-document cursor positions.
    var onCursorChanged: ((Int) -> Void)?

    /// Fired inside `textDidChange` just before the binding setter writes
    /// the new text. Delivers the post-edit caret position so that
    /// Document's V2 task-anchor alignment can see where the cursor ended
    /// up after the keystroke that produced this change. nil when not
    /// wired (legacy / test surfaces — alignment degrades to per-paragraph
    /// per spec §2.4.3).
    var onPostEditCursor: ((Int) -> Void)?

    /// **The identity door's reports** (recorded, not guessed, plan 1 Task 4):
    /// every edit this view committed, as the delegate let it through
    /// (`reportCommittedEdit`), and the facts beside them the door's memory
    /// needs (`EditIdentityNote`). Plain callbacks into the document's
    /// unobserved storage, the `onPostEditCursor` precedent; never the
    /// binding (tripwires 3, 6). Nil on a surface no host wired (the
    /// statement editor, a research note, a test surface): it reports
    /// nothing and keeps none of the state below.
    var onCommittedEdit: ((CommittedEdit, EditIdentityReporter) -> Void)?
    var onEditIdentityNote: ((EditIdentityNote, EditIdentityReporter) -> Void)? {
        didSet { observeUndoGroupsIfWired() }
    }
    /// This view, to the door: every report carries it, so the door never
    /// judges this view's delivery against another view's undo, redo or
    /// burst memory. Lives as long as the coordinator.
    let editIdentityReporter = EditIdentityReporter()
    /// The document the reports go to (`EditingCallbacks.editIdentityDocument`),
    /// or, for a surface whose document binds after mount, the one bound at
    /// the moment of asking (`EditingCallbacks.editIdentityDocumentAtTheCall`,
    /// which wins). Read by a drop to tell a move between two views of one
    /// document (`MaughamTextView.performDragOperation`).
    var editIdentityDocument: ObjectIdentifier? {
        get { editIdentityDocumentAtTheCall?() ?? fixedEditIdentityDocument }
        set { fixedEditIdentityDocument = newValue }
    }
    private var fixedEditIdentityDocument: ObjectIdentifier?
    var editIdentityDocumentAtTheCall: (() -> ObjectIdentifier?)?

    /// **The act a paste, cut or drop in flight gives the edits it makes**
    /// (`reportingEdits(as:_:)`). Created by `MaughamTextView`'s paste, cut
    /// and drop around AppKit's own call; ended by the same call's return
    /// (restored to what it was, so a nested one unwinds). Nothing else sets
    /// it: an undo or redo is read off the undo manager, every other edit is
    /// typing. A merge, a flush or a crash cannot meet it: it lives only
    /// inside one synchronous AppKit call, and nothing persists it.
    private(set) var editActInFlight: EditActInFlight?

    /// **The delivery being made** — what the edits reported since the last
    /// `textDidChange` tell about AppKit's undo step. Created by the first
    /// edit reported after a `textDidChange` (`reportCommittedEdit`); grown
    /// by each later one (nested edits, a composition's marks, each range of
    /// a Replace All). Ended by `textDidChange`, which reads it once
    /// (`settleEditDelivery`) just before the binding is set. A refused
    /// proposal never creates or grows it. Proposals with no
    /// `textDidChange` (marked text, a cancelled composition) keep it open
    /// until the delivery that carries them. `applyExternalText` that
    /// replaces the buffer and `detach` drop it and tell the document to
    /// drop the edits no delivery will carry (`.undeliveredEditsAbandoned`).
    private var editDeliveryInFlight: EditDelivery?
    private struct EditDelivery {
        /// The first edit's range (UTF-16, in the text it met).
        var firstRange: NSRange
        /// Where the last edit's replacement ends, in the text after it.
        var end: Int
        var allTyping: Bool
        var undoOrRedo: Bool
    }
    /// **AppKit's undo step, read off the undo manager**: how many top-level
    /// groups the editor's undo manager opened since the last delivery
    /// settled (`NSUndoManagerDidOpenUndoGroup` at level 1, counted by
    /// `undoGroupObserver`). A group opens lazily, at the first undo
    /// registration of an event, so typing AppKit coalesced into an action
    /// it already holds opens none, and anything that will undo on its own
    /// opens one. Read and zeroed by `settleEditDelivery`; zeroed by
    /// `abandonEditDelivery`. The observer is installed when the surface is
    /// wired (`onEditIdentityNote` set) and removed by `detach` and `deinit`.
    /// A merge reaches the view through `applyExternalText`, which zeroes
    /// it; a flush or autosave registers no undo and leaves it alone; a
    /// crash loses it with the view (never persisted), and the next
    /// session's first delivery starts a group anyway.
    private var undoGroupsOpened = 0
    private var undoGroupObserver: NSObjectProtocol?
    /// The previous delivery was typing: the door's burst (the typing run)
    /// is running. Set by `settleEditDelivery`; cleared by an undo or redo,
    /// `applyExternalText` (so by every merge that reaches the view) and
    /// `detach`. A flush leaves it; a crash loses it (never persisted).
    private var lastDeliveryWasTyping = false
    /// Where the previous delivery's last edit ended (the caret a typing run
    /// continues from). Set by `settleEditDelivery`; cleared by
    /// `applyExternalText` (every merge that reaches the view) and `detach`.
    /// A flush leaves it; a crash loses it (never persisted).
    private var lastDeliveredEditEnd: Int?
    /// The caret `textDidChange` left: a selection change away from it, with
    /// no edit in flight, is the caret leaving (`.caretLeft`). Set by
    /// `textDidChange`, cleared by the first move away, `applyExternalText`
    /// (every merge that reaches the view) and `detach`. A flush leaves it;
    /// a crash loses it (never persisted).
    private var lastPostEditSelection: NSRange?
    /// How many edits this coordinator has reported: `reportingEdits(as:)`
    /// reads it to tell whether its body committed anything.
    private(set) var reportedEditCount = 0

    /// Fired when the cursor's screenplay element changes. Delivers the gutter
    /// abbreviation ("CHAR", "SCENE", "DLG", etc.) or nil when no script is
    /// parsed (prose mode) or the cursor isn't on a classified line. Mirrors
    /// the same delivery points as onCursorChanged: selection change and after
    /// every retokenize (text edits can change the element under the cursor
    /// without moving the selection).
    var onElementChanged: ((String?) -> Void)?

    /// Fired with precomputed `EditorMetrics` on the same debounced trailing
    /// edge as the script broadcast (typing path), and immediately on attach /
    /// applyExternalText / theme. Consumers (ProjectWindow inspector + goal
    /// indicator) do ZERO parsing — the page count comes from the keystroke's
    /// own parse (`lastParsedScript`), the word count from one whitespace split
    /// of the already-nativized text (spec §7). Supersedes the EditorHost
    /// metrics mirror, which this replaces.
    var onMetricsChanged: ((EditorMetrics) -> Void)?

    /// Optional resolver for wiki-link titles. When set, ProseMode underlines
    /// `[[Title]]` tokens whose title resolves to a manuscript document.
    var wikiLinkResolver: ((String) -> Bool)?

    /// Id-returning resolver used by mouseDown click routing. Returns
    /// the doc id if the title resolves, nil otherwise.
    var wikiLinkResolverForClick: ((String) -> String?)?

    /// Called when the text view receives a paste with image content on the
    /// pasteboard. The handler saves the image and returns the Markdown
    /// reference string to insert at the cursor, or nil if the paste should
    /// fall through to standard NSTextView behavior. Nil for non-research-note
    /// editing (manuscript documents, screenplays — standard paste applies).
    var imagePasteHandler: ((NSImage) -> String?)?

    /// Most recent token list, captured each time we retokenize. Used by
    /// click routing to look up wiki-link ranges hit-tested by mouseDown.
    /// Setting it drops the figure-thumbnail marks derived from it, and
    /// derives, in ONE pass, what the per-keystroke and per-caret-move
    /// questions read (whole-branch review M5): the sorted table blocks
    /// (`tableBlockRange(containing:)`) and whether any figure line exists.
    var lastTokens: [Token] = [] {
        didSet {
            figureThumbnailMarksCache = nil
            notePictureMarksCache = nil
            figureCaptionLinesCache = nil
            tokensDescribeAnEarlierText = false
            var tables: [NSRange] = []
            var figures = false
            var markers: [NSRange] = []
            var markup: [NSRange] = []
            for token in lastTokens {
                switch token.kind {
                case .tableBlock: tables.append(token.range)
                case .figureSyntax: figures = true
                case .citation, .crossReference, .footnoteReference: markers.append(token.range)
                default: break
                }
                if Self.isSpellingExempt(token.kind) { markup.append(token.range) }
            }
            tableBlockRanges = tables.sorted { $0.location < $1.location }
            hasFigureLines = figures
            referenceMarkerTokens = markers.sorted { $0.location < $1.location }
            spellingExemptRanges = Self.mergedSorted(markup)
            textHasFenceCache = nil
            figureThumbnailTokensDidChange()
        }
    }

    /// The `.tableBlock` ranges in `lastTokens`, sorted (derived with them).
    private(set) var tableBlockRanges: [NSRange] = []
    /// Whether `lastTokens` holds any figure line (derived with them).
    private(set) var hasFigureLines = false
    /// The citation, cross-reference and footnote-reference token ranges in
    /// `lastTokens`, sorted (derived with them): what the label overlay looks
    /// up the visible range in (plan 3b Task 6).
    private(set) var referenceMarkerTokens: [NSRange] = []

    /// The markup in `lastTokens` the spelling checker never marks (sorted,
    /// overlaps merged; derived with them): see `shouldSetSpellingState`.
    private(set) var spellingExemptRanges: [NSRange] = []
    /// Whether the text `lastTokens` describe holds a ``` at all, asked once
    /// per retokenize on the first spelling mark (cleared by `lastTokens`):
    /// a fence-free document never pays the fence scan.
    private var textHasFenceCache: Bool?

    /// True from a character edit to the text storage until the retokenize
    /// that follows it: `lastTokens` then describe the text BEFORE the edit,
    /// so nothing may place an offset against them (whole-branch review I3 —
    /// AppKit posts a selection change inside `replaceCharacters`, before
    /// `textDidChange` retokenizes). Set by `storageEditObserver`, cleared by
    /// `lastTokens`.
    private(set) var tokensDescribeAnEarlierText = false
    /// Watches this editor's text storage for character edits: marks the
    /// tokens stale and carries the table-tidy anchors through the edit.
    private var storageEditObserver: NSObjectProtocol?

    /// The table block containing `location` (its ends included), by binary
    /// search over `tableBlockRanges` — `MarkdownTokenizer.tableBlockRange`'s
    /// answer without a walk of every token.
    func tableBlockRange(containing location: Int) -> NSRange? {
        var lo = 0, hi = tableBlockRanges.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tableBlockRanges[mid].location <= location { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let range = tableBlockRanges[lo - 1]
        return location <= NSMaxRange(range) ? range : nil
    }

    /// Most recent FountainScript from ScreenplayMode parsing. nil for prose
    /// modes. Updated each time retokenizeAndStyle runs. Source for
    /// the element gutter (3b).
    var lastParsedScript: FountainScript?

    /// Most recent cycle target on the current blank line. Cleared when:
    /// - cursor moves to a different line
    /// - any non-Tab edit triggers textDidChange
    /// - the active line gains content via the cycle's mutator
    /// Used so that subsequent Tab presses on the same blank line cycle
    /// from the prior target rather than re-computing startingElement.
    var lastCycleTarget: ScreenplayElement?

    /// Active line's range at the moment lastCycleTarget was set; used to
    /// detect cursor moves to a different line.
    var lastCycleTargetLineRange: NSRange?

    /// Set to true while cycle(in:direction:) is mutating storage so that
    /// textDidChange knows to leave lastCycleTarget alone.
    var isApplyingTabCycle = false

    /// Tables: where the caret's table is, and the leave-the-table tidy
    /// waiting for the next runloop (`EditorCoordinator+Tables.swift`).
    var tableTidy = TableTidyState()

    /// Trailing-edge debounce for the `.maughamScriptDidUpdate` post on the
    /// typing fast path. Posting the whole parsed `FountainScript` on every
    /// keystroke drove deep SwiftUI `Equatable` deep-compares of the entire
    /// script (and per-row O(document) walks in the scene navigator) — the
    /// 2026-06-10 live profile's dominant Scenes-sidebar cost. We coalesce the
    /// outbound notification to a ~350ms trailing edge while typing; whole-doc
    /// callers (`attach`, `applyExternalText`, theme/typography/focus changes)
    /// still post immediately. `lastParsedScript`/`lastTokens` are updated per
    /// keystroke exactly as before — ONLY the notification is debounced.
    /// Mirrored by `metricsNotifyTask` (the metrics post on the same edge).
    var scriptUpdateNotifyTask: Task<Void, Never>?

    /// Trailing-edge debounce for `onMetricsChanged` on the typing fast path —
    /// the metrics mirror that used to live on `EditorHost`. Coalesced to the
    /// same ~350ms trailing edge as the script broadcast so the footer/inspector
    /// stay live while typing pays only one whitespace split per burst (the page
    /// count is free — it reads the keystroke's own `lastParsedScript`). Whole-
    /// doc callers (attach, applyExternalText, theme) deliver immediately.
    var metricsNotifyTask: Task<Void, Never>?

    /// Trailing-edge debounce for the VISUAL syntax repaint on the typing fast
    /// path (the "settle" behaviour). While typing, the compute stays live
    /// (tokenize, metrics, element, cursor, scroll) but the actual
    /// `applyTypography` paint + focus-dim are deferred to the trailing edge of
    /// the typing burst. This stops transient invalid syntax states (e.g.
    /// editing at the end of an emphasis run momentarily makes `*italic *`,
    /// which is not valid CommonMark) from flipping the styling on every
    /// keystroke — the styling re-renders once, at rest, when typing pauses.
    /// Whole-doc callers (`attach`, `applyExternalText`, theme/typography/focus
    /// changes) paint synchronously and are unaffected. Cancelled in `deinit`,
    /// `attach`, and `applyExternalText` so a stale paint never lands on a torn-
    /// down or replaced document.
    var deferredRestyleTask: Task<Void, Never>?

    /// Settle delay (ms) for `deferredRestyleTask`. ~300ms matches the existing
    /// script/metrics debounce and reads as "styling is secondary to the text".
    /// Overridable so tests can shorten it.
    var restyleSettleDelayMs: Int = 300

    /// The document text from BEFORE the current typing burst began. Captured on
    /// the first edit of a burst (when no settle is pending) and character-diffed
    /// against the post-burst text at settle time so the settle paint restyles
    /// ONLY the paragraph(s) the burst changed — never the whole document. A
    /// whole-doc `setAttributes` invalidates all layout and snaps the scroll
    /// origin toward the top, and the capture/restore that papers over that
    /// mis-lands on the last line; windowing the settle avoids the relayout
    /// entirely. A character diff (not a token diff) is used so it works for
    /// plain prose, which produces no syntax tokens to diff. nil between bursts.
    var burstBaselineText: String?

    /// The document text as of the LAST restyle paint, on the live (non-deferred)
    /// typing path used by element-classification-heavy modes (screenplay, where
    /// `mode.defersRestyleWhileTyping == false`). Each live keystroke character-
    /// diffs the new text against this to window the restyle to just the changed
    /// paragraph(s) — exactly like the deferred settle paint, but applied
    /// synchronously per keystroke instead of once at burst end. Refreshed on
    /// every whole-doc paint (attach / applyExternalText / theme) so the next
    /// live keystroke diffs against the correct baseline. nil until the first
    /// whole-doc paint of a freshly-attached document. Unused on the deferred
    /// (prose) path. See `paintLiveWindowed` and `Maugham/Editor/AREA.md`,
    /// Rules → "Restyle, scroll and typewriter".
    var liveRestyleBaseline: String?

    /// Observer token for `maughamNavigateToScene` notifications.
    private var navigateObserver: NSObjectProtocol?

    /// Observer token for `maughamFindMatchSelected` notifications.
    private var findMatchObserver: NSObjectProtocol?

    /// Observer token for `maughamNavigateToParagraph` notifications, used
    /// to scroll the textView to the paragraph an annotation is anchored
    /// to when the user clicks an annotation row.
    private var paragraphNavigateObserver: NSObjectProtocol?

    /// Observer token for `maughamNavigateToAnnotation` — span-precise jump.
    /// Looks the annotation id up in `resolvedReviewMarks`: an `absoluteRange`
    /// selects the exact span; otherwise it falls back to the paragraph (the
    /// legacy scroll-to-paragraph behaviour).
    private var annotationNavigateObserver: NSObjectProtocol?

    /// Observer tokens for translation-review entry/exit (Task 13). Same
    /// rationale as `readThroughObserver` (Bug B): flip the read-only membrane
    /// SYNCHRONOUSLY in the key window's coordinator so the very next keystroke
    /// already sees the toggled posture — the `control.translationLanguage`
    /// mirror lands a frame later. `ProjectWindow`'s `ReadingLanguageModifier`
    /// still owns the language + the surface swap on the SAME posts; the
    /// model-driven `applyControl → setReadingTranslation` is the no-op-guarded
    /// reconciler both paths converge through (ADR 0017), so they can't diverge.
    private var translationEnterObserver: NSObjectProtocol?
    private var translationExitObserver: NSObjectProtocol?

    /// Observer token for `.maughamSetReadThrough` (shell read-through Task
    /// 2). **Bug B**: a Return pressed right after ⌘⌥⇧R must
    /// meet a refusing view, and `control.readThroughDocIds` lands a turn
    /// later. It flips only this coordinator's stored fact, for its own
    /// document; `ReadThroughModifier` changes the store on the same post,
    /// and `applyControl → setReadThrough` is the reconciler both converge on.
    private var readThroughObserver: NSObjectProtocol?

    /// Observer tokens for the Insert menu's Table (⌘⇧T) and Footnote (⌘⇧N)
    /// (plan 3a Task 4). Key-window scoped like every observer here, and ALSO
    /// gated on `answersInsertCommands`: a research note is a primary editor
    /// that answers the window's other commands, and must not answer these.
    private var insertTableObserver: NSObjectProtocol?
    private var insertFootnoteObserver: NSObjectProtocol?
    /// Insert ▸ Figure… (⌘⇧I, plan 3a Task 6), gated the same way.
    private var insertFigureObserver: NSObjectProtocol?
    /// Insert ▸ Existing Figure… (report plan 8b Task 3), gated the same way.
    private var insertExistingFigureObserver: NSObjectProtocol?
    /// Insert ▸ Citation… (⌘⇧C, plan 3b Task 3) and Insert ▸
    /// Cross-Reference… (⌘⇧X, Task 4), gated the same way.
    private var insertCitationObserver: NSObjectProtocol?
    private var insertCrossReferenceObserver: NSObjectProtocol?
    private var insertCheckedPagesObserver: NSObjectProtocol?
    /// Insert ▸ Convert to Table Figure (⌘⌥⇧T, report plan 7b Task 5), gated
    /// the same way.
    private var convertTableObserver: NSObjectProtocol?
    /// Format ▸ Table (report plan 7c Task 9): the command goes to the
    /// expanded grid's controller. Key-window scoped; a surface with no grid
    /// opening never expands one, so it has nothing to hand on.
    private var figureTableCommandObserver: NSObjectProtocol?
    /// Edit ▸ Comment… and the text's right-click Comment… / Suggest… (shell
    /// p5 Task 7): the annotation composer on the selection. Key-window
    /// scoped and asks `manuscriptCommandContext()`.
    private var commentObserver: NSObjectProtocol?

    /// Whether this editor answers the Insert menu (plan 3a Task 4): true only
    /// for the manuscript editor of a Markdown piece, which `EditorHost` alone
    /// says, through `EditorSurfaceConfiguration.answersInsertCommands`. A
    /// research note, a statement pane and a screenplay say false (the
    /// default). Fixed for the life of a mount; set in `makeCoordinator`.
    /// `InsertCommandTests` counts the files that may name it.
    var answersInsertCommands = false

    /// The cross-reference labels the project's OTHER manuscript documents
    /// define (plan 3a Task 4 fix round 1). **The one shared source** for a
    /// command that mints a label: Insert Table (`tbl:`) and Insert Figure
    /// (`fig:`, Task 6) make theirs unique against these and the live text's
    /// own, because a Report refuses a label defined twice. Built by
    /// `EditorHost` over `ReferenceIndexHost.labelsDefined(excluding:)`
    /// (publishable pieces only): the cached index, or — before its first
    /// build, when it is empty — a walk of the other pieces, so a command is
    /// never told "no labels" by an index that has not looked yet. Asked once
    /// per command, never per keystroke. Nil on every other surface.
    var projectLabelsElsewhere: (() -> Set<ManuscriptLabel>)?

    /// The window's cached reference index (plan 3b Task 1): the project's
    /// citation sources and cross-reference targets with the editor's numbers.
    /// Returns `ReferenceIndexHost`'s cached value; it never builds one, so it
    /// is cheap to ask, but per keystroke ask it only for this document's
    /// markers. Built by `EditorHost`; nil on every other surface.
    var referenceIndex: (() -> ReferenceIndex)?

    /// The index version last applied from `EditorControl.referenceIndexVersion`.
    private(set) var referenceIndexVersion = 0

    /// **The cached card under a figure line** (report plan 7a Task 4): the
    /// path as written → the window's `FigureCardCache` model, nil on a miss.
    /// Memory only, never a disk or op-log read, so the styler may ask it on
    /// both paints (`figureRoom(forLinePath:at:)`). Its redraw trigger is
    /// `EditorControl.figureCardVersion`. Built by `EditorHost`, which knows
    /// the document's path; nil on every other surface.
    var figureCardModel: ((String) -> FigureCardModel?)?

    /// **What a figure line's path names** (report plan 7b Task 7): the path
    /// as written → its `FigureLineResolution.Status` in the window's
    /// `FigureCardCache`, nil before the first fill. Memory only; the problem
    /// check reads it (`ManuscriptChecks.analyse`) and re-reads it on a new
    /// `figureCardVersion`. Built by `EditorHost`; nil on every other surface.
    var figureLineStatus: ((String) -> FigureLineResolution.Status?)?

    /// **The labels that name a parked figure** (plan 9a I3,
    /// `FigureCardCache.parkedLabels`): the problem check calls a reference
    /// to one "in Research now", as Publish does. Memory only, re-read on a
    /// new `figureCardVersion`. Built by `EditorHost`; nil elsewhere.
    var parkedFigureLabels: (() -> Set<ManuscriptLabel>)?

    /// The card version last applied from `EditorControl.figureCardVersion`.
    private(set) var figureCardVersion = 0
    /// A card version landed mid-burst: the settle paint re-lays out the
    /// figure lines whose room changed (`setFigureCardVersion`).
    var figureRoomsWaitForTheSettle = false
    /// How many figure lines `refreshFigureRooms` has re-laid out (tests read it).
    var figureRoomRefreshCount = 0
    /// The trailing figure's path, whether the grid was expanded on it, and
    /// the room it was given, as of the last `refreshFigureRooms` or
    /// whole-document paint (`figureTrailingRoom`).
    var trailingFigureRoomMemo: (path: String, expanded: Bool, room: CGFloat)?
    /// **The table figure expanded in place into its grid** (report plan 7c
    /// Task 6, `EditorCoordinator+FigureGrid.swift`), nil while every card is
    /// folded. Not observable (tripwire 6): the room, the overlay and the
    /// panel read it.
    var figureGrid: FigureGridExpansion?
    /// How this surface opens a table figure's grid; nil where it never
    /// expands. Wired by `EditorHost` (`FigureGridOpening.window`); its
    /// project's figure windows are observed from here (plan 7d Task 9).
    var figureGridOpening: FigureGridOpening? {
        didSet { observeFigureWindows() }
    }
    /// The figure windows list observed now (`observeFigureWindows`).
    var observedFigureWindows: ObjectIdentifier?
    /// The last fold's settling: its writes landed, its visit ended and
    /// closed (plan 7d Task 6). The next visit opens after it; a test awaits it.
    var figureGridFolding: Task<Void, Never>?
    /// The window step the last in-place visit collapsed into, if any (a test's handle).
    var lastFigureVisitStep: FigureVisitUndo?
    /// Every visit step this editor registered on the window's stack, so the
    /// entry into read-through drops them by target: a visit is cells typed,
    /// not a decision. Held weakly — the stack holds a live step (its handler
    /// captures it) — and pruned at each append, so the list is bounded by
    /// the steps still on the stack, never the editor's life. Cleared with
    /// the stack.
    var figureVisitSteps: [FigureVisitUndo] { figureVisitStepRefs.compactMap(\.step) }
    private(set) var figureVisitStepRefs: [WeakFigureVisitUndo] = []

    /// Notes a registered visit step, dropping those the stack let go.
    func noteFigureVisitStep(_ step: FigureVisitUndo) {
        figureVisitStepRefs.removeAll { $0.step == nil || $0.step === step }
        figureVisitStepRefs.append(WeakFigureVisitUndo(step: step))
    }

    /// Forgets every noted visit step (the stack was cleared, or they were dropped).
    func forgetFigureVisitSteps() { figureVisitStepRefs.removeAll() }
    /// How many times `figureTrailingRoom` asked the cards (tests read it).
    var trailingFigureRoomLookupCount = 0

    // MARK: Labels and problem marks (plan 3b Task 6, `ReferenceLabelOverlay.swift`, `ManuscriptChecks.swift`)

    /// The project's profile, which decides a problem mark's colour
    /// (`PublishProblem.isError`). Asked at each check, never per keystroke.
    /// Built by `EditorHost`; nil elsewhere.
    var projectProfile: (() -> ProjectProfile?)?
    /// The label overlay, installed by `syncReferenceLabelOverlay`.
    weak var referenceLabelOverlay: ReferenceLabelOverlay?

    // MARK: The caption bar (report plan 7b Task 8, `ReferenceLabelOverlay.swift`)

    /// The tables and figures the book numbers before this document's first
    /// (`ReferenceIndex.numbersBefore(docId:)`), read off the cached index;
    /// nil before the index has read this piece, and then no caption number
    /// is drawn. Built by `EditorHost`; nil on every other surface.
    var figureNumbersBefore: (() -> ReferenceIndex.NumbersBefore?)?
    /// The figure lines in `lastTokens` with their syntax ranges and their
    /// ordinals in this document (`FigureCaptionBar.lines`), derived once per
    /// retokenize on first ask (tripwire 4). Cleared by `lastTokens`.
    var figureCaptionLinesCache: [FigureCaptionBar.Line]?
    /// The syntax ranges the caret's figure line is shown at full colour on,
    /// as layout-manager temporaries (`refreshFigureSyntaxUnfade`); empty in
    /// reading a translation, which owns every temporary foreground colour.
    var unfadedFigureSyntax: [NSRange] = []
    /// True from a character edit while `unfadedFigureSyntax` is held: the
    /// edit may have moved the temporaries, so their next removal clears the
    /// whole text's temporary foreground (exact outside reading a translation,
    /// where the un-fade is the only one) — at most once per character edit,
    /// never on a caret move (`figureSyntaxUnfadeWholeClears`). Until then,
    /// characters typed right after a shown run may draw in its `shown`
    /// colour; the settle's forced refresh puts the run where it is now
    /// (accepted: transient, display only).
    var unfadedFigureSyntaxIsStale = false
    /// How many times the un-fade cleared the whole text's temporary
    /// foreground after an edit (tests read it).
    var figureSyntaxUnfadeWholeClears = 0
    /// How many times the un-fade actually moved (tests read it: a caret move
    /// along one line moves nothing).
    var figureSyntaxUnfadeMoves = 0
    /// Each footnote's number in this document, from the last check (keyed
    /// by label, so it never drifts while a burst is typed).
    var footnoteNumbers: [String: Int] = [:] {
        didSet { referenceLabelOverlay?.needsDisplay = true }
    }
    /// The marker groups of each block the label overlay has read, keyed by
    /// the block's text, bounded by the total length of those keys
    /// (`referenceGroupCacheBudget`, whole-branch review M5).
    var referenceGroupCache: [String: [ManuscriptChecks.Group]] = [:]
    /// The UTF-16 length of `referenceGroupCache`'s keys.
    var referenceGroupCacheLength = 0
    /// The most text, in UTF-16 units, the group cache keys may hold: 1 MB.
    static let referenceGroupCacheBudget = 512 * 1024
    /// The problems the last check found, underlined.
    var problemMarks: [ManuscriptChecks.Problem] = []
    /// How many times the checks have run (the settle test's counter).
    var problemCheckCount = 0
    /// The problem underlines' tooltips and their owner.
    var problemTooltips: ProblemTooltips?

    // MARK: The completion list (plan 3b Task 2, `EditorCoordinator+Completion.swift`)

    /// The sources that may open the completion list, asked in this order
    /// (citation first, then cross-reference — Tasks 3 and 4 register them).
    /// Empty on every surface that registers none.
    var completionSources: [any CompletionSource] = []
    /// The list view, a scroll-view subview installed by `EditorSurface`.
    weak var completionList: CompletionListView?
    /// The open list's state; nil while closed.
    var completion: CompletionState?
    /// What the edit `shouldChangeTextIn` last let through was; read once by
    /// `textDidChange`.
    var completionEditNote: CompletionEditNote?
    /// True from a keystroke or caret move until the next runloop: a scroll
    /// then follows the caret, and moves the list rather than closing it.
    var completionCaretIsMoving = false
    /// The scroll, resize and resign-key observers, armed while the list is open.
    var completionObservers: [NSObjectProtocol] = []
    /// True while `applyCommandEdit` writes, so its edit is never read as typing.
    var isApplyingCommandEdit = false
    /// True while a paste or a drop is handed to AppKit (`asNotTyping`), so a
    /// pasted `@` is never read as typing.
    var isInsertingNotTyping = false
    /// True while `applyFigureSeparation` makes its edit, so the edit's own
    /// pass through `shouldChangeTextIn` is not judged, transformed or noted
    /// for completion again (the keystroke it replaces was noted already).
    var isApplyingFigureSeparation = false
    /// Whether the event being handled is a held key's repeat: a refused
    /// Backspace then leaves the caret where it is (whole-branch review I3).
    /// A seam so a test can say so without synthesising an event.
    var isKeyRepeat: () -> Bool = {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return event.isARepeat
    }

    /// Makes a picture an image figure of this document and returns the
    /// figure path relative to the document (plan 3a Task 6, report plan 6a
    /// Task 9, `FigureIngest.importImage`). Built by `EditorHost`; nil on every other
    /// surface, which is what keeps their drop and paste unchanged.
    var figureImporter: FigureIngest.Importer?

    /// Makes Insert ▸ Table's and Convert to Table Figure's figures in this
    /// document's piece and answers them (report plan 7b Tasks 4–5,
    /// `FigureIngest.makeTableFigure`). Built by `EditorHost`; nil on every
    /// other surface, where ⌘⇧T and ⌘⌥⇧T do nothing.
    var tableFigureMaker: FigureIngest.TableFigureMaker?

    /// The figures Insert ▸ Existing Figure… offers, built at the command
    /// from the window's listing and this editor's live text, handed in
    /// (`ExistingFigurePicker.entries`). Built by
    /// `EditorHost`; nil on every other surface, where the command does nothing.
    var existingFigures: ((String) -> [ExistingFigurePicker.Entry])?
    /// Whether a figure is parked in Research, asked of the store when the
    /// writer chooses (`chooseExistingFigure`). Built by `EditorHost`.
    var existingFigureIsParked: ((String) async -> Bool)?
    /// The most recent choice's write, when it waited on
    /// `existingFigureIsParked`, so a caller (a test) can await it.
    var existingFigureTask: Task<Void, Never>?
    /// The picker while its sheet is open (`insertExistingFigure`); a test
    /// chooses through it.
    var existingFigurePicker: ExistingFigurePickerSession?

    /// Where a command that could not finish is told — a figure that could
    /// not be made — the host's notice banner, the
    /// channel the editor's other failures use.
    var commandFailureReporter: (@MainActor (String) -> Void)?

    /// The most recent figure ingest, so a caller (a test) can await it
    /// instead of polling.
    var figureIngestTask: Task<Void, Never>?
    /// The most recent Insert ▸ Table or Convert to Table Figure, so a caller (a test) can await it
    /// instead of polling.
    var tableFigureTask: Task<Void, Never>?
    /// The last margin-card action's work (`performReviewCardAction`), for a
    /// test to await rather than poll.
    var reviewActionTask: Task<Void, Never>?
    /// The most recent figure-birth undo or redo's store verb
    /// (`figureBirthUndo`), so a caller (a test) can await it.
    var figureBirthUndoTask: Task<Void, Never>?
    /// How a landed figure waits out an input method's composition: a short
    /// sleep, so a composition of a few seconds is outlasted without spinning
    /// (`beginFigureIngest`). A test hands in its own, so nothing waits on a
    /// clock.
    var figureCompositionWait: () async -> Void = {
        try? await Task.sleep(for: .milliseconds(100))
    }
    /// How many waits before the figure gives up: about 30 seconds.
    var figureCompositionWaitLimit = 300

    /// Resolves a figure path as written to its image file, from THIS
    /// document's own path (plan 3a Task 7, `FigureImageResolver`). Built by
    /// `EditorHost`, which knows the document's project-relative path and the
    /// project URL, and by `ResearchNoteEditor` for a note's own pictures
    /// (`NotePictures.resolve`); nil on every other surface, which therefore
    /// draws no thumbnail. Called off the main thread (it stats the disk).
    var figureImageResolver: FigureThumbnailStore.Resolve?
    /// The thumbnail overlay, installed by `syncFigureThumbnailOverlay` when
    /// this surface shows thumbnails (`FigureThumbnailOverlay.swift`).
    weak var figureThumbnailOverlay: FigureThumbnailOverlay?
    /// Decoded thumbnails and what each written path resolved to. Made with
    /// the overlay; the overlay reads it per draw, and it never blocks.
    var figureThumbnailStore: FigureThumbnailStore?
    /// The figure lines in `lastTokens`, derived on the first draw after a
    /// retokenize (never per draw, tripwire 4). Cleared by `lastTokens`.
    var figureThumbnailMarksCache: [FigureThumbnailLayout.Mark]?
    /// A research note's picture lines, the same way, and which of them open
    /// (`NotePictures.swift`). Nil on every other surface.
    var notePictureMarksCache: [FigureThumbnailLayout.Mark]?
    var notePictureAnswers: NotePictureAnswers?
    /// The last `figureTrailingRoom` the text view was sized with.
    var lastFigureTrailingRoom: CGFloat = 0

    /// The control-plane model (ADR 0017). Set once at `attach` via
    /// `observeControl`; the coordinator READS it (never writes). nil until
    /// `observeControl` runs.
    private var control: EditorControl?

    /// Closure that maps a paragraph_id to its NSRange in textView.string.
    /// Set by EditorSurface.updateNSView so the coordinator can resolve
    /// ranges against the live Document's `displayRange(forParagraphId:)`.
    var paragraphRangeProvider: ((String) -> NSRange?)?
    /// The last source caret told to the host: a surface caret that is its
    /// own image keeps it exact (fix M1) — never clamped to a translation's
    /// length.
    var lastToldSourceCaret: Int?

    /// Resolves a doc-wide UTF-16 location to the containing paragraph_id
    /// and the offset (in the same UTF-16 space) within that paragraph's
    /// text. Wired by EditorHost from `Document.paragraphId(at:)` +
    /// `displayRange(forParagraphId:)`. Used by the checkbox click path.
    var paragraphLocator: ((Int) -> (paragraphId: String, offsetWithinParagraph: Int)?)?

    /// Closure invoked when the user clicks a checkbox glyph — either the
    /// 3-char markdown `- [ ]` / `- [x]` bracket or the 5-char Fountain
    /// `[[todo:]]` / `[[done:]]` prefix. Delivers the paragraph id, the
    /// UTF-16 offset within that paragraph's text, and the marker kind
    /// (so the host can dispatch to `flipBracket` for `.markdown` or
    /// `flipTodoDone` for `.fountain`). The host wires this to
    /// `Document.setParagraph(id:text:)`. Routing the flip through
    /// `setParagraph` keeps the mutation on the standard `.typingBurst`
    /// path and out of the cloud-conflict-only `applyExternalText` channel
    /// (see tripwire #7 / area #2).
    var checkboxToggleHandler: ((String, Int, DocumentFormat) -> Void)?

    /// Maps a doc-wide UTF-16 location into the containing paragraph's id and
    /// its UTF-16 NSRange in `displayText`. Wired by EditorHost from
    /// `Document.paragraphRange(at:)`. Used by the review toolbar to translate
    /// an absolute selection into a paragraph-relative span anchor.
    var paragraphRangeAtLocation: ((Int) -> (id: String, range: NSRange)?)?

    /// Invoked when the reviewer completes a Comment/Query/Suggest annotation
    /// from the selection toolbar's inline composer. Delivers the annotation
    /// kind, the anchored paragraph id, the sub-paragraph span, the typed body,
    /// and (Suggest only) the replacement text. EditorHost wires this to
    /// `Document.addReviewerAnnotation(...)`. Routing is one-way (no write-back
    /// into a binding) — annotation creation is an op-log append, not a text
    /// mutation, so tripwires 6/7 don't apply.
    /// Async so the commit flow can AWAIT the op-log append before re-pulling the
    /// annotation set — that's what makes a just-created annotation's mark + rail
    /// card appear immediately, without the reviewer toggling review off/on. The
    /// model-driven `setReviewAnnotations` apply (EditorHost mirrors the Document's
    /// open set into `control.reviewAnnotations` off `annotationsVersion`) remains
    /// the reconciler for annotations changed elsewhere; the await + provider-pull
    /// is the deterministic path for the LOCAL create.
    var createAnnotationHandler: ((AnnotationKind, String, SpanAnchor, String, String?) async -> Void)?

    /// The inline composer (a small NSTextField) shown when the reviewer clicks
    /// Comment/Query. Minimal by design — Task 5 restyles it into a margin slip.
    weak var annotationComposer: ReviewAnnotationComposerView?

    /// Open annotations to render in review mode. Applied ONE-WAY via the control
    /// model (ADR 0017): EditorHost mirrors the host `Document`'s open set into
    /// `control.reviewAnnotations`, which `applyControl` → `setReviewAnnotations`
    /// reconciles here. Versioned so the recompute only fires when the set actually
    /// changes. Nothing reads this back into a binding (tripwires 2 & 6).
    var reviewAnnotations: [Annotation] = []
    /// Resolves a paragraphId to its DISPLAY text — used to convert an
    /// annotation's grapheme-offset `resolvedSpanRange` to UTF-16 within the
    /// paragraph. Wired by EditorHost from `Document.paragraph(id:)` stripped.
    var reviewParagraphTextProvider: ((String) -> String?)?
    /// Resolves a paragraphId to its UTF-16 NSRange in the full display string.
    /// Wired by EditorHost from `Document.displayRange(forParagraphId:)`.
    var reviewParagraphRangeProvider: ((String) -> NSRange?)?
    /// Pulls the CURRENT open-annotation set on demand. Wired by EditorHost from
    /// `Document.annotations(filter: .open)` — NOT gated on isReviewMode (it's
    /// only CALLED on review entry, so it never re-derives during authoring).
    /// Used by `setReviewMode(_:)` so entering review resolves marks
    /// synchronously from the real set instead of waiting for the lagged
    /// `setReviewAnnotations` push (which, on the first toggle after launch,
    /// arrives only on the next SwiftUI render). One-way; nothing reads it back
    /// (no tripwire-2 loop).
    var reviewAnnotationsProvider: (() -> [Annotation])?
    /// The local reviewer's display name (`UserPreferences.collaboratorDisplayName`),
    /// pulled on demand so ownership (`AnnotationOwnership.isOwn`) can gate the
    /// Edit / Delete affordances on the interactive margin card. Wired by
    /// EditorHost; one-way (read-only).
    var reviewLocalAuthorName: (() -> String)?
    /// Cached, resolved-to-absolute marks. Recomputed when the annotation set or
    /// the text changes — never per draw (tripwire 4). The overlay views read
    /// this directly.
    var resolvedReviewMarks: [ResolvedReviewMark] = []
    let reviewPalette = ReviewPalette()

    /// Inline-mark overlay + right-margin rail, installed lazily on the text
    /// view (like the gutter) and shown only in review mode.
    weak var markRenderer: AnnotationMarkRenderer?
    weak var marginRail: ReviewMarginRailView?
    /// The posture the margin card's dispositions follow (P3c Task 5) —
    /// `EditorControl.posture`, set only through `updateReviewCardVerbs(for:)`.
    var reviewCardPosture: Posture?

    /// Staleness-badge overlay for reading a translation (Task 12): margin dots in
    /// the LEFT inset — amber (stale) / gray-hollow (missing). Installed lazily
    /// on the text view (like the review overlays) and shown only in translation
    /// review. See `EditorCoordinator+TranslationBadges.swift`.
    weak var translationBadgeOverlay: TranslationBadgeOverlayView?
    /// **View ▸ Margin's marks** (shell p5 Task 2), as last applied from
    /// `EditorControl.margin`, and their places in the text (`MarginPlace`),
    /// resolved when the marks arrive and shifted by each storage edit —
    /// never per draw (tripwire 4). The overlay in the trailing inset reads
    /// the places. See `MarginOverlayView.swift`.
    var margin: MarginMarks = .none
    var marginPlaces: [MarginPlace] = []
    weak var marginOverlay: MarginOverlayView?
    /// Moves whenever the places or their layout may have moved, so the
    /// overlay knows its cached rects are stale (fix round 1, M10).
    var marginGeneration = 0
    /// How many times the places were resolved (fix round 1, I3's count pin).
    var marginPlacesRecomputeCount = 0
    /// A re-placing is queued for the next turn (a mark's place was
    /// swallowed by an edit, fix round 2).
    var marginReplaceScheduled = false
    /// Every paragraph's display range, in ONE pass over the document
    /// (`Document.displayRanges`, wired by `EditorHost`; fix round 1, I3).
    var marginParagraphRangesProvider: (() -> [String: NSRange])?
    /// The current per-paragraph badge resolution (¶ → UTF-16 range + status) in
    /// the rendered translated surface. Recomputed only when the pushed model
    /// changes — never per draw (tripwire 4). The overlay reads this directly.
    var resolvedTranslationBadges: [TranslationBadgeLayout.BadgeRange] = []
    /// Last translation-badge model applied, for the per-`applyControl` no-op
    /// guard (the model is pushed on every observation pass, like
    /// `reviewAnnotations`). Nil until the first push.
    var appliedTranslationBadgeModel: EditorControl.TranslationBadgeModel?

    /// The annotation id whose margin card is currently selected (click-to-reveal
    /// actions). nil = nothing selected. Read by `ReviewMarginRailView` to
    /// emphasise the selected card; drives the inline actions row. Lives here (not
    /// on the rail) so a redraw / recompute can reconcile it.
    var selectedReviewCardId: String?

    /// The annotation id of a just-STETTED note whose margin card is holding the
    /// brief "stet" acknowledgement before it resolves out of the open set. While
    /// set, `ReviewMarginRailView.drawCard` paints the STET treatment on that card
    /// and the mark is deliberately NOT refreshed away. Mirrors the
    /// Annotations pane `stetFlourishIds` dwell so the gesture reads in both
    /// surfaces. (M3 P2 moved it off reject, where the word was a lie: a rejected
    /// note is exactly the one that did NOT stand.)
    var stetReviewCardId: String?

    /// Handlers for the interactive margin-card actions, threaded ONE-WAY from
    /// EditorHost (like `createAnnotationHandler`). Each is async so the card can
    /// await the op-log append before refreshing marks. `reply` carries the reply
    /// text; `edit` carries the new body + (suggestion-only) replacement. All
    /// stamp the local author name on the host side where needed. Nothing reads a
    /// binding back (tripwires 6/7) — these are op-log appends, not text writes.
    var reviewAcceptHandler: ((String) async -> Void)?
    var reviewRejectHandler: ((String) async -> Void)?
    var reviewStetHandler: ((String) async -> Void)?
    var reviewArchiveHandler: ((String) async -> Void)?
    var reviewReplyHandler: ((String, String) async -> Void)?
    var reviewEditHandler: ((String, String, String?) async -> Void)?
    var reviewWithdrawHandler: ((String) async -> Void)?

    /// Number of times applyExternalText has been called. Internal so
    /// @testable importers (EditorIntegrationHarness) can assert invariants
    /// about typing not triggering external-text replacement. Production
    /// never reads this.
    internal private(set) var applyExternalTextCallCount: Int = 0

    /// Test seam: NSTextView.undoManager is nil without a window; harness
    /// tests inject a manager here. Production always resolves through the
    /// text view (the window's undo manager — the one ⌘Z reaches).
    var undoManagerOverrideForTesting: UndoManager?

    /// The top-level groups counted since the last delivery settled
    /// (`undoGroupsOpened`), read by `EditorUndoGroupObserverTests`.
    /// Production never reads it.
    var undoGroupsOpenedForTesting: Int { undoGroupsOpened }

    /// Number of times `applyControl` has run. Internal so @testable importers
    /// can assert the control-plane observation is narrowed to `EditorControl`
    /// properties (ADR 0017 D1) — a mutation of a value `applyControl` merely
    /// reads through (Document / UserPreferences) must not increment this.
    /// Production never reads it.
    internal private(set) var applyControlCount: Int = 0

    /// Number of times `applyAppearance` has run (i.e. a whole-doc restyle for a
    /// theme/appearance reason). Internal so @testable importers can assert the
    /// appearance hook is a DIRECT per-view call that no-ops on an unchanged
    /// effective appearance — the piece-flip-stall regression net. Production
    /// never reads it.
    internal var applyAppearanceCount: Int = 0

    /// The effective appearance (NSAppearance.name) as of the last handled
    /// `effectiveAppearanceDidChange()`. AppKit calls
    /// `viewDidChangeEffectiveAppearance` on a view's FIRST mount, not only on an
    /// OS light/dark flip, so this lets the handler no-op the mount-time call when
    /// the appearance hasn't actually changed. `nil` until the first sync.
    var lastEffectiveAppearanceName: NSAppearance.Name?

    /// Set by `detach()` (called from `EditorSurface.dismantleNSView` on
    /// teardown). Once detached the coordinator drops its text-view handle and
    /// refuses restyle work, so a coordinator SwiftUI has not yet released holds
    /// no heavy text-view graph and does nothing on any residual callback.
    private(set) var isDetached = false

    /// Whether this coordinator answers the window's MANUSCRIPT commands —
    /// **every observer this class's `init` registers**, which is what makes the
    /// gating complete rather than a list someone remembered: they all resolve
    /// their scope through `receiverContext(.keyWindow)`, which is where this is
    /// read. Today that is `maughamNavigateToScene`, `maughamFindMatchSelected`,
    /// `maughamNavigateToParagraph`, `maughamNavigateToAnnotation`,
    /// `maughamReadInLanguage`,
    /// `maughamReadInSource`, `maughamSetReadThrough`, and the Insert menu's
    /// `maughamInsertTable`, `maughamInsertFootnote`, `maughamInsertFigure`,
    /// `maughamInsertExistingFigure`,
    /// `maughamInsertCitation`, `maughamInsertCrossReference` and
    /// `maughamConvertTable` (which also ask `answersInsertCommands`), and
    /// `maughamFigureTableCommand` — count the
    /// `MaughamEvent.observe` calls rather than this sentence.
    ///
    /// True for every editor that IS the window's manuscript surface, which is
    /// every one there has ever been. M1A's statement panes are the first case
    /// of a SECOND `EditorSurface` alive in the same window at the same time,
    /// and every one of those commands is about the document in the centre
    /// column: without this the intent pane takes the centre's read-through flip,
    /// moves its caret when the writer clicks a scene in the navigator, and
    /// goes read-only when the manuscript is read in a translation.
    var respondsToWindowCommands: Bool = true

    /// Origin project id (`ProjectIdentifier.id(for:)`) stamped onto every
    /// `.maughamScriptDidUpdate` post so receivers can scope it to their own
    /// window (Channel A). Set by `EditorSurface` from `EditorHost`; nil for
    /// non-manuscript surfaces (research notes), which never post scripts.
    var scriptOriginProjectId: String?

    init(text: Binding<String>,
         mode: any WritingMode,
         theme: Theme,
         typography: TypographySettings,
         typewriterScroll: Bool,
         sentenceFocus: Bool,
         paragraphFocus: Bool,
         wikiLinkResolver: ((String) -> Bool)? = nil) {
        self.binding = text
        self.mode = mode
        self.theme = theme
        self.typography = typography
        self.typewriterScroll = typewriterScroll
        self.sentenceFocus = sentenceFocus
        self.paragraphFocus = paragraphFocus
        self.wikiLinkResolver = wikiLinkResolver
        super.init()
        #if MAUGHAM_DEV_BUILD
        // Weakly register with the scene-storage-spike leak probe (ADR 0021).
        // Dev-only; absent from stable. See CoordinatorLeakProbe.
        CoordinatorLeakProbe.register(self)
        #endif
        // NotificationCenter posts these on `.main` so we're on the main
        // thread when the closures fire, but the closure types aren't
        // @MainActor-annotated. `MainActor.assumeIsolated` bridges the gap
        // without an extra Task hop (and asserts in debug if we're wrong
        // about being on the main thread).
        navigateObserver = MaughamEvent.observe(
            .maughamNavigateToScene,
            context: { [weak self] in self?.receiverContext(.keyWindow) }
        ) { [weak self] note in
            guard let self,
                  let location = note.userInfo?["lineLocation"] as? Int,
                  let textView = self.textView else { return }
            self.navigateToLine(at: location, in: textView)
        }
        findMatchObserver = MaughamEvent.observe(
            .maughamFindMatchSelected,
            context: { [weak self] in self?.receiverContext(.keyWindow) }
        ) { [weak self] note in
            guard let self,
                  let match = note.userInfo?["match"] as? SearchMatch,
                  let textView = self.textView else { return }

            // Defer to allow the document load to complete first. A match is
            // a range of the SOURCE (fix I2): the window reads Source first
            // (`ProjectWindow`'s receiver), and the match is selected once the
            // source is what the view holds — never at source offsets in a
            // translated surface.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                for _ in 0..<60 where self.isReadingTranslation {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard !self.isReadingTranslation else { return }
                self.selectFindMatch(match.charRangeInDocument, in: textView)
            }
        }
        paragraphNavigateObserver = MaughamEvent.observe(
            .maughamNavigateToParagraph,
            context: { [weak self] in self?.receiverContext(.keyWindow) }
        ) { [weak self] note in
            guard let self,
                  let pid = note.userInfo?["paragraph_id"] as? String,
                  let textView = self.textView else { return }
            // A navigation naming another document is that document's: the
            // window opens it, and the editor that loads it lands the place
            // (`EditorControl.pendingPlace`). Never this document's paragraph
            // that happens to share the id.
            if let named = note.userInfo?[ManuscriptNavigation.docIdKey] as? String,
               let mine = self.documentId, named != mine { return }
            self.landOnParagraph(
                pid, offset: note.userInfo?[MaughamEvent.paragraphOffsetKey] as? Int,
                in: textView)
        }
        // Key-window scoped via the helper (ADR 0021) — the former inline
        // `textView.window?.isKeyWindow` guard is deleted; the `.keyWindow`
        // context owns it now.
        annotationNavigateObserver = MaughamEvent.observe(
            .maughamNavigateToAnnotation,
            context: { [weak self] in self?.receiverContext(.keyWindow) }
        ) { [weak self] note in
            guard let self,
                  let annId = note.userInfo?["annotation_id"] as? String,
                  let textView = self.textView else { return }
            // A note on another piece is that piece's: the window holds its
            // span for the editor that loads it (`EditorControl.pendingPlace`).
            if let named = note.userInfo?[ManuscriptNavigation.docIdKey] as? String,
               let mine = self.documentId, named != mine { return }
            let pid = note.userInfo?["paragraph_id"] as? String
            self.navigateToAnnotation(id: annId, fallbackParagraphId: pid, in: textView)
        }
        // Reading a translation (Task 13): flip the read-only membrane
        // synchronously on the key window's coordinator, as read-through's
        // observer below does (Bug B). Language + surface swap stay EditorHost's; this only governs
        // the membrane so the next keystroke is already blocked (or unblocked).
        translationEnterObserver = MaughamEvent.observe(
            .maughamReadInLanguage,
            context: { [weak self] in self?.receiverContext(.keyWindow) }
        ) { [weak self] _ in
            self?.setReadingTranslation(true)
        }
        translationExitObserver = MaughamEvent.observe(
            .maughamReadInSource,
            context: { [weak self] in self?.receiverContext(.keyWindow) }
        ) { [weak self] _ in
            self?.setReadingTranslation(false)
        }
        // This NC receiver exists deliberately (Editor AREA.md, Bug B): ⌘⌥⇧R
        // flips the membrane SYNCHRONOUSLY so the very next keystroke already
        // sees it — a `control.*` mirror would land a frame later.
        readThroughObserver = MaughamEvent.observe(
            .maughamSetReadThrough,
            context: { [weak self] in self?.receiverContext(.keyWindow) }
        ) { [weak self] note in
            guard let self, let request = ReadThrough.request(of: note.userInfo),
                  request.docId == self.documentId else { return }
            self.setReadThrough(request.on)
        }
        // The Insert menu (plan 3a Task 4). The context asks the manuscript-
        // surface gate on top of the key-window one, so a research note — a
        // primary editor, `respondsToWindowCommands` true — never answers.
        insertTableObserver = MaughamEvent.observe(
            .maughamInsertTable,
            context: { [weak self] in self?.insertCommandContext() }
        ) { [weak self] _ in
            self?.insertTableFigure()
        }
        insertFootnoteObserver = MaughamEvent.observe(
            .maughamInsertFootnote,
            context: { [weak self] in self?.insertCommandContext() }
        ) { [weak self] _ in
            self?.insertFootnote()
        }
        insertFigureObserver = MaughamEvent.observe(
            .maughamInsertFigure,
            context: { [weak self] in self?.insertCommandContext() }
        ) { [weak self] _ in
            self?.insertFigure()
        }
        insertExistingFigureObserver = MaughamEvent.observe(
            .maughamInsertExistingFigure,
            context: { [weak self] in self?.insertCommandContext() }
        ) { [weak self] _ in
            self?.insertExistingFigure()
        }
        insertCitationObserver = MaughamEvent.observe(
            .maughamInsertCitation,
            context: { [weak self] in self?.insertCommandContext() }
        ) { [weak self] _ in
            self?.insertCitation()
        }
        insertCrossReferenceObserver = MaughamEvent.observe(
            .maughamInsertCrossReference,
            context: { [weak self] in self?.insertCommandContext() }
        ) { [weak self] _ in
            self?.insertCrossReference()
        }
        // A notebook's Insert Checked Pages at Cursor (handwritten pages plan
        // 3, D8): a button beside the text, never a keystroke of the field
        // that has the focus, so it asks the manuscript's question only — a
        // find field or a rename field focused does not stop it — and lands
        // at the manuscript's own selection. The receipt tells the button.
        insertCheckedPagesObserver = MaughamEvent.observe(
            .maughamInsertCheckedPages,
            context: { [weak self] in self?.manuscriptCommandContext() }
        ) { [weak self] note in
            guard let text = note.userInfo?[MaughamEvent.checkedPagesKey] as? String,
                  self?.insertCheckedPages(text) == true else { return }
            (note.userInfo?[MaughamEvent.checkedPagesReceiptKey] as? MaughamEvent.InsertReceipt)?.inserted = true
        }
        convertTableObserver = MaughamEvent.observe(
            .maughamConvertTable,
            context: { [weak self] in self?.insertCommandContext() }
        ) { [weak self] _ in
            self?.convertTableToFigure()
        }
        commentObserver = MaughamEvent.observe(
            .maughamCommentOnSelection,
            context: { [weak self] in self?.manuscriptCommandContext() }
        ) { [weak self] note in
            self?.commentOnSelection(AnnotationOffer.kind(of: note.userInfo) ?? .comment)
        }
        figureTableCommandObserver = MaughamEvent.observe(
            .maughamFigureTableCommand,
            context: { [weak self] in self?.manuscriptCommandContext() }
        ) { [weak self] note in
            guard let command = note.userInfo?[MaughamEvent.figureTableCommandKey] as? FigureTableCommand
            else { return }
            self?.performFigureTableCommand(command)
        }
        // The former annotation-set-changed notification observer is gone (ADR
        // 0017): an Annotations pane edit/withdraw bumps `annotationsVersion` on the shared
        // Document, which EditorHost mirrors into `control.reviewAnnotations` →
        // `applyControl` → `setReviewAnnotations`, recomputing the crafted marks
        // without a notification. The local in-editor create flow still uses
        // `refreshReviewMarksFromProvider` (awaited, deterministic).
    }

    deinit {
        if let token = undoGroupObserver { NotificationCenter.default.removeObserver(token) }
        scriptUpdateNotifyTask?.cancel()
        metricsNotifyTask?.cancel()
        deferredRestyleTask?.cancel()
        if let token = navigateObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = findMatchObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = paragraphNavigateObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = annotationNavigateObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = translationEnterObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = translationExitObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = readThroughObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = insertTableObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = insertFootnoteObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = insertFigureObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = insertExistingFigureObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = insertCitationObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = insertCrossReferenceObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = insertCheckedPagesObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = convertTableObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = figureTableCommandObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = commentObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = storageEditObserver {
            NotificationCenter.default.removeObserver(token)
        }
        for token in completionObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// Set the text view from outside (called by EditorSurface.makeNSView).
    ///
    /// **SwiftUI may call `makeNSView` again with this same coordinator** (no
    /// `dismantleNSView` between — a `ProjectWindow` opened onto a selected
    /// document does it in its first layout pass). Everything bound to the
    /// previous text view is moved off it first (`releaseTheViewsOf`), and the
    /// installs below put it on this one.
    func attach(to textView: NSTextView) {
        if let previous = self.textView, previous !== textView {
            releaseTheViewsOf(previous)
        }
        isDetached = false
        self.textView = textView
        // Wire the review selection toolbar's button actions to the annotation
        // flow (Suggest is Task 4; for now it falls through to nothing).
        selectionToolbar?.onAction = { [weak self] kind in
            self?.handleToolbarAction(kind)
        }
        // Drop any debounced script post still pending from a prior text so a
        // stale script can't land on the freshly-attached doc's navigator.
        scriptUpdateNotifyTask?.cancel()
        scriptUpdateNotifyTask = nil
        // Same for a pending metrics mirror — the immediate post below carries
        // the freshly-attached doc's metrics; a stale debounced one must not
        // land after it.
        metricsNotifyTask?.cancel()
        metricsNotifyTask = nil
        // Drop any pending settle paint from a prior text — `retokenizeAndStyle`
        // below paints the freshly-attached doc synchronously.
        deferredRestyleTask?.cancel()
        deferredRestyleTask = nil
        burstBaselineText = nil
        applyAppearance(theme: theme, typography: typography)
        // Seed the appearance baseline so the FIRST-mount
        // `viewDidChangeEffectiveAppearance` (same appearance) is a no-op; only a
        // genuine light/dark flip afterwards restyles.
        lastEffectiveAppearanceName = textView.effectiveAppearance.name
        observeStorageEdits(of: textView)
        retokenizeAndStyle()
        // The figure thumbnails (plan 3a Task 7), on a surface that shows them.
        syncFigureThumbnailOverlay()
        // The resolved labels (plan 3b Task 6), above the thumbnails.
        syncReferenceLabelOverlay()
        // A re-attach in review or reading a translation: their overlays (and the
        // dimming, a layout-manager temporary) come back on this text view —
        // the first attach has none to restore, its posture arrives later.
        if isReviewMode { syncReviewOverlays() }
        if isReadingTranslation {
            applyTranslationDimming()
            syncTranslationBadgeOverlay()
        }
        // The margin's marks (shell p5 Task 2), placed against this view's text.
        if !margin.isEmpty { recomputeMarginPlaces() }
        if let source = initialCursorLocation {
            // A SOURCE caret, shown where the text held has it (fix 2, N6).
            lastToldSourceCaret = source
            let location = surfaceLocation(forSource: source)
            let length = (textView.string as NSString).length
            let clamped = max(0, min(location, length))
            let range = NSRange(location: clamped, length: 0)
            textView.setSelectedRange(range)
            // Defer scroll + first-responder acquisition until the textView
            // is actually in a window (it's not yet during attach).
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                textView.scrollRangeToVisible(range)
                textView.window?.makeFirstResponder(textView)
            }
            initialCursorLocation = nil
        }
    }

    /// **The text view this coordinator was attached to is being replaced**
    /// (`attach(to:)`): an expanded grid folds as a teardown does (its open
    /// edit committed — the view it was mounted on is gone), and every view,
    /// tooltip and open composer bound to the old text view leaves it, so the
    /// installs re-make them on the new one. The old view stops calling back.
    private func releaseTheViewsOf(_ old: NSTextView) {
        // The writer's place: the new view's selection is whatever `string =`
        // left, so the caret the old view held is restored by the attach (with
        // the deferred scroll and focus, on the NEW view).
        if initialCursorLocation == nil { initialCursorLocation = old.selectedRange().location }
        forceFoldFigureGrid(.teardown)
        // The old view's table anchors (parity with `applyExternalText`/`detach`).
        // A figure ingest or Insert ▸ Table in flight is not re-bound: it asks
        // `waitOutComposition`, which answers `.gone` for a replaced text view,
        // so it lands nothing and says so (R7b-6).
        tableTidy.anchor = nil
        tableTidy.cancelPending()
        closeCompletion()
        annotationComposer?.dismiss()
        annotationComposer = nil
        problemTooltips?.removeAll(from: old)
        problemTooltips = nil
        let bound: [NSView?] = [figureThumbnailOverlay, referenceLabelOverlay, translationBadgeOverlay,
                                markRenderer, marginRail, marginOverlay]
        for view in bound { view?.removeFromSuperview() }
        figureThumbnailOverlay = nil
        referenceLabelOverlay = nil
        translationBadgeOverlay = nil
        markRenderer = nil
        marginRail = nil
        marginOverlay = nil
        if old.delegate === self { old.delegate = nil }
        if let old = old as? MaughamTextView, old.coordinator === self { old.coordinator = nil }
    }

    /// Release the text-view graph and silence the coordinator. Called from
    /// `EditorSurface.dismantleNSView` when SwiftUI tears the representable down
    /// (piece flip via `.id(path)`, and window close when SwiftUI cooperates).
    ///
    /// The coordinator itself holds no ARC cycle — the delegate, `textView`,
    /// overlay/gutter back-pointers and all NC observers are `weak`/`[weak self]`,
    /// so the only strong owner is SwiftUI's per-scene storage. When a `WindowGroup`
    /// window closes, SwiftUI does not deterministically release that storage, so
    /// the coordinator (and the `NSScrollView`→`NSTextView`→`NSTextStorage` graph
    /// its documentView chain retains) can outlive the window. `detach()` breaks
    /// that graph proactively on every teardown SwiftUI DOES perform and flips
    /// `isDetached`, so any residual callback (a leaked coordinator's own OS
    /// appearance flip) does no whole-doc restyle work.
    func detach() {
        // Explicitly idempotent: on a piece flip BOTH `dismantleNSView` AND
        // `MaughamTextView.viewWillMove(toWindow: nil)` fire, so detach runs
        // twice on the same coordinator. The body below already tolerates a
        // second pass (textView/tokens are nil'd), but the early return makes
        // the contract explicit and skips the redundant work.
        guard !isDetached else { return }
        // An expanded grid folds first, while the text view is still here:
        // its open edit committed, or said as a notice when it will not read.
        forceFoldFigureGrid(.teardown)
        isDetached = true
        // Edits reported that no delivery will now carry (a composition
        // left open) are dropped in the document too.
        abandonEditDelivery()
        if let token = undoGroupObserver { NotificationCenter.default.removeObserver(token) }
        undoGroupObserver = nil
        scriptUpdateNotifyTask?.cancel(); scriptUpdateNotifyTask = nil
        metricsNotifyTask?.cancel(); metricsNotifyTask = nil
        deferredRestyleTask?.cancel(); deferredRestyleTask = nil
        tableTidy.cancelPending()
        figureThumbnailStore?.cancelAll()
        notePictureAnswers?.cancel()
        problemTooltips?.removeAll(from: textView)
        closeCompletion()
        disarmCompletionObservers()
        // The window's manuscript editor no longer has this document — unless
        // the next surface has already recorded its own (`editorDidDetach`
        // clears only this coordinator's record).
        control?.editorDidDetach(self)
        // Explicit liveness contract (ADR 0021): drop the scoped-event tokens on
        // teardown so a coordinator SwiftUI hasn't yet released stops receiving
        // deliveries. `receiverContext` also returns nil once `isDetached`, so
        // this is belt-and-suspenders with the deinit removal (which stays).
        for token in [navigateObserver, findMatchObserver, paragraphNavigateObserver,
                      annotationNavigateObserver,
                      translationEnterObserver, translationExitObserver, readThroughObserver,
                      insertTableObserver, insertFootnoteObserver, insertFigureObserver,
                      insertExistingFigureObserver,
                      insertCitationObserver, insertCrossReferenceObserver, convertTableObserver,
                      figureTableCommandObserver, commentObserver, insertCheckedPagesObserver] {
            if let token { NotificationCenter.default.removeObserver(token) }
        }
        navigateObserver = nil; findMatchObserver = nil; paragraphNavigateObserver = nil
        annotationNavigateObserver = nil
        translationEnterObserver = nil; translationExitObserver = nil; readThroughObserver = nil
        insertTableObserver = nil; insertFootnoteObserver = nil; insertFigureObserver = nil
        insertExistingFigureObserver = nil
        existingFigurePicker?.close()
        insertCitationObserver = nil; insertCrossReferenceObserver = nil; convertTableObserver = nil
        figureTableCommandObserver = nil; commentObserver = nil; insertCheckedPagesObserver = nil
        if let token = storageEditObserver { NotificationCenter.default.removeObserver(token) }
        storageEditObserver = nil
        // Clear the native undo stack before the text-view reference is
        // dropped: a doc switch recreates the EditorSurface via `.id(path)`,
        // and the NEW text view is seeded in `makeNSView` — no
        // `applyExternalText` fires, so nothing else clears the WINDOW's undo
        // manager. Stale typing actions referencing the dismantled text view
        // would stay poppable (the ⌘Z crash family's residual). Cross-doc
        // undo is not a thing: text edits are per-doc, and op-log-level
        // accept actions target the by-then-husked Document anyway.
        dropTheUndoStack()
        ReadingUndoGuard.remove(from: textView?.window, for: self)
        if let tv = textView, tv.delegate === self {
            tv.delegate = nil
        }
        (textView as? MaughamTextView)?.coordinator = nil
        textView = nil
        selectionToolbar = nil
        completionList = nil
    }

    /// **This editor's typing undo goes** — the one spelling, for the two
    /// moments the writer leaves a manuscript's text: `detach` (the piece left
    /// the centre), and the centre item's cover arriving over it (shell plan 3
    /// Task 5 fix 3, `CentreKeysView`), the only state that keeps a hidden
    /// piece bound with its typing on the window's stack. ADR 0023: no
    /// cross-subject undo.
    ///
    /// **Both stacks go** (fix 2, N1): the manager its typing registered on
    /// (`typingUndoManager` — the window's for the primary editor, named
    /// explicitly, never the view's answer, which over a translation is the
    /// throwaway) and the reading throwaway.
    func dropTheUndoStack() {
        typingUndoManager?.removeAllActions()
        readingUndoManager.removeAllActions()
        forgetFigureVisitSteps()
    }

    /// The non-View `MaughamEvent.observe` liveness contract (ADR 0021): the
    /// scope context the scene/find/paragraph/annotation/review observers filter
    /// each delivery against. `nil` — once detached or before attach — drops the
    /// delivery. `.keyWindow` also excludes closed/background windows (a closed
    /// window is never key), fixing cross-window navigation: previously every
    /// live editor moved its cursor on another window's scene/find/history jump.
    /// Internal (not private) so MaughamEventLivenessTests can pin the positive
    /// path deterministically — the negative-path zombie tests alone can't
    /// distinguish correct scoping from a context that always returns nil.
    func receiverContext(_ kind: EventReceiverContext.Kind) -> EventReceiverContext? {
        guard !isDetached, respondsToWindowCommands, let tv = textView else { return nil }
        return .forWindow(tv.window, kind: kind)
    }

    /// External (binding-side) update — replace text without disturbing user.
    func applyExternalText(_ text: String, preserveUndoStack: Bool = false) {
        applyExternalTextCallCount += 1
        // A replaced buffer ends any completion the writer was in.
        closeCompletion()
        // Cloud-conflict resolution replaces the whole buffer — drop any
        // debounced typing-path script post so it can't land after the
        // immediate whole-doc post this call's retokenizeAndStyle emits.
        scriptUpdateNotifyTask?.cancel()
        scriptUpdateNotifyTask = nil
        metricsNotifyTask?.cancel()
        metricsNotifyTask = nil
        // A cloud-conflict replace repaints the whole buffer synchronously via
        // retokenizeAndStyle below; cancel any pending typing settle paint so it
        // can't land afterwards on the replaced text.
        deferredRestyleTask?.cancel()
        deferredRestyleTask = nil
        burstBaselineText = nil
        // A sync is not the writer leaving a table: forget the table and any
        // pending tidy, so no tidy follows that the writer didn't cause.
        tableTidy.anchor = nil
        tableTidy.cancelPending()
        guard let textView, textView.string != text else { return }
        // The identity door: this text came from outside it (the document
        // reseeded at the render that made it, `Document
        // .noteTextChangedOutsideTheDoor`); edits reported against the text
        // it replaces are dropped, and a typing run cannot continue across it.
        abandonEditDelivery()
        // Replacing the buffer out from under NSTextView invalidates every
        // native typing-undo action (they capture text-storage state; popping
        // one afterwards is the ⌘Z EXC_BAD_ACCESS in _NSUndoStack
        // popAndInvoke — crash 2026-07-08). Drop them — unless this apply was
        // flagged undo-coherent by the Document (accept/revert registered its
        // own action and already cleared the stale ones; wiping here would
        // kill that registration).
        if !preserveUndoStack {
            // Over a translation the clear is the reading surface's own
            // (fix I5): the window's stack is kept, unreachable, until the
            // source lands (`sourceLanded` decides then).
            (bufferHoldsTranslation
                ? readingUndoManager
                : (undoManagerOverrideForTesting ?? textView.undoManager))?
                .removeAllActions()
        }
        isApplyingExternalUpdate = true
        defer { isApplyingExternalUpdate = false }

        // Preserve cursor where possible
        let oldSelection = textView.selectedRange()
        let gridLine = figureGrid.map { ($0.lineLocation, textView.string) }
        textView.string = text
        // The expanded grid's line, followed through the replace by a line
        // diff (report plan 7c Task 6): kept, rewritten, or gone.
        if let (line, oldText) = gridLine {
            figureGrid?.followReplacement(of: line, old: oldText, new: text)
        }
        let clamped = NSRange(
            location: min(oldSelection.location, text.utf16.count),
            length: 0
        )
        textView.setSelectedRange(clamped)
        // The surface's own ranges before anything is painted or counted over
        // it (fix M10): the control's model arrives through observation a
        // turn later, so a swapped surface would draw a frame in full ink.
        bufferBadges = bufferHoldsTranslation
            ? TranslationBadgeLayout.ranges(entries: control?.translationBadges.entries ?? []) : []
        if bufferHoldsTranslation, let control { setTranslationBadges(control.translationBadges) }
        retokenizeAndStyle()
        if bufferHoldsTranslation { applyTranslationDimming() }
        // A whole-buffer replace: the margin's places are read again.
        if !margin.isEmpty { recomputeMarginPlaces() }
        // The clamp is not a move the caret-left fold should see later.
        figureGrid?.textSelection = textView.selectedRange()
    }

    /// Default vertical text inset (matches EditorSurface.makeNSView). Restored
    /// when typewriter scroll is off.
    private static let defaultVerticalInset: CGFloat = 24

    /// Typewriter scroll setting changed — update and apply immediately.
    func applyTypewriterScroll(_ enabled: Bool) {
        self.typewriterScroll = enabled
        guard let textView else { return }
        refreshTypewriterInset(in: textView)
        if enabled && !isReviewMode {
            scrollSelectionToVerticalCenter(in: textView)
        } else {
            // Inset shrank back to default; keep the caret on screen.
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }

    /// Reserve half a viewport of padding above and below the text when
    /// typewriter scroll is on, so the active line can always reach the
    /// vertical center — including at the very start and very end of the
    /// document, where there'd otherwise be no content to scroll into and the
    /// line would pin to the top/bottom edge. Restores the default inset when
    /// typewriter scroll is off. Idempotent and guarded against no-op churn;
    /// safe to call on every resize. The matching coordinate correction lives
    /// in `scrollSelectionToVerticalCenter` (line rects are in container space,
    /// so the inset must be added back to land in view space).
    func refreshTypewriterInset(in textView: NSTextView) {
        let clipHeight = textView.enclosingScrollView?
            .contentView.bounds.height ?? 0
        // Review posture suppresses typewriter centering — restore the default
        // inset so the active line isn't pinned to the viewport center.
        let target = (typewriterScroll && !isReviewMode && clipHeight > 0)
            ? max(Self.defaultVerticalInset, clipHeight / 2)
            : Self.defaultVerticalInset
        guard abs(textView.textContainerInset.height - target) > 0.5 else { return }
        textView.textContainerInset = NSSize(
            width: textView.textContainerInset.width, height: target)
        // Every line moved: the problem tooltips follow (whole-branch review M1).
        rebuildProblemTooltipsIfTheColumnMoved(in: textView)
    }

    /// Review posture changed — flip the membrane and re-apply the posture.
    ///
    /// Threaded ONE-WAY from EditorSurface.updateNSView (tripwires 2 & 6). When
    /// review turns ON: typing/paste/delete are rejected (via `EditorEditPolicy`
    /// in `shouldChangeTextIn`), focus-dim and typewriter centering are
    /// suppressed, and the selection toolbar becomes eligible to show. When it
    /// turns OFF the prior focus/typewriter behavior is restored. Idempotent and
    /// guarded against no-op churn (updateNSView calls every layout pass).
    /// Hard editing lock changed (WF1 iCloud role). Plain stored-property flip
    /// threaded ONE-WAY from EditorSurface.updateNSView (tripwires 2 & 6). The
    /// membrane reads `lockEditing` live in `shouldChangeTextIn`, so no restyle
    /// is needed — the next keystroke sees the new value. Idempotent / no-op
    /// guarded (updateNSView runs every layout pass).
    func setLockEditing(_ locked: Bool) {
        guard lockEditing != locked else { return }
        lockEditing = locked
        closeCompletionIfTheMembraneRefuses()
        refreshFigureGridAccess()
    }

    /// The share's read-only flag (`EditorControl.shareIsReadOnly`).
    /// Self-guarded (D2); only the figure grid's gate reads it.
    func setShareIsReadOnly(_ readOnly: Bool) {
        guard shareIsReadOnly != readOnly else { return }
        shareIsReadOnly = readOnly
        refreshFigureGridAccess()
        // The project's figure windows read the share live (plan 7d Task 9).
        figureGridOpening?.windows?.setShareIsReadOnly(readOnly)
    }

    /// Whether a checkbox click may flip its bracket: the membrane's answer
    /// for a click (`EditorEditPolicy.allowsCheckboxToggle`), read from the
    /// coordinator's own stored flags — no new state (tripwire 2).
    var allowsCheckboxToggle: Bool {
        EditorEditPolicy.allowsCheckboxToggle(
            lockEditing: lockEditing, isReadingTranslation: isReadingTranslation)
    }

    /// Translation-review posture changed (Task 11). Plain stored-property flip
    /// threaded ONE-WAY from EditorSurface (tripwires 2 & 6). The membrane reads
    /// `isReadingTranslation` live in `shouldChangeTextIn`, so no restyle is needed
    /// — the next keystroke sees the new value (mirrors `setLockEditing`). The
    /// translated-surface buffer swap itself is EditorHost's job (the text binding
    /// value changes, flowing through the single `applyExternalText` site in
    /// `updateNSView`); this setter only governs the membrane. Idempotent /
    /// no-op guarded (updateNSView / applyControl run every layout pass).
    ///
    /// Returns `true` when the flag actually flipped (used by
    /// `EditorSurface.reconcileTextBuffer` to detect a translation entry/exit
    /// swap in the same layout pass, so it can force a non-undo-coherent buffer
    /// replace regardless of any one-shot undo-coherent flag).
    @discardableResult
    func setReadingTranslation(_ enabled: Bool) -> Bool {
        guard translationRequested != enabled else { return false }
        translationRequested = enabled
        readingPostureChanged()
        return true
    }

    /// **The buffer now holds (or no longer holds) a translated surface** —
    /// see `bufferHoldsTranslation`. Self-guarded. Set it BEFORE the
    /// translated text goes in and clear it AFTER the source has landed.
    /// Returns whether it flipped.
    @discardableResult
    func setBufferHoldsTranslation(_ holds: Bool, in mountingView: NSTextView? = nil,
                                   control mountingControl: EditorControl? = nil) -> Bool {
        guard bufferHoldsTranslation != holds else { return false }
        // At a mount the fact is set BEFORE `attach` (fix 2, N2), so the view
        // and the control are handed in; everywhere else they are this
        // coordinator's own.
        let view = mountingView ?? textView
        if holds {
            // A surface mounted already holding the translation is described
            // by the control's model; a swap about to bring one in overwrites
            // this as it applies.
            bufferBadges = TranslationBadgeLayout.ranges(
                entries: (mountingControl ?? control)?.translationBadges.entries ?? [])
            sourceTextBeforeTranslation = mountingView == nil ? view?.string : nil
            // The typing in flight ends here (fix 2, N4): nothing typed after
            // the source comes back may coalesce into an action whose ranges
            // the translated surface invalidated.
            view?.breakUndoCoalescing()
            bufferHoldsTranslation = true
            refreshEditability(in: view)
            ReadingUndoGuard.install(over: view?.window, for: self)
        } else {
            bufferHoldsTranslation = false
            bufferBadges = []
            // A piece in read-through lands non-editable; a recovery view stays so.
            refreshEditability(in: view)
            ReadingUndoGuard.remove(from: view?.window, for: self)
        }
        readingPostureChanged()
        return true
    }

    /// **Whether the view takes typing**: not in a read-only recovery, not
    /// over a translation, not in read-through. The one writer of the
    /// manuscript view's `isEditable` after the mount.
    func refreshEditability(in mountingView: NSTextView? = nil) {
        (mountingView ?? textView)?.isEditable =
            !readOnlyRecovery && !bufferHoldsTranslation && !isInReadThrough
    }

    /// **The piece this buffer holds goes into, or out of, read-through.**
    /// Self-guarded. On: an open composition is committed, the typing in
    /// flight ends, the TYPING undo is dropped by its target (as
    /// `sourceLanded` drops it; op-level ADR 0023 entries are kept — AppKit
    /// would spend a typing entry silently on a view that is not editable),
    /// the completion list closes, and editability, the review render, the
    /// figure grids' access and the selection toolbar are refreshed, then the
    /// caret redrawn. Off refreshes the same. At a mount the view is handed
    /// in (`EditorSurface.mount`), before `attach`.
    func setReadThrough(_ on: Bool, in mountingView: NSTextView? = nil) {
        guard isInReadThrough != on else { return }
        let view = mountingView ?? textView
        if on, let view {
            // The composition's text stays, as typed; the input method lets go.
            if view.hasMarkedText() {
                view.unmarkText()
                view.inputContext?.discardMarkedText()
            }
            // An expanded grid folds first, its open edit committed, and its
            // visit leaves no window step: cells typed before the entry are
            // typing, never a decision ⌘Z may reach in read-through.
            if mountingView == nil { forceFoldFigureGrid(.readThroughEntry) }
            view.breakUndoCoalescing()
            tableTidy.cancelPending()
            // A fresh mount has no typing of its own yet (detach dropped the
            // last piece's), so only a live view drops. Every target that is
            // the writer's typing goes — the text's storage, a figure's birth
            // riding a command's line (`FigureBirthUndo`, target the manager),
            // and the grid visits' steps; op-level entries stay.
            if mountingView == nil, let um = typingUndoManager {
                if let storage = view.textStorage { um.removeAllActions(withTarget: storage) }
                um.removeAllActions(withTarget: um)
                for step in figureVisitSteps { um.removeAllActions(withTarget: step) }
                forgetFigureVisitSteps()
            }
        }
        isInReadThrough = on
        closeCompletionIfTheMembraneRefuses()
        refreshEditability(in: view)
        // Before `attach` there is nothing to draw: the control's first apply
        // enters the render whole (its on-entry pull, Bug A).
        if textView != nil { setReviewMode(reviewRenderWanted) }
        refreshFigureGridAccess()
        if let textView { updateSelectionToolbar(in: textView) }
        view?.needsDisplay = true
    }

    /// The review render: the review forced by the posture, or this piece in
    /// read-through — `EditorControl.reviewRenders(docId:)` asked with the
    /// coordinator's own fact, so the synchronous flip draws it before the
    /// control's mirror lands.
    var reviewRenderWanted: Bool { (control?.isReviewMode ?? false) || isInReadThrough }

    /// Typing is off and a reading position is drawn instead of a caret: the
    /// buffer holds a translation, or the piece is in read-through.
    var typingIsOff: Bool { bufferHoldsTranslation || isInReadThrough }

    /// **The manager this editor's typing registers on** (fix 2, N1): a
    /// second editor's own; the primary editor's is the WINDOW's — named
    /// explicitly, because over a translation the view's `undoManager`
    /// answers the reading throwaway (`undoManager(for:)`), and clearing that
    /// would leave the writer's typing on the window's stack against a view
    /// about to go.
    var typingUndoManager: UndoManager? {
        if let override = undoManagerOverrideForTesting { return override }
        if let view = textView as? MaughamTextView, view.usesPrivateUndoManager { return view.undoManager }
        return textView?.window?.undoManager ?? textView?.undoManager
    }

    /// **The source has landed in the view** (`reconcileTextBuffer`): the
    /// buffer no longer holds a translation, and the window's undo stack is
    /// kept when the source is the very text it was built on — otherwise its
    /// typing ranges are stale and it goes (ADR 0023 D1).
    func sourceLanded(_ text: String) {
        let before = sourceTextBeforeTranslation
        guard setBufferHoldsTranslation(false) else { return }
        sourceTextBeforeTranslation = nil
        if before != text, let storage = textView?.textStorage {
            // Only the TYPING goes (fix 2, N5): its ranges are the old
            // source's (ADR 0023 D1). Typing registers with the text storage
            // as its target (`EditorTypingUndoManager`); an op-level entry — a
            // note resolved, a Translator's note filed while reading —
            // re-checks the world when it fires, and is kept.
            typingUndoManager?.removeAllActions(withTarget: storage)
        }
        // The source's own script and counts (fix 2, N2): the swap that
        // brought it in ran while the buffer still held the translation, so
        // it posted neither.
        sourceDidLand()
    }

    /// What a change in the reading posture redraws: the completion list, the
    /// figure grids' access, the caret line's figure syntax (the dimming owns
    /// the temporary foreground while reading), the review marks (none drawn
    /// over a translation, fix I3), the inks and badges, and the caret.
    private func readingPostureChanged() {
        if bufferHoldsTranslation { ReadingUndoGuard.install(over: textView?.window, for: self) }
        closeCompletionIfTheMembraneRefuses()
        refreshFigureGridAccess()
        refreshFigureSyntaxUnfade(force: true)
        recomputeReviewMarks()
        refreshReviewOverlays()
        applyTranslationDimming()
        syncTranslationBadgeOverlay()
        if let textView { updateSelectionToolbar(in: textView) }
        textView?.needsDisplay = true
    }

    /// **The text view's undo manager** (fix I5): a throwaway while the buffer
    /// holds a translation, so ⌘Z neither spends nor reaches the writer's
    /// history there; the window's otherwise, as AppKit would choose.
    func undoManager(for view: NSTextView) -> UndoManager? {
        bufferHoldsTranslation ? readingUndoManager : view.window?.undoManager
    }

    func setReviewMode(_ enabled: Bool) {
        guard isReviewMode != enabled else { return }
        isReviewMode = enabled
        closeCompletionIfTheMembraneRefuses()
        refreshFigureGridAccess()
        guard let textView else { return }
        // Re-style from scratch so any focus-dim attributes from the prior
        // posture are cleared, then re-apply focus-dim only when not in review.
        retokenizeAndStyle()
        applyFocusDim(in: textView)
        refreshTypewriterInset(in: textView)
        if !enabled {
            // Leaving review: keep the caret on screen with the restored inset.
            textView.scrollRangeToVisible(textView.selectedRange())
        }
        // Hide the toolbar when leaving review; show-on-selection resumes via
        // textViewDidChangeSelection while review is on.
        updateSelectionToolbar(in: textView)
        // Entering review must show existing open annotations' marks + rail
        // PROMPTLY, not only after some later unrelated update (Bug A). PULL the
        // current set directly from the provider so this never depends on the
        // lagged `setReviewAnnotations` push: on the first toggle after launch
        // the coordinator's stored `reviewAnnotations` is still empty (review was
        // off, so EditorHost gated its derivation to []) and the real set only
        // arrives on the NEXT SwiftUI render — pulling here resolves marks from
        // the real set immediately. The assignment mirrors `setReviewAnnotations`'
        // no-op guard, so a subsequent push with the same set no-ops and there's
        // no double recompute. (The provider is only invoked here, on entry, so
        // it never re-derives annotations during authoring.)
        if enabled {
            if let provider = reviewAnnotationsProvider {
                let pulled = provider()
                if pulled != reviewAnnotations {
                    reviewAnnotations = pulled
                }
            }
            recomputeReviewMarks()
        }
        // Crafted-render overlays follow the review posture.
        syncReviewOverlays()
    }

    /// Begin observing the control-plane model. Runs an initial apply, then
    /// re-arms on every change via Observation. Pure AppKit-side — independent
    /// of SwiftUI's layout cadence, which is the whole point (ADR 0017): a
    /// control change that doesn't trigger a layout pass (e.g. the async iCloud
    /// role resolve) still reaches the membrane here.
    func observeControl(_ control: EditorControl) {
        // `makeNSView` may hand the same control over again on this coordinator
        // (`attach(to:)`): one observation chain per control, never two.
        if self.control === control, isObservingControl { return }
        self.control = control
        isObservingControl = true
        armControlObservation()
    }
    /// Whether an observation chain over `control` is armed (it re-arms itself).
    private var isObservingControl = false

    private func armControlObservation() {
        guard let control else { return }
        // Apply OUTSIDE the tracking closure (ADR 0017 D1). `applyControl` reads
        // through Document/UserPreferences providers (recomputeReviewMarks,
        // reviewLocalAuthorName) in review posture; if that ran inside
        // `withObservationTracking`, those reads would be tracked and any shared
        // UserPreferences / Document mutation would re-fire the whole-doc restyle
        // in every review-mode window. Keeping the apply outside means the
        // tracked set is EXACTLY the EditorControl properties touched below.
        applyControl(control)
        withObservationTracking {
            // Establish the observation set: read ONLY EditorControl's own
            // properties — the exact set `applyControl` consumes. Touch each
            // explicitly so the tracked set never silently widens.
            _ = control.lockEditing
            _ = control.shareIsReadOnly
            _ = control.isReviewMode
            _ = control.readThroughDocIds
            _ = control.posture
            _ = control.theme
            _ = control.typography
            _ = control.typewriterScroll
            _ = control.sentenceFocus
            _ = control.paragraphFocus
            _ = control.reviewAnnotations
            _ = control.margin
            _ = control.translationLanguage
            _ = control.translationBadges
            _ = control.referenceIndexVersion
            _ = control.figureCardVersion
        } onChange: { [weak self] in
            // onChange fires once (pre-change). Re-arm on the next main-actor
            // turn — after the mutation commits — so the re-applied values are
            // current. Re-entering withObservationTracking synchronously inside
            // onChange is unsafe, hence the hop.
            Task { @MainActor [weak self] in self?.armControlObservation() }
        }
    }

    /// Apply the full control model through the existing setters. INVARIANT D2:
    /// every sub-area is no-op-guarded, so a single property change re-applies
    /// only the area that changed (the setters that aren't self-guarding —
    /// appearance/typewriter/focus — are guarded here at the call site, exactly
    /// as `updateNSView` did).
    ///
    /// D1 safety: `setReviewAnnotations` early-returns on its `annotations ==
    /// reviewAnnotations` guard when `reviewAnnotations` is empty (normal
    /// authoring), so `recomputeReviewMarks()` and its `doc`-reading provider
    /// closures never run inside `withObservationTracking`'s tracking closure —
    /// `Document`'s observable state stays untracked. A future unconditional
    /// `Document` read in this path would cause observation to fire every keystroke.
    func applyControl(_ c: EditorControl) {
        applyControlCount += 1
        setLockEditing(c.lockEditing)        // self-guarded
        setShareIsReadOnly(c.shareIsReadOnly) // self-guarded
        // Read-through asks about the document this buffer holds — only when
        // the mirrored set MOVED (D2, on the control's value): an apply for
        // another property, landing before the mirror, never undoes the key's
        // synchronous flip.
        if appliedReadThroughDocIds != c.readThroughDocIds {
            appliedReadThroughDocIds = c.readThroughDocIds
            setReadThrough(ReadThrough.isOn(documentId, in: c.readThroughDocIds))   // self-guarded
        }
        setReviewMode(c.isReviewMode || isInReadThrough)   // self-guarded; `reviewRenders(docId:)` on the fact
        updateReviewCardVerbs(for: c.posture) // self-guarded
        // Reading a translation is a pure membrane flip driven off language
        // presence; the surface buffer swap is EditorHost's (the text binding).
        setReadingTranslation(c.translationLanguage != nil)   // self-guarded
        if theme != c.theme || typography != c.typography {
            applyAppearance(theme: c.theme, typography: c.typography)
        }
        if typewriterScroll != c.typewriterScroll {
            applyTypewriterScroll(c.typewriterScroll)
        }
        if sentenceFocus != c.sentenceFocus || paragraphFocus != c.paragraphFocus {
            applyFocusPrefs(sentence: c.sentenceFocus, paragraph: c.paragraphFocus)
        }
        setReviewAnnotations(c.reviewAnnotations)   // self-guarded
        setMargin(c.margin)                         // self-guarded
        setTranslationBadges(c.translationBadges)   // self-guarded
        setReferenceIndexVersion(c.referenceIndexVersion)   // self-guarded
        setFigureCardVersion(c.figureCardVersion)           // self-guarded
    }

    /// The reference index changed (a new version arrived through
    /// `EditorControl`). Self-guarded (D2). What the editor draws from the
    /// index repaints from here (Task 6); the index itself is re-read through
    /// `referenceIndex`, never pushed.
    func setReferenceIndexVersion(_ version: Int) {
        guard version != referenceIndexVersion else { return }
        referenceIndexVersion = version
        // Temporaries and the visible labels only, never a restyle (D1).
        refreshProblemMarks()
        referenceLabelOverlay?.needsDisplay = true
        // An open picker's rows follow the new index (whole-branch review M2).
        requeryOpenCompletion()
        // A figure window's "Table N" and caption follow it (plan 7d Task 9).
        refreshFigureWindowLines()
    }

    /// The window's figure cards changed (a new version arrived through
    /// `EditorControl`). Self-guarded (D2). The cards themselves are re-read
    /// through `figureCardModel`, never pushed.
    ///
    /// The figure lines whose room changed re-lay out here
    /// (`refreshFigureRooms`, report plan 7a Task 5), and the figure-line
    /// diagnostics re-check (`refreshProblemMarks`, plan 7b Task 7: a figure
    /// removed or restored elsewhere) — but never inside a typing burst:
    /// while one is in flight both wait for the burst's settle paint
    /// (`performDeferredRestyle`), which runs each once.
    func setFigureCardVersion(_ version: Int) {
        guard version != figureCardVersion else { return }
        figureCardVersion = version
        // The expanded grid's book and room (report plan 7c Task 6) first,
        // so the re-layout below carries a room that grew.
        figureGridCardsChanged()
        if isInTypingBurst {
            figureRoomsWaitForTheSettle = true   // the settle checks the problems anyway
        } else {
            refreshFigureRooms()
            refreshProblemMarks()
        }
    }

    /// A typing burst is in flight: its settle paint is pending, its baseline
    /// is held, or a character edit has not yet been retokenized. A baseline
    /// held for an edit that never landed parks the work until the next
    /// settle or whole-document paint, which runs or covers it.
    var isInTypingBurst: Bool {
        deferredRestyleTask != nil || burstBaselineText != nil || tokensDescribeAnEarlierText
    }

    // MARK: - NSTextViewDelegate

    /// The membrane and every verdict below (`judgeEdit`); an edit let
    /// through is reported to the identity door (`reportCommittedEdit`),
    /// one refused never is. Only through here (and the multi-range
    /// question below) does an edit of this view reach the door.
    func textView(_ textView: NSTextView,
                  shouldChangeTextIn affectedCharRange: NSRange,
                  replacementString: String?) -> Bool {
        let allowed = judgeEdit(textView, affectedCharRange, replacementString)
        if allowed, let replacementString, !isApplyingExternalUpdate {
            reportCommittedEdit(range: affectedCharRange, replacement: replacementString, in: textView)
        }
        return allowed
    }

    /// **AppKit's multi-range question** (Replace All, a multi-selection
    /// edit), answered so the door sees each range (spike h1m); AppKit asks
    /// it instead of the single-range one whenever the delegate answers it,
    /// so one range, or attributes only, is the single-range question as
    /// before. Several ranges are judged as AppKit judged them before this
    /// method existed: one covering range and the text it will hold. Let
    /// through, each range is reported on its own, last first, so each is
    /// in the text before it; an undo or redo is reported as the one
    /// covering edit, the patch its undo group made.
    func textView(_ textView: NSTextView, shouldChangeTextInRanges affectedRanges: [NSValue],
                  replacementStrings: [String]?) -> Bool {
        let ranges = affectedRanges.map(\.rangeValue)
        guard let first = ranges.first else { return true }
        guard ranges.count > 1 else {
            return self.textView(textView, shouldChangeTextIn: first, replacementString: replacementStrings?.first)
        }
        let start = ranges.map(\.location).min() ?? first.location
        let union = NSRange(location: start, length: (ranges.map { NSMaxRange($0) }.max() ?? start) - start)
        guard let strings = replacementStrings, strings.count == ranges.count else {
            return self.textView(textView, shouldChangeTextIn: union, replacementString: nil)
        }
        let pairs = zip(ranges, strings).sorted { $0.0.location > $1.0.location }
        var span = (textView.string as NSString).substring(with: union) as NSString
        for (range, string) in pairs {
            span = span.replacingCharacters(in: NSRange(location: range.location - start, length: range.length),
                                            with: string) as NSString
        }
        let allowed = judgeEdit(textView, union, span as String)
        guard allowed, !isApplyingExternalUpdate else { return allowed }
        let undo = undoManagerOverrideForTesting ?? textView.undoManager
        if undo?.isUndoing == true || undo?.isRedoing == true {
            reportCommittedEdit(range: union, replacement: span as String, in: textView)
        } else {
            for (range, string) in pairs { reportCommittedEdit(range: range, replacement: string, in: textView) }
        }
        return allowed
    }

    // MARK: - The identity door's reports (recorded, not guessed, Task 4)

    /// Reports one committed edit: its act is the undo manager's (undoing,
    /// redoing), else the paste, cut or drop in flight
    /// (`editActInFlight`), else typing. A drop this view cannot describe
    /// (`.unreportable`) is told as such, never guessed. Nothing on a
    /// surface no host wired.
    private func reportCommittedEdit(range: NSRange, replacement: String, in textView: NSTextView) {
        guard let onCommittedEdit else { return }
        let undo = undoManagerOverrideForTesting ?? textView.undoManager
        let act: CommittedEdit.Act?
        if undo?.isUndoing == true {
            act = .undo
        } else if undo?.isRedoing == true {
            act = .redo
        } else {
            switch editActInFlight {
            case nil: act = .typing
            case .paste(let token)?: act = .paste(token: token)
            case .cut(let token)?: act = .cut(token: token)
            case .unreportable?: act = nil
            }
        }
        let end = range.location + replacement.utf16.count
        if var delivery = editDeliveryInFlight {
            delivery.end = end
            delivery.allTyping = delivery.allTyping && act == .typing
            delivery.undoOrRedo = delivery.undoOrRedo || act == .undo || act == .redo
            editDeliveryInFlight = delivery
        } else {
            editDeliveryInFlight = EditDelivery(
                firstRange: range, end: end,
                allTyping: act == .typing, undoOrRedo: act == .undo || act == .redo)
        }
        reportedEditCount += 1
        guard let act else {
            tellTheDoor(.unreportableEdit)
            return
        }
        onCommittedEdit(CommittedEdit(range: range.location..<NSMaxRange(range), replacement: replacement,
                                      act: act), editIdentityReporter)
    }

    private func tellTheDoor(_ note: EditIdentityNote) {
        onEditIdentityNote?(note, editIdentityReporter)
    }

    /// Runs `body` (a paste, cut or drop) with `act` as the act of every
    /// edit it commits; true when it committed any.
    @discardableResult
    func reportingEdits(as act: EditActInFlight, _ body: () -> Void) -> Bool {
        let was = editActInFlight, count = reportedEditCount
        editActInFlight = act
        defer { editActInFlight = was }
        body()
        return reportedEditCount != count
    }

    /// **Where AppKit's undo step begins** (`textDidChange`, before the
    /// binding is set): the door's undo groups must be AppKit's, so that an
    /// undo replaces exactly the patch one group made. Read, not predicted:
    /// a delivery starts a group when the undo manager opened a top-level
    /// group since the last delivery (`undoGroupsOpened`), or when no
    /// delivery came before it on this buffer. An empty group, or one a
    /// foreign registration opened, is an extra boundary, which only makes
    /// an undo fall back; a missed one can choose wrongly
    /// (`ParagraphEditIdentity.Memory.noteUndoGroupBoundary`). An undo or
    /// redo closes its group by itself.
    ///
    /// The typing run is the door's burst (b4: words typed in it give way
    /// to the paragraph's own at a split): typing that does not start where
    /// the last typing delivery ended starts one, anything but typing ends
    /// it, and an undo or redo ends it by itself.
    private func settleEditDelivery(in textView: NSTextView) {
        guard let delivery = editDeliveryInFlight else { return }
        editDeliveryInFlight = nil
        let opened = undoGroupsOpened
        undoGroupsOpened = 0
        let lastEnd = lastDeliveredEditEnd, wasTyping = lastDeliveryWasTyping
        lastDeliveredEditEnd = delivery.end
        lastDeliveryWasTyping = delivery.allTyping && !delivery.undoOrRedo
        guard !delivery.undoOrRedo else { return }
        if opened > 0 || lastEnd == nil { tellTheDoor(.undoGroupBoundary) }
        if delivery.allTyping {
            let continues = wasTyping && lastEnd.map {
                delivery.firstRange.location == $0 || NSMaxRange(delivery.firstRange) == $0
            } == true
            if !continues { tellTheDoor(.typingRunStarted) }
        } else if wasTyping {
            tellTheDoor(.typingRunEnded)
        }
    }

    /// Counts the top-level groups the editor's undo manager opens
    /// (`undoGroupsOpened`), once the surface is wired.
    ///
    /// **App-wide, so the thread is asked first** (#174 R8): the manager to
    /// compare is resolved per group (the window's, or a translation's reading
    /// one), so `object:` cannot be pinned at registration, and every undo
    /// manager in the process posts here, on its own thread. The editor's is
    /// the main thread's, so a group opened anywhere else is not the editor's
    /// and returns before `assumeIsolated`, which would trap off the main
    /// thread. The identity check is the first thing under isolation.
    private func observeUndoGroupsIfWired() {
        guard onEditIdentityNote != nil, undoGroupObserver == nil else { return }
        undoGroupObserver = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidOpenUndoGroup, object: nil, queue: nil
        ) { [weak self] note in
            guard Thread.isMainThread, let manager = note.object as? UndoManager,
                  manager.groupingLevel == 1 else { return }
            MainActor.assumeIsolated {
                guard let self, let textView = self.textView,
                      manager === (self.undoManagerOverrideForTesting ?? textView.undoManager) else { return }
                self.undoGroupsOpened += 1
            }
        }
    }

    /// The buffer is replaced, or the view goes: edits reported that no
    /// delivery will carry are dropped, here and in the document.
    private func abandonEditDelivery() {
        if editDeliveryInFlight != nil { tellTheDoor(.undeliveredEditsAbandoned) }
        editDeliveryInFlight = nil
        lastDeliveredEditEnd = nil
        lastDeliveryWasTyping = false
        lastPostEditSelection = nil
        undoGroupsOpened = 0
    }

    /// The selection moved with no edit in flight: the caret left the
    /// place an edit left it, so an emptied line is no longer held.
    private func noteSelectionForEditIdentity(_ textView: NSTextView) {
        guard onEditIdentityNote != nil, editDeliveryInFlight == nil,
              let left = lastPostEditSelection, textView.selectedRange() != left else { return }
        lastPostEditSelection = nil
        tellTheDoor(.caretLeft)
    }

    /// Every verdict on a proposed edit: the membrane, then each transform
    /// that makes the edit itself (and refuses AppKit's).
    private func judgeEdit(_ textView: NSTextView, _ affectedCharRange: NSRange,
                           _ replacementString: String?) -> Bool {
        // Review posture (WF1): annotate-only read-only membrane. When review
        // mode is on, the manuscript text cannot be mutated through the editor.
        // This is the single choke point for every text mutation (typing, paste,
        // delete, drag-drop, smart-typography re-insert) because AppKit funnels
        // them all through shouldChangeTextIn. Selection / scroll / copy do NOT
        // pass through here, so they keep working. Returning false here also
        // stops the smart-typography path below from running its insertText, so
        // no mutation leaks. Placed at the very top, before the existing guard.
        guard EditorEditPolicy.allowsTextMutation(
            isReviewMode: isReviewMode, lockEditing: lockEditing,
            isReadingTranslation: isReadingTranslation, isInReadThrough: isInReadThrough) else {
            return false
        }
        guard let replacementString,
              !isApplyingExternalUpdate else { return true }
        // The figure-line separation's own edit, already judged: make it as it is.
        if isApplyingFigureSeparation { return true }

        // The completion trigger (plan 3b Task 2): what this edit is — a typed
        // character, a deletion, or anything else — read by `textDidChange`.
        noteEditForCompletion(in: textView, replacing: affectedCharRange, with: replacementString)

        // Remember the pre-burst text on the first edit of a new typing burst
        // (no settle pending) so `performDeferredRestyle` can character-diff it
        // against the post-burst text and window the restyle to just the changed
        // paragraph(s). Captured here — before the edit lands — because this is
        // the one choke point that still sees the pre-edit string.
        if deferredRestyleTask == nil, burstBaselineText == nil {
            burstBaselineText = textView.string
        }

        // Smart typography handling.
        // `transform` returns the substitute glyph AND the full replacement range
        // (including any preceding ASCII run to consume). The coordinator uses
        // the range directly — it never back-computes how many chars to eat.
        if let result = mode.smartTypographyTransform(
            currentText: textView.string,
            replacementRange: affectedCharRange,
            replacement: replacementString,
            settings: typography
        ) {
            textView.insertText(result.substitute, replacementRange: result.range)
            return false
        }
        // A figure line keeps its own paragraph: an edit that would glue text
        // to one is made with the break inside it, as one undo step (the
        // smart-typography shape above), or refused with the caret moved.
        if keepsFigureLinesApart(in: textView, replacing: affectedCharRange, with: replacementString) {
            return false
        }
        return true
    }

    /// Applies `FigureLineSeparation` to this edit; true when it was made
    /// (or refused) here instead. Prose only; never during a command's own
    /// edit (an inline insert asks itself, `applyCommandEdit`), an undo or
    /// redo (which restores a text that was), or while an input method
    /// composes — its commit is judged instead (`compositionDidCommit`).
    private func keepsFigureLinesApart(in textView: NSTextView, replacing range: NSRange,
                                       with replacement: String) -> Bool {
        guard !(mode is ScreenplayMode), !isApplyingCommandEdit,
              !textView.hasMarkedText(),
              textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true,
              let decision = FigureLineSeparation.decide(text: textView.string as NSString, range: range,
                                                         replacement: replacement)
        else { return false }
        switch decision {
        case .replace(let range, let replacement, let caret):
            applyFigureSeparation(in: textView, replacing: range, with: replacement, caret: caret)
        case .refuse(let caret):
            // A held key's repeats stay put: the first press moved the caret
            // already, and moving it again would delete what is there.
            if let caret, !isKeyRepeat() { textView.setSelectedRange(NSRange(location: caret, length: 0)) }
        }
        return true
    }

    /// Makes the separated edit as ONE change, the caret placed BEFORE
    /// `didChangeText`, so everything `textDidChange` tells — the post-edit
    /// cursor, the completion trigger, the scroll and typewriter — reads the
    /// final caret (whole-branch review M3). It joins the event's undo group:
    /// one ⌘Z takes back the keystroke and the break.
    private func applyFigureSeparation(in textView: NSTextView, replacing range: NSRange,
                                       with replacement: String, caret: Int) {
        guard let storage = textView.textStorage else { return }
        isApplyingFigureSeparation = true
        defer { isApplyingFigureSeparation = false }
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        let selection = NSRange(location: min(caret, storage.length), length: 0)
        textView.setSelectedRange(selection)
        textView.didChangeText()
        textView.scrollRangeToVisible(selection)
    }

    /// An input method's composition committed `committed` (a dead key's é,
    /// a held key's accent, a CJK commit): judged now as the insert it is,
    /// in the same event as the commit so one ⌘Z takes back both (whole-branch
    /// review I1). Called by `MaughamTextView.insertText` after the commit.
    func compositionDidCommit(in textView: NSTextView, at committed: NSRange) {
        guard !(mode is ScreenplayMode), !isApplyingCommandEdit, !isApplyingFigureSeparation,
              !textView.hasMarkedText(), textView.isEditable,
              EditorEditPolicy.allowsTextMutation(isReviewMode: isReviewMode, lockEditing: lockEditing,
                                                  isReadingTranslation: isReadingTranslation,
                                                  isInReadThrough: isInReadThrough),
              textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true
        else { return }
        let text = textView.string as NSString
        guard committed.location != NSNotFound, NSMaxRange(committed) <= text.length, committed.length > 0
        else { return }
        let string = text.substring(with: committed)
        let before = text.replacingCharacters(in: committed, with: "") as NSString
        guard case .replace(_, let replacement, let caret)? = FigureLineSeparation.decide(
            text: before, range: NSRange(location: committed.location, length: 0), replacement: string)
        else { return }
        applyFigureSeparation(in: textView, replacing: committed, with: replacement, caret: caret)
    }

    func textView(_ textView: NSTextView,
                  doCommandBy commandSelector: Selector) -> Bool {
        // The completion list's keys come first (plan 3b Task 2): with it open,
        // Tab and Return accept even in a table cell; closed, they fall through
        // to the arms below untouched. `complete:` is swallowed in prose.
        if handleCompletionCommand(commandSelector, in: textView) { return true }
        // Prose: Tab, Shift-Tab and Return move through and grow a table when
        // the caret is in one; anywhere else they fall through to AppKit.
        guard mode is ScreenplayMode else {
            // Return inside a table figure's line expands its grid (R7c-3).
            if handleFigureGridCommand(commandSelector, in: textView) { return true }
            return handleTableCommand(commandSelector, in: textView)
        }

        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)):
            cycleElementForward(in: textView)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            cycleElementBackward(in: textView)
            return true
        default:
            return false
        }
    }

    func textDidChange(_ notification: Notification) {
        // A buffer holding a translated surface never reaches the binding,
        // whatever changed it (fix I1): the binding writes MANUSCRIPT text.
        guard let textView = notification.object as? NSTextView,
              !isApplyingExternalUpdate, !bufferHoldsTranslation else { return }
        if !isApplyingTabCycle {
            lastCycleTarget = nil
            lastCycleTargetLineRange = nil
        }
        // Capture the post-edit cursor position. retokenizeAndStyle mutates
        // storage attributes which can jostle NSTextView's selection (most
        // visibly after paste of a multi-char string). We restore the
        // captured range both synchronously (in case the move is in
        // retokenizeAndStyle) and on the next runloop tick (in case it's an
        // async layout-pass effect from storage.endEditing).
        // Skip the cursor-restore when a Tab cycle is in flight — the cycle
        // method sets the cursor explicitly AFTER didChangeText (e.g.,
        // inside the opening paren on Parenthetical wrap), and the restore
        // would clobber that intent. Capture the flag now since `defer` in
        // cycle() will reset it before the async block fires.
        let skipCursorRestore = isApplyingTabCycle
        let postEditSelection = textView.selectedRange()
        // NOTE: the typing fast path never paints the whole document on the
        // keystroke (prose defers to the burst-settle — `scheduleDeferredRestyle`;
        // screenplay paints live but windowed — `paintLiveWindowed`). With no
        // per-keystroke whole-range setAttributes there is no layout
        // invalidation to snap the scroll origin toward the top, so the old
        // capture-and-restore-the-origin workaround is gone from here — it was
        // actively fighting AppKit's own caret-following autoscroll (the
        // "recoil on the last line" + "caret runs off the bottom" bugs). The
        // settle paint is windowed too; only `performDeferredRestyle`'s
        // no-baseline fallback relayouts the whole document, and it guards the
        // origin itself (`Maugham/Editor/AREA.md`, Rules → "Restyle, scroll and
        // typewriter").
        // Notify the host of the post-edit caret position so Document's
        // V2 task-anchor alignment can read it inside the immediately-
        // following setFullText call. Must fire BEFORE binding-set so the
        // host has a chance to stash the value on the Document.
        onPostEditCursor?(postEditSelection.location)
        // The identity door hears where AppKit's undo step begins before the
        // delivery its edits ride (`settleEditDelivery`).
        if onEditIdentityNote != nil {
            settleEditDelivery(in: textView)
            lastPostEditSelection = postEditSelection
        }
        // Nativize before handing the text to the Swift pipeline (setFullText
        // parse, word counting): NSString-backed strings pay per-character
        // objc dispatch on every scan — see the matching note in
        // retokenizeAndStyle. One O(N) copy per keystroke, 5–20× faster scans.
        var editedText = textView.string
        editedText.makeContiguousUTF8()
        binding.wrappedValue = editedText
        // Typing fast path: window the structural restyle to the
        // classification-changed region. All other restyle callers stay
        // whole-document. Thread the already-nativized `editedText` so the
        // keystroke nativizes exactly once (it is byte-identical to
        // textView.string here — same MainActor slice, no intervening edit).
        retokenizeAndStyle(windowedTyping: true, nativizedText: editedText)
        if !skipCursorRestore {
            // Sync restore covers paste-induced cursor jostle from
            // storage.endEditing() — that happens during retokenizeAndStyle
            // synchronously, so the cursor is at its final position by the
            // time we check here. Any earlier async restore was racy under
            // rapid typing: queued main.async blocks vs queued key events
            // don't have guaranteed order on the next runloop tick, so the
            // restore could fire BEFORE the next textDidChange and force
            // the cursor back into the middle of a word the user just typed
            // forward through. The sync check below is sufficient for the
            // jostle case and has no race because it runs on the same
            // dispatch as the keystroke that triggered it.
            if textView.selectedRange() != postEditSelection {
                textView.setSelectedRange(postEditSelection)
                textView.scrollRangeToVisible(postEditSelection)
            }
        }
        if typewriterScroll {
            scrollSelectionToVerticalCenter(in: textView)
        }
        // Typewriter off: rely on AppKit's native caret-following autoscroll.
        // The deferred settle paint preserves the scroll origin itself.
        // Text edits shift every absolute mark position; recompute + redraw the
        // crafted-render overlays. (In review posture text is read-only, so this
        // is a no-op there; it keeps the cache honest on the rare edit path.)
        if isReviewMode {
            recomputeReviewMarks()
            refreshReviewOverlays()
        }
        // The selection changes AppKit posted inside the edit were read
        // against stale tokens and ignored (`noteSelectionForTableTidy`); read
        // the caret's table once more now the tokens describe this text.
        noteSelectionForTableTidy(in: textView)
        // The completion list (plan 3b Task 2), with fresh tokens and the
        // caret final: open on a typed trigger, follow, or close.
        completionTextDidChange(in: textView)
    }

    /// One observer per attach on the storage's `didProcessEditing`, which
    /// `NSTextStorage` posts for every character edit, whoever makes it, BEFORE
    /// its layout managers (and so the text view's selection) hear of it.
    private func observeStorageEdits(of textView: NSTextView) {
        if let token = storageEditObserver { NotificationCenter.default.removeObserver(token) }
        storageEditObserver = nil
        guard let storage = textView.textStorage else { return }
        storageEditObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
        ) { [weak self] note in
            guard let storage = note.object as? NSTextStorage,
                  storage.editedMask.contains(.editedCharacters) else { return }
            let range = storage.editedRange, delta = storage.changeInLength
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tokensDescribeAnEarlierText = true
                if !self.unfadedFigureSyntax.isEmpty { self.unfadedFigureSyntaxIsStale = true }
                self.tableTidy.noteEdit(editedRange: range, changeInLength: delta)
                self.figureGrid?.noteEdit(editedRange: range, changeInLength: delta)
                self.marginNoteEdit(editedRange: range, changeInLength: delta)
            }
        }
    }

    /// Continuous spell checking marks words only, never the markup the
    /// tokenizer recognised: a figure line's `![`/`](path)`, a `{#…}` label,
    /// a citation, cross-reference or footnote marker, a link's URL and other
    /// syntax punctuation, inline code, a task anchor, a table's pipes — and,
    /// in prose, a line inside a ``` fence. A caption, a link's text and
    /// every other word stay checked. Only the spelling bit is refused: a
    /// grammar mark stays, and clearing a mark (`0`) is never refused. While
    /// `lastTokens` describe an earlier text nothing is refused (the next
    /// check after the retokenize decides), so a stale token never hides a
    /// real misspelling.
    func textView(_ textView: NSTextView, shouldSetSpellingState value: Int,
                  range affectedCharRange: NSRange) -> Int {
        let spelling = NSAttributedString.SpellingState.spelling.rawValue
        guard value & spelling != 0, affectedCharRange.length > 0,
              !tokensDescribeAnEarlierText else { return value }
        if Self.intersectsAny(affectedCharRange, sorted: spellingExemptRanges) {
            return value & ~spelling
        }
        guard !(mode is ScreenplayMode) else { return value }
        let text = textView.string as NSString
        if textHasFenceCache == nil { textHasFenceCache = text.range(of: "```").location != NSNotFound }
        if textHasFenceCache == true, Self.isInFencedCode(affectedCharRange.location, in: text) {
            return value & ~spelling
        }
        return value
    }

    /// The token kinds that are markup, not words, to the spelling checker.
    static func isSpellingExempt(_ kind: Token.Kind) -> Bool {
        switch kind {
        case .figureSyntax, .attributeBlock, .citation, .crossReference,
             .footnoteReference, .footnoteLabel, .code, .syntaxPunctuation,
             .invisibleAnchor, .tableSyntax:
            return true
        default:
            return false
        }
    }

    /// `ranges` sorted by location with overlapping or touching ranges merged.
    static func mergedSorted(_ ranges: [NSRange]) -> [NSRange] {
        var out: [NSRange] = []
        for r in ranges.sorted(by: { $0.location < $1.location }) where r.length > 0 {
            if let last = out.last, r.location <= NSMaxRange(last) {
                out[out.count - 1].length = max(NSMaxRange(last), NSMaxRange(r)) - last.location
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Whether `range` shares a character with any of `sorted` (sorted,
    /// disjoint), by binary search.
    static func intersectsAny(_ range: NSRange, sorted: [NSRange]) -> Bool {
        var lo = 0, hi = sorted.count
        while lo < hi {   // the first range ending after `range` starts
            let mid = (lo + hi) / 2
            if NSMaxRange(sorted[mid]) <= range.location { lo = mid + 1 } else { hi = mid }
        }
        return lo < sorted.count && sorted[lo].location < NSMaxRange(range)
    }

    /// Whether the line holding `location` is inside a ``` fence (the fence
    /// lines included). `FigureLineSeparation.isInCode` counts the fences; an
    /// indented line it also calls code is prose here (a writer's indented
    /// paragraph is no code block to the shared parser), so it is not asked.
    static func isInFencedCode(_ location: Int, in text: NSString) -> Bool {
        guard location <= text.length else { return false }
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                          for: NSRange(location: location, length: 0))
        let first = start < contentsEnd ? text.character(at: start) : 0
        if first == 0x20 || first == 0x09 {
            let line = text.substring(with: NSRange(location: start, length: contentsEnd - start))
            if line.hasPrefix("    ") || line.hasPrefix("\t") { return false }
        }
        return FigureLineSeparation.isInCode(lineAt: location, in: text)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView,
              !isApplyingExternalUpdate else { return }
        // A text view `makeNSView` built but `attach(to:)` has not yet taken:
        // its default selection is not the writer's.
        if let attached = self.textView, attached !== textView { return }
        noteSelectionForEditIdentity(textView)
        // Clear lastCycleTarget when cursor moves to a different line.
        if let lineRange = lastCycleTargetLineRange {
            let cursor = textView.selectedRange().location
            if cursor < lineRange.location || cursor > NSMaxRange(lineRange) {
                lastCycleTarget = nil
                lastCycleTargetLineRange = nil
            }
        }
        if typewriterScroll && !isReviewMode {
            scrollSelectionToVerticalCenter(in: textView)
        }
        // Cursor-only selection changes (arrow keys, click) don't go through
        // retokenizeAndStyle. Re-dim here (no-op in review posture).
        applyFocusDim(in: textView)
        // The caption bar: the caret's figure line shows its syntax, on
        // temporaries over at most two lines — no storage edit, no re-layout.
        refreshFigureSyntaxUnfade()
        // The host hears the SOURCE caret (fix 2, N6): over a translation the
        // surface's caret is told as the same paragraph's place, read against
        // the ranges of the text the view holds.
        if let told = sourceLocation(forSurface: textView.selectedRange().location) {
            lastToldSourceCaret = told
            onCursorChanged?(told)
        }
        onElementChanged?(currentElementAbbreviation(in: textView))
        // One-way drive of the floating selection toolbar (review posture only).
        // No write-back into SwiftUI state.
        updateSelectionToolbar(in: textView)
        // A caret that leaves a table schedules its tidy for the next runloop.
        noteSelectionForTableTidy(in: textView)
        // An open completion list follows a caret inside its trigger, and
        // closes on one that leaves it.
        completionSelectionDidChange(in: textView)
        // A caret leaving an expanded grid's line folds it, as a navigation.
        figureGridSelectionDidChange(in: textView)
    }

    /// AppKit's own completion (`complete:`, which F5 or a direct call reaches) is never
    /// offered in prose: the completion list is the editor's (plan 3b Task 2).
    func textView(_ textView: NSTextView, completions words: [String],
                  forPartialWordRange charRange: NSRange,
                  indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
        mode is ScreenplayMode ? words : []
    }

}
