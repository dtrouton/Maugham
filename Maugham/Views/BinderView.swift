import SwiftUI
import MaughamCore

struct BinderView: View {
    @Bindable var store: ProjectStore
    /// The window's subject (shell p1 Task 3). The `List` selects through
    /// `BinderTreeSelection` — a click is the click rule; a verb that makes a
    /// row points the window at it through `ClickRule.navigate`.
    @Binding var subject: WindowSubject
    /// **The Research and Palette sections' state, owned by the WINDOW**
    /// (stage-3a Task 4). It was `@State` here until the sections learned to be
    /// opened and closed: `ProjectWindow.openResearchItem` and its Show twin
    /// have to open the section a revealed item lives in, and a flag held
    /// privately by whichever tree happens to be mounted is a flag the window
    /// cannot reach. Taken rather than defaulted so the compiler asks every
    /// host — a default would allocate a fresh state per body pass and lose the
    /// writer's disclosure and selection on the next render.
    let treeState: BinderTreeSectionsState
    /// The tree's Tab to the canvas and ⇧Tab back — see `TreeCanvasKeyboard`.
    /// Defaulted for the tree fixtures with no canvas beside them; the window's
    /// argument is censused in `PromotionCommandTests`.
    var canvasKeyboard = TreeCanvasKeyboard()
    @State private var renamingItemId: String?
    /// Written only from `canvasKeyboard.treeKeyboardRequest`'s changes; SwiftUI
    /// keeps it true while the list holds the keyboard.
    @FocusState private var listHoldsTheKeyboard: Bool
    @State private var pendingError: String?
    /// What a rename could not rewrite (controller ruling AH) — said, since
    /// those `[[links]]` now dangle for the whole book.
    @State private var renameNotice: String?
    @State private var pendingTidyParentId: String?
    @State private var showingTidyConfirmation: Bool = false

