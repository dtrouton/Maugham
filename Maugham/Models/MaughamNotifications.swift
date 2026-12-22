import Foundation

/// Every `maugham.*` name below posts and is received exclusively via
/// `MaughamEvent` (`Maugham/Events/MaughamEvent.swift`, ADR 0021) — no raw
/// `NotificationCenter.default.post`/`addObserver`/`.onReceive` outside the
/// wrapper (enforced by `TripwireGrepTests`). Two more `maugham.*` names live
/// outside this file (`ExportsListView.maughamPublicationCompleted`, `.project`;
/// `TestOpenBridge.maughamTestOpenProject`, dev-only, `.allWindows`) — they
/// follow the same rule but aren't declared here. Names below are
/// grouped/annotated by their delivery scope class:
///
/// - **`.keyWindow`** (the majority — menu-command class; unannotated names
///   below are this class unless noted otherwise): delivered only to the key
///   window.
/// - **`.project(id:)`** (data events for windows on one project —
///   `maughamScriptDidUpdate`, `maughamOpenRewind`, `maughamMCPNoteAdded`,
///   `maughamCheckpointAdded`, `maughamQuarantineRecordsChanged`,
///   `maughamSessionLogChanged`, `maughamNavigateToDocument`,
///   `maughamTranslationDidUpdate`, `maughamCanvasNodesAdded`,
///   `maughamDocumentNotice`, `maughamAnnotationsChanged`,
///   `maughamDesignProposalsChanged`, `maughamTranslationRoundEnded`,
///   `maughamTranslationRoundChanged`): delivered
///   to live windows on the matching project only.
/// - **`.allWindows`** (genuinely global fan-out, no liveness guard — see the
///   per-name zombie-harm audit note where present): `maughamNewProject`,
///   `maughamOpenProject`, `maughamAppWillTerminate`, `maughamShowHelp`.
///
/// `.document(docId:)` exists in `EventScope` and is tested, but no shipped
/// name currently posts at that scope.
extension Notification.Name {
    /// Scope: .allWindows (no liveness guard — must reach everything; ADR 0021).
    /// Zombie-harm audit: sole receiver is `WelcomeHost`
    /// (`MaughamApp.swift`), which sets `showingNewProject = true` to drive a
    /// `.sheet`. A retained closed-Welcome zombie just flips that `@State`;
    /// the sheet can't actually present on an invisible/closed window, so
    /// there is no downstream `openWindow` call and no visible effect.
    /// Harmless. OK.
    public static let maughamNewProject = Notification.Name("maugham.newProject")
    /// Scope: .allWindows (no liveness guard — must reach everything; ADR 0021).
    /// Zombie-harm audit: sole receiver is `WelcomeHost`
    /// (`MaughamApp.swift`), which calls `open(url)` →
    /// `recents.record(url); openWindow(id: "project", value: url)`. A
    /// retained closed-Welcome zombie still runs this: `recents.record`
    /// is idempotent (Recents is a plain most-recently-used list, re-adding
    /// just re-promotes the entry), and `openWindow(id:value:)` on a
    /// `WindowGroup(for: URL.self)` brings the existing window for that URL
    /// forward rather than opening a duplicate (SwiftUI scene identity by
    /// value) — or opens exactly one window if none is open yet. Harmless
    /// duplication at worst. OK.
    public static let maughamOpenProject = Notification.Name("maugham.openProject")
    /// File ▸ Import… with a project window in front (import plan 1): that
    /// window chooses files for the import sheet, with its project as where
    /// they go. With none in front the menu asks `ImportDesk` for the welcome
    /// window and nothing is posted. Scope: .keyWindow.
    public static let maughamImport = Notification.Name("maugham.import")
    /// Scope: .keyWindow — ⌘R, Check Writing (`RunCommand.checkWriting`).
    /// The compiler's warm trigger: the key window asks its
    /// `CompilerOrchestrator` to check the piece its subject names. A command,
    /// not a data event — a background window running against its own
    /// document would spend a real API call on prose nobody is looking at.
    public static let maughamRunCompiler = Notification.Name("maugham.run.compiler")
    /// Scope: .keyWindow — ⇧⌘R, Reread (`RunCommand.reread`).
    /// The same check read cold: the
    /// warm session is retired and the piece is read whole, rather than the
    /// delta since the last run's marker. Key-window-scoped for exactly the
    /// reason ⌘R is, and more so — a cold read is the most expensive thing the
    /// compiler can be asked for, and a background window spending one on
    /// prose nobody is looking at is the worst case of the same defect.
    public static let maughamFreshEyesCompiler =
        Notification.Name("maugham.run.compiler.fresheyes")
    /// Scope: .keyWindow — ⌃⌘R, Run Round (`RunCommand.runRound`): the key
    /// window asks its compiler for a numbered round on the piece its subject
    /// names. Key-window-scoped for ⌘R's reason.
    public static let maughamRunRound = Notification.Name("maugham.run.round")
    /// Scope: .keyWindow — ⌃⇧⌘R, Fresh Eyes (`RunCommand.freshEyes`): the
    /// round read cold. Key-window-scoped for ⇧⌘R's reason, and more so.
    public static let maughamFreshEyesRound =
        Notification.Name("maugham.run.round.fresheyes")
    public static let maughamToggleNoChrome = Notification.Name("maugham.toggleNoChrome")
    /// **The open piece is to be read in a language** (shell p4 Task 8):
    /// `userInfo["language"]` carries the BCP-47 tag. The SETTING event — a
    /// reveal's first post (`TranslationReveal.perform`) and the window's own
    /// choice (`ReadingLanguageModifier`) post it; the window writes
    /// `EditorControl.translationLanguage` (EditorHost swaps in the derived
    /// surface) and the key window's coordinator flips its membrane
    /// synchronously. Scope: .keyWindow.
    public static let maughamReadInLanguage = Notification.Name("maugham.readInLanguage")
    /// **The open piece is to be read in its source again** — the setting
    /// event's other half. Scope: .keyWindow.
    public static let maughamReadInSource = Notification.Name("maugham.readInSource")
    /// **The writer chose a language to read in** — the toolbar's language
    /// switch, View ▸ Read In and ⌃⌘L. `userInfo["language"]` names it; its
    /// absence is Source. The window keeps the writer's place (the caret's
    /// paragraph) across the swap and posts the setting event itself.
    /// Scope: .keyWindow.
    public static let maughamChooseReadingLanguage = Notification.Name("maugham.chooseReadingLanguage")
    /// View ▸ Show Source Under Translation: the window flips it and
    /// remembers it for the project. Scope: .keyWindow.
    public static let maughamToggleSourceUnder = Notification.Name("maugham.toggleSourceUnder")
    /// Posted by `write_translation` after it appends new translation records —
    /// a data event, so its scope is `.project(for: projectURL)` (mirrors
    /// `maughamMCPNoteAdded`, delivered to live windows on the project only).
    /// `userInfo["document_id"]` and `userInfo["language"]` name the affected
    /// (doc, language). A window already reading a translation for that
    /// pair re-derives its read-only surface so a retranslation lands live
    /// rather than staying frozen until the writer exits and re-enters. Scope:
    /// .project(id:).
    public static let maughamTranslationDidUpdate = Notification.Name("maugham.translation.did.update")
    /// Posted by `initialize_publish_template` once the publish template is
    /// installed, so a live window's tree draws its Editions rows (shell p1
    /// Task 3) without waiting for a manifest change. Data event. Scope:
    /// .project(id:).
    public static let maughamPublishInitialized = Notification.Name("maugham.publish.initialized")
    /// Posted by the window's pipeline wiring when a round ends — data event,
    /// scope `.project(for: projectURL)`, like `maughamTranslationDidUpdate`.
    /// `userInfo["language"]`, `["document_id"]`, `["round"]` (Int).
    public static let maughamTranslationRoundEnded = Notification.Name("maugham.translation.round.ended")
    /// Posted when a round's RECORD changes under a verb — a departure
    /// dismissed or ruled, a glossary proposal adopted or skipped (shell p4
    /// Task 6 fix round) — so an edition's To resolve, its tree mark, its
    /// Status and an open round report read again. Data event, scope
    /// `.project(for: projectURL)`.
    public static let maughamTranslationRoundChanged = Notification.Name("maugham.translation.round.changed")
    /// Posted by the presenter's `.notebook` arm when a notebook's record
    /// changes on disk (another Mac's read arriving, or this Mac's own echo),
    /// so the tree's notebook lines read the record again
    /// (`NotebookReadingModifier`). Data event, scope `.project(for: projectURL)`.
    public static let maughamNotebookRecordChanged = Notification.Name("maugham.notebook.record.changed")
    /// Posted by the round report and the Translation pane to take the writer
    /// to one paragraph of one edition, read in its language. Scope: .keyWindow.
    /// `userInfo["document_id"]`, `["language"]`, `["paragraph_id"]`.
    public static let maughamRevealTranslation = Notification.Name("maugham.revealTranslation")
    public static let maughamToggleFullScreen = Notification.Name("maugham.toggleFullScreen")
    public static let maughamDummySave = Notification.Name("maugham.dummySave")
    public static let maughamShowProjectSettings = Notification.Name("maugham.showProjectSettings")
    public static let maughamShowClaudeDesktopHelp = Notification.Name("maugham.showClaudeDesktopHelp")
    /// Posted when the owner picks "Share Project via iCloud…" — the key ProjectWindow
    /// presents the iCloud Collaborate share sheet for its folder URL, or the
    /// move-to-iCloud explanation when the folder isn't in iCloud Drive.
    public static let maughamShareForReview = Notification.Name("maugham.shareForReview")
    public static let maughamToggleInspector = Notification.Name("maugham.toggleInspector")
    /// Posted by View ▸ View as … (⌃⌘1/2/3): the key window's centre shows
    /// the chosen view (`CentreViewSwitch`), as its toolbar switch does.
    /// Payload: `MaughamEvent.centreViewKey`. Scope: .keyWindow.
    public static let maughamChooseCentreView = Notification.Name("maugham.chooseCentreView")
    public static let maughamTidyAllFilenames = Notification.Name("maugham.tidyAllFilenames")
    /// Scope: .allWindows (no liveness guard — must reach everything; ADR 0021).
    /// Zombie-harm audit: receivers are `WelcomeHost` (`MaughamApp.swift`,
    /// `Task { await mcpServer?.stop() }` — stopping an already-stopped
    /// server is inert) and `ProjectWindow` (`ProjectWindow.swift`,
    /// `documentStore?.close()`). A closed `ProjectWindow`'s `.onDisappear`
    /// already called `documentStore.close()`; `DocumentStore.close()`
    /// (`DocumentStore.swift`) is idempotent on a second call —
    /// `flushSessionOnQuit()` guards on `activeSession` (nil after the first
    /// close, so `endSessionImmediately` no-ops), `flushPendingSave()` flushes
    /// an already-empty debounce scheduler, the registry drain iterates an
    /// already-empty `_openDocuments` (drained on the first close), and the
    /// file-presenter removal is guarded by `if let presenter = _presenter`
    /// (nilled after the first removal). Harmless double-close. OK.
    public static let maughamAppWillTerminate = Notification.Name("maugham.appWillTerminate")
    public static let maughamAddResearchFile = Notification.Name("maugham.addResearchFile")
    public static let maughamNavigateToDocument = Notification.Name("maugham.navigateToDocument")
    public static let maughamSessionLogChanged = Notification.Name("maugham.sessionLogChanged")
    public static let maughamShowProjectStatistics = Notification.Name("maugham.showProjectStatistics")
    public static let maughamScriptDidUpdate = Notification.Name("maugham.script.did.update")
    public static let maughamNavigateToScene = Notification.Name("maugham.navigate.to.scene")
    public static let maughamShowSyntaxHelp = Notification.Name("maugham.show.syntax.help")
    /// Scope: .allWindows (no liveness guard — must reach everything; ADR
    /// 0021) — this is also why this name stays .allWindows rather than
    /// .keyWindow: Help must work when NO project window exists (Welcome-only
    /// state). Zombie-harm audit: receivers in `WelcomeHost`
    /// (`MaughamApp.swift`) and `ParagraphNavModifier`
    /// (`ProjectWindow.swift`) both call `openWindow(id: "help")` against the
    /// singleton `Window("Maugham Help", id: "help")` — idempotent (brings
    /// the one Help window forward / opens it once). OK.
    public static let maughamShowHelp = Notification.Name("maugham.show.help")
    public static let maughamRestoreLastDeleted = Notification.Name("maugham.restore.last.deleted")
    public static let maughamToggleResearchPreview = Notification.Name("maugham.toggle.research.preview")
    public static let maughamFindMatchSelected = Notification.Name("maugham.find.match.selected")
    public static let maughamFindInProject = Notification.Name("maugham.find.in.project")
    public static let maughamCloseFind = Notification.Name("maugham.close.find")
    /// Posted by ⌘⌥C / Edit ▸ Translator's Note… (translation pipeline P2):
    /// the window opens the note sheet on the paragraph under the caret.
    /// Scope: .keyWindow — a command, not a data event.
    public static let maughamTranslatorsNote = Notification.Name("maugham.translators.note")
    /// Posted by Insert ▸ Table (⌘⇧T) and Insert ▸ Footnote (⌘⇧N) (plan 3a
    /// Task 4). The key window's MANUSCRIPT editor answers
    /// (`EditorCoordinator.insertCommandContext`), writing through Route A as
    /// one undo step; a research note or statement never does.
    /// Scope: .keyWindow — a command, not a data event.
    public static let maughamInsertTable = Notification.Name("maugham.insert.table")
    public static let maughamInsertFootnote = Notification.Name("maugham.insert.footnote")
    /// Posted by Insert ▸ Figure… (⌘⇧I). The item stays disabled until plan 3a
    /// Task 6 wires its receiver. Scope: .keyWindow.
    public static let maughamInsertFigure = Notification.Name("maugham.insert.figure")
    /// Posted by Insert ▸ Existing Figure… (report plan 8b Task 3, D8b-1):
    /// the manuscript editor opens its picker of the book's figures and
    /// writes the chosen one's line at the caret through Route A. Gated as
    /// the other Insert items are. Scope: .keyWindow.
    public static let maughamInsertExistingFigure = Notification.Name("maugham.insert.existingfigure")
    /// Posted by Insert ▸ Citation… (⌘⇧C, plan 3b Task 3): the manuscript
    /// editor writes `[@` at the caret through Route A and opens the citation
    /// picker. Gated as the other Insert items are. Scope: .keyWindow.
    public static let maughamInsertCitation = Notification.Name("maugham.insert.citation")
    /// Posted by Insert ▸ Cross-Reference… (⌘⇧X, plan 3b Task 4): the
    /// manuscript editor writes `@` at the caret through Route A and opens the
    /// cross-reference picker with every target. Scope: .keyWindow.
    public static let maughamInsertCrossReference = Notification.Name("maugham.insert.crossreference")
    /// Posted by a notebook's pages beside the manuscript, Insert Checked
    /// Pages at Cursor (handwritten pages plan 3, D8): the manuscript editor
    /// writes the payload's text (`MaughamEvent.checkedPagesKey`) as its own
    /// paragraphs at the caret through Route A, one undo step. Gated as the
    /// Insert items are. Scope: .keyWindow.
    public static let maughamInsertCheckedPages = Notification.Name("maugham.insert.checkedpages")
    /// Posted by Insert ▸ Convert to Table Figure (⌘⌥⇧T, report plan 7b Task
    /// 5): the manuscript editor turns the caret's pipe table into a table
    /// figure (`convertTableToFigure`); outside a table it does nothing.
    /// Scope: .keyWindow.
    public static let maughamConvertTable = Notification.Name("maugham.insert.converttable")
    /// Posted by Format ▸ Table's items (report plan 7c Task 9, R7c-10;
    /// `MaughamEvent.postFigureTableCommand`), the command in the payload:
    /// the key window's manuscript editor hands it to its expanded table
    /// grid (`EditorCoordinator.performFigureTableCommand`); with no grid
    /// expanded it does nothing. Scope: .keyWindow — a command, not a data event.
    public static let maughamFigureTableCommand = Notification.Name("maugham.figureTable.command")
    /// Posted by the expanded grid's ⤢ and a card already in a window (report
    /// plan 7d, `MaughamEvent.postOpenFigureWindow`), the figure id in the
    /// payload: the key window opens that figure in its own window, or brings
    /// the open one front (`FigureWindowOpenModifier`). Scope: .keyWindow — a
    /// command from the window the writer is in.
    public static let maughamOpenFigureWindow = Notification.Name("maugham.figure.window.open")
    /// Posted by ⌘⌥O (shell-finish stage-3a Task 5). The outline is no longer
    /// a right-pane segment — it is the project row's altitude view (Tasks
    /// 1–3), so the shortcut's new job is to land the writer on that row: the
    /// same `selectedSubject = .project` write Escape and the canvas's own
    /// `selectTheProjectRow` closure already make (spec §4.1), not a second
    /// write invented for the key. Scope: .keyWindow.
    public static let maughamSelectProjectRow = Notification.Name("maugham.select.project.row")
    /// Posted by ⌘⌥R (shell-finish stage-3a Task 5). Research stopped being a
    /// right-pane segment when shell-finish stage 2a gave every tree
    /// its own Research section — so the shortcut's new job is opening that
    /// section if the writer had closed it, not showing a pane. Refused while
    /// `treeFindActive` covers the column: the overlay is the tree's
    /// replacement, not its sibling. Scope: .keyWindow.
    public static let maughamRevealResearchSection = Notification.Name("maugham.reveal.research.section")
    /// ⌘⌥P's twin, for the tree's Palette section. Same task, same refusal.
    /// Scope: .keyWindow.
    public static let maughamRevealPaletteSection = Notification.Name("maugham.reveal.palette.section")
    /// Posted by ⌘1/⌘2/⌘3 and the old pane keys that land on a position
    /// (shell plan 3): the right column shows that position
    /// (`MaughamEvent.postPosition`, `postResolve`). Scope: .keyWindow.
    public static let maughamSetRightColumn = Notification.Name("maugham.set.right.column")
    /// Posted by a click on the line above the prose (`IntentStrip`, shell
    /// plan 3): the faces go to the open piece and the right column shows its
    /// Brief (`MaughamEvent.postBriefOfTheOpenPiece`). Scope: .keyWindow.
    public static let maughamShowOpenPieceBrief = Notification.Name("maugham.show.open.piece.brief")
    /// Posted by a click on a margin mark (shell p5 Task 2, View ▸ Margin):
    /// To resolve shows that paragraph's group; the editor moves nothing
    /// (`MaughamEvent.postShowParagraphInResolve`). Scope: .keyWindow.
    public static let maughamShowParagraphInResolve = Notification.Name("maugham.show.paragraph.in.resolve")
    /// Posted by View ▸ Margin's items (shell p5 Task 2): the key window's
    /// margin setting (`MaughamEvent.postMarginSetting`). Scope: .keyWindow.
    public static let maughamSetMargin = Notification.Name("maugham.set.margin")
    /// Posted by ⌘⌥G/⌘⌥Y/⌘⌥V/⌃⌘H (shell plan 3): a Book statement or the
    /// faces' piece's History is pulled up beside the centre
    /// (`MaughamEvent.postPullUp`). Scope: .keyWindow.
    public static let maughamPullUp = Notification.Name("maugham.pull.up")
    /// Posted by ⌘[ (View ▸ Back, appraisal wave): what was
    /// pulled up before goes up again (`MaughamEvent.postPullUpPrevious`,
    /// `PulledUpHistory`). Scope: .keyWindow.
    public static let maughamPullUpPrevious = Notification.Name("maugham.pull.up.previous")
    /// Posted by ⌘⌥E (shell plan 3): what a piece is pinned to is its fold in
    /// the tree, so the key opens the faces' piece's fold and scrolls to it.
    /// Scope: .keyWindow.
    public static let maughamShowPieceFold = Notification.Name("maugham.show.piece.fold")
    /// Posted by ⌘⌥K (shell p4 Task 7): the To resolve of the edition the
    /// window is reading in, else the Source edition's — the faces move to
    /// it (`MaughamEvent.postShowEditionResolve`). Scope: .keyWindow.
    public static let maughamShowEditionResolve = Notification.Name("maugham.show.edition.resolve")
    /// Posted by the Editions `+`, the Source row's menu and a proposed
    /// brief's Add (shell p4 Task 7): present the Add Language sheet
    /// (`MaughamEvent.postAddLanguage`). Scope: .keyWindow.
    public static let maughamAddLanguage = Notification.Name("maugham.add.language")
    /// Posted by a translated edition's row menu and File ▸ Remove Edition…
    /// (shell p4 closing round): ask, then hide the edition named by
    /// `userInfo["language"]` (`MaughamEvent.postRemoveEdition`). Scope:
    /// .keyWindow.
    public static let maughamRemoveEdition = Notification.Name("maugham.remove.edition")
    /// Posted by ⌘⌥B (shell p1 Task 6): open the Inbox in the centre — the
    /// same click on the Inbox row the tree makes, through `ClickRule`. The
    /// Inbox stopped being a right-column pane when it became a row.
    /// Scope: .keyWindow.
    public static let maughamOpenInbox = Notification.Name("maugham.open.inbox")
    /// Posted by View ▸ Go to the Canvas (shell p5 Task 7): open the Canvas
    /// in the centre — the click on its binder row, through `ClickRule`.
    /// Scope: .keyWindow.
    public static let maughamOpenCanvas = Notification.Name("maugham.open.canvas")
    /// Posted by View ▸ Open in Centre (shell p5 Task 7): the binder's
    /// selected row, else what is pulled up, in the centre — ⌘↓'s act
    /// (`TreeRowKeys.centreOpening`). Scope: .keyWindow.
    public static let maughamOpenInCentre = Notification.Name("maugham.open.inCentre")
    /// Posted by File ▸ Translate This Chapter into … / Translate Whole Book
    /// into … (shell p5 Task 7): To resolve shows, and its head runs its own
    /// Run (`ResolveRequest.translate`). Scope: .keyWindow.
    public static let maughamTranslateFromMenu = Notification.Name("maugham.translate.fromMenu")
    /// Posted by File ▸ New Chapter / New Part and the binder's own root
    /// verbs (shell p5 Task 7): add a piece or a group at the binder's root,
    /// `userInfo["binder_item"]` naming which (`MaughamEvent.postAddBinderItem`).
    /// Scope: .keyWindow.
    public static let maughamAddBinderItem = Notification.Name("maugham.add.binderItem")
    /// Posted by Edit ▸ Comment… and the text's right-click Comment… /
    /// Suggest… (shell p5 Task 7): open the annotation composer on the key
    /// window's selection, `userInfo["kind"]` naming the kind
    /// (`AnnotationOffer`). Scope: .keyWindow.
    public static let maughamCommentOnSelection = Notification.Name("maugham.comment.onSelection")
    /// Posted by every read-through route (`ReadThrough.post`): start or
    /// resume `userInfo["doc_id"]`'s read-through as `userInfo["on"]` says
    /// (`ReadThroughModifier`). Scope: .keyWindow.
    public static let maughamSetReadThrough = Notification.Name("maugham.set.read.through")
    /// Posted by the manuscript editor when a typed character met a view
    /// that refuses typing (a piece in read-through, a translation —
    /// `EditorHost.typingRefusal`): the quiet line over the text pulses once.
    /// Scope: .keyWindow.
    public static let maughamTypingRefused = Notification.Name("maugham.typing.refused")
    public static let maughamMCPNoteAdded = Notification.Name("maugham.mcp.note.added")
    public static let maughamAddLoosePiece = Notification.Name("maugham.add.loose.piece")
    public static let maughamAddScreenplayPiece = Notification.Name("maugham.add.screenplay.piece")
    public static let maughamLinkProject = Notification.Name("maugham.link.project")
    public static let maughamPromotePiece = Notification.Name("maugham.promote.piece")
    /// Scope: .keyWindow — "Promote…" (⌘⇧↩) acting on the canvas's current
    /// selection. **Distinct from `maughamPromotePiece`**, which promotes a
    /// collection piece to its own project: two different verbs that happen to
    /// share a word.
    public static let maughamPromoteCanvasSelection =
        Notification.Name("maugham.promote.canvas")
    /// Posted by `add_canvas_scraps` once Claude's batch has reached whichever
    /// canvas is real. A data event, so it is scoped like `maughamMCPNoteAdded`:
    /// a window on another project must not announce cards it did not receive,
    /// and a closed window must not announce anything at all (the receive
    /// helper's liveness guard, ADR 0021).
    ///
    /// `userInfo[MaughamEvent.canvasScrapCountKey]` (Int) is how many cards
    /// arrived; `[MaughamEvent.canvasRegionIDKey]` (String) is the region they
    /// landed in, so a receiver can take the writer to them without re-reading
    /// the canvas. Scope: .project(id:).
    public static let maughamCanvasNodesAdded =
        Notification.Name("maugham.canvas.nodes.added")
    public static let maughamOpenRewind = Notification.Name("maugham.open.rewind")
    /// The one channel a `Document` has for saying something to the writer.
    ///
    /// `Document` is model code with no view of its own, and three things it
    /// does are only honest if the writer hears about them: a ⌘Z it declines
    /// because the document drifted (RULING-7 / M4-RW-026), an annotation-edit
    /// ⌘Z it declines for the same reason (RULING-22 / M5-AN-019), and the
    /// batch of notes the typing sweep archived while the writer was deleting
    /// paragraphs (RULING-32 / M5-AN-041). All three previously reached
    /// `documentLog` and nobody else. Rather than mint a name per occasion,
    /// the Document posts a finished sentence and the window renders it in the
    /// toast `RewindModifier` already owns.
    ///
    /// `userInfo[MaughamEvent.noticeMessageKey]` (String) is that sentence —
    /// written at the post site, because only the caller knows what happened.
    /// Post via `MaughamEvent.postNotice`, never by hand.
    ///
    /// Scope: .project(id:) — a data event, like `maughamMCPNoteAdded`. Windows
    /// on another project must not report a decline that was not theirs, and a
    /// closed window must report nothing at all (the receive helper's liveness
    /// guard, ADR 0021).
    public static let maughamDocumentNotice = Notification.Name("maugham.document.notice")
    /// **A document's ANNOTATIONS changed** (M3 P2 Task 9) — the first event
    /// this app has had for that fact.
    ///
    /// `Document.annotationsVersion` already tells any surface HOLDING that
    /// document; this is for the surfaces that are not holding it and cannot
    /// be — the review board's open-notes column, which counts notes across
    /// every piece open or closed, and the queue in project scope, whose walk
    /// (`ProjectStore.listAnnotationsAcrossProject`) is deliberately
    /// non-reactive. Without it a note arriving in a CLOSED document (a peer
    /// device's sync) changes a number on screen that nothing re-reads until
    /// the writer reopens the project.
    ///
    /// `userInfo[MaughamEvent.annotationDocIdKey]` (String) is the document
    /// whose notes moved. Post via `MaughamEvent.postAnnotationsChanged`, never
    /// by hand — there are six post sites across `Document` and
    /// `DocumentStore`, and a scope spelled six times is a scope spelled wrong
    /// once.
    ///
    /// **Posted from the APPEND sites, never from the cache invalidator.**
    /// `invalidateAnnotationsCache` fires on keystroke-adjacent paths, and the
    /// receivers walk every document in the project; the same reason the
    /// presenter's open-document arm routes through `handleExternalLogChange`'s
    /// echo guard rather than announcing every callback (`NSFilePresenter`
    /// fires on our own writes).
    ///
    /// Scope: .project(id:) — a data event, like `maughamMCPNoteAdded`. Windows
    /// on another project must not re-walk their own manuscripts because this
    /// one gained a note, and a closed window must walk nothing at all (the
    /// receive helper's liveness guard, ADR 0021).
    public static let maughamAnnotationsChanged = Notification.Name(
        "maugham.annotations.changed")
    /// Posted when ⌘S is pressed — triggers a checkpoint capture with an auto-label.
    public static let maughamSaveCheckpoint = Notification.Name("maugham.save.checkpoint")
    /// Posted when Shift-⌘S is pressed — triggers the checkpoint label prompt sheet.
    public static let maughamNamedCheckpoint = Notification.Name("maugham.named.checkpoint")
    /// Posted when `.maugham/checkpoints.jsonl` is added or changed.
    public static let maughamCheckpointAdded = Notification.Name("maughamCheckpointAdded")
    /// Posted when a document's SET-ASIDE (Plan B quarantine) records change
    /// behind another surface's back: `EditorHost`'s auto-return sweep runs on
    /// every normal document open and can return or supersede a record without
    /// anyone asking. `HistoryPane` shows those records and offers a Retry per
    /// pane load, so without this its standing notice went stale and its button
    /// re-attempted history that had already come back.
    ///
    /// No payload: which records are held is the receiving pane's own answer
    /// (it re-reads them for its `activeDocId`), not the sweep's.
    ///
    /// Scope: .project(id:) — a data event, like `maughamCheckpointAdded`. The
    /// sweep is scoped to a project's files, every window on that project shows
    /// the same records, and a closed window must reload nothing (the receive
    /// helper's liveness guard, ADR 0021).
    public static let maughamQuarantineRecordsChanged = Notification.Name(
        "maugham.quarantine.recordsChanged")
    /// Posted when the Annotations pane wants the editor to scroll to/select a paragraph.
    /// userInfo["paragraph_id"] contains the paragraph id string.
    public static let maughamNavigateToParagraph = Notification.Name(
        "maughamNavigateToParagraph")
    /// Posted when an annotation should be selected with span precision — the
    /// editor selects the exact resolved span (not just the paragraph) and
    /// scrolls it into view. Carries `userInfo["annotation_id"]` (String) and,
    /// for the paragraph-only fallback, `userInfo["paragraph_id"]` (String?).
    /// The key-window `EditorCoordinator` looks the id up in its
    /// `resolvedReviewMarks`: an `absoluteRange` selects the span; otherwise it
    /// falls back to scrolling to the paragraph (the legacy behaviour). Posted
    /// by `Annotations pane.jump(_:)` and by clicking an interactive margin card.
    public static let maughamNavigateToAnnotation = Notification.Name(
        "maughamNavigateToAnnotation")
    /// Posted by `TreeTravelClickWatcher` for a click on a tree row's LABEL
    /// LEAF (tripwire 9: never the row container, or the gesture eats drag
    /// initiation the way `TaskRow.swift`'s once did). A double-click opens the
    /// row in the centre; a single click on the row already selected is how
    /// the tree hears a click its `List` writes nothing for (shell p1 Task 3).
    /// `userInfo[MaughamEvent.treeTravelSubjectKey]` (`BinderSubject`) is the
    /// row's OWN tag — never
    /// read from `state.selection`, so the posted subject cannot drift from
    /// what the writer actually clicked. Menu-command class: only the key
    /// window travels. Scope: .keyWindow.
    public static let maughamTreeTravel = Notification.Name("maugham.tree.travel")
    /// **A design proposal's record changed** (publish-department P4 Task 6) —
    /// the gate's Approve, Revert or Finalize, which is the only thing in the app
    /// that rewrites `proposal.json` behind another surface's back.
    ///
    /// The department desk derives its Design row from
    /// `.maugham/design/proposals/`, and its `.task(id:)` key watches the
    /// designer's RUN state — a promotion is not a run, and it touches neither
    /// the manifest nor any other event. Without this the desk goes on saying
    /// "waiting for your review" over a proposal the writer approved one column
    /// away.
    ///
    /// No payload: which proposals a surface holds is its own answer (it
    /// re-lists them), not the verb's. Post via
    /// `MaughamEvent.postDesignProposalsChanged`, never by hand.
    ///
    /// Scope: .project(id:) — a data event, like `maughamAnnotationsChanged`.
    /// Windows on another book must not re-list this one's proposals, and a
    /// closed window must list nothing at all (the receive helper's liveness
    /// guard, ADR 0021).
    public static let maughamDesignProposalsChanged = Notification.Name(
        "maugham.design.proposals.changed")

