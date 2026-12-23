import SwiftUI
import MaughamCore
import AppKit

/// **What the editor tells the identity door beside its edits** (recorded,
/// not guessed, plan 1 Task 4): the facts a range does not carry, for
/// `Document.noteEditIdentity`, which hands each to the door's memory.
enum EditIdentityNote: Equatable {
    /// The next delivery starts a new undo step in AppKit's undo manager.
    case undoGroupBoundary
    /// The next delivery begins a typing run: the door's burst carries on
    /// if one runs over this text, else starts (`Memory.noteTypingResumed`).
    case typingRunStarted
    /// The next delivery is not typing: the run is over. The door's burst
    /// outlives it (what was typed stays typed).
    case typingRunEnded
    /// The caret moved away from where the last edit left it.
    case caretLeft
    /// An edit this view committed but cannot describe (a drag from this
    /// view dropped in it): the delivery must fall back.
    case unreportableEdit
    /// Edits were reported that no delivery will carry (the buffer was
    /// replaced, or the view went, mid-composition).
    case undeliveredEditsAbandoned
}

/// **Which editor view a report to the identity door comes from**: one per
/// `EditorCoordinator`, for as long as it lives, never reused. The door keeps
/// undo, redo, burst and held-line memory for one view's stack only, and
/// forgets it when another view reports (`Document.noteEditIdentity`); a
/// cut marker may cross views, an undo record may not.
struct EditIdentityReporter: Equatable {
    private let id = UUID()
}

/// **The act a paste, cut or drop gives the edits it makes** (the text
/// view sets it around AppKit's call: `EditorCoordinator.reportingEdits`).
enum EditActInFlight: Equatable {
    /// A paste, and the cut marker its pasteboard carried, if any.
    case paste(token: String?)
    /// A cut, under the one-use marker it writes beside its text.
    case cut(token: String)
    /// A drop whose source is a view of the same document (this one, or
    /// another window's): a move AppKit makes as edits whose source range
    /// no delegate call carries.
    case unreportable
}

/// The pasteboard type a cut writes its one-use marker under, beside the
/// text (`MaughamTextView.cut(to:)`): a random token, never words. A paste
/// that finds one hands it to the door, whose memory knows which
/// paragraphs that cut took; from another app, or a copy, there is none.
enum CutMarker {
    static let pasteboardType = NSPasteboard.PasteboardType(BuildVariant.cutMarkerPasteboardType)
}

/// SwiftUI host for an NSTextView-backed editor surface, driven by a
/// WritingMode (ProseMode in 1b).
/// Concern-grouped packaging of every `EditorSurface` input EXCEPT the `text`
/// Binding. This is pure parameter packaging (hardening Task 2): each field keeps
/// its original name, type, and wiring — nothing about the binding contract or the
/// applyExternalText / undo-coherent machinery changes shape. The fragile data-plane
/// seam (`@Binding var text`, tripwires 2/3/6/7) stays a direct member of
/// `EditorSurface`; this struct carries the ~40 closures/values that used to be a
/// call-site init wall, so the host builds it in one dedicated function.
struct EditorSurfaceConfiguration {
    /// How the surface first renders — seeds `makeCoordinator` and drives the
    /// column-width / gutter reconciliation in make/updateNSView. Runtime
    /// appearance changes flow via `control` (ADR 0017); these are seed values.
    struct Presentation {
        var theme: Theme
        var typography: TypographySettings
        var mode: any WritingMode
        var typewriterScroll: Bool
        var sentenceFocus: Bool
        var paragraphFocus: Bool
        var showElementGutter: Bool = true
    }

    /// Coordinator → host callbacks plus the first-attach cursor seed.
    struct EditingCallbacks {
        /// Cursor location to restore on first attach (nil = leave at 0).
        var initialCursorLocation: Int? = nil
        /// Fired on every selection change with the new caret location.
        var onCursorChanged: ((Int) -> Void)? = nil
        /// Fired inside `textDidChange` just before the binding setter writes
        /// new text. Delivers the post-edit caret position so the host can
        /// thread it into Document's V2 task-anchor alignment.
        var onPostEditCursor: ((Int) -> Void)? = nil
        /// The identity door (recorded, not guessed): every edit the view
        /// committed, and the facts beside them, for the document's next
        /// delivery (`EditorCoordinator.onCommittedEdit`). The manuscript
        /// editor (`EditorHost`) and the statement editor
        /// (`StatementEditorHost`, whose essay is a verbatim prefix of its
        /// document's text, so its offsets are the document's) wire them.
        /// Each comes with the reporting view (`EditIdentityReporter`).
        var onCommittedEdit: ((CommittedEdit, EditIdentityReporter) -> Void)? = nil
        var onEditIdentityNote: ((EditIdentityNote, EditIdentityReporter) -> Void)? = nil
        /// The document those reports go to, so a drag between two views of
        /// it is known for the move it is (`MaughamTextView
        /// .performDragOperation`). Nil where the door is not wired.
        var editIdentityDocument: ObjectIdentifier? = nil
        /// The same, asked at each drop, for a surface whose document binds
        /// and rebinds under a mounted view (the statement editor); wins over
        /// `editIdentityDocument` where set.
        var editIdentityDocumentAtTheCall: (() -> ObjectIdentifier?)? = nil
        /// Fired when the cursor's screenplay element changes (or after retokenize).
        /// Delivers a gutter abbreviation ("CHAR", "SCENE", "DLG", etc.) or nil
        /// in prose mode. Omit at call sites that don't need element tracking.
        var onElementChanged: ((String?) -> Void)? = nil
        /// Fired with precomputed `EditorMetrics` on the coordinator's debounced
        /// trailing edge (typing) and immediately on attach / external replace.
        /// The consumer (ProjectWindow) does zero parsing — the page count comes
        /// from the keystroke's own parse. Omit at call sites without metrics.
        var onMetricsChanged: ((EditorMetrics) -> Void)? = nil
        /// Recovery spec §4: fired when the reader tries to type into a
        /// `readOnlyRecovery` surface — the host's cue to offer the next rung.
        var onTypingRefused: (() -> Void)? = nil
        /// Also answer a typed key refused by the membrane while the view
        /// stays editable (`EditorControl.lockEditing`) — a research note of
        /// a piece in read-through, whose line pulses as the text's does.
        /// True only for THAT reason: a share or posture lock gives no
        /// "Resume writing" line to point at. Re-wired on every update.
        var answersLockedTyping: Bool = false
    }