    var body: some View {
        // One `List`, always — including when the structure is empty. The empty
        // state used to REPLACE the list, and with a project row at its head that
        // would mean deleting the last document takes the only remaining subject
        // away with it: no row to click, nothing selectable, and a window whose
        // project-scoped panes can never be pointed at anything again.
        //
        // **The empty state is an overlay, and the two obvious alternatives were
        // both measured and rejected** (macOS 26.5, `BinderProjectRowTests`):
        //
        // - *as a row, `selectionDisabled()`* — the row is selected anyway, and
        //   because it carries no `.tag` the List writes `nil` through the
        //   binding. Clicking "No documents yet" silently deselected the project.
        //   `selectionDisabled` did not refuse it: `table.selectedRow` was 1.
        // - *as a `Section` footer* — a `Section` costs a leading row of its own
        //   even with no header, so the project row stopped being row zero and
        //   every row index moved with it.
        //
        // An overlay is neither a row nor a selection, so it cannot become a
        // subject. It intercepts only its own glyphs and buttons — nothing gives
        // it a background — so the project row above it stays clickable.
        //
        // **The selection is a projection, not the binding itself** (stage-2a
        // Task 4): the sections below carry untagged placeholder rows when they
        // are empty, and the measurement above is exactly why one of those may
        // not reach the binding. `BinderTreeSelection` refuses the `nil`; every
        // tagged row still writes straight through.
        //
        // **And it is a SET** (stage-2b Task 3), because 2b deletes the panes
        // that hold the app's only batch verbs and the tree has to carry them.
        // The window still has exactly one subject: it is derived from the set,
        // and a write of one row goes through the very rule 2a shipped.
        //
        // **A `ScrollViewReader` around the `List`** (stage-3b Task 8) — the
        // proxy it hands back is what `consumingTreeScrollRequests` scrolls,
        // wired at the end of the chain so every row's `.id()` below is
        // already in the tree it addresses.
        ScrollViewReader { proxy in
            List(selection: BinderTreeSelection.binding(
                    subject: $subject, state: treeState, store: store)) {
                // The rows in `TreeRowSlot`'s order: the Book, Inbox and
                // Canvas, the manuscript, then the sections (Figures,
                // Research, Palette, Editions). The project row stays row zero.
                projectRow
                TreeTopRows(hasInbox: TreeTopRows.hasInbox(
                    state: treeState, store: store, subject: subject),
                            hasNewCaptures: TreeTopRows.hasNewCaptures(store: store),
                            canvasDrop: .init(store: store, state: treeState,
                                              open: subject.open))
                outline(items: store.manifest.structure)
                BinderTreeSections(store: store, state: treeState,
                                   subject: $subject)
            }
            .listStyle(.sidebar)
            .treeRowStates(state: treeState, subject: subject)
            // Return/Space pull a fold row up; ⌘↓ opens any row in the centre.
            .treeRowKeys(store: store, state: treeState, subject: $subject,
                         hostIsRenaming: renamingItemId != nil)
            // The tree's Tab hands the keyboard to the canvas; anywhere else, or
            // during a rename, it is ignored and travels on as before.
            .onKeyPress(keys: [.tab], phases: .down) { press in
                guard canvasKeyboard.tabGoesToTheCanvas(
                        modifiers: press.modifiers,
                        renamingRow: renamingItemId,
                        renamingInSections: treeState.renamingItemId)
                else { return .ignored }
                canvasKeyboard.giveTheCanvasTheKeyboard()
                return .handled
            }
            .focused($listHoldsTheKeyboard)
            .onChange(of: canvasKeyboard.treeKeyboardRequest) { _, _ in
                listHoldsTheKeyboard = true
            }
            // At the column's foot, its own height (shell p1 Task 3): the
            // tree's rows — the Book, Canvas, the sections, the Editions — fill
            // its head, and a centred full-height overlay's buttons sat over
            // one of them.
            .overlay(alignment: .bottom) {
                if store.manifest.structure.isEmpty {
                    emptyState.onDrop(of: [.fileURL], isTargeted: nil) { treeVerbs.routeEmptyManuscriptDrop($0) }
                }
            }
            .binderTreeSections(store: store, state: treeState,
                                subject: $subject)
            .pieceFoldIndex(store: store, state: treeState)
            // A picture row's thumbnail is resolved under this project.
            .environment(\.rowThumbnailRoot, store.url)
            // Root context menu — attached at the binder level so it's
            // available even when the structure is empty (right-clicking
            // a row gives the per-row menu instead, no overlap).
            .contextMenu {
                // **Starting a piece is the book author's** (P3c Task 8,
                // ruling R3): hidden, never greyed, where the posture refuses.
                // File ▸ New Chapter / New Part's twins: the same post, one
                // receiver (`.maughamAddBinderItem`).
                if mayStartAPiece {
                    Button(Self.newPieceTitle(noun)) { MaughamEvent.postAddBinderItem(.piece) }
                    Button(Self.newGroupTitle(noun)) { MaughamEvent.postAddBinderItem(.group) }
                }
            }
            // A piece the File menu or a root verb made goes into rename here,
            // once its row exists (the receiver adds it before it asks).
            .onChange(of: treeState.pendingBinderRenameId, initial: true) { _, id in
                guard let id else { return }
                renamingItemId = id
                treeState.pendingBinderRenameId = nil
            }
            .alert("Couldn't update project",
                   isPresented: Binding(
                    get: { pendingError != nil },
                    set: { if !$0 { pendingError = nil } }
                   )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(pendingError ?? "")
            }
            .alert("Renamed",
                   isPresented: Binding(
                    get: { renameNotice != nil },
                    set: { if !$0 { renameNotice = nil } }
                   )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(renameNotice ?? "")
            }
            .alert("Renumber filenames?",
                   isPresented: $showingTidyConfirmation,
                   presenting: pendingTidyParentId
            ) { _ in
                Button("Renumber", role: .destructive) {
                    if let parentId = pendingTidyParentId {
                        Task { await runTidy(parentId: parentId) }
                    } else {
                        Task { await runTidy(parentId: nil) }
                    }
                    pendingTidyParentId = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingTidyParentId = nil
                }
            } message: { _ in
                Text("Existing files will be moved to fix gaps in numbering. This change is visible to other apps that read this folder.")
            }
            .consumingTreeScrollRequests(proxy, state: treeState)
            // Dev builds only, and inert in every test host — see
            // `TreeScrollProbe.swift`. It watches this tree's own clip view and
            // writes the stack that moves it; it touches nothing.
            .treeScrollProbe()
        }
    }

