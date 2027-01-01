import SwiftUI
import MaughamCore
import Foundation

/// Which load of `EditorHost`'s `Document` is the current one.
///
/// A reference type so `EditorHost` can claim a generation and read it back
/// after a suspension without a `@State` write invalidating the body on every
/// document switch. See `EditorHost.loads`.
@MainActor
final class EditorHostLoadGeneration {
    private var current = 0
    /// Claim the next generation, superseding every load already in flight.
    func claim() -> Int {
        current += 1
        return current
    }
    /// Whether the load that claimed `generation` is still the wanted one.
    func isCurrent(_ generation: Int) -> Bool { generation == current }
    /// Supersede every in-flight load without starting one — the teardown case,
    /// where a bind would leave a registered `Document` nothing is left to close.
    func abandon() { current += 1 }
}

/// Who answers a keystroke the manuscript view refused
/// (`EditorHost.typingRefusal`): the recovery banner, the quiet line over
/// the text (read-through, or a translation), or nobody but AppKit's beep.
enum TypingRefusal: Equatable { case recovery, readThrough, none }

/// Hosts the EditorSurface for a single selected document.
/// Picks the WritingMode by file extension. As of Stage 2 of the
/// document-first-class refactor (T10), the editor binds to a per-document
/// `Document` actor that owns its own op log, pending buffer, burst
/// scheduler, autosave, and conflict detection. After T11 those properties
/// no longer exist on DocumentStore; this view binds directly to the
/// owning Document.
///
/// The binding shape is `Binding(get: { doc.displayText }, set: { doc.setFullText($0) })`.
/// Document.setFullText writes `displayText` exactly once at the end, which
/// is what keeps the milestone-1e binding-loop race closed (harness test 8).
struct EditorHost: View {
    @Bindable var store: ProjectStore
    @Bindable var documentStore: DocumentStore
    let selectedItemId: String?
    /// Called with precomputed `EditorMetrics` for the inspector + goal
    /// indicator. The EditorCoordinator computes these from the keystroke's
    /// own parse (zero extra parsing) and delivers them on its own debounced
    /// trailing edge while typing, immediately on attach. This replaces the
    /// old per-keystroke text mirror + EditorHost-side debounce (spec §7).
    var onMetricsChanged: ((EditorMetrics) -> Void)? = nil
    /// Called when the cursor's screenplay element changes. Delivers the gutter
    /// abbreviation ("CHAR", "SCENE", "DLG", etc.) or nil in prose mode.
    /// Default is a no-op; only the manuscript call site in ProjectWindow
    /// supplies this. The research-note call site omits it.
    var onElementChanged: (String?) -> Void = { _ in }
    var wikiLinkResolver: ((String) -> Bool)? = nil
    var wikiLinkClickResolver: ((String) -> String?)? = nil
    /// Control-plane model owned by ProjectWindow, threaded ONE-WAY to the
    /// EditorSurface/coordinator (ADR 0017).
    var control: EditorControl
    /// **The window's reference index** (plan 3b Task 1; the window's since
    /// report plan 8a Task 2, so the Figures listing numbers with no editor
    /// mounted): the project's sources and targets, cached and rebuilt off the
    /// main thread. A plain reference handed down, never observed by this body
    /// (tripwire 6): its redraw trigger reaches the editor one-way through
    /// `control.referenceIndexVersion` (`ReferenceIndexWiring` writes it), and
    /// the coordinator reads the value through the `referenceIndex` provider.
    /// This host feeds it the editor's edges only: a settle and a document
    /// switch.
    let referenceIndex: ReferenceIndexHost
    /// The window's table-grid presence (report plan 7c Task 9, R7c-10),
    /// passed through to the grid opening — the coordinator sets it, the
    /// window's menus read it. Never read here (tripwire 6).
    var figureGridPresence: FigureGridPresence? = nil
    /// The project's figure windows (plan 7d Task 9), passed through to the
    /// grid opening for ⤢ and "Editing in window". Never read here (tripwire 6).
    var figureWindows: FigureWindows? = nil
    /// The window's figure listing (report plan 8b Task 3), read only when
    /// Insert ▸ Existing Figure… asks (`existingFigures`), never in a body
    /// (tripwire 6). Nil offers nothing.
    var figureListing: FigureListingModel? = nil
    /// **The review pass a note written from the margin belongs to**
    /// (M3 P2 Task 8) — asked of the window, per document id, at the moment of
    /// creation.
    ///
    /// Keyed on the doc id rather than a bare `() -> String?` because this
    /// host's loaded `Document` and the window's selected subject are two
    /// values that agree *eventually* (`loadDocumentIfNeeded` is asynchronous
    /// and generation-guarded), and a note must carry the pass of the piece it
    /// is ON, never the pass of whatever the tree last named. The default
    /// stamps nothing, so the probe mounts keep compiling and keep writing
    /// unstamped notes.
    var activeReviewPassId: (String) -> String? = { _ in nil }
    @Environment(UserPreferences.self) private var userPreferences
    /// The window's undo manager — the one ⌘Z reaches. Passed into every
    /// accept/revert so the Document registers its undo action against it
    /// (and clears the stale native typing-undo stack that a buffer replace
    /// would otherwise leave dangling — the ⌘Z EXC_BAD_ACCESS class).
    @Environment(\.undoManager) private var undoManager

    /// The currently-bound Document. Owns the editor's text state and the
    /// op-log machinery for the open manuscript.
    @State private var document: Document?
    /// item.id of the currently-loaded document. Distinct from the registry
    /// key because the registry is path-keyed but selection state is item-id
    /// keyed.
    @State private var loadedItemId: String?
    /// Manuscript-relative path of the currently-loaded document. Tracked
    /// alongside `loadedItemId` so `loadDocumentIfNeeded` can unregister the
    /// previously-bound Document from the DocumentStore registry when the
    /// editor switches away.
    @State private var priorLoadedPath: String?
    /// Which load this host most recently STARTED (whole-branch review, M1A).
    ///
    /// **Not observable state, and deliberately not `@State` of its own**
    /// (tripwire 6): a plain box, mutated without invalidating the body, holding
    /// one `Int`. `loadDocumentIfNeeded` is reached from two `.onChange`s firing
    /// unstructured `Task`s that nothing cancels and from a `.task` that is
    /// cancelled, and nothing between `Document.load`'s suspension and the
    /// assignments below asked whether the load was still the wanted one. A
    /// superseded load then overwrote `document`/`loadedItemId`/`priorLoadedPath`
    /// with the document the writer had already clicked away from: the body's
    /// `loadedItemId == item.id` guard keeps that off the binding (so no
    /// keystroke is lost — this is where it differs from the statement pane's
    /// C1), but the pane sticks on "Loading…" until the writer clicks elsewhere,
    /// and the correct `Document` is left registered and never closed.
    ///
    /// A generation rather than a named destination because the destination
    /// alone does not settle it: both `.onChange`s fire on one selection change,
    /// so two loads of the SAME path are in flight and a destination check would
    /// let both bind, leaving two `Document`s on one path each with its own
    /// `PendingBuffer`. Only "a newer load has started since mine" refuses that,
    /// and it is correct whichever of the two returns first.
    @State private var loads = EditorHostLoadGeneration()
    /// **The window's figure cards** (report plan 7a Task 3): each figure's
    /// card, filled off the typing path, read synchronously by the editor. A
    /// plain reference like `loads`, never observed by this body.
    @State private var figureCards = FigureCardCache()

    /// **What a document that did not open is showing**, instead of an eternal
    /// "Loading…" (RULING-7 + RULING-54, widened by signed op log P3a Task 8).
    ///
    /// ONE `@State`, widened rather than joined by a second (tripwire 6): a
    /// refusal and the waiting state are the same slot — no manuscript on
    /// screen and a sentence saying why — and two pieces of state for one slot
    /// could disagree about which is true.
    enum LoadOutcome: Equatable {
        /// A document that REFUSES to open — an unreadable op-log file, an
        /// unlistable ops directory — said why in the load error's own words.
        case refused(String)
        /// Spec §4.6: this Mac may not write this piece and its history has not
        /// arrived here yet. **Not a failure**: no notice is posted, no
        /// recovery ladder is offered, and the load is re-attempted by itself
        /// when the piece's ops change on disk.
        ///
        /// **RULING-71's locked chapter rides the same case**: `preview` is
        /// the chapter's text from the load's one sanctioned read, drawn
        /// read-only under the sentence, and `mayEditAnyway` offers the one
        /// way past the wait. Both empty/false in a narrowed book.
        case waitingForPiece(
            docId: String, sentence: String,
            preview: [String] = [], mayEditAnyway: Bool = false)

        var sentence: String {
            switch self {
            case .refused(let message): return message
            case .waitingForPiece(_, let sentence, _, _): return sentence
            }
        }

        /// The locked chapter's paragraphs, or nothing to draw.
        var lockedPreview: [String] {
            guard case .waitingForPiece(_, _, let preview, _) = self else { return [] }
            return preview
        }

        /// Whether the pane shows **Edit Anyway** — only over a locked
        /// chapter whose starter is the one thing in the way (R-D).
        var offersEditAnyway: Bool {
            guard case .waitingForPiece(_, _, _, let may) = self else { return false }
            return may
        }

        /// **The waiting outcome for a refused load** — the view's one
        /// decision about what the pane draws, as a value
        /// (`LockedChapterOutcomeTests`). The sentence is decided by
        /// `Document.waitingSentence`, which is a permit question.
        static func waiting(
            _ error: DocumentLoadError, docId: String, sentence: String
        ) -> LoadOutcome {
            guard case .waitingForPiece(_, _, let locked?) = error else {
                return .waitingForPiece(docId: docId, sentence: sentence)
            }
            return .waitingForPiece(
                docId: docId, sentence: sentence,
                preview: locked.paragraphs, mayEditAnyway: locked.mayEditAnyway)
        }

    }
    @State private var loadOutcome: LoadOutcome? = nil

    /// The derived translated surface shown in a read-only translation
    /// (Task 11), or nil when the editor shows the source manuscript. This is
    /// DELIBERATE one-way threaded state (tripwire 6): it is recomputed ONLY on
    /// explicit events — `control.translationLanguage` changing, or an
    /// `annotationsVersion` tick while in the posture — never observed off
    /// `displayText`. When non-nil it becomes the EditorSurface's `text` value,
    /// so the buffer swap flows through the single `applyExternalText` site in
    /// `EditorSurface.updateNSView`; the editor membrane (flipped in the
    /// coordinator off `control.translationLanguage`) blocks every edit, so the
    /// surface is read-only and produces zero ops.
    @State private var translatedSurfaceText: String? = nil

    /// This view's hosting NSWindow, resolved via `WindowAccessor` so the
    /// project-scoped `maughamTranslationDidUpdate` observer can apply the
    /// ADR 0021 liveness/scope filter (a closed window must not act).
    @State private var window: NSWindow? = nil

    /// The standing banner over a read-only partial open (recovery spec §4),
    /// or nil for every ordinary document. Minted at the ONE bind site in
    /// `loadDocumentIfNeeded` from the doc's own `readOnlyRecovery` state, so a
    /// normal load leaves it nil and this view renders exactly as before.
    ///
    /// Not parallel text state (tripwire 6): it holds the unreadable FILE NAMES
    /// and a readability poll, never the manuscript's text, and nothing it owns
    /// feeds the editor binding. Its single output is `offersReopen`, which the
    /// banner renders as a button — the reload happens only when the writer
    /// presses it (`retryFullLoad`), never on the watcher's own authority.
    @State private var recoveryBannerModel: RecoveryBannerModel? = nil