    /// Resolvers that map paragraphs / locations / links for click routing,
    /// image paste, checkbox toggling, and script-scope stamping.
    struct ParagraphProviders {
        /// Optional resolver for wiki-link titles. When set, ProseMode underlines
        /// `[[Title]]` tokens whose title matches a manuscript document.
        var wikiLinkResolver: ((String) -> Bool)? = nil
        /// Optional id-returning resolver used by mouseDown click routing.
        /// Returns the doc id if the title resolves, nil otherwise.
        var wikiLinkClickResolver: ((String) -> String?)? = nil
        /// Origin project id (`ProjectIdentifier.id(for:)`) stamped onto the
        /// coordinator's `.maughamScriptDidUpdate` posts so receivers scope them
        /// to their own window (Channel A). Passed by manuscript hosts
        /// (EditorHost); nil for research notes, which never post scripts.
        var scriptOriginProjectId: String? = nil
        /// The id of the document this surface shows — `EditorHost` alone
        /// passes it (a surface is keyed `.id(path)`, so it is fixed for the
        /// mount). The coordinator lands a pending place only on this
        /// document (`EditorControl.pendingPlace`); nil (a research note, a
        /// statement) lands none.
        var documentId: String? = nil
        /// When set, the text view's paste(_:) routes pasteboard images to this
        /// handler instead of pasting them as text. Used for research notes to
        /// save images to a sibling _assets/ folder and insert a Markdown ref.
        /// The handler returns the Markdown ref string; the text view inserts it
        /// at the current cursor position.
        var imagePasteHandler: ((NSImage) -> String?)? = nil
        /// Resolves a paragraph_id to its NSRange in the current displayText.
        /// Wired through to the coordinator's paragraphRangeProvider so that
        /// `.maughamNavigateToParagraph` notifications (fired by clicking an
        /// annotation row) scroll the textView to the right paragraph.
        var paragraphRangeProvider: ((String) -> NSRange?)? = nil
        /// Resolves a doc-wide UTF-16 location to (paragraphId, offset) within
        /// that paragraph. Used by the markdown-checkbox click path.
        var paragraphLocator: ((Int) -> (paragraphId: String, offsetWithinParagraph: Int)?)? = nil
        /// Invoked when the user clicks a checkbox bracket — markdown `- [ ]`
        /// or Fountain `[[todo:]]`. The host wires this to
        /// `Document.setParagraph(id:text:)` with the flipped bracket text,
        /// dispatching by `DocumentFormat` to `MarkdownCheckboxScanner.flipBracket`
        /// or `FountainBoneyardScanner.flipTodoDone`.
        var checkboxToggleHandler: ((String, Int, DocumentFormat) -> Void)? = nil
        /// Maps a doc-wide UTF-16 location to the containing paragraph's id + range.
        /// Wired to `Document.paragraphRange(at:)`. Used by the review toolbar to
        /// capture a paragraph-relative span anchor for the selection.
        var paragraphRangeAtLocation: ((Int) -> (id: String, range: NSRange)?)? = nil
        /// The labels the project's OTHER manuscript documents define — the one
        /// shared source for a command that mints a label (Insert Table's
        /// `tbl:`, Insert Figure's `fig:`). Asked per command, never per
        /// keystroke. Wired by `EditorHost`; nil elsewhere.
        var projectLabelsElsewhere: (() -> Set<ManuscriptLabel>)? = nil
        /// The window's cached reference index (plan 3b Task 1,
        /// `ReferenceIndexHost`): cheap, it returns the cached value. Its
        /// redraw trigger is `EditorControl.referenceIndexVersion`. Wired by
        /// `EditorHost`; nil elsewhere.
        var referenceIndex: (() -> ReferenceIndex)? = nil
        /// The tables and figures the book numbers before this document
        /// (report plan 7b Task 8, the caption bar's "Table 2."), off the
        /// cached index. Wired by `EditorHost`; nil elsewhere.
        var figureNumbersBefore: (() -> ReferenceIndex.NumbersBefore?)? = nil
        /// The project's profile, which colours a problem underline red or
        /// amber (plan 3b Task 6, `PublishProblem.isError`). Asked at each
        /// check, never per keystroke. Wired by `EditorHost`; nil elsewhere.
        var projectProfile: (() -> ProjectProfile?)? = nil
        /// Makes a picture an image figure of the document and returns the
        /// figure path relative to the document (plan 3a Task 6, report plan
        /// 6a Task 9, `FigureIngest.importImage`). With it set on a surface that answers
        /// the Insert menu, Insert Figure…, an image drop and an image paste
        /// make figures. Wired by `EditorHost`; nil elsewhere.
        var figureImporter: FigureIngest.Importer? = nil
        /// Makes a table figure in the document's piece — Insert ▸ Table's
        /// 3×3 header-row one, or Convert to Table Figure's from a pipe
        /// table — and answers its id and line path (report plan 7b Tasks 4–5,
        /// `FigureIngest.makeTableFigure`). With it set on a surface that
        /// answers the Insert menu, ⌘⇧T and ⌘⌥⇧T make table figures. Wired by
        /// `EditorHost`; nil elsewhere.
        var tableFigureMaker: FigureIngest.TableFigureMaker? = nil
        /// The figures Insert ▸ Existing Figure… offers (report plan 8b
        /// Task 3). Wired by `EditorHost`; nil elsewhere.
        var existingFigures: ((String) -> [ExistingFigurePicker.Entry])? = nil
        /// Whether a figure is parked in Research, asked at the choice.
        var existingFigureIsParked: ((String) async -> Bool)? = nil
        /// Where a command that could not finish is told (a sentence): a
        /// figure that could not be made.
        var commandFailureReporter: (@MainActor (String) -> Void)? = nil
        /// Resolves a figure path as written, from the document's own path, for
        /// the thumbnail drawn under each figure line (plan 3a Task 7,
        /// `FigureThumbnailOverlay`). Wired by `EditorHost`, together with a
        /// mode that reserves the thumbnails' space, and by
        /// `ResearchNoteEditor` for a note's pictures (`NotePictures`), with a
        /// mode that draws those; nil elsewhere.
        var figureImageResolver: FigureThumbnailStore.Resolve? = nil
        /// The cached card under a figure line, by its path as written
        /// (report plan 7a Task 4, `FigureCardCache`): memory only, so the
        /// styler asks it on both paints. Its re-layout trigger is
        /// `EditorControl.figureCardVersion`. Wired by `EditorHost`; nil
        /// elsewhere, where every figure line keeps the fixed room.
        var figureCardModel: ((String) -> FigureCardModel?)? = nil
        /// What a figure line's path names in the window's registry (report
        /// plan 7b Task 7, `FigureCardCache.status`), for the figure-line
        /// diagnostics: memory only, nil before the first fill. Wired by
        /// `EditorHost`; nil elsewhere, which skips the registry checks.
        var figureLineStatus: ((String) -> FigureLineResolution.Status?)? = nil
        /// The labels that name a parked figure (plan 9a I3,
        /// `FigureCardCache.parkedLabels`), so a reference to one is "in
        /// Research now". Wired by `EditorHost`; nil elsewhere.
        var parkedFigureLabels: (() -> Set<ManuscriptLabel>)? = nil
        /// Opens a table figure's grid in place (report plan 7c Task 6): the
        /// window's stores and the document's path. Wired by `EditorHost`;
        /// nil elsewhere, where a card never expands.
        var figureGridOpening: FigureGridOpening? = nil
    }

    /// Review-mode annotation authoring plus the resolvers the crafted render
    /// uses to place marks. (Interactive card *actions* live in `annotationActions`.)
    struct ReviewProviders {
        /// Invoked when the reviewer commits a Comment/Query/Suggest annotation
        /// from the selection toolbar. The trailing `String?` is the replacement
        /// text (Suggest only; nil for Comment/Query). Wired to
        /// `Document.addReviewerAnnotation(...)`.
        var createAnnotationHandler: ((AnnotationKind, String, SpanAnchor, String, String?) async -> Void)? = nil
        /// Resolves a paragraphId → its display text (for grapheme→UTF-16 of spans).
        var reviewParagraphTextProvider: ((String) -> String?)? = nil
        /// Resolves a paragraphId → its UTF-16 NSRange in the full display string.
        var reviewParagraphRangeProvider: ((String) -> NSRange?)? = nil
        /// Every paragraph's display range in one pass — View ▸ Margin's
        /// places (`Document.displayRanges`).
        var marginParagraphRangesProvider: (() -> [String: NSRange])? = nil
        /// Pulls the CURRENT open-annotation set on demand — used by the coordinator
        /// to resolve marks synchronously on review entry (first-toggle marks fix).
        var reviewAnnotationsProvider: (() -> [Annotation])? = nil
        /// The local reviewer's display name — gates Edit/Delete on the interactive
        /// margin card (`AnnotationOwnership.isOwn`). Pulled on demand.
        var reviewLocalAuthorName: (() -> String)? = nil
    }

    /// Interactive margin-card action handlers (Part 1). Each maps an annotation
    /// id (+ payload for reply/edit) to the matching `Document` mutation. Threaded
    /// ONE-WAY; wired in make/update like `createAnnotationHandler`.
    struct AnnotationActions {
        var reviewAcceptHandler: ((String) async -> Void)? = nil
        var reviewRejectHandler: ((String) async -> Void)? = nil
        var reviewStetHandler: ((String) async -> Void)? = nil
        var reviewArchiveHandler: ((String) async -> Void)? = nil
        var reviewReplyHandler: ((String, String) async -> Void)? = nil
        var reviewEditHandler: ((String, String, String?) async -> Void)? = nil
        var reviewWithdrawHandler: ((String) async -> Void)? = nil
    }

    var presentation: Presentation
    /// **The `text` this surface is handed is a translated surface** (shell p4
    /// Task 8 fix I1), not the manuscript — the host's own answer, from the
    /// same state its binding's `get` reads, so the membrane follows what the
    /// buffer holds rather than the control. False for every surface but a
    /// manuscript read in a language.
    var servesTranslatedSurface: Bool = false
    /// Control-plane model (ADR 0017). The coordinator observes this directly;
    /// it is the channel for posture/appearance/annotation changes, replacing
    /// the per-prop pushes in updateNSView. Threaded ONE-WAY from the owning
    /// view (ProjectWindow via EditorHost for manuscripts; ResearchNoteEditor
    /// for research notes). Required — all production call sites must pass a
    /// real, populated model.
    var control: EditorControl
    /// Recovery spec §4: when true, `makeNSView` sets the text view non-editable
    /// and wires its refusal signal to `callbacks.onTypingRefused`. Default false
    /// keeps every existing call site an editable surface unchanged.
    var readOnlyRecovery: Bool = false
    var callbacks: EditingCallbacks = .init()
    var paragraphProviders: ParagraphProviders = .init()
    var reviewProviders: ReviewProviders = .init()
    var annotationActions: AnnotationActions = .init()
    /// One-shot pull from the Document: was the pending displayText change
    /// produced by an undo-registered mutation (accept/revert)? Consumed ONLY
    /// when a buffer replace actually happens. TRIPWIRE-SENSITIVE (applyExternalText /
    /// _undoCoherentApplyPending) — packaged here 1:1; its shape and its
    /// consume-on-every-pass semantics in `updateNSView` are unchanged. See the
    /// tripwire discussion in EditorCoordinator.applyExternalText.
    var consumeUndoCoherentApplyFlag: (() -> Bool)? = nil
    /// Whether this surface is a SECOND editor alive in a window that already
    /// has one. False for every surface there has ever been; M1A's statement
    /// panes are the first true, and they sit in the right column beside the
    /// manuscript editor in the centre.
    ///
    /// Two things follow, and both are defects if left undone — see
    /// `StatementEditorMountTests`:
    ///
    /// - **It answers no window commands.** Every observer
    ///   `EditorCoordinator`'s init registers — the ⌘⌥⇧R review membrane, scene /
    ///   find-match / paragraph / annotation navigation, the translation
    ///   membrane — is about the manuscript, and all of them are gated at the
    ///   one funnel they share (`EditorCoordinator.respondsToWindowCommands`).
    /// - **It owns its undo stack.** Every text view in a window shares the
    ///   window's `UndoManager`, and `EditorCoordinator.detach()` calls
    ///   `removeAllActions()` on the one it can reach — so a second editor being
    ///   taken down (a pane switch) wiped the manuscript's ⌘Z history. Measured,
    ///   not reasoned: the test asserting it fails without
    ///   `MaughamTextView.usesPrivateUndoManager`.
    ///
    /// Fixed for the lifetime of a mount, so it is applied in
    /// `makeCoordinator`/`makeNSView` and nowhere else.
    var isSecondEditorInItsWindow: Bool = false
    /// A second editor's own manager, handed in by its host rather than made
    /// by the text view, so the host's other writers can register beside the
    /// typing (a statement's Adopt, Revoke, Edit ruling; shell plan 3 Task 5
    /// fix 3). Nil makes one. Ignored for a primary editor.
    var privateUndoManager: UndoManager? = nil
    /// Whether this surface answers the Insert menu (Table, Footnote, Figure…;
    /// plan 3a Task 4). **`EditorHost` is the one file that may set it**, and
    /// it says true only for a Markdown manuscript; a research note, a
    /// statement and a screenplay keep the default false, so an Insert
    /// command never writes report syntax into them even though they share
    /// `ProseMode` (`InsertCommandTests` counts the files that name it). Fixed
    /// for the lifetime of a mount: applied in `makeCoordinator` only.
    var answersInsertCommands: Bool = false
}