    /// The row at the head of the tree naming the project itself (spec §3.3).
    ///
    /// **It is a row, not a control.** Its whole implementation is a label and a
    /// `.tag`, so `List(selection:)` matches it against the binding exactly as it
    /// matches every chapter — tripwire 9 is the reason it is not a `Button` and
    /// not an `.onTapGesture`: hit-testing for either is unreliable inside
    /// `List(.sidebar)`. It writes the selection through the same binding on the
    /// same synchronous path a chapter does, and does nothing else on the way
    /// (tripwire 3).
    ///
    /// Deliberately not renamable, not draggable, not a drop target, and with no
    /// context menu of its own: the binder's root `.contextMenu` hangs off this
    /// view, so right-clicking here offers New Document / New Group exactly as
    /// right-clicking empty space always has. A menu on the row would shadow it.
    private var projectRow: some View {
        ProjectRowLabel(title: store.manifest.title)
            // The LABEL LEAF only, before `.tag` (tripwire 9) — see
            // TreeTravel.swift. The project row carries no `.draggable` at
            // all, so there is no drag-interior claim to make here; the mark
            // still has to stay off `.tag`'s own row-wide selection target
            // rather than widen onto it.
            .treeTravelOnDoubleClick(.project)
            .tag(TreeRowTag.subject(.project))
    }

    /// `depth` exists ONLY to place `ProjectRowLabel.childIndent`, and only at
    /// the top level. Everything in this list sits under the project row, so the
    /// top level is inset once; a group's own children are already indented
    /// under it by `DisclosureGroup`, and adding the inset per level as the
    /// recursion descends would compound it into a staircase.
    ///
    /// The inset goes on the whole `DisclosureGroup` rather than on its label,
    /// so a group's children move with their group. Padding the label alone
    /// leaves the children at the un-inset base — sitting to the LEFT of the row
    /// they belong to, which is the opposite of what the indent is for.
    private func outline(items: [StructureItem], depth: Int = 0) -> some View {
        let indent = depth == 0 ? ProjectRowLabel.childIndent : 0
        return ForEach(items) { item in
            if item.type == .group, let children = item.children {
                // Bound, so ⌘⌥E can open the Parts above the chapter it shows.
                DisclosureGroup(isExpanded: treeState.groupExpansion(of: item.id)) {
                    AnyView(outline(items: children, depth: depth + 1))
                } label: {
                    row(for: item)
                }
                .padding(.leading, indent)
                .tag(TreeRowTag.subject(.item(item.id)))
                // The scroll target a find manuscript match lands on
                // (stage-3b Task 8) — the same value the tag above already
                // carries.
                .id(BinderSubject.item(item.id))
            } else {
                documentEntry(for: item, indent: indent)
            }
        }
    }