    /// **A statement proposal was staged or cleared** (translation pipeline
    /// P5) — `propose_edition_brief`/`propose_visual_language` wrote a slot
    /// under `.maugham/statements/proposals/`, or the writer's Adopt/Discard
    /// emptied one. `StatementPane` draws its gate from that slot, the desk
    /// marks its language row and `RightColumnControl` puts a dot on Brief;
    /// none of them can otherwise see a file an MCP tool wrote behind them.
    ///
    /// No payload: which slots a surface cares about is its own answer (it
    /// re-reads them). Post via `MaughamEvent.postStatementProposalsChanged`,
    /// never by hand. Scope: .project(id:) — a data event, like
    /// `maughamDesignProposalsChanged`; a closed window reads nothing.
    public static let maughamStatementProposalsChanged = Notification.Name(
        "maugham.statement.proposals.changed")

    /// **A device is waiting to be admitted to this book** (signed op log P2b,
    /// spec §4.1) — a load found held lines from a key this Mac's chain says
    /// nothing about, a stranger's file arrived through sync, or the writer
    /// pressed History's *Admit…*.
    ///
    /// The payload carries only `maugham.admission.forced`: whether this is the
    /// writer ASKING (History's button), which clears a sheet they dismissed
    /// earlier in this window, or the book merely reporting a stranger, which a
    /// *Not now* goes on suppressing until the next open (spec §4.1). WHICH
    /// devices are waiting is the receiving window's own answer — it re-derives
    /// them through `AdmissionDecision` from the provenance it already holds.
    ///
    /// Post via `MaughamEvent.postAdmissionRequested`, never by hand. Scope:
    /// .project(id:) — trust is per project, and a closed window must put up no
    /// sheet at all (the receive helper's liveness guard, ADR 0021).
    public static let maughamAdmissionRequested = Notification.Name(
        "maugham.admission.requested")

    /// **A device was admitted to this book** (signed op log P2b) — a person
    /// record was written, and every surface that reports on trust is now
    /// describing a registry that has changed underneath it.
    ///
    /// A second name rather than a payload on `maughamAdmissionRequested`, for
    /// `maughamFreshEyesCompiler`'s reason: the two are different promises. One
    /// says *somebody is waiting* and may put a sheet up; the other says
    /// *somebody is in* and must never do that. A receiver forced to read a
    /// flag out of a `userInfo` dictionary to tell them apart is a receiver
    /// that can put a sheet up about a device it just let in.
    ///
    /// No payload: which devices a surface cares about is its own answer (it
    /// re-derives them). Post via `MaughamEvent.postAdmissionSettled`, never by
    /// hand. Scope: .project(id:) — trust is per project, and a second window
    /// on the same book must stop saying *14 notes waiting* too.
    public static let maughamAdmissionSettled = Notification.Name(
        "maugham.admission.settled")
}