struct EditorSurface: NSViewRepresentable {
    @Binding var text: String
    /// Everything else that used to be an init parameter, grouped by concern so
    /// the host call site is a handful of labelled groups instead of a ~40-line
    /// wall (built in a dedicated `makeSurfaceConfiguration`, ProjectWindow pattern).
    var configuration: EditorSurfaceConfiguration

    func makeCoordinator() -> EditorCoordinator {
        let p = configuration.presentation
        let cb = configuration.callbacks
        let pp = configuration.paragraphProviders
        let rp = configuration.reviewProviders
        let coordinator = EditorCoordinator(
            text: $text, mode: p.mode,
            theme: p.theme, typography: p.typography,
            typewriterScroll: p.typewriterScroll,
            sentenceFocus: p.sentenceFocus,
            paragraphFocus: p.paragraphFocus,
            wikiLinkResolver: pp.wikiLinkResolver)
        coordinator.initialCursorLocation = cb.initialCursorLocation
        coordinator.onCursorChanged = cb.onCursorChanged
        coordinator.onPostEditCursor = cb.onPostEditCursor
        coordinator.onCommittedEdit = cb.onCommittedEdit
        coordinator.onEditIdentityNote = cb.onEditIdentityNote
        coordinator.editIdentityDocument = cb.editIdentityDocument
        coordinator.editIdentityDocumentAtTheCall = cb.editIdentityDocumentAtTheCall
        coordinator.onElementChanged = cb.onElementChanged
        coordinator.onMetricsChanged = cb.onMetricsChanged
        coordinator.wikiLinkResolverForClick = pp.wikiLinkClickResolver
        coordinator.imagePasteHandler = pp.imagePasteHandler
        coordinator.paragraphRangeProvider = pp.paragraphRangeProvider
        coordinator.paragraphLocator = pp.paragraphLocator
        coordinator.checkboxToggleHandler = pp.checkboxToggleHandler
        coordinator.paragraphRangeAtLocation = pp.paragraphRangeAtLocation
        coordinator.projectLabelsElsewhere = pp.projectLabelsElsewhere
        coordinator.referenceIndex = pp.referenceIndex
        coordinator.figureNumbersBefore = pp.figureNumbersBefore
        coordinator.projectProfile = pp.projectProfile
        coordinator.figureImporter = pp.figureImporter
        coordinator.tableFigureMaker = pp.tableFigureMaker
        coordinator.existingFigures = pp.existingFigures
        coordinator.existingFigureIsParked = pp.existingFigureIsParked
        coordinator.commandFailureReporter = pp.commandFailureReporter
        coordinator.figureImageResolver = pp.figureImageResolver
        coordinator.figureCardModel = pp.figureCardModel
        coordinator.figureLineStatus = pp.figureLineStatus
        coordinator.parkedFigureLabels = pp.parkedFigureLabels
        coordinator.figureGridOpening = pp.figureGridOpening
        coordinator.createAnnotationHandler = rp.createAnnotationHandler
        coordinator.reviewParagraphTextProvider = rp.reviewParagraphTextProvider
        coordinator.reviewParagraphRangeProvider = rp.reviewParagraphRangeProvider
        coordinator.marginParagraphRangesProvider = rp.marginParagraphRangesProvider
        coordinator.reviewAnnotationsProvider = rp.reviewAnnotationsProvider
        coordinator.scriptOriginProjectId = pp.scriptOriginProjectId
        coordinator.documentId = pp.documentId
        coordinator.respondsToWindowCommands = !configuration.isSecondEditorInItsWindow
        coordinator.answersInsertCommands = configuration.answersInsertCommands
        if configuration.answersInsertCommands { coordinator.registerReferencePickers() }
        assignReviewCardHandlers(to: coordinator)
        return coordinator
    }

    /// Thread the interactive-card handlers + local-author provider onto the
    /// coordinator. Shared by make/update so the wiring can't drift between them.
    private func assignReviewCardHandlers(to coordinator: EditorCoordinator) {
        let rp = configuration.reviewProviders
        let aa = configuration.annotationActions
        coordinator.reviewLocalAuthorName = rp.reviewLocalAuthorName
        coordinator.reviewAcceptHandler = aa.reviewAcceptHandler
        coordinator.reviewRejectHandler = aa.reviewRejectHandler
        coordinator.reviewStetHandler = aa.reviewStetHandler
        coordinator.reviewArchiveHandler = aa.reviewArchiveHandler
        coordinator.reviewReplyHandler = aa.reviewReplyHandler
        coordinator.reviewEditHandler = aa.reviewEditHandler
        coordinator.reviewWithdrawHandler = aa.reviewWithdrawHandler
    }

    func makeNSView(context: Context) -> NSScrollView {
        let mode = configuration.presentation.mode
        let columnWidth = mode.textColumnWidth(
            typography: configuration.presentation.typography)

        let textView = MaughamTextView()
        // BEFORE anything that could register an undo action (or read the undo
        // manager): a second editor in the window keeps its own stack rather
        // than sharing — and clearing — the manuscript's. See
        // `EditorSurfaceConfiguration.isSecondEditorInItsWindow`.
        textView.usesPrivateUndoManager = configuration.isSecondEditorInItsWindow
        if configuration.isSecondEditorInItsWindow, let manager = configuration.privateUndoManager {
            textView.privateUndoManager = manager
            (manager as? EditorTypingUndoManager)?.textView = textView
        }
        // Pin the editor to TextKit 1. On recent macOS a fresh NSTextView is
        // TextKit 2, whose caret is a private `NSTextInsertionIndicator` we can't
        // resize — so the empty-line caret renders at the full line-fragment
        // height (glyph + the ~12pt line spacing) and "shrinks" when you type.
        // Touching `layoutManager` permanently downgrades the view to TextKit 1,
        // where `MaughamTextView.drawInsertionPoint` can clamp the caret. This
        // also makes prose consistent with screenplay/review/typewriter, which
        // already run TK1 (the gutter/overlays touch `layoutManager`) — and the
        // typing-perf work was tuned against that TK1 screenplay path. Do NOT
        // remove this line: it reads as unused but it is what selects the engine.
        _ = textView.layoutManager
        textView.columnWidth = columnWidth
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.isEditable = !configuration.readOnlyRecovery
        textView.onTypingRefusedWhileReadOnly = configuration.callbacks.onTypingRefused
        textView.answersLockedTyping = configuration.callbacks.answersLockedTyping
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        // Inline prediction rewrites text behind the scenes via marked-text
        // ranges. It races with our paragraph-anchor parsing and produces
        // "deleted text after cursor" symptoms when the user edits in a way
        // that contradicts a pending prediction — AppKit reverts the user's
        // edit, then we replay our shorter displayText through
        // applyExternalText and wipe the full content. Turn it off; focused-
        // writing users want their own words, not an OS-suggested completion.
        // (Was wrapped in `if #available(macOS 14.0, *)` until the deployment
        // target became macOS 26 on 2026-08-04 — the check was always true.)
        textView.inlinePredictionType = .no
        textView.delegate = context.coordinator
        textView.string = text
        // Let the text view fill the scroll view's width; centering happens
        // via textContainerInset, recomputed on every resize.
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: 24)

        if let container = textView.textContainer {
            container.widthTracksTextView = false
            container.size = NSSize(width: columnWidth,
                                    height: .greatestFiniteMagnitude)
        }

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        // Install the floating selection toolbar. It is added directly to the
        // NSScrollView (NOT to documentView and NOT to contentView), so it
        // floats above the scrolled text and is NOT clipped by the content clip
        // view — the standard place for a scroll-view accessory overlay. The
        // coordinator positions it in this parent's coordinate space via
        // `textView.convert(_:to:)` and only un-hides it while review posture is
        // on (see EditorCoordinator.updateSelectionToolbar).
        //
        // This MUST be assigned BEFORE `attach(to:)`, which wires
        // `selectionToolbar?.onAction`. If the toolbar is nil at attach time the
        // optional-chain no-ops and the entire Comment/Query/Suggest authoring
        // flow goes dead (clicking a toolbar button hits nothing). The toolbar
        // depends only on the already-created scrollView, not on anything attach
        // sets up, so this ordering is safe.
        let toolbar = SelectionToolbarView(frame: .zero)
        toolbar.isHidden = true
        toolbar.translatesAutoresizingMaskIntoConstraints = true
        scrollView.addSubview(toolbar)
        context.coordinator.selectionToolbar = toolbar