    /// A document's row, and — when it has research of its own — the fold that
    /// research hangs in (stage-2a Task 6).
    ///
    /// **The chevron belongs to the piece row, and the piece row is unchanged.**
    /// `row(for:)` is the same `BinderRow` with the same context menu either
    /// way, so a chapter that unfolds is still draggable, still renamable, and
    /// still the subject when clicked. This is the shape the group branch above
    /// already uses — the `.tag` and the inset go on the `DisclosureGroup` so
    /// the children move with the row they belong to (see `outline`).
    ///
    /// **An empty fold gets no chevron**: a triangle onto nothing is noise on
    /// every chapter of a novel whose writer has linked nothing yet. The row is
    /// still where the first item lands — it is a drop target.
    ///
    /// **Looked up, never computed** (tripwire 4): the fold's contents and
    /// layout are `PieceFoldIndex`'s, built once per key in `.task`
    /// (`pieceFoldIndex(store:state:)` on the list) — shell p3 Task 7.
    @ViewBuilder
    private func documentEntry(for item: StructureItem, indent: CGFloat) -> some View {
        if let layout = treeState.foldLayout(of: item.id, in: store.manifest) {
            // Bound rather than SwiftUI-private (stage-3b Task 7): a
            // piece-scoped research id is revealed by OPENING this fold, and a
            // flag the window cannot reach is a fold the reveal cannot open.
            DisclosureGroup(isExpanded: treeState.foldExpansion(of: item.id)) {
                BinderPieceFold(store: store, state: treeState,
                                subject: $subject,
                                documentId: item.id, layout: layout)
            } label: {
                row(for: item)
            }
            .padding(.leading, indent)
            .tag(TreeRowTag.subject(.item(item.id)))
            // The find manuscript-match scroll target — `outline`'s comment
            // carries the reasoning, not restated here.
            .id(BinderSubject.item(item.id))
        } else {
            row(for: item)
                .padding(.leading, indent)
                .tag(TreeRowTag.subject(.item(item.id)))
                .id(BinderSubject.item(item.id))
        }
    }

    private func row(for item: StructureItem) -> some View {
        BinderRow(
            item: item,
            effectiveReviewPasses: store.manifest.effectiveReviewPasses,
            renamingItemId: $renamingItemId,
            onRename: { id, newTitle in
                Task { await rename(id: id, to: newTitle) }
            },
            // **A manuscript row now receives two kinds of drag** (stage-2a
            // Task 7). A chapter dropped on a chapter is the binder's own
            // reorder, unchanged and still `handleDrop`'s; a research note
            // dropped on a chapter is a scope change, and what it means is
            // `TreeDropIntent`'s to say. The row returns whichever answer
            // comes back, so a chapter that cannot take a note bounces it.
            onDrop: { draggedId, position in
                // **A structure row the posture may not move is refused by the
                // drop itself** (P3c Task 8) — the drag bounces home rather
                // than landing and being undone. Research dragged here is not
                // structure and is `TreeDropIntent`'s, untouched.
                if let dragged = TreeWalk.find(id: draggedId, in: store.manifest.structure),
                   !structureVerbs(for: dragged).move {
                    return false
                }
                return treeVerbs.routePieceRowDrop(
                    draggedId: draggedId, documentId: item.id,
                    structureReorder: {
                        Task { await handleDrop(draggedId: draggedId,
                                                position: position,
                                                target: item) }
                    })
            },
            // **And a third kind, from outside the app** (stage-2b Task 4): a
            // file dropped on a chapter is that chapter's research, which in a
            // novel means shared-plus-a-link and in a group or a screenplay's
            // script means a bounce. `TreeDropIntent` says which.
            onExternalDrop: { providers, position in
                treeVerbs.routeExternalDrop(
                    providers: providers, position: position,
                    target: .pieceRow(item.id))
            },
            // What the row shows while a drag is over it: the drop's own
            // classification, with the same posture refusal (shell p4 Task 10).
            dropAnswers: {
                treeVerbs.dropAnswers(on: .pieceRow(item.id), refusesStructure: { id in
                    TreeWalk.find(id: id, in: store.manifest.structure)
                        .map { !structureVerbs(for: $0).move } ?? false
                })
            },
            // The figures this chapter's text uses (D8-1), read off the
            // tree's cached rows; pressing it filters the Figures section.
            figureCount: treeState.figureCountText(
                forPiece: item.id, projectType: store.manifest.type),
            onShowFigures: { treeState.showFigures(inPiece: item.id) }
        )
        .contextMenu {
            // **Only what the posture allows, hidden rather than greyed** (P3c
            // Task 8). Cooperative: the store's structural verbs carry no
            // guard of their own — roles guard the words, not the binder.
            let verbs = structureVerbs(for: item)
            if verbs.newInside {
                Button(Self.newPieceTitle(noun)) {
                    Task {
                        await addItem(
                            parent: item, kind: .document(store.manifest.type.primaryFormat))
                    }
                }
                Button(Self.newGroupTitle(noun)) {
                    Task { await addItem(parent: item, kind: .group) }
                }
                Divider()
            }
            if verbs.duplicate {
                Button("Duplicate") {
                    Task { await duplicate(id: item.id) }
                }
            }
            if verbs.rename {
                Button("Rename") { renamingItemId = item.id }
            }
            if verbs.delete {
                Button("Delete", role: .destructive) {
                    Task { await deleteItem(id: item.id) }
                }
            }
            if verbs.linkResearch, let openLinkPicker = linkResearchVerb(for: item) {
                Divider()
                Button("Link Research…", action: openLinkPicker)
            }
            // Tags…, Link to Another Chapter…, Publishing… (shell p3 Task 8):
            // the old Inspector's controls, offered by the same verbs.
            PieceRowMenuButtons(item: item, verbs: verbs, state: treeState,
                                offersTarget: PieceRowMenus.target(for: item, store: store) != nil,
                                noun: PieceNoun.of(item, in: store.manifest),
                                homes: treeState.researchHomes(in: store.manifest))
            if verbs.tidy, item.type == .group {
                Divider()
                Button("Tidy Filenames") {
                    pendingTidyParentId = item.id
                    showingTidyConfirmation = true
                }
            }
        }
    }