    /// The refusal ladder shown where the manuscript would be (recovery spec
    /// §3), or nil for every document that opened. Minted at the ONE catch site
    /// in `loadDocumentIfNeeded`, from the classified cause, and torn down
    /// everywhere the host binds a document or retries.
    ///
    /// **Held, not built in `body`.** The model owns a readability watch; a
    /// `RecoveryPaneModel(...)` written inline in the view would start a fresh
    /// poller on every render pass. It is re-created only when a refusal is
    /// classified, which is exactly "keyed to the cause".
    ///
    /// **And it is the only state the cause lives in** (tripwire 6's shape): a
    /// second `@State` holding the `RecoveryCause` beside it would be two things
    /// to keep in sync for no read that `recoveryPaneModel?.cause` doesn't
    /// already serve. Nothing here feeds the editor binding — the model's whole
    /// output is the pane's copy and its two buttons.
    @State private var recoveryPaneModel: RecoveryPaneModel? = nil

    /// Session id stable for the lifetime of this app launch. Stamped onto
    /// every `typing_burst` Op so multi-window edits can be merged across
    /// instances. Computed once via a lazy static.
    private static let sessionId: String = UUID().uuidString

    // The device id this host used to pass is gone (signed op log P1b): both
    // loads below name `.author`, and `Document.load` derives the id from that
    // actor's key. A private copy of the writer's id sitting here is exactly
    // what the actor argument exists to make unnecessary.