        // The completion list (plan 3b Task 2): a scroll-view subview like the
        // toolbar, added after it so it sits above the toolbar and above every
        // text-view overlay (thumbnails, labels). Hidden until a trigger opens it.
        let completionList = CompletionListView(frame: .zero)
        completionList.isHidden = true
        completionList.translatesAutoresizingMaskIntoConstraints = true
        scrollView.addSubview(completionList)
        context.coordinator.completionList = completionList

        // A document mounted already read in a language (the language carried
        // to it): its buffer holds the translation from the first frame, so
        // the refusal holds from the first frame too (fix I1) — and the fact
        // is set BEFORE `attach`, whose first parse must already know it
        // (fix 2, N2: no translated script, translation-only counts).
        context.coordinator.readOnlyRecovery = configuration.readOnlyRecovery
        Self.mount(context.coordinator, on: textView,
                   servesTranslation: configuration.servesTranslatedSurface,
                   control: configuration.control)
        // Hand the control-plane model to the coordinator. It observes the model
        // from here on; the per-prop pushes below remain during the parallel
        // migration (ADR 0017) and are removed in later tasks.
        context.coordinator.observeControl(configuration.control)
        // A document has just loaded into this editor (the surface is keyed
        // `.id(path)`, so this is its first text): the window learns which,
        // and a place it was asked to go to before the editor had it lands
        // now, or is dropped (`EditorControl.pendingPlace`, shell p1 Task 4b).
        context.coordinator.documentDidMount(control: configuration.control)
        textView.coordinator = context.coordinator
        if mode is ScreenplayMode && configuration.presentation.showElementGutter {
            textView.installGutter(coordinator: context.coordinator)
        }

        // Guard the wiring above: `attach` sets `selectionToolbar?.onAction`,
        // so the toolbar MUST already be assigned (it is, four lines up). If
        // this ever regresses to a nil toolbar at attach time the whole
        // Comment/Query/Suggest authoring flow goes dead. This path can't be
        // driven from a unit test (NSViewRepresentable.Context is unsynthesizable);
        // the coordinator-side contract is covered by a test, this is the
        // production-path backstop. (Smoke-only otherwise.)
        #if DEBUG
        assert(context.coordinator.selectionToolbar?.onAction != nil,
               "selection toolbar onAction must be wired after makeNSView")
        #endif

        // The open annotation set is no longer seeded here: it flows through the
        // control model (ADR 0017), applied by `observeControl`/`applyControl`
        // above. A fresh-launch-straight-into-review still shows existing marks
        // because `setReviewMode`'s on-entry `reviewAnnotationsProvider` pull
        // resolves the real set synchronously (Bug A), independent of the model.

        return scrollView
    }

    /// **The mount's order** (fix 2, N2): the buffer's facts first — a
    /// translation, and read-through of the document the coordinator holds
    /// (asked of its own `documentId`), so a piece in read-through refuses
    /// from its first frame — then `attach`, whose first parse, metrics and
    /// caret restore read them.
    @MainActor
    static func mount(_ coordinator: EditorCoordinator, on textView: NSTextView,
                      servesTranslation: Bool, control: EditorControl) {
        if servesTranslation {
            coordinator.setBufferHoldsTranslation(true, in: textView, control: control)
        }
        coordinator.setReadThrough(
            ReadThrough.isOn(coordinator.documentId, in: control.readThroughDocIds), in: textView)
        // A view made again on this coordinator takes the facts it already holds.
        coordinator.refreshEditability(in: textView)
        coordinator.attach(to: textView)
    }

    /// Teardown hook — SwiftUI calls this when the representable leaves the view
    /// tree (piece flip via `.id(path)`, and window close when SwiftUI releases
    /// the scene). Break the coordinator↔text-view graph and cancel its async
    /// work so a coordinator SwiftUI has not yet released holds nothing heavy and
    /// does no work. See `EditorCoordinator.detach()` for why the leak is scene
    /// retention rather than an ARC cycle.
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: EditorCoordinator) {
        MainActor.assumeIsolated {
            // A view SwiftUI discarded after making another on this coordinator
            // (`attach(to:)`) tears down only itself.
            guard coordinator.textView == nil || coordinator.textView === scrollView.documentView else { return }
            coordinator.detach()
        }
    }

    /// Reconcile the text buffer for one layout pass: flip the mutation membrane
    /// to reflect the current control value, then swap the buffer if it drifted.
    ///
    /// Extracted from `updateNSView` so the ORDERING is unit-testable without a
    /// synthesizable `NSViewRepresentable.Context` (the closest real-wiring test
    /// the entry/exit race admits — `ReadingTranslationPostureTests` hand-pumps
    /// this against the real coordinator).
    ///
    /// Why the membrane flip lives HERE, strictly before the buffer swap: entering
    /// reading a translation changes `control.translationLanguage`, which drives TWO
    /// independent reactions with no ordering guarantee — (1) the coordinator's
    /// `withObservationTracking` re-arm (`applyControl → setReadingTranslation`),
    /// which applies on a LATER main-actor turn, and (2) SwiftUI's
    /// `.onChange → translatedSurfaceText → render → updateNSView`, which swaps the
    /// translated text into the buffer via `applyExternalText`. If (2) wins,
    /// translated text is briefly EDITABLE (membrane still off) and a keystroke
    /// lands in the op log as manuscript text. Flipping the membrane synchronously
    /// here, in the same pass as the swap, closes that window; the async re-arm
    /// stays for genuinely out-of-band control changes (ADR 0017's purpose).
    ///
    /// `setReadingTranslation` is a cheap no-op-guarded stored-property flip, so it
    /// is safe on every pass — this does NOT re-introduce the per-keystroke control
    /// bookkeeping ADR 0017 removed (that was the full appearance/posture/focus
    /// compare set; only the translation membrane flag is touched here).
    @MainActor
    static func reconcileTextBuffer(
        textView: NSTextView,
        coordinator: EditorCoordinator,
        translationLanguage: String?,
        text: String,
        undoCoherentApply: Bool,
        textIsTranslation: Bool? = nil
    ) {
        // Membrane BEFORE swap — see the doc-comment above.
        let translationMembraneChanged =
            coordinator.setReadingTranslation(translationLanguage != nil)
        // **What the buffer holds decides, not the control** (fix I1): a
        // translated surface is refused before it goes in, and the refusal
        // lifts only once the source has landed (`sourceLanded`) — never on
        // the pass where the language has cleared but the binding still
        // serves the translation.
        let servesTranslation = textIsTranslation ?? (translationLanguage != nil)
        // The reader's place, read off the text the view holds NOW — before
        // the flag below changes what describes it (fix round (c)).
        let involvesTranslation = servesTranslation || coordinator.bufferHoldsTranslation
        let place = involvesTranslation && textView.string != text ? coordinator.readingPlace() : nil
        if servesTranslation { coordinator.setBufferHoldsTranslation(true) }
        guard textView.string != text else {
            if !servesTranslation { coordinator.sourceLanded(text) }
            return
        }
        // The undo stack may be preserved ONLY for an ordinary in-place
        // accept/revert replace on the SOURCE manuscript. Any translation-review
        // buffer replace must drop it: the translated buffer is a different text,
        // and carrying the source's native undo actions across the swap re-opens
        // the ⌘Z EXC_BAD_ACCESS class (EditorUndoStackClearTests). That covers
        // two cases the membrane-changed check alone misses — not just the
        // entry/exit TRANSITION (`translationMembraneChanged`), but also an
        // IN-MODE translated-content refresh (already reading a translation, the
        // membrane doesn't flip this pass) where an unrelated accept/revert
        // one-shot flag set in the same pass would otherwise retain a stale undo
        // action across the replace. Gating on `translationLanguage == nil` (the
        // editor is showing the source manuscript) forces the clear in both.
        let preserveUndoStack = undoCoherentApply && translationLanguage == nil
            && !translationMembraneChanged && !coordinator.bufferHoldsTranslation
        coordinator.applyExternalText(text, preserveUndoStack: preserveUndoStack)
        if !servesTranslation { coordinator.sourceLanded(text) }
        // The same paragraph, the same distance in, at the same height —
        // across a change of language, the source-under setting, or a
        // refresh of the surface (fix round (c), I4).
        if let place { coordinator.restore(place) }
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MaughamTextView else { return }
        // SwiftUI's NSViewRepresentable doesn't always propagate scroll-view
        // size changes through AppKit autoresizing the way a pure-AppKit
        // window would. Force-track the content width here so MaughamTextView's
        // setFrameSize override fires and recenters the column gutters on
        // every layout pass.
        // Wiring: whether a membrane-refused key is answered follows the
        // host's current reason (a research note's read-through, not its share).
        textView.answersLockedTyping = configuration.callbacks.answersLockedTyping
        let targetWidth = scrollView.contentSize.width
        if targetWidth > 0, abs(textView.frame.width - targetWidth) > 0.5 {
            textView.frame.size.width = targetWidth
        }
        // Consume the Document's one-shot undo-coherent flag on EVERY pass, not
        // only when a replace occurs: the setter (accept/revert) changes
        // displayText in the same MainActor turn, so the consuming pass IS the
        // replacing pass in the legitimate flow — but a mutation that happens to
        // leave displayText byte-identical (no-op accept) must still discharge
        // the flag, or it would wrongly mark the NEXT unrelated replace as
        // undo-coherent and skip the stale-undo-stack clear (the ⌘Z crash class).
        let undoCoherentApply = configuration.consumeUndoCoherentApplyFlag?() ?? false
        Self.reconcileTextBuffer(
            textView: textView,
            coordinator: context.coordinator,
            translationLanguage: configuration.control.translationLanguage,
            text: text,
            undoCoherentApply: undoCoherentApply,
            textIsTranslation: configuration.servesTranslatedSurface)
        let p = configuration.presentation
        let pp = configuration.paragraphProviders
        let rp = configuration.reviewProviders
        // Appearance itself flows via EditorControl (ADR 0017); only the
        // text-container width remains a layout concern handled here.
        let columnWidth = p.mode.textColumnWidth(typography: p.typography)
        if abs(textView.columnWidth - columnWidth) > 0.5 {
            textView.columnWidth = columnWidth
            textView.textContainer?.size = NSSize(
                width: columnWidth, height: .greatestFiniteMagnitude)
        }
        // Mode-change reconciliation for gutter.
        let needsGutter = (p.mode is ScreenplayMode) && p.showElementGutter
        if needsGutter && textView.gutterView == nil {
            textView.installGutter(coordinator: context.coordinator)
        } else if !needsGutter && textView.gutterView != nil {
            textView.removeGutter()
        }
        context.coordinator.imagePasteHandler = pp.imagePasteHandler
        context.coordinator.paragraphRangeProvider = pp.paragraphRangeProvider
        context.coordinator.paragraphLocator = pp.paragraphLocator
        context.coordinator.checkboxToggleHandler = pp.checkboxToggleHandler
        context.coordinator.paragraphRangeAtLocation = pp.paragraphRangeAtLocation
        context.coordinator.projectLabelsElsewhere = pp.projectLabelsElsewhere
        context.coordinator.referenceIndex = pp.referenceIndex
        context.coordinator.figureNumbersBefore = pp.figureNumbersBefore
        context.coordinator.projectProfile = pp.projectProfile
        context.coordinator.figureImporter = pp.figureImporter
        context.coordinator.tableFigureMaker = pp.tableFigureMaker
        context.coordinator.existingFigures = pp.existingFigures
        context.coordinator.existingFigureIsParked = pp.existingFigureIsParked
        context.coordinator.commandFailureReporter = pp.commandFailureReporter
        context.coordinator.figureImageResolver = pp.figureImageResolver
        context.coordinator.figureCardModel = pp.figureCardModel
        context.coordinator.figureLineStatus = pp.figureLineStatus
        context.coordinator.parkedFigureLabels = pp.parkedFigureLabels
        context.coordinator.figureGridOpening = pp.figureGridOpening
        context.coordinator.createAnnotationHandler = rp.createAnnotationHandler
        // Crafted-render providers — kept current so the model-driven recompute
        // (via `applyControl` → `setReviewAnnotations`) and the on-entry provider
        // pull both read fresh resolvers. The open annotation set itself no longer
        // pushes from here; it flows through the control model (ADR 0017).
        context.coordinator.reviewParagraphTextProvider = rp.reviewParagraphTextProvider
        context.coordinator.reviewParagraphRangeProvider = rp.reviewParagraphRangeProvider
        context.coordinator.marginParagraphRangesProvider = rp.marginParagraphRangesProvider
        // Pull-on-entry provider: the coordinator invokes it on review entry to
        // resolve the real annotation set synchronously (first-toggle marks fix).
        context.coordinator.reviewAnnotationsProvider = rp.reviewAnnotationsProvider
        context.coordinator.scriptOriginProjectId = pp.scriptOriginProjectId
        // Interactive-card handlers + local-author provider must be current before
        // the recompute path reads ownership.
        assignReviewCardHandlers(to: context.coordinator)
    }
}