    // MARK: - What the posture allows here (P3c Task 8)

    /// **Which structural verbs this row may offer** — asked of the window's
    /// posture door, per the pieces the row is about. A tree with no door
    /// behind it offers NOTHING (whole-branch fix wave, Minor 2): every
    /// production window adopts its `DocumentStore` before the tree is drawn
    /// (`ProjectWindow.load`), but `ProjectStore.documentStore` is weak and
    /// the window nils its store a frame before the tree goes, so the absence
    /// fails CLOSED — as `postureDrawn(forDocId:)` does — never open.
    func structureVerbs(for item: StructureItem) -> TreeStructureVerbs {
        TreeStructureVerbs.decide(for: item, in: store)
    }

    /// New Document / New Group at the root, and the empty state's buttons.
    var mayStartAPiece: Bool {
        guard let documentStore = store.documentStore else { return false }
        return TreeStructureVerbs.mayStartAPiece(
            documentStore.posture(forDocId: DocumentClass.projectStreamDocId))
    }

    /// Whether `item`'s row offers **"Link Research…"** (shell-finish
    /// stage-3b Task 9), and — when it does — what pressing it does.
    ///
    /// `nil` covers every row the verb has no business on: a group (research
    /// links to a DOCUMENT — `researchRouting` throws before `.type` is even
    /// asked), a Collection's own piece (`.pieceFolder` — research is
    /// contained in the piece's own folder, not linked), a screenplay's
    /// single file or a short story's (`.sharedOnly` — everything is already
    /// that document's). This is the same boundary `BinderTreeDrops` already
    /// enforces on the drag path — `ResearchScope.researchRouting(for:)`,
    /// asked and never re-derived.
    ///
    /// Not `private`: `.contextMenu`'s `NSMenu` is built on right-click and
    /// unreachable from a headless test (`TreeStructureCreationTests`'
    /// own note on this SDK), so `ResearchLinkPickerTests` asserts the
    /// boundary at this predicate directly rather than trying to press a menu
    /// item that does not exist until a real click builds one.
    func linkResearchVerb(for item: StructureItem) -> (() -> Void)? {
        guard item.type == .document,
              let routing = try? store.researchRouting(for: item),
              case .sharedPlusLink = routing else { return nil }
        return { treeState.linkPickerDocumentId = item.id }
    }

    // MARK: - Actions