    var body: some View {
        // Snapshot the environment undo manager before the EditorSurface init
        // list — @Environment values can't be captured directly by the
        // escaping accept closures built there.
        let um = undoManager
        return Group {
            // `priorLoadedPath == path` gates out the husk window: a rename of
            // the OPEN document keeps its item id but moves its file, and the
            // typed mover (DocumentStore.relocate/relocateUserContent) closes
            // the open Document before the move (tripwire 14). Until
            // loadDocumentIfNeeded re-loads from the new path, `document` is a
            // closed husk whose setFullText rejects mutations — binding it
            // would silently eat keystrokes. Show "Loading…" instead.
            //
            // `!doc.isClosed` gates out the other husk (F7 final round, C1): a
            // Document the STORE closed out from under this host — another
            // device removed the piece, or this Mac trashed it — while the
            // markers still name its item and path. A closed Document takes no
            // keystroke (`rejectMutationIfNotWritable`), so it is never bound.
            if let item = currentItem, item.type == .document, let path = item.path,
               let doc = document, !doc.isClosed,
               loadedItemId == item.id, priorLoadedPath == path {
                EditorSurface(
                    // The setter writes via Document.setFullText, then routes the
                    // project-level side-effects through DocumentStore. See
                    // recordEditorTextWrite's doc-comment for why both steps are
                    // load-bearing. This Binding is the fragile data-plane seam
                    // (tripwires 2/3/6/7) — it stays inline here, NOT packaged into
                    // the configuration.
                    text: Binding(
                        // While a translation is read the surface shows the derived
                        // translated buffer, not the source manuscript.
                        get: { translatedSurfaceText ?? doc.displayText },
                        set: { newText in
                            // Defense in depth: the coordinator membrane already
                            // blocks every mutation while a translation is read, so no
                            // set should reach here — but if one did, it must
                            // NEVER write the translated buffer back onto the
                            // source op log.
                            guard translatedSurfaceText == nil else { return }
                            doc.setFullText(newText)
                            documentStore.recordEditorTextWrite(
                                documentId: doc.docId,
                                newText: newText,
                                mode: WritingModeFactory.mode(for: path),
                                store: store)
                        }
                    ),
                    configuration: makeSurfaceConfiguration(doc: doc, path: path, um: um)
                )
                // Recovery spec §4: the read-only partial view's standing
                // banner, in `ViewOnlyShareNotice`'s position over the writing
                // column. Inside `.id(path)` on purpose, so a document switch
                // tears the banner down and its `.onDisappear` cancels the
                // readability watch. Nothing renders for an ordinary document.
                .safeAreaInset(edge: .top) { recoveryBannerInset(doc: doc) }
                // A piece read in a language says so over its text, quietly:
                // read-only, what to do instead, what is out of date, and the
                // press back to Source (shell p4 Task 8). It reads the control
                // and feeds nothing back.
                // A piece in read-through says so the same way, with the one
                // press back to writing (shell read-through Task 3) — never
                // both lines: over a translation the language's stands.
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let language = control.translationLanguage {
                        ReadingLanguageLine(language: language,
                                            entries: control.translationBadges.entries,
                                            window: window)
                    } else if let offer = control.readThroughLineOffer(docId: doc.docId) {
                        ReadThroughLine(offer: offer, window: window)
                    }
                }
                .id(path)
                // Crafted review render (Component F): the open-annotation set now
                // flows through the control model (ADR 0017), not a per-prop push.
                // EditorHost mirrors the Document's open set into
                // `control.reviewAnnotations` whenever it changes; the coordinator
                // observes the model and reconciles via `applyControl` →
                // `setReviewAnnotations`. Reading `doc.annotationsVersion` /
                // `control.reviewRenders(docId:)` in these closures is safe (unlike reading
                // `displayText`): it never feeds the text binding, so the
                // cursor-race triad (tripwires 6/7) stays closed. An Annotations pane
                // edit bumps `annotationsVersion` on the SAME registered Document
                // instance, so the first `.onChange` carries it through.
                .onChange(of: doc.annotationsVersion) { _, _ in
                    control.reviewAnnotations = control.reviewRenders(docId: doc.docId)
                        ? Self.reviewRenderSet(doc) : []
                    // While a translation is read, a source-side edit (which
                    // flips paragraphs stale) must re-derive the surface. Note
                    // this fires on annotation-set changes only; a fresh
                    // translation WRITE (write_translation) does not bump
                    // annotationsVersion — that refresh arrives via the
                    // maughamTranslationDidUpdate observer below.
                    // A source-side edit re-derives a translated surface on
                    // the trailing edge of the refresh below (fix I4), never
                    // here, synchronously, per burst.
                }
                // A retranslation landed via write_translation for THIS doc:
                // re-derive so the read-only surface + badges refresh live
                // instead of freezing until the writer exits and re-enters.
                // Project-scoped (ADR 0021); the liveness/scope filter lives in
                // MaughamEvent.shouldDeliver. Guarded on being in-mode and the
                // event naming the loaded doc.
                .onProjectEvent(
                    .maughamTranslationDidUpdate, url: store.url, window: window
                ) { note in
                    // A table's cell translations (plan 9e-1 Task 7): the
                    // cards refill in the review language.
                    if note.userInfo?["figure_id"] is String { figureCards.translationsChanged() }
                    guard control.translationLanguage != nil,
                          note.userInfo?["document_id"] as? String == doc.docId
                    else { return }
                    control.translationRevision += 1
                }
                // **A translated surface refreshes on a trailing edge, off the
                // main actor** (fix I4): a burst of source edits or of
                // translation writes coalesces to one read, the read and the
                // derive run detached, and an unchanged surface swaps nothing.
                // The explicit events (a language, the source-under setting,
                // a bind) stay immediate.
                .task(id: TranslatedSurfaceRefresh(annotations: doc.annotationsVersion,
                                                   translations: control.translationRevision)) {
                    guard control.translationLanguage != nil else { return }
                    try? await Task.sleep(for: .milliseconds(Self.surfaceRefreshDelayMs))
                    guard !Task.isCancelled else { return }
                    await refreshTranslatedSurface(doc: doc)
                }
                .onChange(of: control.reviewRenders(docId: doc.docId)) { _, nowReview in
                    control.reviewAnnotations = nowReview ? Self.reviewRenderSet(doc) : []
                }
                // Dedicated one-way recompute: reading a translation
                // (language becomes non-nil) derives the surface once; exiting
                // (nil) drops it so `text` reverts to `doc.displayText` and the
                // existing applyExternalText site swaps the source buffer back in.
                .onChange(of: control.translationLanguage) { _, language in
                    recomputeTranslatedSurface(doc: doc)
                    figureCards.setReviewLanguage(language)
                }
                // The source under each paragraph turned on or off: the same
                // one-way recompute, while a translation is up.
                .onChange(of: control.showsSourceUnder) { _, _ in
                    if control.translationLanguage != nil { recomputeTranslatedSurface(doc: doc) }
                }
                .onAppear {
                    control.reviewAnnotations = control.reviewRenders(docId: doc.docId)
                        ? Self.reviewRenderSet(doc) : []
                    // A re-mount while a language is selected must restore the
                    // translated surface.
                    recomputeTranslatedSurface(doc: doc)
                    figureCards.setReviewLanguage(control.translationLanguage)
                    // A document switch: the piece just left may have changed
                    // since its last settle, so every piece is asked again
                    // (cheaply: a closed one only when its op log moved).
                    referenceIndex.invalidate(.all)
                }
            } else if currentItem?.type == .group {
                placeholder("Select a document inside this group to edit.")
            } else if currentItem?.type == .document {
                recoveryOrPlaceholder
            } else {
                placeholder("Select a document.")
            }
        }
        .onChange(of: selectedItemId) { _, _ in
            Task { await loadDocumentIfNeeded() }
        }
        // Re-load when the SELECTED item's file moves under us (rename of the
        // open doc — near-inevitable for a brand-new chapter, whose creation
        // drops the binder row straight into rename mode — or a sibling
        // reorder renumbering paths). The typed mover closed the open
        // Document at the old path; without this trigger the editor stayed
        // bound to that closed husk and every keystroke was silently dropped
        // ("can't type until I switch away and back"). Reads only manifest
        // state — no editor observable state (tripwire 6 stays closed).
        .onChange(of: currentItem?.path) { _, _ in
            Task { await loadDocumentIfNeeded() }
        }
        // **A promotion gave a piece back** (shell p4 Task 11). It closed the
        // piece's `Document` under this host; after a failure the piece is
        // where it was, at the same path and id, so nothing above fires and
        // the husk would stay bound to "Loading…". Loads only when the held
        // Document is closed or stale (`needsReload`); reads only the store's
        // counter (tripwire 6 stays closed).
        .onChange(of: documentStore.withdrawalReturns) { _, _ in
            Task { await loadDocumentIfNeeded() }
        }
        // The reference index's manifest edges are the window's
        // (`ReferenceIndexWiring`). Research changing can move a figure's pin
        // status (its card's flag); it never reads the text binding
        // (tripwires 2, 6).
        .onChange(of: store.manifest.research) { _, _ in figureCards.invalidate() }
        // A figure made, renamed or removed here changes the registry
        // without a presenter pass.
        .onChange(of: store.manifest.figures) { _, _ in figureCards.invalidate() }
        .onAppear { attachFigureCards() }
        .onDisappear {
            // EditorHost's `.onDisappear` fires only on document-abandonment
            // paths: leaving the manuscript/scenes/find segment (a fresh
            // EditorHost re-mounts and reloads on return) and window close
            // (SwiftUI never dismantles the zombie scene — GraphHost.sharedGraph
            // retains it — but `.onDisappear` still fires). In BOTH the Document
            // is being abandoned, so scorch it here rather than leaking its
            // paragraphs + op-log mirror into the retained scene graph.
            //
            // EditorHost is the sole owner of Document.close(): DocumentStore.close()
            // (called by ProjectWindow) flushes the session/UI-state/presenter but
            // does NOT close registered Documents. `Document.close()` is idempotent
            // anyway (flushBurstNow no-ops on empty pending, autosave flush no-ops,
            // pending.clear is idempotent), so this can't race the doc-switch close
            // in `loadDocumentIfNeeded`. `Task { … }` captures `doc` by value, so
            // nil-ing @State immediately is safe.
            //
            // No isLive guard (EditorHost holds no window ref, and tripwire 6
            // forbids adding observable state): instead we also nil loadedItemId
            // and priorLoadedPath, so if this fires spuriously and the view
            // re-appears, `.task`/`.onChange(of: selectedItemId)` see
            // loadedItemId != item.id and reload — no stuck "Loading…".
            if let doc = document, let path = priorLoadedPath {
                // The window's reference index outlives this host (report
                // plan 8a Task 2): the piece just left is read again from its
                // flushed op log, or the listing keeps its text as of the
                // last settle — the switch path's own edge, mirrored.
                Task { [referenceIndex] in
                    await doc.close()
                    referenceIndex.invalidate(.piece(doc.docId))
                }
                documentStore.unregister(path: path)
            }
            document = nil
            recoveryBannerModel = nil
            // Stopped here as well as in the pane's own `.onDisappear`:
            // nested `.onDisappear` ordering is unreliable on window close,
            // and a poller that outlives its host holds an action that would
            // reload a document nobody is looking at. Dropping the model then
            // keeps a returning host from re-showing a refusal it has not
            // re-derived.
            recoveryPaneModel?.stopWatching()
            recoveryPaneModel = nil
            detachFigureCards()
            loadedItemId = nil
            priorLoadedPath = nil
            // And nothing in flight may bind into a host that has gone: it
            // would register a Document this teardown has already passed.
            loads.abandon()
        }
        // The inspector/goal-indicator metrics mirror now lives entirely in the
        // EditorCoordinator (spec §7): it delivers precomputed `EditorMetrics`
        // via `onMetricsChanged` on its own debounced trailing edge while typing
        // and immediately on attach. The former `.onChange(of: displayText)`
        // mirror + `metricsMirrorTask` here is deleted — re-introducing any
        // read of `document.displayText` into this view's body would reopen the
        // parallel-observable-state cursor races (tripwires 6 and 7).
        .task { await loadDocumentIfNeeded() }
        .background(WindowAccessor(window: $window))
        // The second trigger (the BinderRow.claimFocus double-trigger shape):
        // a load can complete before WindowAccessor resolves the window, and
        // a post made then is dropped by the liveness guard — deliver again
        // when the window arrives. `consumePendingRecoveryFailure` is
        // consume-once, so at most one of the two triggers posts.
        .onChange(of: window) { _, _ in deliverPendingRecoveryNoticeIfPossible() }
        // **The waiting state's own re-attempt** (spec §4.6, P3a Task 8). A
        // piece this Mac may not write yet is waiting for its OPS, and the
        // presenter already routes every `.maugham/ops/` change through
        // `MaughamSidecarPath` — `DocumentStore` posts this for a document
        // nothing has open, which is precisely the waiting one. Guarded on the
        // waiting state AND on the doc id, so an ordinary refusal is never
        // re-attempted (its notice would post again) and another chapter's
        // sync never disturbs this one.
        //
        // **An event arriving while an attempt is in flight is dropped**, and
        // that self-heals rather than stranding the writer: the guard reads
        // `loadOutcome`, which this arm has already cleared, so a second post
        // during the load does nothing — and the attempt it lands in is reading
        // the very files that post was about, since the load globs the whole
        // op-log file set at the moment it runs rather than a snapshot taken
        // when the event fired. If that attempt is somehow too early, it puts
        // the waiting state back and the NEXT arrival tries again; a piece
        // syncing in arrives as a burst of files, not as one.
        .onProjectEvent(.maughamAnnotationsChanged, url: store.url, window: window) { note in
            // (The reference index's own re-read of that piece is the
            // window's: `ReferenceIndexWiring`.)
            guard case .waitingForPiece(let waitingFor, _, _, _) = loadOutcome,
                  note.userInfo?[MaughamEvent.annotationDocIdKey] as? String
                    == waitingFor
            else { return }
            loadOutcome = nil
            loadedItemId = nil
            Task { await loadDocumentIfNeeded() }
        }
    }

    /// RULING-54 (M9-OL-010): post the crash-recovery notice exactly once,
    /// and only when a window exists to render it. Without a window the stamp
    /// stays on the document for the next trigger.
    ///
    /// **Two causes, two sentences** (P3a Task 8). RULING-54's is *we could not
    /// read it, and what could be salvaged is in a record*. The permit's is *we
    /// read nothing and touched nothing* — saying a record was set aside there
    /// would be untrue, and the file is not lost but waiting.
    private func deliverPendingRecoveryNoticeIfPossible() {
        guard window != nil, let doc = document,
              let failure = doc.consumePendingRecoveryFailure() else { return }
        switch failure.cause {
        case .unreadable:
            MaughamEvent.postNotice(
                "Maugham couldn’t recover unsaved keystrokes from your last session "
                + "(\(failure.name): \(failure.reason)). Everything you saved is intact; "
                + "a record of what couldn’t be read was set aside inside the project.",
                projectURL: store.url)
        case .notPermitted:
            MaughamEvent.postNotice(
                "Unsaved keystrokes from an earlier session are still here, "
                + "untouched (\(failure.name)) — \(failure.reason), so they "
                + "haven’t been added to it. They’ll be picked up the next time "
                + "you open it after that changes.",
                projectURL: store.url)
        }
    }

    /// What a document that did not open shows: the recovery ladder when the
    /// refusal was one this ladder owns (spec §3), and otherwise the bare
    /// message the load path has always shown — an unclassified error keeps
    /// today's rendering rather than being dressed up in a pane that offers
    /// rungs it cannot climb.
    ///
    /// Extracted from `body` for the same reason `recoveryBannerInset` is: the
    /// type-check budget (`ProjectWindow.body`'s ceiling, CLAUDE.md).
    @ViewBuilder
    private var recoveryOrPlaceholder: some View {
        if let paneModel = recoveryPaneModel {
            // Keyed on the MODEL's identity, not the view's position. One
            // refusal can follow another (the writer clicks a second broken
            // document), and a swapped-in model at a stable identity restarts
            // nothing: `DocumentRecoveryPane`'s `.task` begins the watch on
            // appear, and its `.onDisappear` stops it — neither fires for an
            // update. The new cause would be shown with no watch behind it
            // while the old cause's poller ran on, holding a callback that
            // reloads a document the writer has left.
            DocumentRecoveryPane(model: paneModel)
                .id(ObjectIdentifier(paneModel))
        } else if let outcome = loadOutcome,
                  case .waitingForPiece(let docId, let sentence, _, _) = outcome,
                  !outcome.lockedPreview.isEmpty || outcome.offersEditAnyway {
            lockedChapter(
                docId: docId, sentence: sentence,
                paragraphs: outcome.lockedPreview,
                offersEditAnyway: outcome.offersEditAnyway)
        } else {
            placeholder(loadOutcome?.sentence ?? "Loading…")
        }
    }

    /// **A locked chapter** (RULING-71): the sentence, Edit Anyway where it is
    /// offered, and the chapter's text under them.
    ///
    /// **Read-only and out of every annotation's and Claude's reach, by
    /// construction:** the paragraphs are plain SwiftUI `Text` with selection
    /// disabled — no `NSTextView`, no `EditorSurface`, no selection for an
    /// annotation command to read — and no `Document` exists or is registered
    /// for this chapter (`document` is nil on this path), which is the only
    /// thing MCP and every annotation verb act on.
    private func lockedChapter(
        docId: String, sentence: String, paragraphs: [String], offersEditAnyway: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "lock")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(sentence)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                if offersEditAnyway {
                    Button("Edit Anyway") { editAnyway(docId: docId) }
                }
            }
            ScrollView {
                // Lazy: a single-file screenplay holds thousands of paragraphs,
                // built only as they scroll in (fix wave M5).
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .textSelection(.disabled)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// **Edit Anyway** (RULING-71): remembered for this window and session on
    /// the store, then the same reload the arrival retry does — this time the
    /// load mints under `LocalWritePermit.mintingAnyway()`.
    private func editAnyway(docId: String) {
        guard case .waitingForPiece(let waitingFor, _, _, true) = loadOutcome,
              waitingFor == docId else { return }
        documentStore.editAnyway(docId: docId)
        loadOutcome = nil
        loadedItemId = nil
        Task { await loadDocumentIfNeeded() }
    }

    /// The recovery banner, or nothing at all. Extracted from `body` for the
    /// same reason every other wall here is (the type-checker budget), and
    /// gated twice — on the doc's own posture and on a minted model — so an
    /// ordinary document's render path is untouched.
    @ViewBuilder
    private func recoveryBannerInset(doc: Document) -> some View {
        if doc.isReadOnlyRecovery, let bannerModel = recoveryBannerModel {
            // Neither action is identity-guarded, and neither needs to be: both
            // are built fresh on every render pass, from the `doc` the body is
            // currently rendering, so a superseded one cannot exist to fire.
            // (The PANE's three actions are the opposite case — minted once
            // with the model, one of them fired by a poller — which is what the
            // recoveryActionIsCurrent guard exists for.)
            RecoveryBanner(
                model: bannerModel,
                onReopen: { Task { await retryFullLoad() } },
                onSetAside: { Task { await quarantineAndContinue() } })
        }
    }

    /// Close whatever is bound (recovery or stale) and run the normal load
    /// again. Reached from `RecoveryBanner`'s Reopen — the writer's own press,
    /// which is the only thing allowed to swap the view under them.
    ///
    /// No `documentStore.unregister` here, and that is not an omission: a
    /// read-only recovery doc is never registered (spec §4), so there is no
    /// registry entry of its own to withdraw.
    private func retryFullLoad() async {
        if let doc = document { await doc.close() }
        document = nil
        recoveryBannerModel = nil
        // Reached from the pane's own auto-open as well as the banner's
        // Reopen, so the ladder must come down here too: if the retry refuses
        // again, the catch below mints a fresh model for the fresh cause, and
        // a stale one left standing would keep polling beside it. Stopped
        // explicitly rather than relying on the watch having returned by
        // itself — it has, when the auto-open is what called this, but the
        // banner's Reopen reaches here with the watch still running.
        recoveryPaneModel?.stopWatching()
        recoveryPaneModel = nil
        loadedItemId = nil
        priorLoadedPath = nil
        await loadDocumentIfNeeded()
    }

    /// Rung 1 (spec §4): bind a read-only partial Document. NEVER registered —
    /// DocumentStore's registry is how MCP resolves open docs, and a
    /// registered partial view would hand Claude the partial state §6 forbids.
    ///
    /// It claims a load generation like every other bind here: the writer's
    /// press can land while a normal load is in flight, and two Documents on
    /// one path would each carry their own `PendingBuffer`.
    private func openReadOnly() async {
        guard let item = currentItem, let path = item.path else { return }
        let generation = loads.claim()
        do {
            let doc = try await DocumentStore.loadManuscript(
                path: path, title: item.title,
                url: try store.resolvedProjectPath(path),
                actor: .author, session: Self.sessionId,
                presenter: documentStore.presenter,
                recovery: .readOnlyPartial,
                through: documentStore)
            guard loads.isCurrent(generation) else {
                await doc.close()
                return
            }
            document = doc
            loadedItemId = item.id
            priorLoadedPath = path
            loadOutcome = nil
            // Symmetry with every other teardown: stop the watch before
            // dropping the model. The pane is about to leave the screen, but
            // its `.onDisappear` cannot run until a render pass this bind
            // precedes, and a poller left running would auto-open editable
            // over the read-only view the writer just asked for.
            recoveryPaneModel?.stopWatching()
            recoveryPaneModel = nil
            recoveryBannerModel = RecoveryBannerModel(
                unreadableFiles: doc.readOnlyRecovery?.unreadableFiles ?? [],
                opsDirectory: store.url.appendingPathComponent(".maugham/ops"))
        } catch {
            guard loads.isCurrent(generation) else { return }
            // The partial view refused too (it can: `nothingUnreadable`, or a
            // directory nothing can enumerate). The pane STAYS — its other
            // rung, Restore from Backup, is still the right offer — so the
            // refusal is told as a notice rather than into a `loadError` the
            // pane is covering (RULING-5: never a silent refusal).
            loadOutcome = .refused(error.localizedDescription)
            MaughamEvent.postNotice(
                "Maugham couldn’t open a read-only view of this document "
                + "(\(error.localizedDescription)).",
                projectURL: store.url)
        }
    }

    /// Rung 3 (spec §5): set the unreadable op-log file(s) aside and open the
    /// document EDITABLE without them. The writer keeps writing; the bytes are
    /// moved, never deleted, and Plan B's return path brings them back — merged,
    /// never overwriting — the moment they read again.
    ///
    /// **Reached from both surfaces**, which is why the decision lives here
    /// rather than in either of them: from the refusal pane, where no `Document`
    /// exists at all, and from the read-only banner, where one does and the
    /// writer has just been stopped from typing. The two differ only in what
    /// they know, and the difference is the first block below.
    ///
    /// It ends in `retryFullLoad()` — the one path that closes what is bound and
    /// runs the ordinary load — so a successful set-aside arrives as an ordinary
    /// editable document, and a still-refusing one arrives as a freshly
    /// classified refusal rather than a stale pane.
    private func quarantineAndContinue() async {
        guard let item = currentItem, let path = item.path else {
            // Both of this function's early exits are a WRITER'S PRESS that
            // achieved nothing, and both were bare returns (the review's M4).
            // Unreachable today by construction — the button only exists on a
            // pane or banner raised for a selected document with a path, and
            // the `targets` list below is non-empty for every cause that offers
            // this rung (`RecoveryPaneModel.offersSetAside`) — so this is the
            // belt, in `openReadOnly`'s catch's shape: RULING-5, never a silent
            // refusal.
            MaughamEvent.postNotice(Self.setAsideNoDocumentNotice, projectURL: store.url)
            return
        }
        guard let docURL = try? store.resolvedProjectPath(path) else {
            MaughamEvent.postNotice(Self.setAsideNoDocumentNotice, projectURL: store.url)
            return
        }
        let opsDir = store.url.appendingPathComponent(".maugham/ops", isDirectory: true)

        // What to move, and the reason each move records. The BANNER is looking
        // at an open partial view, which names EVERY file that failed — a
        // partial open can be blocked by more than one, and setting one aside
        // while leaving its neighbour would refuse the load again for the same
        // reason. The PANE is looking at a refusal, whose cause names the one
        // file the strict load died on. `.icloudNotDownloaded` and
        // `.unlistableOpsDirectory` are absent by construction: neither offers
        // this rung (`RecoveryPaneModel.offersSetAside`), and the `case` below
        // is what makes that a shape rather than a promise.
        var targets: [(url: URL, reason: String)] = []
        if let doc = document, doc.isReadOnlyRecovery,
           let unreadable = doc.readOnlyRecovery?.unreadableFiles {
            targets = unreadable.map {
                (url: opsDir.appendingPathComponent($0.name), reason: $0.reason)
            }
        } else if case .unreadableFile(_, let fileURL, let reason)? = recoveryPaneModel?.cause {
            targets = [(url: fileURL, reason: reason)]
        }
        guard !targets.isEmpty else {
            // The second belt (see the guard above): a press with nothing
            // nameable to move says so instead of returning silently.
            MaughamEvent.postNotice(Self.setAsideNothingToMoveNotice, projectURL: store.url)
            return
        }

        // The id the record is filed under — and the id the return path will
        // look it up by, so it has to be the same one the op log itself is
        // written against. An open doc knows its own. A refusal has no
        // `Document` at all, so it is resolved from the path through
        // `resolveDocId`, the function `Document.load` itself calls — never a
        // second parser (tripwire 19's shape: one implementation, not a
        // stricter local copy).
        let docId: String
        if let doc = document {
            docId = doc.docId
        } else {
            do {
                docId = try resolveDocId(for: docURL)
            } catch {
                loadOutcome = .refused(error.localizedDescription)
                MaughamEvent.postNotice(
                    "Maugham couldn’t work out which document this history "
                    + "belongs to, so it set nothing aside "
                    + "(\(error.localizedDescription)).",
                    projectURL: store.url)
                return
            }
        }

        for target in targets {
            do {
                try OpLogQuarantine.quarantine(
                    fileURL: target.url, docId: docId,
                    reason: target.reason, in: store.url)
            } catch {
                // A throw part-way through leaves some files moved and this one
                // where it was — which is a COHERENT state, not a half-done
                // one: each move is a complete, recorded, reversible act of its
                // own, and nothing here has touched the document. So we stop
                // rather than push past the failure, and say which file and
                // why. No reload is attempted: what the writer is looking at
                // stays put, and their next attempt reclassifies against
                // whatever STILL blocks the load — which is exactly the files
                // that did not move.
                loadOutcome = .refused(error.localizedDescription)
                MaughamEvent.postNotice(
                    "Maugham couldn’t set “\(target.url.lastPathComponent)” aside "
                    + "(\(Self.explainSetAsideFailure(error))). Nothing was lost — "
                    + "any files it did move are kept in the project’s "
                    + "conflicts folder.",
                    projectURL: store.url)
                return
            }
        }
        await retryFullLoad()
    }

    /// Why a set-aside failed, in a sentence. `QuarantineError` is a plain
    /// enum, so its `localizedDescription` is the unhelpful "The operation
    /// couldn’t be completed" — and its one case is one the writer can act on
    /// (by waiting), so it gets its own words. Every other error is a real
    /// filesystem failure whose own description is the better one.
    ///
    /// Reachable from the BANNER only: the pane never offers this rung for a
    /// stub (`RecoveryPaneModel.offersSetAside`), but a partial open names
    /// every file that failed, and one of those can be a file iCloud is still
    /// bringing down.
    private static func explainSetAsideFailure(_ error: Error) -> String {
        guard let quarantineError = error as? QuarantineError else {
            return error.localizedDescription
        }
        switch quarantineError {
        case .datalessStub:
            return "iCloud is still downloading it — it isn’t broken, and "
                 + "moving it now would fight that download"
        }
    }

    /// Point the window's figure cards at this project (report plan 7a Task
    /// 3): the store tells the cache when a figure changes, and a fill reads
    /// through the store (`figureCardInputs`), which opens no figure host.
    private func attachFigureCards() {
        let control = control
        figureCards.onVersionChange = { control.figureCardVersion = $0 }
        documentStore.attachFigureCardCache(figureCards)
        figureCards.attach(FigureCardCache.Source(
            readInLanguage: { [weak documentStore] in await documentStore?.figureCardInputs(language: $0) }))
    }

    /// The host is going: no fill lands, and the store stops telling this
    /// cache; every other window's cards on the project keep refreshing.
    private func detachFigureCards() {
        figureCards.attach(nil)
        documentStore.detachFigureCardCache(figureCards)
    }

    /// Build the EditorSurface configuration wall in a dedicated function so the
    /// `body` type-checker load drops (the extracted-ViewModifier / ProjectWindow
    /// pattern). Pure packaging (hardening Task 2): every closure below is the
    /// same one that used to sit inline in the ~40-param init — same captures
    /// (`doc`/`path`/`um` threaded in, the rest via `self`), same types, same
    /// wiring. The text Binding and its undo-coherent flag are the only
    /// tripwire-sensitive pieces; the Binding stays inline at the call site and
    /// the flag is packaged 1:1 as `consumeUndoCoherentApplyFlag`.
    private func makeSurfaceConfiguration(
        doc: Document, path: String, um: UndoManager?
    ) -> EditorSurfaceConfiguration {
        EditorSurfaceConfiguration(
            presentation: .init(
                theme: userPreferences.theme,
                typography: ProjectStore.effectiveTypography(
                    override: store.manifest.typography,
                    userDefault: userPreferences.typography),
                // The manuscript editor reserves room under each figure line
                // for its thumbnail (plan 3a Task 7), drawn by the overlay the
                // `figureImageResolver` below turns on. The two go together.
                mode: WritingModeFactory.mode(for: path, figureThumbnails: true),
                typewriterScroll: userPreferences.typewriterScroll,
                sentenceFocus: userPreferences.sentenceFocus,
                paragraphFocus: userPreferences.paragraphFocus,
                showElementGutter: store.manifest.showElementGutter ?? true),
            // What the binding's `get` serves (fix I1): the membrane follows it.
            servesTranslatedSurface: translatedSurfaceText != nil,
            control: control,
            // Recovery spec §4: a read-only partial open refuses typing at the
            // AppKit level (Task 4) and answers the attempt by emphasising the
            // banner. Both are `false`/`nil` for an ordinary document, which is
            // the configuration this call site has always produced.
            readOnlyRecovery: doc.isReadOnlyRecovery,
            callbacks: .init(
                // SOURCE carets both ways (fix 2, N6): the coordinator shows
                // this one where the text it holds has it, and tells the
                // source caret back — over a translation, the same
                // paragraph's place — against the ranges of that text.
                initialCursorLocation: doc.cursorLocation,
                onCursorChanged: { offset in
                    doc.cursorLocation = offset
                    // Stash the latest cursor position so Document's V2
                    // task-anchor alignment in setFullText can read it
                    // as the pre-edit cursor input.
                    doc.recordCursorAt(offset)
                },
                onPostEditCursor: { doc.recordPostEditCursor($0) },
                // The identity door (recorded, not guessed): each committed
                // edit, and the facts beside it, for the next setFullText.
                onCommittedEdit: { doc.recordCommittedEdit($0, from: $1) },
                onEditIdentityNote: { doc.noteEditIdentity($0, from: $1) },
                editIdentityDocument: ObjectIdentifier(doc),
                onElementChanged: onElementChanged,
                // The metrics edge (350 ms after typing stops, and on
                // attach) is the open document's settle: the reference index
                // takes its text then, never per keystroke.
                onMetricsChanged: { [referenceIndex] metrics in
                    onMetricsChanged?(metrics)
                    referenceIndex.noteSettled(docId: doc.docId, text: doc.displayText)
                },
                // Every manuscript answers a refused keystroke: the recovery
                // banner as ever, else the quiet line over the text pulses
                // (`.maughamTypingRefused`) instead of AppKit's beep.
                onTypingRefused: {
                    switch Self.typingRefusal(
                        isRecovery: doc.isReadOnlyRecovery,
                        isInReadThrough: ReadThrough.isOn(doc.docId, in: control.readThroughDocIds),
                        isReadingTranslation: control.translationLanguage != nil) {
                    case .recovery: recoveryBannerModel?.noteTypingRefused()
                    case .readThrough: MaughamEvent.post(.maughamTypingRefused, to: .keyWindow)
                    case .none: NSSound.beep()
                    }
                }),
            paragraphProviders: .init(
                wikiLinkResolver: wikiLinkResolver,
                wikiLinkClickResolver: wikiLinkClickResolver,
                // Scope this window's script posts to its project so another
                // window's screenplay re-parse can't relayout this editor or
                // clobber its scene navigator (Channel A, ADR 0017 addendum).
                scriptOriginProjectId: ProjectIdentifier.id(for: store.url),
                // Where a pending place may land (`EditorControl.pendingPlace`).
                documentId: doc.docId,
                // The SOURCE's paragraph ranges: over a translation the
                // coordinator reads its own buffer's (`paragraphRangeNow`).
                paragraphRangeProvider: { paragraphId in
                    doc.displayRange(forParagraphId: paragraphId)
                },
                paragraphLocator: { location in
                    guard let pid = doc.paragraphId(at: location),
                          let range = doc.displayRange(forParagraphId: pid)
                    else { return nil }
                    return (paragraphId: pid,
                            offsetWithinParagraph: location - range.location)
                },
                checkboxToggleHandler: { [documentStore] paragraphId, offset, kind in
                    Self.toggleCheckbox(on: doc, paragraphId: paragraphId, offset: offset, kind: kind,
                                        undoManager: um, documentStore: documentStore)
                },
                paragraphRangeAtLocation: { location in
                    doc.paragraphRange(at: location)
                },
                // The labels the project's OTHER manuscripts define, for a
                // command that mints one (Insert Table; Insert Figure, Task 6).
                // Read off the cached reference index, which holds each
                // piece's live or op-log-derived text (tripwire 20), or walked
                // now while no build has published (whole-branch review I1);
                // this document's own labels come from its live text at the
                // command.
                projectLabelsElsewhere: { [referenceIndex] in
                    referenceIndex.labelsDefined(excluding: doc.docId)
                },
                // The project's sources and targets (plan 3b Task 1): the
                // cached value, never a build.
                referenceIndex: { [referenceIndex] in referenceIndex.index },
                // The caption bar's numbers (report plan 7b Task 8): the
                // tables and figures earlier pieces number, off the same index.
                figureNumbersBefore: { [referenceIndex] in
                    referenceIndex.index.numbersBefore(docId: doc.docId)
                },
                // The profile colours a problem underline (plan 3b Task 6):
                // red for what a Report refuses to publish on, amber otherwise.
                projectProfile: { [store] in store.manifest.profile },
                // Image figures (plan 3a Task 6, report plan 6a Task 9):
                // Insert Figure…, an image drop and an image paste make an
                // image figure of this document's piece in `figures/` and hand
                // back its path relative to the document. A failure is told
                // on the notice banner.
                figureImporter: { [store] url, taken in
                    try await FigureIngest.importImage(url, documentId: doc.docId,
                                                       documentPath: path, taken: taken,
                                                       store: store)
                },
                // Insert ▸ Table (report plan 7b Task 4) and Convert to Table
                // Figure (Task 5): a table figure of this document's piece —
                // a 3×3 header-row one, or the pipe table's cells — its line
                // path relative to the document; the coordinator writes the line.
                tableFigureMaker: { [store] request in
                    try await FigureIngest.makeTableFigure(documentId: doc.docId,
                                                           documentPath: path, request: request,
                                                           store: store)
                },
                // Insert ▸ Existing Figure… (report plan 8b Task 3): the
                // window's listing, parked figures left out by this editor's
                // cards, used read from the listing and the editor's live
                // text and every other open document's (a line placed there
                // since the settle), a used figure's label off its line in the
                // cached index — at the command, never per keystroke.
                existingFigures: { [figureListing, figureCards, referenceIndex, store, documentStore] liveText in
                    let records = store.manifest.figures ?? []
                    let index = referenceIndex.index
                    return ExistingFigurePicker.entries(
                        listing: figureListing?.rows ?? [], records: records,
                        isParked: { figureCards.model(forFigureId: $0)?.kind == .parked },
                        documentPath: path, docId: doc.docId,
                        live: ExistingFigurePicker.liveUses(in: liveText, records: records,
                                                            documentPath: path),
                        elsewhere: ExistingFigurePicker.liveUsesElsewhere(
                            in: Self.otherOpenTexts(documentStore, excluding: doc.docId, store: store),
                            records: records),
                        lineLabel: { _, use in
                            index.numberedLines.first {
                                $0.docId == use.docId && $0.line == use.lineIndex
                            }?.targetLabel
                        },
                        pieceTitle: { FigureSectionVerbs.pieceTitle($0, in: store.manifest.structure) })
                },
                // The store's answer at the choice: the cards can lag.
                existingFigureIsParked: { [documentStore] figureId in
                    (try? await documentStore.figureIsParked(figureId)) ?? false
                },
                commandFailureReporter: { [store] message in
                    MaughamEvent.postNotice(message, projectURL: store.url)
                },
                // The thumbnail under each figure line (plan 3a Task 7): a
                // figure path resolves from this document's own project-relative
                // path, as publishing resolves it. Called off the main thread.
                figureImageResolver: { [projectURL = store.url] figurePath in
                    FigureImageResolver.resolve(
                        figurePath, piecePath: path, projectURL: projectURL,
                        allowed: FigureThumbnailStore.triedExtensions)
                },
                // The card under each figure line (report plan 7a Task 4): the
                // window's cached model, memory only; a miss is nil and keeps
                // the placeholder room until the fill lands (R7a-2).
                figureCardModel: { [figureCards] linePath in
                    figureCards.model(forLinePath: linePath, documentPath: path)
                },
                // What each figure line names (report plan 7b Task 7), for
                // its diagnostic: the cache's status, memory only. Before the
                // first fill a path that is not local is still said (the
                // rule is lexical); the registry's answers wait for the fill.
                figureLineStatus: { [figureCards] linePath in
                    if let status = figureCards.status(forLinePath: linePath, documentPath: path) {
                        return status
                    }
                    if case .notLocal = FigurePathRule.lexical(linePath, piecePath: path) { return .notLocal }
                    return nil
                },
                // The parked figures' labels (plan 9a I3): a reference to one
                // says "in Research now", as Publish does. Memory only.
                parkedFigureLabels: { [figureCards] in figureCards.parkedLabels },
                // A table card expanded in place into its grid (report plan
                // 7c Task 6): the window's stores, this document's path.
                figureGridOpening: .window(store: documentStore, projectStore: store, documentPath: path,
                                           presence: figureGridPresence, windows: figureWindows,
                                           piece: doc.docId)),
            reviewProviders: .init(
                createAnnotationHandler: { kind, paragraphId, span, body, suggestedText in
                    // Annotation creation is an op-log append, not a text
                    // mutation — it doesn't write the editor binding, so the
                    // applyExternalText tripwires (6/7) don't apply. The
                    // Annotations pane re-renders automatically off the
                    // Document's `annotationsVersion` bump (invalidated
                    // inside addAnnotation). The handler is async so the
                    // coordinator can await this append, then re-pull the
                    // annotation set and refresh the crafted marks — so a
                    // just-created annotation renders immediately in review
                    // mode without a toggle.
                    try? await doc.addReviewerAnnotation(
                        kind: kind,
                        paragraphId: paragraphId,
                        span: span,
                        body: body,
                        suggestedText: suggestedText,
                        authorName: userPreferences.collaboratorDisplayName,
                        // The pass the writer is working this piece through
                        // (M3 P2 Task 8), so the note lands in that pass's
                        // queue. Nil when no pass is active: the note is the
                        // writer's own (Mine in To resolve), in no pass.
                        reviewPassId: activeReviewPassId(doc.docId))
                },
                reviewParagraphTextProvider: { pid in
                    doc.paragraph(id: pid).map {
                        RenderFilter.stripTaskAnchorsInline($0)
                    }
                },
                reviewParagraphRangeProvider: { pid in
                    doc.displayRange(forParagraphId: pid)
                },
                marginParagraphRangesProvider: { doc.displayRanges() },
                // Pull-on-demand: the coordinator invokes this when entering
                // review (membrane toggle OR fresh launch) and when a note's
                // jump needs its span before review has resolved any marks
                // (`navigateToAnnotation`) — never per keystroke. NOT gated
                // on isReviewMode: the first toggle's entry happens while
                // isReviewMode is still flipping.
                reviewAnnotationsProvider: { Self.reviewRenderSet(doc) },
                // Local reviewer name — gates Edit/Delete on margin cards.
                reviewLocalAuthorName: { userPreferences.collaboratorDisplayName }),
            // Interactive margin-card actions (Part 1). Each is an op-log
            // append routed through Document — NOT a text-binding write, so
            // the applyExternalText tripwires (6/7) don't apply. The
            // coordinator refreshes its marks from the provider after each.
            annotationActions: .init(
                reviewAcceptHandler: { id in
                    do {
                        // `mayWrite` is the window's yield-aware posture
                        // (#79), asked at the press and again inside the
                        // suggestion's ⌘Z and ⇧⌘Z (`InlineToggleUndo`'s shape).
                        try await Self.acceptFromCard(id, on: doc, undoManager: um,
                                                      documentStore: documentStore)
                    } catch AnnotationAcceptError.paragraphChangedDuringThePress {
                        // A merge changed the paragraph during the press,
                        // which wrote nothing but the typing (review C1).
                        // The pane's stale confirm, in its own words; "Apply
                        // anyway" is the second press, on the merged text.
                        await Self.acceptFromCardAgain(id, on: doc, undoManager: um,
                                                       documentStore: documentStore)
                    } catch let error as AnnotationAcceptError {
                        // RULING-5's told-why half on the margin-card surface —
                        // a try? here was the branch review's silent-refusal
                        // catch. Same words as the pane's alert.
                        await MainActor.run {
                            let alert = NSAlert()
                            alert.messageText = "This suggestion can no longer be applied"
                            alert.informativeText = Self.cardRefusalText(error)
                            alert.alertStyle = .informational
                            alert.runModal()
                        }
                    } catch {
                        documentLog.error("margin-card accept failed for \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                },
                reviewRejectHandler: { id in
                    // The card has no reasoning field; the reason-capture sheet
                    // stays in the Annotations pane. A card-reject records no
                    // reason (a follow-up could surface the sheet from here).
                    try? await doc.rejectAnnotation(id: id, undoManager: um)
                },
                reviewStetHandler: { id in
                    // M3 P2's fourth resolution. Like reject, the card has no
                    // reasoning field — a stet needs none: the answer IS "no
                    // change", and the pane is where a writer explains one.
                    try? await doc.stetAnnotation(id: id, undoManager: um)
                },
                reviewArchiveHandler: { id in
                    try? await doc.archiveAnnotation(id: id, undoManager: um)
                },
                reviewReplyHandler: { [documentStore] id, reply in
                    try? await doc.acceptAnnotation(
                        id: id, userResponse: reply, undoManager: um,
                        mayWrite: Self.mayWriteText(documentStore, docId: doc.docId))
                },
                reviewEditHandler: { id, newBody, newSuggested in
                    try? await doc.editReviewerAnnotation(
                        id: id,
                        newBody: newBody,
                        newSuggestedText: newSuggested,
                        authorName: userPreferences.collaboratorDisplayName,
                        undoManager: um)
                },
                reviewWithdrawHandler: { id in
                    try? await doc.withdrawReviewerAnnotation(
                        id: id,
                        authorName: userPreferences.collaboratorDisplayName,
                        undoManager: um)
                }),
            consumeUndoCoherentApplyFlag: { doc.consumeUndoCoherentApplyFlag() },
            // The Insert menu answers the manuscript editor of a Markdown piece
            // and no other surface (plan 3a Task 4). This is the one file that
            // may set it (`InsertCommandTests`' census).
            answersInsertCommands: !DocumentFormat.ofManuscript(path: path).isScreenplay)
    }

    /// Re-derive the read-only translation surface for the live document, or
    /// clear it when no language is selected (Task 11). Pulls the persisted
    /// translation records for `control.translationLanguage`, derives against the
    /// live doc's authoritative `sequence`/`paragraphs`, and joins the entries in
    /// order as `translatedText ?? sourceText` with the pinned `"\n\n"` separator
    /// (the same render `ProjectStoreASTSource` uses for publish). Called only on
    /// explicit events (language change, annotationsVersion tick while in mode,
    /// re-mount) — never off `displayText` — so it stays one-way threaded state,
    /// not parallel observable state feeding the binding (tripwire 6).
    private func recomputeTranslatedSurface(doc: Document) {
        guard let language = control.translationLanguage else {
            translatedSurfaceText = nil
            control.translationBadges = .empty
            return
        }
        let derivedSurface = Self.derivedSurface(
            records: Result { try TranslationStore.loadMerged(
                forDocId: doc.docId, language: language, in: store.url) },
            sequence: doc.sequence, paragraphs: doc.paragraphs, language: language,
            showsSourceUnder: control.showsSourceUnder, isScreenplay: isScreenplay)
        adopt(derivedSurface)
    }

    /// The trailing-edge refresh's delay (fix I4): longer than a typing
    /// burst's flush interval, so a writer typing in another window costs a
    /// reading window one refresh per pause, not one per burst.
    static let surfaceRefreshDelayMs = 400

    /// **The refresh, off the main actor** (fix I4): the source is snapshotted
    /// here, the translation read and the surface derived detached, and the
    /// result adopted only if nothing it was asked for has moved since.
    private func refreshTranslatedSurface(doc: Document) async {
        guard let language = control.translationLanguage else { return }
        let shows = control.showsSourceUnder
        let screenplay = isScreenplay
        let sequence = doc.sequence, paragraphs = doc.paragraphs
        let docId = doc.docId, url = store.url
        let derived = await Task.detached(priority: .userInitiated) {
            Self.derivedSurface(
                records: Result { try TranslationStore.loadMerged(forDocId: docId, language: language, in: url) },
                sequence: sequence, paragraphs: paragraphs, language: language,
                showsSourceUnder: shows, isScreenplay: screenplay)
        }.value
        guard !Task.isCancelled, document === doc, control.translationLanguage == language,
              control.showsSourceUnder == shows else { return }
        adopt(derived)
    }

    /// Takes a derived surface: an unchanged one touches nothing, so no swap
    /// and no restyle follow (fix I4).
    private func adopt(_ derived: DerivedSurface) {
        if translatedSurfaceText != derived.text { translatedSurfaceText = derived.text }
        if control.translationBadges != derived.model { control.translationBadges = derived.model }
    }

    private var isScreenplay: Bool {
        currentItem?.path.map { DocumentFormat.ofManuscript(path: $0).isScreenplay } ?? false
    }

    /// A translated surface and its badge model.
    struct DerivedSurface: Equatable, @unchecked Sendable {
        let text: String
        let model: EditorControl.TranslationBadgeModel
    }

    /// **The read-only translated surface, derived** — pure over the records
    /// read (or why they could not be), the source's order and text, the
    /// language and the two display choices. Callable off the main actor.
    nonisolated static func derivedSurface(
        records: Result<[TranslationRecord], Error>, sequence: [String],
        paragraphs: [String: String], language: String,
        showsSourceUnder: Bool, isScreenplay: Bool
    ) -> DerivedSurface {
        let loaded: [TranslationRecord]
        switch records {
        case .success(let read): loaded = read
        case .failure(let error):
            // **The pane says why instead of showing the source** (P2a D0). A
            // skipped actor file would render this document's paragraphs as
            // `missing` and fall back to source text — a read-only surface
            // that LOOKS like an untranslated manuscript, over a translation
            // that is sitting on disk intact. The refusal's own sentence names
            // the file, and the badges go empty so nothing claims coverage.
            return DerivedSurface(text: translationSurfaceRefusal(error), model: .empty)
        }
        let derived = TranslationDeriver.derive(
            records: loaded, sequence: sequence,
            paragraphs: paragraphs, language: language)
        // The badge overlay measures ¶ ranges by accumulating each entry's OWN
        // text (TranslationBadgeLayout.ranges) rather than re-splitting a
        // joined string, so hand it the same per-block text the buffer swap
        // joins — same bytes as `translatedSurfaceText` below, just chunked
        // per paragraph (Task 12 fix round 1).
        //
        let badgeEntries = reviewBadgeEntries(
            from: derived.entries, showsSourceUnder: showsSourceUnder, isScreenplay: isScreenplay)
        return DerivedSurface(text: TranslationBadgeLayout.surface(entries: badgeEntries),
                              model: EditorControl.TranslationBadgeModel(
                                entries: badgeEntries, orphans: derived.orphans))
    }

    /// Every OTHER open document's live text, with its manuscript path — what
    /// Insert ▸ Existing Figure… reads for lines placed since the settle.
    @MainActor static func otherOpenTexts(_ documentStore: DocumentStore, excluding docId: String,
                                          store: ProjectStore) -> [(docId: String, path: String, text: String)] {
        documentStore.allOpenDocuments().compactMap { open in
            guard open.docId != docId,
                  let path = TreeWalk.find(id: open.docId, in: store.manifest.structure)?.path else { return nil }
            return (docId: open.docId, path: path, text: open.displayText)
        }
    }

    /// What the read-only translation surface shows when the read refuses
    /// (P2a D0). Pure + static so `EditorHostTranslationSurfaceTests` can pin
    /// that the file's own name reaches the writer without an AppKit surface.
    nonisolated static func translationSurfaceRefusal(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Build the per-paragraph entries of the read-only translated surface
    /// from a derived translation. This is the ONE place that surface's text
    /// is constructed — the buffer (`translatedSurfaceText`, joined by
    /// `TranslationBadgeLayout.surface`), the badge ranges, the source inks
    /// and the translation pane all derive from these entries, so stripping
    /// inline task anchors here keeps them byte-consistent and anchor-free. A
    /// `missing` paragraph falls back to its source text, which can carry
    /// `<!--t-XXXX-->` anchors; without this strip they'd render raw.
    ///
    /// **The source under each paragraph** (shell p4 Task 8), when
    /// `showsSourceUnder`: drawn under a paragraph that HAS a translation
    /// (`sourceUnder`). Off, the surface is byte-for-byte the surface before
    /// there was a source under it (`TranslationSourceUnderTests`).
    ///
    /// **A screenplay keeps its structure**: its translated text carries the
    /// source's elements (`TranslatedFountainStructure.displayText`, the rule
    /// Publish renders by — the source element wins), and its source sits a
    /// blank line under it, so each half parses as its own block.
    ///
    /// Pure + static so `EditorHostTranslationSurfaceTests` and
    /// `TranslationSourceUnderTests` pin it without an AppKit surface.
    nonisolated static func reviewBadgeEntries(
        from entries: [TranslatedDocument.Entry],
        showsSourceUnder: Bool = false,
        isScreenplay: Bool = false
    ) -> [TranslationBadgeLayout.Entry] {
        entries.map { entry in
            let shown = isScreenplay
                ? TranslatedFountainStructure.displayText(for: entry)
                : (entry.translatedText ?? entry.sourceText)
            let text = RenderFilter.stripTaskAnchorsInline(shown)
            let source = showsSourceUnder
                ? sourceUnder(entry, shownAs: text, isScreenplay: isScreenplay) : nil
            return TranslationBadgeLayout.Entry(
                paragraphId: entry.paragraphId, text: text, source: source,
                status: entry.status,
                sourceSeparator: isScreenplay
                    ? TranslationBadgeLayout.screenplaySourceSeparator
                    : TranslationBadgeLayout.proseSourceSeparator)
        }
    }

    /// **The source drawn under one paragraph, or nil.** Nil where the
    /// paragraph has no translation (its source is already the text — shown
    /// once, never twice), where the source is blank or says exactly what the
    /// translation says (a verbatim paragraph), and under a figure or a table:
    /// a second figure line would draw a second picture, and a second table a
    /// second grid, for a caption or a cell the Publish pages carry anyway.
    nonisolated static func sourceUnder(_ entry: TranslatedDocument.Entry, shownAs text: String,
                            isScreenplay: Bool) -> String? {
        guard entry.translatedText != nil else { return nil }
        let source = RenderFilter.stripTaskAnchorsInline(entry.sourceText)
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              source != text else { return nil }
        if !isScreenplay, source.hasPrefix("![") || source.contains("|") {
            switch ManuscriptBlocks.parse(source).first?.block {
            case .figure?, .table?: return nil
            default: break
            }
        }
        return source
    }

    private var currentItem: StructureItem? {
        guard let id = selectedItemId else { return nil }
        return TreeWalk.find(id: id, in: store.manifest.structure)
    }

    /// **Whether `item` is a manuscript this host loads**: a document with a
    /// path, and never a Collection's reference piece — whose path is its
    /// `.maugham-link.json`, and which a promotion turns the open piece into
    /// while this host is still mounted on it (shell p4 Task 11). Static +
    /// pure for `EditorHostReloadPredicateTests`.
    static func loadsAsAManuscript(_ item: StructureItem) -> Bool {
        item.type == .document && item.path != nil && item.pieceKind != .reference
    }

    /// **What the review render draws beside the text** (shell p5 Task 2):
    /// the open notes a person wrote, through the margin's one predicate
    /// (`MarginMarks.drawnBesideTheText`). Claude's notes stay in To resolve
    /// under read-through too — the owner's answer of 2026-11-22 (ADR 0027
    /// §1, amended). Every push and pull of `reviewAnnotations` reads this.
    static func reviewRenderSet(_ doc: Document) -> [Annotation] {
        MarginMarks.drawnBesideTheText(doc.annotations(filter: AnnotationFilter(statuses: [.open])),
                                       owner: doc.noteOwner)
    }

    // MARK: - The decisions' handlers (read-through: typing off, decisions on)

    /// The margin card's words for a refused accept.
    static func cardRefusalText(_ error: AnnotationAcceptError) -> String {
        switch error {
        case .suggestionAnchorLost:
            return "The passage it would replace is no longer in the paragraph, so applying it could put the replacement in the wrong place. The suggestion stays open — ask Claude for a fresh one against the current text."
        case .suggestionChangedSinceApplied:
            return SuggestionSplice.changedSinceAppliedSentence
        case .suggestionParagraphReshaped(let why):
            return SuggestionSplice.reshapedSentence(why)
        case .paragraphChangedDuringThePress:
            // The card asks the stale confirm for this one instead
            // (`acceptFromCardAgain`); never reached from the card.
            return ResolveDialogs.staleConfirmMessage
        }
    }

    /// **What a decision asks before it writes**: the window's yield-aware
    /// posture (#74, #79), asked at the press and again inside every undo and
    /// redo. Never the editor's membrane or `isEditable`: a decision passes in
    /// read-through (`ReadThroughDecisionTests` runs through these).
    static func mayWriteText(_ documentStore: DocumentStore?, docId: String) -> @MainActor () -> Bool {
        { [weak documentStore] in documentStore?.posture(forDocId: docId).allows(.writeText) ?? false }
    }

    /// **A checkbox click's flip** (`checkboxToggleHandler`): through
    /// `Document.setParagraph`, never `applyExternalText` (tripwire 7). ⌘Z is
    /// a guarded flip-back (`InlineToggleUndo`, which sets the undo-coherent
    /// flag so the buffer replace keeps the fresh registration).
    static func toggleCheckbox(on doc: Document, paragraphId: String, offset: Int,
                               kind: DocumentFormat, undoManager um: UndoManager?,
                               documentStore: DocumentStore?) {
        guard let para = doc.paragraph(id: paragraphId) else { return }
        let flipped: String
        switch kind {
        case .markdown:
            flipped = MarkdownCheckboxScanner.flipBracket(in: para, atUTF16Offset: offset)
        case .fountain:
            flipped = FountainBoneyardScanner.flipTodoDone(in: para, atUTF16Offset: offset)
        }
        guard flipped != para else { return }
        InlineToggleUndo.perform(
            on: doc, paragraphId: paragraphId, prior: para, flipped: flipped, undoManager: um,
            mayWrite: mayWriteText(documentStore, docId: doc.docId))
    }

    /// **The margin card's Accept** (`reviewAcceptHandler`), undoable on `um`.
    static func acceptFromCard(_ id: String, on doc: Document, undoManager um: UndoManager?,
                               documentStore: DocumentStore?) async throws {
        try await doc.acceptAnnotation(id: id, undoManager: um,
                                       mayWrite: mayWriteText(documentStore, docId: doc.docId))
    }

    /// **The card's stale confirm, after a press a merge refused** (review
    /// C1): the pane's words; "Apply anyway" is the second press, on the
    /// merged text, and only the writer's answer repeats it.
    static func acceptFromCardAgain(_ id: String, on doc: Document, undoManager um: UndoManager?,
                                    documentStore: DocumentStore?) async {
        let again = await MainActor.run {
            let alert = NSAlert()
            alert.messageText = ResolveDialogs.staleConfirmTitle
            alert.informativeText = ResolveDialogs.staleConfirmMessage
            alert.addButton(withTitle: "Apply anyway")
            alert.addButton(withTitle: "Cancel")
            return alert.runModal() == .alertFirstButtonReturn
        }
        guard again else { return }
        do {
            try await acceptFromCard(id, on: doc, undoManager: um, documentStore: documentStore)
        } catch AnnotationAcceptError.paragraphChangedDuringThePress {
            await acceptFromCardAgain(id, on: doc, undoManager: um, documentStore: documentStore)
        } catch let error as AnnotationAcceptError {
            await MainActor.run {
                let alert = NSAlert()
                alert.messageText = "This suggestion can no longer be applied"
                alert.informativeText = cardRefusalText(error)
                alert.alertStyle = .informational
                alert.runModal()
            }
        } catch {
            documentLog.error("margin-card accept failed for \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// **Who answers a keystroke the view refused** (shell read-through Task
    /// 2): a read-only recovery's banner; a piece in read-through, or a
    /// translation, by the quiet line over the text pulsing once
    /// (`.maughamTypingRefused`); otherwise AppKit's beep.
    static func typingRefusal(isRecovery: Bool, isInReadThrough: Bool,
                              isReadingTranslation: Bool) -> TypingRefusal {
        if isRecovery { return .recovery }
        if isInReadThrough || isReadingTranslation { return .readThrough }
        return .none
    }

    /// Whether the bound document must be (re)loaded for the given item.
    /// True when nothing (or a different item) is loaded — the original
    /// selection-change case — AND when the SAME item's on-disk path changed
    /// (rename/tidy moved the file; the typed mover closed the open Document,
    /// so the husk must be replaced by a fresh load from the new path). Also
    /// true when a prior load failed (`loadedPath` nil), so the next trigger
    /// retries instead of sticking on "Loading…". And true when the held
    /// Document is CLOSED (F7 final round, C1): the store closes a registered
    /// Document out from under this host when another device removes the piece
    /// or this Mac trashes it, and when the piece comes back at the same path
    /// with the same id nothing else here asks for a reload — the husk would be
    /// bound and every keystroke dropped. Static + pure for
    /// `EditorHostReloadPredicateTests`.
    static func needsReload(
        itemId: String, path: String,
        loadedItemId: String?, loadedPath: String?,
        loadedIsClosed: Bool
    ) -> Bool {
        loadedIsClosed || loadedItemId != itemId || loadedPath != path
    }

    /// Whether a recovery action minted against `minted` may still act.
    ///
    /// The refusal pane's two actions are minted ONCE, when a cause is
    /// classified, and one of them is fired by a poller rather than by a press:
    /// the iCloud rung opens the document by itself the moment the file lands.
    /// A `View` is a struct, so those closures carry the value of
    /// `selectedItemId` — a `let` — from the moment they were built, and the
    /// writer is free to select another document while the poll runs. Firing
    /// stale, the action would close the document the writer is now in and
    /// re-bind the one they left, with the binder still highlighting the other:
    /// no words lost (the close flushes), but the wrong manuscript silently on
    /// screen, which is the race class tripwires 2/3/6/7 exist for.
    ///
    /// `recoveryPaneModel` is `@State`, so a read through it inside the closure
    /// sees LIVE storage rather than the captured copy — the one channel by
    /// which these closures can learn that the world moved. Identity, not the
    /// cause: a second refusal for the same reason on a different document is
    /// still a different pane.
    ///
    /// Static + pure so `EditorHostRecoveryActionGuardTests` can pin the rule
    /// without a window (the `needsReload` precedent).
    static func recoveryActionIsCurrent(
        minted: RecoveryPaneModel?, current: RecoveryPaneModel?
    ) -> Bool {
        guard let minted else { return false }
        return minted === current
    }

    /// The two notices `quarantineAndContinue` posts when a writer's press
    /// cannot proceed at all. Both are belts over states unreachable by
    /// construction today; both are `static let` so the copy is pinnable
    /// without mounting a window (`RecoveredHistorySheet.documentClosedReason`'s
    /// discipline), and both say "set aside" — the internal term never reaches
    /// the writer.
    static let setAsideNoDocumentNotice =
        "Maugham couldn’t tell which file this document is, so it set nothing aside."
    static let setAsideNothingToMoveNotice =
        "Maugham couldn’t tell which part of this document’s history to set aside, "
        + "so it set nothing aside."

    /// Maps the outcomes of an auto-return sweep (Task 6) to the notice text
    /// to post, or nil when nothing should be said. Silence is deliberate for
    /// `.stillUnreadable`/`.corrupt` — the writer never asked for this
    /// attempt, so the standing History-pane notice (`HistoryPane.quarantineNotice`)
    /// is the only surface a held record needs. `.returned`/`.supersededBySync`
    /// share one sentence, orphan counts summed across every record the sweep
    /// touched, via the SAME copy `HistoryPane`'s explicit Retry button uses
    /// (`recoveredHistoryNotice(orphanCount:)`) — one sentence, one place it's
    /// worded.
    ///
    /// Static + pure so a unit test can pin the mapping without mounting a
    /// window — the `needsReload`/`recoveryActionIsCurrent` precedent above.
    static func autoReturnNotice(outcomes: [ReturnOutcome]) -> String? {
        var reports: [RecoveredHistoryReport] = []
        for outcome in outcomes {
            switch outcome {
            case .returned(let report), .supersededBySync(let report):
                reports.append(report)
            case .stillUnreadable, .corrupt, .setAsideByProvenance:
                // `.setAsideByProvenance` joins the silent arm for a stronger
                // reason than the other two: a `.lines` record is not a file
                // waiting to come back, so there is no report to aggregate and
                // never will be. Task 6 keeps such records out of the sweep's
                // input entirely; this arm is the belt.
                break
            }
        }
        guard !reports.isEmpty else { return nil }
        // The sweep's own aggregate rather than a running total: one place
        // decides what several returns add up to, and it is the same one the
        // History pane's Retry hands to the sheet.
        let sweep = RecoveredHistoryReport.aggregate(reports)
        return HistoryPane.recoveredHistoryNotice(orphanCount: sweep.orphans.count)
    }

    /// Whether the History pane's picture of this doc's set-aside history is
    /// now stale — the ONE decision behind the ONE post. Two causes: this load
    /// set lines aside (a new `.lines` record the pane has never seen), or the
    /// auto-return sweep changed a `.file` record on disk. Either is a change
    /// to what that pane draws, and the pane is in another column with its own
    /// load, so it is told once and told the same way.
    ///
    /// Static + pure so the OR is pinnable without a window, like its two
    /// neighbours.
    static func quarantineRecordsChanged(
        setAsideAtLoad: Bool, outcomes: [ReturnOutcome]
    ) -> Bool {
        setAsideAtLoad || autoReturnChangedARecord(outcomes: outcomes)
    }

    /// Whether a sweep changed any record ON DISK — `.returned` and
    /// `.supersededBySync` each rewrite a sidecar and take a record out of the
    /// held set; `.stillUnreadable`/`.corrupt` leave everything as it was.
    ///
    /// Separate from `autoReturnNotice` on purpose, though today they answer
    /// nil/false together: this one decides whether OTHER surfaces showing
    /// those records are now stale, and tying that to whether a sentence was
    /// worth saying would make the pane's freshness a property of the copy.
    static func autoReturnChangedARecord(outcomes: [ReturnOutcome]) -> Bool {
        outcomes.contains {
            switch $0 {
            case .returned, .supersededBySync: return true
            case .stillUnreadable, .corrupt, .setAsideByProvenance: return false
            }
        }
    }

    private func loadDocumentIfNeeded() async {
        guard let item = currentItem,
              Self.loadsAsAManuscript(item),
              let path = item.path,
              Self.needsReload(
                  itemId: item.id, path: path,
                  loadedItemId: loadedItemId, loadedPath: priorLoadedPath,
                  loadedIsClosed: document?.isClosed ?? false)
        else { return }
        // Claimed BEFORE the first suspension: everything from here on may be
        // superseded, and only the newest claim may write the markers below.
        let generation = loads.claim()
        // A refusal belongs to the selection that raised it, and this host
        // KEEPS ITS IDENTITY across a document switch (ProjectWindow's
        // `manuscriptEditor` layers rather than branches, so nothing unmounts).
        // Left standing, the previous document's pane stays on screen for the
        // whole of this load with its poller running — and that poller holds an
        // action minted against the previous selection. Stopped and dropped
        // HERE rather than left to the view's `.onDisappear`, which cannot run
        // until a render pass this suspension precedes.
        recoveryPaneModel?.stopWatching()
        recoveryPaneModel = nil
        // The outgoing doc's pending metrics mirror is cancelled inside the
        // coordinator's own teardown/attach now (a doc switch makes a fresh
        // EditorSurface via `.id(path)`, whose coordinator's `attach` cancels
        // any stranded debounced metrics post and delivers the new doc's
        // metrics immediately). No EditorHost-side cancel is needed.
        // Tear down any prior document before loading the new one. close()
        // flushes the pending typing-burst + pending autosave (T6) so a
        // fast-fingered doc switch never drops unflushed paragraph changes.
        if let prior = document, let priorPath = priorLoadedPath {
            await prior.close()
            documentStore.unregister(path: priorPath)
            // The piece just left, now flushed and closed: the reference
            // index reads it again from its op log, whatever the new
            // document's mount does (plan 3b Task 1 fix round 1, I1).
            referenceIndex.invalidate(.piece(prior.docId))
        }
        // **A promotion holds this piece** (shell p4 Task 11): its file is
        // staged away, and a `Document` loaded now would register at the old
        // path and write the file back there. Wait for the promotion to give
        // the path back, then ask again what the item is: after a failure the
        // same loose piece at the same path, which loads; after a success a
        // reference, which never does (the centre shows its card). A new piece
        // an import is still landing is held the same way, and opens here once
        // it has landed.
        if documentStore.isWithdrawn(path: path) {
            await documentStore.waitWhileWithdrawn(path: path)
            guard loads.isCurrent(generation), let now = currentItem,
                  Self.loadsAsAManuscript(now), now.id == item.id, now.path == path
            else { return }
        }
        do {
            // Through the promotion door (fix round 1, I1): a path a
            // promotion took while this load was reading, or one a finished
            // promotion turned into a reference's, is closed and refused
            // there (caught below: `withdrawalReturns` loads again).
            let doc = try await DocumentStore.loadManuscript(
                path: path, title: item.title,
                url: try store.resolvedProjectPath(path),
                actor: .author,
                session: Self.sessionId,
                presenter: documentStore.presenter,
                editingAnyway: documentStore.isEditingAnyway(docId: item.id),
                through: documentStore)
            // Superseded while we were in file I/O — the writer clicked on, or
            // this view went away. Never register it and never write the
            // markers; close it, or it deallocates with a pending buffer and
            // the load that IS wanted is the one left looking stale.
            guard loads.isCurrent(generation) else {
                await doc.close()
                return
            }
            // A promotion took the path while this load was reading it, or a
            // promotion came and went across the whole load: the `Document`
            // is registered only if the item is still this loose piece at
            // this path (fix round 1, M2) — never over a file being staged
            // away, never at a reference's old path.
            guard !documentStore.isWithdrawn(path: path),
                  let still = currentItem, Self.loadsAsAManuscript(still),
                  still.id == item.id, still.path == path else {
                await doc.close()
                return
            }
            documentStore.register(document: doc, for: path)
            document = doc
            loadedItemId = item.id
            priorLoadedPath = path
            // The surface a carried language reads in is this document's from
            // its first frame — never the chapter just left (shell p4 Task 8).
            recomputeTranslatedSurface(doc: doc)
            loadOutcome = nil
            // A document that opened has no refusal to show: the ladder goes
            // away with the failure that raised it. This is the belt — the
            // stop-and-drop before the load's first suspension (defence 1)
            // has already cleared it, and this ALSO clears whatever a
            // re-entrant refusal minted while we were in file I/O.
            recoveryPaneModel = nil
            // Recovery spec §4: mint the banner only for a doc that came back
            // read-only. `Document.load`'s ordinary path leaves
            // `readOnlyRecovery` nil, so this is nil for every normal load and
            // the render path above is unchanged.
            recoveryBannerModel = doc.readOnlyRecovery.map {
                RecoveryBannerModel(
                    unreadableFiles: $0.unreadableFiles,
                    opsDirectory: store.url.appendingPathComponent(".maugham/ops"))
            }
            // RULING-54 (M9-OL-010): the crash-recovery failure is stamped on
            // the doc by `Document.load` and delivered HERE, where a window
            // can exist — a load-time post from a windowless context was
            // dropped by the liveness guard and then destroyed on close.
            deliverPendingRecoveryNoticeIfPossible()
            // Plan B (spec §5's return path), Task 6: a document that just
            // bound normally tries its own held quarantine records without
            // being asked. Guarded on `!doc.isReadOnlyRecovery` — a recovery
            // bind is read-only by definition (spec §4) and must never touch
            // quarantine bookkeeping.
            if !doc.isReadOnlyRecovery {
                let autoReturnDocId = doc.docId
                let autoReturnProjectURL = store.url
                // Signed op log P1: the load may have SET ASIDE lines
                // something other than Maugham wrote, filing a `.lines`
                // record. Like the pending-recovery stamp, the load says
                // nothing itself — a windowless post is dropped by the
                // liveness guard — so the fact rides here as a value and
                // joins the one post below.
                let setAsideAtLoad = (doc.provenance?.quarantinedLines ?? 0) > 0
                // `docId`/`projectURL` are captured as VALUES here, not
                // `doc`/`store` themselves: if the writer switches documents
                // mid-return the attempt still completes harmlessly — it is
                // scoped to the filesystem, not to this view's live binding —
                // and the notice it may post is project-scoped rather than
                // doc-scoped, so nothing here needs a
                // `recoveryActionIsCurrent`-style staleness guard.
                Task {
                    // `.file` records ONLY: a `.lines` record is not a file
                    // waiting to come back (`attemptReturn` answers
                    // `.setAsideByProvenance` and touches nothing), so putting
                    // one through the sweep would be a call that cannot do
                    // anything. Its arrival is reported by `setAsideAtLoad`.
                    let held = OpLogQuarantine.records(
                        forDocId: autoReturnDocId, in: autoReturnProjectURL
                    ).filter { $0.status == .held && $0.kind == .file }
                    var outcomes: [ReturnOutcome] = []
                    for record in held {
                        // `presenter: nil` is deliberate, not an omission:
                        // handing this call the VIEW's own presenter would
                        // exclude the project's `ProjectFolderPresenter` from
                        // the coordinated move, and it is THAT presenter's
                        // `presentedItemDidChange` (`handleExternalLogChange`,
                        // ADR 0012) that lets the still-open Document notice
                        // the returned ops land and merge them in. `nil`
                        // keeps the project's presenter eligible.
                        outcomes.append(await OpLogQuarantine.attemptReturn(
                            record: record, in: autoReturnProjectURL,
                            presenter: nil))
                    }
                    // Known interaction (carried from Task 4/5's review):
                    // `quarantineAndContinue` ends in `retryFullLoad`, so this
                    // very hook fires again on the fresh bind and immediately
                    // re-probes the file just set aside. For a persistent
                    // cause that lands a harmless `.stillUnreadable` (silent,
                    // below); for a cause that healed in the gap it is a
                    // fast, welcome return. Accepted — no debounce.
                    // Anything that came back changed what the History pane is
                    // showing, and that pane is in another column with its own
                    // load — so it is told, project-scoped, before the toast.
                    if Self.quarantineRecordsChanged(
                        setAsideAtLoad: setAsideAtLoad, outcomes: outcomes) {
                        MaughamEvent.post(
                            .maughamQuarantineRecordsChanged,
                            to: .project(for: autoReturnProjectURL))
                    }
                    if let notice = Self.autoReturnNotice(outcomes: outcomes) {
                        MaughamEvent.postNotice(notice, projectURL: autoReturnProjectURL)
                    }
                }
            }
            // Metrics for the freshly-loaded doc are delivered by the new
            // EditorSurface's coordinator `attach` (immediate, non-debounced) —
            // no EditorHost-side mirror call.
        } catch is any ManuscriptWithdrawn {
            // The door refused a held path (or closed a load a promotion
            // overtook): not a failure, and nothing to mark — the path's
            // return (`withdrawalReturns`) loads again.
            return
        } catch {
            // A superseded failure must not overwrite the markers either: doing
            // so unbinds a document that loaded perfectly well and leaves the
            // editor on "Loading…" for a file that is open.
            guard loads.isCurrent(generation) else { return }
            // A place the window held for this piece is dropped: no editor will
            // land it, and it must not land on a later open
            // (`EditorControl.pendingPlace`).
            control.dropPendingPlace(naming: item.id)
            document = nil
            recoveryBannerModel = nil
            loadedItemId = item.id
            priorLoadedPath = nil
            // **Spec §4.6's waiting state, which is not a failure** (P3a Task
            // 8). This Mac may not write this piece and its history has not
            // arrived here yet — so nothing is wrong, there is nothing to
            // recover, and the writer is owed a sentence rather than an alarm.
            // No notice (a toast says *something happened*, and nothing did),
            // no recovery ladder (its three rungs all propose writing), and
            // nothing is read from the `.md` here (tripwire 20): the pane
            // draws the sentence — and, for RULING-71's locked chapter, the
            // preview the load carried from its one sanctioned read — and the
            // re-attempt below waits for the ops.
            if let waiting = error as? DocumentLoadError,
               case .waitingForPiece(let docId, _, _) = waiting {
                recoveryPaneModel = nil
                // **One more arm on the same outcome** (P3b Task 7). Where
                // this Mac may write SOME of the book, what it is waiting for
                // is not a file — it is the root saying this piece is hers.
                // `Document.waitingSentence` is where that is decided, because
                // it is a permit question and this is a view.
                loadOutcome = .waiting(
                    waiting, docId: docId,
                    sentence: Document.waitingSentence(
                        waiting, docId: docId, in: store.url,
                        noun: PieceNoun.of(TreeWalk.find(id: docId, in: store.manifest.structure),
                                           in: store.manifest)))
                return
            }
            // RULING-7 + RULING-54: the refusal is SHOWN — in the pane where
            // the manuscript would be, and as a project notice — never an
            // eternal "Loading…" placeholder over a real error.
            loadOutcome = .refused(error.localizedDescription)
            MaughamEvent.postNotice(error.localizedDescription, projectURL: store.url)
            // Recovery spec §3: classify the refusal, and mint the ladder's
            // model HERE — the one place a cause is known — so the pane's
            // readability watch is started once per refusal rather than once
            // per render. `classify` returns nil for errors this ladder does
            // not own, and then `recoveryOrPlaceholder` shows the bare message
            // exactly as before.
            let cause = RecoveryCause.classify(loadError: error, projectURL: store.url)
            recoveryPaneModel = cause.map { cause in
                // `minted` is WEAK and assigned after the init: the model holds
                // these closures, so a strong capture of it here is a cycle
                // that keeps a poller alive for the life of the process.
                weak var minted: RecoveryPaneModel?
                let model = RecoveryPaneModel(
                    cause: cause,
                    projectURL: store.url,
                    onOpenEditable: { Task {
                        guard Self.recoveryActionIsCurrent(
                            minted: minted, current: recoveryPaneModel) else { return }
                        await retryFullLoad()
                    } },
                    onOpenReadOnly: { Task {
                        guard Self.recoveryActionIsCurrent(
                            minted: minted, current: recoveryPaneModel) else { return }
                        await openReadOnly()
                    } },
                    // Guarded like its two siblings, and with the most to lose
                    // of the three: this one MOVES A FILE. Fired from a pane the
                    // writer has left behind, it would set aside part of one
                    // document's history while they are inside another.
                    onSetAside: { Task {
                        guard Self.recoveryActionIsCurrent(
                            minted: minted, current: recoveryPaneModel) else { return }
                        await quarantineAndContinue()
                    } })
                minted = model
                return model
            }
        }
    }

    private func placeholder(_ message: String) -> some View {
        VStack {
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

/// What a translated surface's trailing-edge refresh is keyed on (shell p4
/// Task 8 fix I4): the open document's annotation edge (a source burst's
/// flush moves it) and the translation writes heard for it.
struct TranslatedSurfaceRefresh: Hashable {
    let annotations: Int
    let translations: Int
}