/// NSTextView subclass that fills the scroll view's width and uses
/// `textContainerInset` to center the column. The container itself is fixed
/// at `columnWidth`; the inset on each side absorbs the gutters and updates
/// whenever the text view resizes (which happens automatically when the
/// scroll view's clip view changes size due to `autoresizingMask = [.width]`).
final class MaughamTextView: NSTextView {
    var columnWidth: CGFloat = 0 {
        didSet { updateColumnInset() }
    }

    weak var coordinator: EditorCoordinator?

    var gutterView: ElementGutterView?

    /// **What VoiceOver reaches inside the editor** (shell p5 Task 5 fix
    /// round 1): a text view lists no subview as a child, so its own
    /// children, then each SHOWN overlay that publishes elements — the
    /// translation's badges while a translation is read, the margin's marks
    /// while the margin shows. One rule for both, read off the view tree, so
    /// neither overlay can replace the other's.
    override func accessibilityChildren() -> [Any]? {
        let overlays = subviews.filter {
            !$0.isHidden && ($0 is TranslationBadgeOverlayView || $0 is MarginOverlayView)
        }
        guard !overlays.isEmpty else { return super.accessibilityChildren() }
        return (super.accessibilityChildren() ?? []) + NSAccessibility.unignoredChildren(from: overlays)
    }

    /// Take this view's undo actions off the window's shared `UndoManager` and
    /// onto one of its own. Set once, in `EditorSurface.makeNSView`, before any
    /// edit can register — see
    /// `EditorSurfaceConfiguration.isSecondEditorInItsWindow` for why a second
    /// editor in one window must not share.
    var usesPrivateUndoManager = false

    /// The second editor's own manager. Its host may hand one in
    /// (`EditorSurfaceConfiguration.privateUndoManager`) so the verbs about
    /// the same text register where this view's ⌘Z runs (a statement's).
    lazy var privateUndoManager = UndoManager()

    /// `NSTextView` registers its typing undo with `self.undoManager`, so
    /// overriding here moves REGISTRATION onto the private manager and leaves
    /// the primary editor on exactly the manager it has always used. ⌘Z is
    /// not covered by this: see `undo(_:)` below.
    override var undoManager: UndoManager? {
        usesPrivateUndoManager ? privateUndoManager : super.undoManager
    }

    // MARK: - ⌘Z on a second editor's own manager

    /// **A second editor's ⌘Z runs its own manager** (shell plan 3 Task 5
    /// fix 2, measured). `undoManager` above covers REGISTRATION only: AppKit
    /// resolves Edit ▸ Undo by walking the responder chain for the first
    /// object that implements `undo:`, and with none on this view the walk
    /// reached the window's handler, which runs the window's SHARED manager —
    /// so ⌘Z in a statement pane (or the centre's statement cover) undid the
    /// manuscript's typing. `ScrapEditorHost` and `CanvasEventView` answer the
    /// same walk the same way. The primary editor does not respond, so its
    /// ⌘Z goes exactly where it always went.
    override func responds(to aSelector: Selector!) -> Bool {
        if !usesPrivateUndoManager, let aSelector, Self.undoSelectors.contains(aSelector) { return false }
        return super.responds(to: aSelector)
    }