    /// The tree's research verbs, over this view's own section state — the same
    /// value the Research section and every fold act through, so a drop on a
    /// chapter row and a drop on a row inside its fold cannot come to disagree
    /// about what scope means. Built per access like `BinderTreeSections.verbs`:
    /// it is a handful of closures over the store, and nothing in it is state.
    private var treeVerbs: BinderTreeVerbs {
        BinderTreeVerbs(store: store, state: treeState,
                        subject: $subject)
    }

    private func addItem(parent: StructureItem?, kind: StructureItemKind) async {
        do {
            let item = try await Self.addItem(parent: parent, kind: kind, in: store)
            renamingItemId = item.id  // immediately go to rename mode
            $subject.navigate(to: .item(item.id), in: store)
        } catch {
            pendingError = error.localizedDescription
        }
    }

    /// What the project calls a piece (`PieceNoun`): every creation verb
    /// and the empty binder say it.
    private var noun: PieceNoun { PieceNoun.of(nil, in: store.manifest) }

    /// "New Chapter" / "New Part" — the binder's creation verbs, in the
    /// project's words; a project with no word for a group says "Group".
    static func newPieceTitle(_ noun: PieceNoun) -> String { "New \(noun.capitalised)" }
    static func newGroupTitle(_ noun: PieceNoun) -> String { "New \(noun.group ?? "Group")" }
    static func emptyTitle(_ noun: PieceNoun) -> String { "No \(noun.plural) yet" }
    static func emptyHint(_ noun: PieceNoun) -> String { "Add your first \(noun.singular)." }

    /// **New Chapter / New Part's verb, windowless** — what every creation
    /// button and menu item in the tree runs, pinned without a press
    /// (tripwire 33, `TreeStructureCreationTests`): a document or group
    /// inside `parent` when it is a group, beside it otherwise, at the root
    /// for `nil`. The view's own `addItem` adds the rename and the selection.
    static func addItem(parent: StructureItem?, kind: StructureItemKind,
                        in store: ProjectStore) async throws -> StructureItem {
        let parentId: String? = {
            guard let parent else { return nil }
            return parent.type == .group
                ? parent.id
                : findParent(childId: parent.id, in: store.manifest.structure, parent: nil)
        }()
        let noun = PieceNoun.of(nil, in: store.manifest)
        let title: String
        switch kind {
        case .document: title = newPieceTitle(noun)
        case .group:    title = newGroupTitle(noun)
        }
        let item = try await store.addStructureItem(
            parentId: parentId, title: title, kind: kind)
        return item
    }