    static let undoSelectors: Set<Selector> = [#selector(undo(_:)), #selector(redo(_:))]

    @objc func undo(_ sender: Any?) {
        guard usesPrivateUndoManager, privateUndoManager.canUndo else { return }
        privateUndoManager.undo()
    }

    @objc func redo(_ sender: Any?) {
        guard usesPrivateUndoManager, privateUndoManager.canRedo else { return }
        privateUndoManager.redo()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        guard usesPrivateUndoManager else { return super.validateUserInterfaceItem(item) }
        switch item.action {
        case #selector(undo(_:)):
            (item as? NSMenuItem)?.title = privateUndoManager.undoMenuItemTitle
            return privateUndoManager.canUndo
        case #selector(redo(_:)):
            (item as? NSMenuItem)?.title = privateUndoManager.redoMenuItemTitle
            return privateUndoManager.canRedo
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    /// An input method's commit (marked text replaced by its final text) is
    /// handed to the coordinator after it lands, in the same event, so a
    /// figure line it glued text onto is kept apart (whole-branch review I1).
    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard hasMarkedText() else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let target = replacementRange.location == NSNotFound ? markedRange() : replacementRange
        let length = ((string as? NSAttributedString)?.string ?? (string as? String) ?? "").utf16.count
        let before = (self.string as NSString).length
        super.insertText(string, replacementRange: replacementRange)
        // Committed only when the composition ended and the text took it.
        guard !hasMarkedText(), (self.string as NSString).length == before - target.length + length
        else { return }
        coordinator?.compositionDidCommit(in: self, at: NSRange(location: target.location, length: length))
    }

    override var acceptsFirstResponder: Bool { true }
    /// The text taking the focus folds an expanded grid (report plan 7c
    /// Task 7) — every `makeFirstResponder(textView)` at once: a click in
    /// the text, a task, scene or annotation jump, Insert's landing. Its open
    /// edit is committed; a formula that will not read keeps the grid, and
    /// the text refuses (R7c-8).
    override func becomeFirstResponder() -> Bool {
        guard coordinator?.figureGridYieldsToText() != false else { return false }
        return super.becomeFirstResponder()
    }

    /// Recovery spec §4: typing in a read-only recovery view is refused AND
    /// answered — the host surfaces the next rung's offer. Fired only when
    /// `isEditable == false` and only for an event that would have INSERTED
    /// text (`isTextInsertionEvent`); nil (the default) restores plain AppKit
    /// refusal.
    var onTypingRefusedWhileReadOnly: (() -> Void)?
    /// Answer a refused key while editable too, when the membrane locks it
    /// (`coordinator.lockEditing`): a research note in read-through.
    var answersLockedTyping = false

    override func keyDown(with event: NSEvent) {
        if !isEditable || (answersLockedTyping && coordinator?.lockEditing == true),
           let onTypingRefusedWhileReadOnly,
           Self.isTextInsertionEvent(event) {
            onTypingRefusedWhileReadOnly()
            return
        }
        super.keyDown(with: event)
    }

    /// Would this event have put a character in the text, had the view been
    /// editable? Only those are refused-and-signalled; **everything else must
    /// reach `super`**, because a reading view is for reading: arrows, page,
    /// home/end, escape and ⌘-chords all navigate, and swallowing them leaves
    /// the writer looking at a document they cannot scroll while the banner
    /// flares at them for pressing ↓.
    ///
    /// The discriminator is the code point AppKit delivers.
    /// `charactersIgnoringModifiers` gives navigation and function keys a
    /// scalar in the private-use block `NSUpArrowFunctionKey…` (0xF700–0xF8FF),
    /// and escape/tab/return/delete arrive as C0 controls or DEL — none of
    /// which is a character anyone meant to type.
    static func isTextInsertionEvent(_ event: NSEvent) -> Bool {
        // ⌘-anything is a command being sent, not a word being written — and
        // ⌃-anything is AppKit's emacs-style navigation (⌃A/⌃E to the ends of
        // the line, ⌃P/⌃N up and down). Those chords hand back the BARE letter
        // in `charactersIgnoringModifiers`, so the code-point test below reads
        // ⌃E as someone typing "e": excluded here, or the reading view swallows
        // the caret move and flares the banner for a navigation key.
        if !event.modifierFlags.isDisjoint(with: [.command, .control]) { return false }
        guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first
        else { return false }
        if (0xF700...0xF8FF).contains(scalar.value) { return false }
        if scalar.value < 0x20 || scalar.value == 0x7F { return false }
        return true
    }

    // MARK: - Insertion point height

    /// The natural glyph line height for `font` — the height AppKit uses for the
    /// caret on a line that contains text. Empty lines instead get the full
    /// line-fragment height, which includes the body paragraph style's inter-line
    /// `lineSpacing` (≈12pt at the default 1.7 line-height), so the empty-line
    /// caret stands taller than the text and visibly "shrinks" the moment you
    /// type. `clampedCaretRect` brings the empty-line caret back to this height.
    static func caretLineHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender + abs(font.descender) + font.leading)
    }

    /// Clamp a caret rect's height to `lineHeight` (top-aligned) when it exceeds
    /// it. Shrinks only — never grows — so AppKit's invalidation of the original
    /// (taller) rect always covers what we draw and the blink leaves no artifact.
    static func clampedCaretRect(_ rect: NSRect, toLineHeight lineHeight: CGFloat) -> NSRect {
        guard rect.height > lineHeight + 0.5 else { return rect }
        var r = rect
        r.size.height = lineHeight
        return r
    }

    override func drawInsertionPoint(
        in rect: NSRect, color: NSColor, turnedOn flag: Bool
    ) {
        // **A translation, or a piece in read-through, is read, not typed
        // into** (shell p4 Task 8, fix round (b)): the view is not editable
        // there, and its reading position is drawn in the quieter secondary
        // ink — the arrows move it, so keyboard reading is not blind, and it
        // does not look like a caret that types.
        let ink = Self.caretColor(typingIsOff: coordinator?.typingIsOff ?? false, editing: color)
        let font = (typingAttributes[.font] as? NSFont)
            ?? self.font
            ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        super.drawInsertionPoint(
            in: Self.clampedCaretRect(rect, toLineHeight: Self.caretLineHeight(for: font)),
            color: ink, turnedOn: flag)
    }