    /// Empty-state shown when `store.manifest.structure` has zero items —
    /// an OVERLAY on the list rather than a replacement for it, so the project
    /// row survives an empty binder (see `body` for the two shapes that did not
    /// work). The binder's root `.contextMenu` covers right-click; this view
    /// gives the writer a discoverable button-driven alternative.
    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text")
                .imageScale(.large)
                .foregroundStyle(.secondary)
            Text(Self.emptyTitle(noun))
                .font(.headline)
            Text(Self.emptyHint(noun))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if mayStartAPiece {
                HStack(spacing: 8) {
                    Button {
                        MaughamEvent.postAddBinderItem(.piece)
                    } label: {
                        Label(Self.newPieceTitle(noun), systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        MaughamEvent.postAddBinderItem(.group)
                    } label: {
                        Label(Self.newGroupTitle(noun), systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    private func rename(id: String, to newTitle: String) async {
        do {
            let outcome = try await store.renameStructureItem(id: id, newTitle: newTitle)
            renameNotice = outcome.sentence
        } catch {
            pendingError = error.localizedDescription
        }
    }

    /// **No subject repair here.** It used to clear the subject when the
    /// deleted id WAS the subject, which is the right answer for a document and
    /// the wrong one for a group — `TreeWalk.remove` takes the group's children
    /// with it, and the selected child's id is not the group's, so the subject
    /// survived naming a row that was gone. It was also one of three callers of
    /// `deleteStructureItem` and the only one that repaired anything. The rule
    /// now watches the structure instead: `SubjectValidationModifier`.
    private func deleteItem(id: String) async {
        do {
            try await store.deleteStructureItem(id: id)
        } catch {
            pendingError = error.localizedDescription
        }
    }

    private func handleDrop(
        draggedId: String,
        position: DropIntent.Position,
        target: StructureItem
    ) async {
        guard draggedId != target.id else { return }
        let intent = DropIntent.classify(position: position, target: target)
        let toParentId: String?
        let destIndex: Int
        switch intent {
        case .insertAbove(let targetId):
            toParentId = findParentId(of: targetId)
            destIndex = currentIndex(of: targetId, in: toParentId)
        case .insertBelow(let targetId):
            toParentId = findParentId(of: targetId)
            destIndex = currentIndex(of: targetId, in: toParentId) + 1
        case .insertChild(let parentId):
            toParentId = parentId
            destIndex = 0
        }
        do {
            try await store.moveStructureItem(
                id: draggedId, toParentId: toParentId, atIndex: destIndex)
        } catch ProjectStoreError.cycle {
            pendingError = "Can't move a group into one of its own descendants."
        } catch {
            pendingError = error.localizedDescription
        }
    }

    private func duplicate(id: String) async {
        do {
            let copy = try await store.duplicateStructureItem(id: id)
            renamingItemId = copy.id  // immediately offer rename
            $subject.navigate(to: .item(copy.id), in: store)
        } catch {
            pendingError = error.localizedDescription
        }
    }

    private func runTidy(parentId: String?) async {
        do {
            try await store.tidyFilenames(parentId: parentId)
        } catch {
            pendingError = error.localizedDescription
        }
    }

    private func currentIndex(of id: String, in parentId: String?) -> Int {
        let siblings: [StructureItem]
        if let parentId,
           let parent = TreeWalk.find(id: parentId, in: store.manifest.structure) {
            siblings = parent.children ?? []
        } else {
            siblings = store.manifest.structure
        }
        return siblings.firstIndex(where: { $0.id == id }) ?? 0
    }

    /// Find the parent id of an item by id, or nil if at root.
    private func findParentId(of childId: String) -> String? {
        Self.findParent(childId: childId, in: store.manifest.structure, parent: nil)
    }

    private static func findParent(
        childId: String, in items: [StructureItem], parent: String?
    ) -> String? {
        for item in items {
            if item.id == childId { return parent }
            if let children = item.children {
                if let found = findParent(
                    childId: childId, in: children, parent: item.id) {
                    return found
                }
            }
        }
        return nil
    }
}

// MARK: - The tree's structural verbs, by posture (P3c Task 8)

/// **Which structural verbs a manuscript row may offer** — a pure decision over
/// the posture of every piece the row is about, so the tree's menus, its drop
/// delegate and `CollectionPiecesPane` ask one question.
///
/// **Cooperative, and only that** (ADR 0032's limits; plan ruling R3): the
/// store's structural verbs carry no guard, and nothing at storage refuses a
/// reviewer's manifest write. A verb hidden here is hidden because the writer
/// whose piece it is would not want it offered, not because anything would
/// refuse it — roles guard the words, not the binder.
///
/// - **A document** asks its own posture's `.restructure` — *may you write this
///   piece's text* (ruling R3).
/// - **A group** asks it of EVERY piece it contains, at any depth: renaming,
///   moving, tidying or deleting a group moves every chapter in it, so an
///   author of some pieces may not delete a group holding somebody else's
///   chapter. A group holding no piece is the book's own structure and asks the
///   project stream, which only an author of the whole book writes.
/// - **Starting a piece** — New Document / New Group, from a row or the root —
///   is `.startAPiece`, the book author's until plan 2 (ruling R3). So is
///   **Duplicate**: a copy is a NEW piece, whose id no author-of-some-pieces'
///   list names, so it needs the start probe as well as the row's own.
struct TreeStructureVerbs: Equatable {
    let newInside: Bool
    let duplicate: Bool
    let rename: Bool
    let delete: Bool
    let move: Bool
    let linkResearch: Bool
    let tidy: Bool

    /// The P1 tree — every verb. What a book-author's posture decides.
    static let unrestricted = TreeStructureVerbs(
        newInside: true, duplicate: true, rename: true, delete: true,
        move: true, linkResearch: true, tidy: true)

    /// No verb — the answer where no window's door stands behind the tree
    /// (fails closed; whole-branch fix wave, Minor 2).
    static let none = TreeStructureVerbs(
        newInside: false, duplicate: false, rename: false, delete: false,
        move: false, linkResearch: false, tidy: false)

    /// Whether any verb at all is offered — a row with none draws no menu.
    var offersAny: Bool {
        newInside || duplicate || rename || delete || move || linkResearch || tidy
    }

    /// **A row's verbs, from the window's posture door** — the one wrapper
    /// every tree asks (the binder, the Collection's pieces, a screenplay's
    /// script row). A `ProjectStore` with no `DocumentStore` behind it offers
    /// NOTHING: `ProjectStore.documentStore` is weak and the window nils its
    /// store a frame before the tree goes, so the absence fails CLOSED.
    @MainActor
    static func decide(for item: StructureItem, in store: ProjectStore) -> TreeStructureVerbs {
        guard let documentStore = store.documentStore else { return .none }
        return decide(for: item, postureOf: { documentStore.posture(forDocId: $0) })
    }

    static func decide(
        for item: StructureItem, postureOf: (String) -> Posture
    ) -> TreeStructureVerbs {
        let start = mayStartAPiece(postureOf(DocumentClass.projectStreamDocId))
        let restructure = mayRestructure(item, postureOf: postureOf)
        return TreeStructureVerbs(
            newInside: start,
            duplicate: restructure && start,
            rename: restructure,
            delete: restructure,
            move: restructure,
            linkResearch: restructure && item.type == .document,
            tidy: restructure && item.type == .group)
    }

    /// New Document / New Group anywhere in the tree (ruling R3).
    static func mayStartAPiece(_ project: Posture) -> Bool {
        project.allows(.startAPiece)
    }

    /// `.restructure` on the row's piece, or on every piece a group contains.
    static func mayRestructure(
        _ item: StructureItem, postureOf: (String) -> Posture
    ) -> Bool {
        guard item.type == .group else {
            return postureOf(item.id).allows(.restructure)
        }
        let pieces = TreeWalk.collect(in: item.children ?? []) { $0.type == .document }
        guard !pieces.isEmpty else {
            return postureOf(DocumentClass.projectStreamDocId).allows(.restructure)
        }
        return pieces.allSatisfy { postureOf($0.id).allows(.restructure) }
    }
}

/// The tree's Tab between the binder and the canvas (spec §1, "Getting to the
/// canvas from the binder"), handed down by `ProjectWindow`. Both directions
/// are one-way counters (tripwire 2): Tab here calls
/// `giveTheCanvasTheKeyboard`, which bumps the window's request the canvas
/// serves; the canvas's ⇧Tab bumps `treeKeyboardRequest`, and each change
/// focuses the binder's `List`.
///
/// The default is the tree with no canvas beside it: Tab stays AppKit's.
struct TreeCanvasKeyboard {
    /// Whether the canvas is open in the centre — whether there is a canvas
    /// to hand to.
    var tabReachesTheCanvas = false
    var giveTheCanvasTheKeyboard: () -> Void = {}
    var treeKeyboardRequest = 0

    /// Whether Tab goes to the canvas: only beside one, and never while a row
    /// is being renamed — Tab in a rename stays in the rename.
    /// Caps Lock is not a modifier the writer chose, so it does not stop it.
    func tabGoesToTheCanvas(modifiers: EventModifiers,
                            renamingRow: String?, renamingInSections: String?) -> Bool {
        modifiers.subtracting(.capsLock).isEmpty
            && tabReachesTheCanvas && renamingRow == nil && renamingInSections == nil
    }
}