    /// **Copy from a translation copies the translation** (fix round (a)):
    /// pasteboard only — the text, its storage and the binding are untouched.
    override func writeSelection(to pboard: NSPasteboard,
                                 types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let coordinator, coordinator.bufferHoldsTranslation else {
            return super.writeSelection(to: pboard, types: types)
        }
        let copied = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }.map {
            TranslationBadgeLayout.copyable(string, selection: $0,
                                            ranges: coordinator.bufferBadges)
        }
        guard !copied.isEmpty else { return false }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(copied.joined(separator: "\n"), forType: .string)
    }

    /// The singular writer takes the same road (fix 2, N7): no pasteboard
    /// route takes the grey source lines.
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard coordinator?.bufferHoldsTranslation == true else {
            return super.writeSelection(to: pboard, type: type)
        }
        return writeSelection(to: pboard, types: [type])
    }

    /// The caret's ink: the editing colour, or the secondary ink of a reading
    /// position where typing is off (a translation, read-through).
    static func caretColor(typingIsOff: Bool, editing: NSColor) -> NSColor {
        typingIsOff ? .secondaryLabelColor : editing
    }

    /// A non-editable view draws no insertion point; where typing is off it
    /// draws the reading position (fix round (b)), which the arrows move.
    override var shouldDrawInsertionPoint: Bool {
        super.shouldDrawInsertionPoint || Self.drawsReadingPosition(
            typingIsOff: coordinator?.typingIsOff ?? false,
            isFirstResponder: window?.firstResponder === self,
            selectionIsEmpty: selectedRange().length == 0)
    }

    static func drawsReadingPosition(typingIsOff: Bool, isFirstResponder: Bool,
                                     selectionIsEmpty: Bool) -> Bool {
        typingIsOff && isFirstResponder && selectionIsEmpty
    }

    /// Losing the focus closes the completion list (plan 3b Task 2): its keys
    /// arrive through this view's `doCommandBy`, so it has no use without it.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { coordinator?.closeCompletion() }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // A click in the text folds an expanded grid (report plan 7c Task 7;
        // the grid's own room is its panel, a subview, so never reaches
        // here). The window has offered this view the focus already; a fold
        // refused there (a formula that will not read) swallows the click, so
        // no caret moves under the grid.
        guard coordinator?.figureGridYieldsToText() != false else { return }
        // A double-click on a table figure's card expands it in place (report
        // plan 7c Task 6). The card is decided by geometry
        // (`FigureCardHit`): the character index would land on the next line.
        if event.clickCount == 2, coordinator?.expandFigureGrid(atCardPoint: point) == true {
            return
        }
        let charIndex = characterIndexForInsertion(at: point)
        // Checkbox click (markdown `- [ ]` or Fountain `[[todo:]]`) → flip
        // the bracket. Routed through the host's wiring of
        // Document.setParagraph (standard typing-burst path), NOT through
        // applyExternalText — see tripwire #7.
        // A flip writes text, so it asks the membrane a keystroke asks
        // (hard lock, translation view). Refused, it falls through to the
        // wiki-link check and `super.mouseDown`, so caret, selection and copy
        // still work. Without this a book author's Mac yielding to a piece's
        // starter flipped the box and silently claimed it (#74). Review mode
        // deliberately does not gate it: the writer's own review render keeps
        // checkboxes live, like the Tasks pane.
        if coordinator?.allowsCheckboxToggle == true,
           let hit = coordinator?.checkboxHitTest(atCharacterIndex: charIndex),
           let toggle = coordinator?.checkboxToggleHandler {
            toggle(hit.paragraphId, hit.offsetWithinParagraph, hit.kind)
            return
        }
        if let title = coordinator?.wikiLinkTitle(atCharacterIndex: charIndex),
           let resolver = coordinator?.wikiLinkResolverForClick,
           let id = resolver(title),
           // The coordinator's origin project id is wired for ALL manuscript
           // modes (EditorHost → EditorSurface, not screenplay-only), and
           // wiki links only exist in manuscripts, so it's present here.
           // Scope the navigation to this project (ADR 0021).
           let projectId = coordinator?.scriptOriginProjectId {
            MaughamEvent.post(
                .maughamNavigateToDocument,
                to: .project(id: projectId),
                payload: ["id": id])
            return
        }
        super.mouseDown(with: event)
    }

    /// The right-click menu: AppKit's, with Convert to Table Figure first when
    /// the click is in a pipe table (report plan 7b Task 5), then Comment… (and
    /// Suggest…) on a selection where the posture offers them (shell p5 Task
    /// 7). The coordinator decides (`convertTableMenuItem(atCharacterIndex:)`,
    /// `annotationMenuItems()`) and `AnnotationOffer.compose` builds; no test
    /// may synthesise the right-click (tripwire 33), so the tests ask those.
    override func menu(for event: NSEvent) -> NSMenu? {
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        return AnnotationOffer.compose(
            base: super.menu(for: event),
            convert: coordinator?.convertTableMenuItem(atCharacterIndex: index),
            annotate: coordinator?.annotationMenuItems() ?? [])
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        var types = super.readablePasteboardTypes
        if coordinator?.imagePasteHandler != nil || coordinator?.answersFigures == true {
            // AppKit's menu-item validation for Edit→Paste checks
            // readablePasteboardTypes; include image types so Paste is
            // enabled when image content is on the clipboard.
            let imageTypes: [NSPasteboard.PasteboardType] = [
                .init("public.png"),
                .init("public.tiff"),
                .tiff
            ]
            for t in imageTypes where !types.contains(t) {
                types.append(t)
            }
        }
        return types
    }

    /// **A surface with an image-paste handler OWNS pasteboard images**, and
    /// falls through to `super` only when there is no handler or no image.
    ///
    /// The `let ref = handler(image)` used to be part of the same condition, so a
    /// handler returning nil fell through to `super.paste` — which, because
    /// `readablePasteboardTypes` above advertises image types whenever a handler
    /// is set, accepts the image and inserts an **attachment character**. Measured
    /// 2026-08-01 on the visual-language pane: pasting a picture into a statement
    /// that had no file yet put `![](./visual-language_assets/…png)\n\n￼` into the
    /// writer's op log — the ref from the handler's own asynchronous path, and a
    /// `U+FFFC` from `super`. A research note whose paste failed to encode got the
    /// same character with no ref at all.
    ///
    /// So nil now means *"handled, with nothing to insert here"* rather than
    /// *"not mine"* — the only two handlers are `ResearchNoteEditor`'s, where nil
    /// is an encoding failure it has already logged, and
    /// `StatementEditorHost`'s, where nil means the ref is arriving by another
    /// route. Neither wants `super` to have a go. What is given up is `super`'s
    /// handling of a mixed pasteboard's TEXT when an image is also present, which
    /// on these two surfaces was never the intent.
    ///
    /// A manuscript that makes figures (plan 3a Task 6) asks
    /// `EditorCoordinator.pasteFigure` first, under the same rule: a picture on
    /// the pasteboard is handled there — ingested, refused or reported — and
    /// never reaches `super`.
    override func paste(_ sender: Any?) {
        paste(from: .general, sender: sender)
    }

    /// **The paste, from `pasteboard`** (shell p4 Task 11). ⌘V's `paste(_:)`
    /// is this with `.general`; a test passes a uniquely named pasteboard,
    /// because `.general` is shared by every process on the machine — the
    /// writer's own ⌘C or a Universal Clipboard arrival during a gate replaced
    /// a test's picture mid-paste (`StatementImageIngestTests`, once, 15.6 s).
    /// Text from any other pasteboard is read as `super` reads the general
    /// one (`readSelection(from:)`).
    func paste(from pasteboard: NSPasteboard, sender: Any? = nil) {
        // A paste is never typing: a pasted `@` opens no completion list.
        guard let coordinator else { return pasteAsTyped(from: pasteboard, sender) }
        // Its edits are a paste to the identity door, carrying the cut
        // marker the board holds (one this editor's cut wrote), if any.
        let marker = pasteboard.string(forType: CutMarker.pasteboardType)
        coordinator.reportingEdits(as: .paste(token: marker)) {
            coordinator.asNotTyping { pasteAsTyped(from: pasteboard, sender) }
        }
    }

    /// Paste and Match Style, and its rich sibling: a paste to the door too.
    override func pasteAsPlainText(_ sender: Any?) {
        guard let coordinator else { return super.pasteAsPlainText(sender) }
        let marker = NSPasteboard.general.string(forType: CutMarker.pasteboardType)
        coordinator.reportingEdits(as: .paste(token: marker)) {
            coordinator.asNotTyping { super.pasteAsPlainText(sender) }
        }
    }

    override func pasteAsRichText(_ sender: Any?) {
        guard let coordinator else { return super.pasteAsRichText(sender) }
        let marker = NSPasteboard.general.string(forType: CutMarker.pasteboardType)
        coordinator.reportingEdits(as: .paste(token: marker)) {
            coordinator.asNotTyping { super.pasteAsRichText(sender) }
        }
    }

    /// **A cut writes a one-use marker beside its text** (recorded, not
    /// guessed): a random token under `CutMarker.pasteboardType`, written
    /// only when the cut's deletion was committed (a refused one leaves the
    /// copy plain), and its deletion is reported as `.cut(token:)`, so the
    /// door remembers which paragraphs that token took and the paste that
    /// brings it back moves them. ⌘X is this with `.general`; a test passes
    /// its own pasteboard (tripwire 60). A surface the door does not hear
    /// (no host wired it) cuts as AppKit does, with no marker.
    ///
    /// The token's life: written here; it stays on the board until the board
    /// is next written (a copy anywhere replaces it); every paste of that
    /// board carries it; the door honours it once (a second paste is a copy)
    /// and forgets it whenever its memory starts again (`applyExternalText`'s
    /// page, a merge, a fallback, a load).
    override func cut(_ sender: Any?) {
        cut(to: .general, sender: sender)
    }

    func cut(to pasteboard: NSPasteboard, sender: Any? = nil) {
        guard let coordinator, coordinator.onCommittedEdit != nil else {
            return cutAsAppKitDoes(to: pasteboard, sender)
        }
        let token = UUID().uuidString
        let committed = coordinator.reportingEdits(as: .cut(token: token)) {
            cutAsAppKitDoes(to: pasteboard, sender)
        }
        guard committed else { return }
        pasteboard.addTypes([CutMarker.pasteboardType], owner: nil)
        pasteboard.setString(token, forType: CutMarker.pasteboardType)
    }

    /// AppKit's cut onto the general pasteboard; onto any other, what it
    /// does there: the selection written as a copy writes it, then deleted.
    private func cutAsAppKitDoes(to pasteboard: NSPasteboard, _ sender: Any?) {
        if pasteboard === NSPasteboard.general { return super.cut(sender) }
        let types = writablePasteboardTypes
        pasteboard.declareTypes(types, owner: nil)
        guard writeSelection(to: pasteboard, types: types) else { return }
        delete(sender)
    }

    private func pasteAsTyped(from pasteboard: NSPasteboard, _ sender: Any?) {
        if let coordinator, coordinator.answersFigures,
           coordinator.pasteFigure(from: pasteboard) {
            return
        }
        if let handler = coordinator?.imagePasteHandler,
           pasteboard.canReadObject(forClasses: [NSImage.self], options: nil),
           let image = NSImage(pasteboard: pasteboard) {
            if let ref = handler(image) {
                insertText(ref, replacementRange: selectedRange())
            }
            return
        }
        if pasteboard === NSPasteboard.general {
            super.paste(sender)
        } else {
            _ = readSelection(from: pasteboard)
        }
    }

    // MARK: - Dropping a picture (plan 3a Task 6)

    /// What a drag of `urls` does here: nil when it is not a figure drop (the
    /// text view's own behaviour), `[]` when the membrane refuses one (the
    /// no-entry cursor), `.copy` when the picture will become a figure. The
    /// one decision the drag callbacks below read.
    func figureDragOperation(for urls: [URL]) -> NSDragOperation? {
        guard let coordinator else { return nil }
        switch coordinator.figureDropDecision(for: urls) {
        case .notOurs: return nil
        case .refuse: return []
        case .accept: return .copy
        }
    }

    private func draggedFileURLs(_ sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let operation = figureDragOperation(for: draggedFileURLs(sender)) else {
            return super.draggingEntered(sender)
        }
        // `super` draws the drop caret where the figure will land.
        if !operation.isEmpty { _ = super.draggingEntered(sender) }
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let operation = figureDragOperation(for: draggedFileURLs(sender)) else {
            return super.draggingUpdated(sender)
        }
        if !operation.isEmpty { _ = super.draggingUpdated(sender) }
        return operation
    }

    /// A figure drop never reaches `super`, which would insert the file's
    /// path (plain text) or an attachment character into the op log. The
    /// figure goes where the pointer let go.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = draggedFileURLs(sender)
        switch coordinator?.figureDropDecision(for: urls) {
        case .accept(let images)?:
            let at = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
            coordinator?.beginFigureIngest(images, at: at)
            return true
        case .refuse?:
            return false
        case .notOurs?, nil:
            // A drop is never typing: a dropped `@` opens no completion list.
            guard let coordinator else { return super.performDragOperation(sender) }
            // To the identity door a drop from elsewhere (another document,
            // another app), or a copy-only drag, is a paste (a copy); a drag
            // that may move from a view of this same document (this one, or
            // another window's) is a move whose source range no delegate call
            // carries, so both its halves fall back, never guessed: the
            // source view's deletion at its session's end too.
            let source = sender.draggingSource as? MaughamTextView
            let fromThisDocument = source === self || (source?.coordinator?.editIdentityDocument).map {
                $0 == coordinator.editIdentityDocument
            } == true
            let movesWithinThisDocument = fromThisDocument
                && sender.draggingSourceOperationMask.contains(.move)
            var performed = false
            coordinator.reportingEdits(as: movesWithinThisDocument ? .unreportable : .paste(token: nil)) {
                performed = coordinator.asNotTyping { super.performDragOperation(sender) }
            }
            if movesWithinThisDocument && performed { source?.moveDroppedInThisDocumentAwaitingSessionEnd = true }
            return performed
        }
    }

    /// **A move from this view, dropped in a view of the same document,
    /// awaits its session's end** (recorded, not guessed): AppKit inserts
    /// the dropped text at the drop
    /// (`performDragOperation`) and deletes the dragged source only when the
    /// session ends — `-[NSTextView draggingSession:endedAtPoint:operation:]`
    /// enumerates the dragged ranges (kept current across the drop by
    /// `_fixDragAndDropCharRangesForChangeInRanges:`) and deletes each with
    /// `_NSDoUserDeleteForCharRange`, a user delete through the delegate,
    /// synchronously (read from AppKit's disassembly on macOS 27.2; the test
    /// host has no drag session to observe it). That deletion is the
    /// move's source half, which no delegate call can tie to the drop, so it
    /// is unreportable too and falls back rather than deleting the moved
    /// paragraph's id exactly.
    /// - Created: by a drop from this view, that may move, that AppKit
    ///   performed, in this view or in another window's view of the same
    ///   document (`EditingCallbacks.editIdentityDocument`), which arms it
    ///   here, on the source.
    /// - Ended: by the session's end, whatever its operation (a cancelled
    ///   drag, or one dropped in another document or app, which then deletes
    ///   the source as the paragraph leaving this page: reported exactly,
    ///   never armed).
    ///   Read nowhere else, so a later ordinary edit never sees it; the view
    ///   goes with its document's mount. A merge, a flush or a crash do not
    ///   touch it.
    fileprivate(set) var moveDroppedInThisDocumentAwaitingSessionEnd = false

    /// AppKit's end of a drag session this view started (see
    /// `moveDroppedInThisDocumentAwaitingSessionEnd`).
    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                                  operation: NSDragOperation) {
        draggingSessionEnded(operation: operation) {
            super.draggingSession(session, endedAt: screenPoint, operation: operation)
        }
    }

    /// The session's end, around AppKit's work (`appKit`): under a move
    /// dropped in a view of this document, the edits it makes are
    /// unreportable; otherwise (dropped in another document or app: the
    /// source leaving this page) they are reported as the deletions they
    /// are. Disarms whatever the operation.
    func draggingSessionEnded(operation: NSDragOperation, appKit: () -> Void) {
        let droppedHere = moveDroppedInThisDocumentAwaitingSessionEnd
        moveDroppedInThisDocumentAwaitingSessionEnd = false
        guard let coordinator else { return appKit() }
        guard droppedHere else { return coordinator.asNotTyping { appKit() } }
        coordinator.reportingEdits(as: .unreportable) { coordinator.asNotTyping { appKit() } }
    }

    /// Grows the frame to hold a trailing figure's room when it falls short
    /// (`EditorCoordinator.figureThumbnailTokensDidChange`, after each
    /// retokenize). Never shrinks, so a call that changes nothing is free.
    func holdTrailingFigureRoom() {
        let held = heightHoldingATrailingFigure(frame.size)
        if held.height > frame.height { setFrameSize(held) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(heightHoldingATrailingFigure(newSize))
        updateColumnInset()
    }

    /// TextKit 1 lays out no `paragraphSpacing` after a final paragraph with
    /// no newline, so a figure on the document's last line would draw its
    /// thumbnail past the frame, where no scroll reaches it. The view grows by
    /// the room itself (`EditorCoordinator.figureTrailingRoom`, derived from
    /// the text) — never by a character in the storage. Computed from the
    /// laid-out text each time, so repeated calls never accumulate.
    private func heightHoldingATrailingFigure(_ size: NSSize) -> NSSize {
        guard isVerticallyResizable, let room = coordinator?.figureTrailingRoom, room > 0,
              let layoutManager, let textContainer else { return size }
        let needed = textContainerOrigin.y + layoutManager.usedRect(for: textContainer).maxY
            + room + textContainerInset.height
        return NSSize(width: size.width, height: max(size.height, needed))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A view mounted already holding a translation reaches its window
        // here: Edit ▸ Undo is barred over it from every responder (fix 2, N3).
        if let coordinator, coordinator.bufferHoldsTranslation {
            ReadingUndoGuard.install(over: window, for: coordinator)
        }
        // SwiftUI may set the scroll-view geometry only after the text view
        // has already been mounted, so the initial setFrameSize sees a
        // pre-layout width. Recompute once we're attached to a window.
        DispatchQueue.main.async { [weak self] in
            self?.updateColumnInset()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // Window close: SwiftUI never calls `EditorSurface.dismantleNSView` for
        // a closed `WindowGroup` scene — `GraphHost.sharedGraph` retains the
        // dead scene's view graph indefinitely (see the scene-storage spike
        // note, "Retain-root trace"). So the coordinator's `detach()`, which
        // rides `dismantleNSView` on IN-window teardowns (the `.id(path)` piece
        // flip), never fires on ⌘W. Catch that path here: when the view is
        // leaving its window, break the coordinator↔text-view graph and cancel
        // its async work so a coordinator SwiftUI has not yet released holds
        // nothing heavy and does no work. `detach()` is idempotent, so the flip
        // path (dismantle + this) is safe.
        if newWindow == nil, let coordinator,
           coordinator.textView == nil || coordinator.textView === self {
            coordinator.detach()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // OS appearance flipped (or app appearance changed under Follow System).
        // Re-render so syntax highlighting and theme colors re-resolve.
        needsDisplay = true
        // Tell THIS view's coordinator directly — one delegate hop. AppKit calls
        // this on a view's FIRST mount too (every EditorSurface build = every
        // piece flip), so a NotificationCenter broadcast (object: nil) fanned a
        // full whole-doc restyle out to every live coordinator, including leaked
        // ones from closed windows. The direct call touches only our own
        // coordinator, which further no-ops when the appearance is unchanged.
        coordinator?.effectiveAppearanceDidChange()
    }

    fileprivate func updateColumnInset() {
        guard columnWidth > 0, bounds.width > 0 else { return }
        // Always reserve a minimum gutter on each side so text never runs
        // edge-to-edge against the binder/inspector dividers. When the
        // pane is wider than columnWidth the natural centering produces
        // generous gutters; when it's narrower we shrink the column to
        // bounds.width − 2·minGutter so the breathing room is preserved.
        let minGutter: CGFloat = 16
        let availableForColumn = max(40, bounds.width - 2 * minGutter)
        let effectiveColumn = min(columnWidth, availableForColumn)
        let horizontal = max(0, (bounds.width - effectiveColumn) / 2)
        if let container = textContainer,
           abs(container.size.width - effectiveColumn) > 0.5 {
            container.size = NSSize(
                width: effectiveColumn,
                height: .greatestFiniteMagnitude)
        }
        if abs(textContainerInset.width - horizontal) > 0.5 {
            textContainerInset = NSSize(
                width: horizontal,
                height: textContainerInset.height)
        }

        // Update gutter frame if present.
        if let gutter = gutterView {
            let gutterWidth = max(0, horizontal)
            gutter.frame = NSRect(
                x: 0,
                y: 0,
                width: gutterWidth,
                height: max(bounds.height, frame.height))
            gutter.needsDisplay = true
        }

        // Typewriter scroll reserves a viewport-relative vertical inset so the
        // active line can reach center even at the document's start/end. The
        // viewport height changes on resize, so recompute here. The method is
        // guarded against no-op churn, so this won't loop with setFrameSize.
        coordinator?.refreshTypewriterInset(in: self)

        // Re-frame the crafted-render overlays (mark layer covers the view; rail
        // sits in the right inset) on every resize, like the gutter above.
        coordinator?.layoutReviewOverlays(in: self)
        coordinator?.refreshReviewOverlays()

        // Re-frame the translation-badge overlay (covers the view; dots in the
        // left inset) on resize too (Task 12).
        coordinator?.layoutTranslationBadgeOverlay(in: self)
        coordinator?.translationBadgeOverlay?.needsDisplay = true
        // And the margin's marks (covers the view; marks in the right inset).
        coordinator?.layoutMarginOverlay(in: self)
        coordinator?.marginOverlay?.needsDisplay = true

        // Re-frame the figure-thumbnail overlay (covers the view) too.
        coordinator?.layoutFigureThumbnailOverlay(in: self)
        // The expanded grid follows its line to the new column.
        coordinator?.layoutFigureGrid()
        // And the label overlay, with the problem tooltips on a new width.
        coordinator?.layoutReferenceLabelOverlay(in: self)
    }

    func installGutter(coordinator: EditorCoordinator) {
        guard gutterView == nil else { return }
        let gutter = ElementGutterView(frame: NSRect(x: 0, y: 0, width: 0, height: 0))
        gutter.coordinator = coordinator
        gutter.associatedTextView = self
        gutter.autoresizingMask = [.height]
        addSubview(gutter)
        gutterView = gutter
        updateColumnInset()
    }

    func removeGutter() {
        gutterView?.removeFromSuperview()
        gutterView = nil
    }
}

/// **A second editor's own undo manager that can drop its TYPING alone**
/// (shell plan 3 Task 5 fix 5). ADR 0023's D1 drops undo entries whose text
/// RANGES a buffer replace makes stale. Those are the text view's native
/// typing actions, and `NSTextView` registers them with its TEXT STORAGE as
/// the target (measured on TextKit 1 and 2: `removeAllActions(withTarget:)`
/// with the storage removes the typing and nothing else; with the view, the
/// layout manager or the container it removes nothing). Everything else on a
/// statement editor's stack is range-free and re-resolves when it fires — a
/// statement verb's inverse (target: the store), a checkbox flip (the
/// `Document`, guarded by the paragraph's value), a table visit — so it may
/// stay across the replace.
final class EditorTypingUndoManager: UndoManager {
    /// The editor this manager is private to (`EditorSurface.makeNSView`).
    weak var textView: NSTextView?

    /// Drop the typing, on both stacks. With no text view to name the
    /// target, drop everything: the safe side of D1.
    func removeTypingActions() {
        guard let storage = textView?.textStorage else { return removeAllActions() }
        removeAllActions(withTarget: storage)
    }
}
