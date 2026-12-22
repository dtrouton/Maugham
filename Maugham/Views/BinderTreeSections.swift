import SwiftUI
import MaughamCore
import AppKit
import os
import UniformTypeIdentifiers

/// Subsystem from the running bundle id so dev/stable logs separate without
/// hardcoding "com.maugham" (tripwire 13 spirit).
private let _binderTreeSectionsLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "BinderTreeSections")

/// **Where a scroll-to request in a binder tree should land** (shell-finish
/// stage-3b Task 8, spec's arrival posture).
///
/// `Hashable`, not just `Equatable` — `.researchHeader`/`.paletteHeader` ARE
/// the `.id()` values their section headers carry (there is no existing
/// Hashable identity for a header the way `BinderSubject` already serves a
/// row), while `.row` wraps the `BinderSubject` a structure or research row is
/// already tagged with, so a scroll target for a row and that row's own
/// `.id()`/`.tag()` are the same value by construction.
enum TreeScrollTarget: Hashable {
    case figuresHeader
    case researchHeader
    case paletteHeader
    case row(BinderSubject)
    /// A research row inside a piece's fold (shell p5 Task 4a): the row's own
    /// `.id` is its tag there (`TreeRowTag.inFold`), one per fold.
    case foldRow(researchId: String, piece: String)
}

/// **The Research and Palette sections at the foot of every binder tree**
/// (shell-finish stage-2a Task 4, spec §3).
///
/// The milestone gives the window ONE left column, so research and palette
/// stop being panes the writer switches to and become furniture at the foot of
/// whichever tree the project type puts up. There are three of those hosts —
/// `BinderView`, `CollectionPiecesPane`, `SceneNavigatorPane` — and a writer
/// must not be able to tell which one they are looking at from the sections'
/// behaviour.
///
/// **So the sections are one implementation, mounted three times, rather than
/// one per host.** The plan's contract says "each host fills ONE
/// `ResearchTreeActions` bundle"; there is one bundle in the app, built here,
/// which is that contract's stronger form. Three copies of ~150 lines of store
/// wiring is precisely the shape CLAUDE.md means by *a copy drifts* — and stage
/// 2b Task 7 deleted `ResearchView` and `CollectionResearchPane`, which was far
/// cheaper against one implementation than three.
///
/// **Mounting takes two touchpoints, and the second is not optional.** The rows
/// go inside the host's `List`; the presentations they need — the Add Link
/// sheet, the error alert, the palette-card load, the deferred rename commit —
/// go OUTSIDE it via `.binderTreeSections(store:state:subject:)`, which
/// is where the deleted `CollectionResearchPane` put the same two modifiers, for
/// the same reason: a sheet attached to a row inside a lazy list is presented from a view
/// the list may unmount. Forgetting the modifier is a live defect that no row
/// count would catch, so `TripwireGrepTests` censuses the pairing.
struct BinderTreeSections: View {
    @Bindable var store: ProjectStore
    @Bindable var state: BinderTreeSectionsState
    /// The window's subject. A row selects through the tree's `List`
    /// (`BinderTreeSelection`, the click rule); a verb that makes something
    /// points the window at it through `ClickRule.navigate`.
    @Binding var subject: WindowSubject
    /// A drag over the Research and Figures headers (`TreeDropHover`).
    @State var researchHeaderTargeted = false
    @State var figuresHeaderTargeted = false

    var body: some View {
        // Between the manuscript the host drew and Research (spec §7), and
        // only where the project has a figure that is not parked (D8-1).
        figuresSection
        researchSection
        paletteSection
        // Last, after the Palette (shell p1 Task 3): one row per language,
        // the source first — `TreeEditionRows`.
        TreeEditionRows(rows: state.editionRows,
                        mayAddLanguage: store.documentStore.map {
                            EditionCastVerbs.mayAddLanguage(documentStore: $0)
                        } ?? false)
    }

    // MARK: - Research

    private var researchSection: some View {
        // **A plain `Section` whose rows read the flag** (Denver's smoke,
        // 2026-08-10), rather than stage-3a Task 4's `isExpanded:` binding — see
        // `sectionChevron` for the whole argument. The flag itself is untouched:
        // `reveal`, ⌘⌥R and the writer's click all still write
        // `state.researchSectionExpanded`, and the only change is that this
        // `if` reads it instead of SwiftUI.
        //
        // **A section whose content builder produces nothing keeps its header
        // row** — measured on this SDK before the conversion, because the
        // chevron that reopens the section lives in that header and a `Section`
        // that vanished when it closed would trap the writer out of it. It is
        // also the premise `ResearchSubjectRevealTests` already depends on: a
        // closed Research section holding two notes draws `open - 2` rows, the
        // header being the one that stays.
        Section {
            if state.researchSectionExpanded {
                // **The book's research only** (shell p5 Task 4a, either/or):
                // a piece's is drawn in its fold, never here too. One
                // derivation per manifest, cached (tripwire 4).
                let homes = state.researchHomes(in: store.manifest)
                let roots = homes.wholeBook
                let noun = PieceNoun.of(nil, in: store.manifest)
                if roots.isEmpty {
                    placeholder(Self.emptyResearchText(
                        anyUnderAPiece: !homes.pieceOrder.allSatisfy { homes.foldRoots(of: $0).isEmpty },
                        underAPiece: homes.underAPiece, noun: noun),
                                onDrop: { ids in
                        sharedSectionDrop(ids)
                    }, onExternalDrop: { providers in
                        sharedSectionExternalDrop(providers)
                    }, answers: { verbs.dropAnswers(on: .sharedSection) })
                    .padding(.leading, ProjectRowLabel.childIndent)
                } else {
                    ForEach(roots) { item in
                        ResearchTreeNode(
                            item: item,
                            renamingItemId: $state.renamingItemId,
                            findParentId: { findParentId(of: $0) },
                            actions: actions,
                            // The one difference from the old panes: their
                            // `List`s select over `Set<String>` and tag bare
                            // ids; the tree's selection is the WINDOW's subject.
                            tagFor: { BinderSubject.research($0.id) },
                            inFold: nil,
                            // Drawn once: the book's research has no fold row.
                            offersRename: { _ in true },
                            caption: nil,
                            // The section's groups open out of the shared state,
                            // so `reveal` can open the ones between a revealed
                            // item and the root. The piece folds pass nothing
                            // and keep SwiftUI's own — see
                            // `ResearchTreeNode.expandedGroups`.
                            expandedGroups: $state.expandedResearchGroups,
                            // **The section's rows carry `.id(tagFor(item))`**
                            // (Task 8), a fold's rows their fold tag: either/or
                            // draws no row twice under one id.
                            appliesScrollIdentity: true)
                            // Under the section's title, as the Palette's
                            // cards are; on the node, so a group's own
                            // children move with it.
                            .padding(.leading, ProjectRowLabel.childIndent)
                    }
                    // **Where the rest went** (shell closing A8): one quiet
                    // line at the foot, from the cached homes' count.
                    if let elsewhere = Self.researchElsewhereText(underAPiece: homes.underAPiece,
                                                                  noun: noun) {
                        placeholder(elsewhere, onDrop: { ids in
                            sharedSectionDrop(ids)
                        }, onExternalDrop: { providers in
                            sharedSectionExternalDrop(providers)
                        }, answers: { verbs.dropAnswers(on: .sharedSection) })
                        .padding(.leading, ProjectRowLabel.childIndent)
                    }
                }
            }
        } header: {
            sectionHeader("Research", section: .research) {
                Button("New Note") { actions.newNote(nil) }
                if let newTable = actions.newTable {
                    Button("New Table") { _ = newTable(nil) }
                }
                Button("New Group") { actions.newGroup(nil) }
                Button("Add File…") { actions.addFile(nil) }
                Button(ResearchTreeActions.addWebLinkTitle) { actions.addLink(nil) }
            }
            // **The header's own scroll identity** (Task 8) — what ⌘⌥R's
            // `scrollRequest = .researchHeader` targets. A revealed research
            // ITEM scrolls to its own row instead (`.row`, above); this is
            // only for the section's own chevron.
            .id(TreeScrollTarget.researchHeader)
            // **The header is the section's drop target when the section has
            // rows** (Task 7). The placeholder below is the target when it has
            // none, and a `Section` gets no live drop region of its own — so
            // without this there would be no way to drag a note OUT of a
            // chapter's fold onto a section that has whole-book rows.
            // ONE provider `.onDrop` (#109): AppKit offers a drag to the innermost
            // drop modifier only, and a header is no table-dispatched List row.
            // Census: `test_theProviderRouteIsMountedOnTheCanvasAndTheResearchHeaderOnly`.
            .onDrop(of: ProviderDropRoute.acceptedTypes,
                    isTargeted: $researchHeaderTargeted) { providers in
                return sharedSectionHeaderDrop(
                    typeIdentifiers: providers.flatMap(\.registeredTypeIdentifiers),
                    providers: providers,
                    draggedId: { Self.draggedId(on: NSPasteboard(name: .drag)) })
            }
            .treeDropHover(internalTargeted: researchHeaderTargeted) {
                verbs.dropAnswers(on: .sharedSection)
            }
        }
    }

    // MARK: - Palette

    /// **The Palette, as a row** (shell p1 Task 3): the row is the wall —
    /// selecting it makes the Palette the subject, and `open == .palette` is
    /// the wall in the centre (`showsPaletteWallCentre`). It replaced the
    /// header's "Open Wall" door. The cards fold beneath it.
    ///
    /// Palette cards are FLAT and carry no tree of their own: a card is a
    /// research `.document` under `research/palette/`. They are tagged
    /// `.research(card.id)` because `PaletteCard.id` **is** the research item's
    /// id — a `.paletteCard` subject case would be a second name for one id.
    ///
    /// The cards come from `state.cards`, loaded once per manifest change by
    /// `.binderTreeSections(store:state:subject:)` — tripwire 4: a row that
    /// reads its own card off disk turns a binder click into N file reads.
    ///
    /// **A `Section` with no header**, so the Palette stands apart from the
    /// Research section above it; the row is its first row.
    ///
    /// **A `DisclosureGroup`, so its triangle is the outline's own** (owner's
    /// hand check, 2026-11-21: Palette read as indented under Research). A
    /// top-level row's cell starts PAST the outline's disclosure gutter, so a
    /// chevron drawn inside the row can only sit right of every chapter's
    /// triangle — and one pulled left into the gutter is outside the cell and
    /// takes no clicks. The group puts the Palette's triangle in the gutter
    /// itself, the column a chapter's fold uses, and `sectionChevron` draws
    /// Research's and Figures' to match it (`TreeSectionColumn`). The flag is
    /// the same one ⌘⌥P and `reveal` write.
    private var paletteSection: some View {
        Section {
            DisclosureGroup(isExpanded: $state.paletteSectionExpanded) {
                if state.cards.isEmpty {
                    // The palette's placeholder refuses: a card is MADE (the
                    // row's `+` menu), never dragged into being.
                    placeholder("No cards yet.", onDrop: { ids in
                        refuseDrop("palette placeholder", payload: ids.first,
                                   reason: .notAResearchTarget)
                    }, onExternalDrop: { _ in
                        // A card is MADE, from the `+` menu — and that goes
                        // for a Finder file too: a dropped image is research,
                        // and a card is a written thing with an image on it.
                        refuseDrop("palette placeholder", payload: nil,
                                   reason: .notAResearchTarget)
                    })
                } else {
                    // One outline level down, which is the indent: no
                    // `childIndent` here, or the cards would sit a level
                    // deeper than Research's notes.
                    ForEach(state.cards) { card in
                        Label(card.title,
                              systemImage: PaletteCardTile.kindSymbol(for: card.kind))
                            // The LABEL LEAF, before `.tag`/`.contentShape`/
                            // `.draggable` widen the row (tripwire 9), and a
                            // mark rather than a gesture — see TreeTravel.swift
                            // and BinderRow's twin.
                            .treeTravelOnDoubleClick(.research(card.id))
                            .tag(TreeRowTag.subject(.research(card.id)))
                            // **The same value as the tag** (Task 8) — a card
                            // is drawn once, flat, so its scroll identity is
                            // never ambiguous the way a fold's copy could be.
                            .id(BinderSubject.research(card.id))
                            .contentShape(Rectangle())
                            // **A card is dragged by its BARE id** (final
                            // review's I2). That is the canvas's own drop
                            // contract — the canvas reads a research id and
                            // derives its node id from it — and it is what
                            // `ResearchRow` sends, so a card and a note are the
                            // same payload to every reader. The Inbox's prefixed
                            // payload is the exception and says so at its own
                            // site.
                            .draggable(card.id) {
                                Text(card.title)
                                    .padding(6)
                                    .background(.regularMaterial,
                                                in: RoundedRectangle(cornerRadius: 4))
                            }
                            .contextMenu { paletteRowMenu(for: card) }
                    }
                }
            } label: {
                paletteRow
            }
            // On the group, as a chapter's fold carries its own (`outline`).
            .tag(TreeRowTag.subject(.palette))
            // **The row's own scroll identity** — what ⌘⌥P's
            // `scrollRequest = .paletteHeader` targets.
            .id(TreeScrollTarget.paletteHeader)
        }
    }

    /// **What a writer can do to a card from the tree** (stage 2b final
    /// review's I2).
    ///
    /// Every management verb the palette had lived on `ResearchView`'s rows and
    /// died with that pane in Task 7: the capability census enumerated the PANE's
    /// affordances and missed that 2a's palette rows were already bare `Label`s,
    /// so there was nothing on the tree for the deletion to take away and nothing
    /// to notice. A card could be made and edited and never removed.
    ///
    /// **Duplicate and Delete, through the same bundle the research rows use** —
    /// a card is an ordinary research `.document` under `research/palette/`, so
    /// `duplicateResearchItem`/`deleteResearchItem(s)` are its verbs too and no
    /// new store API exists here.
    ///
    /// **Rename is deliberately absent, and so is Move to.** A card's title is
    /// the card's own H1 — `PaletteCardEditor` owns it, and
    /// `updatePaletteCard` routes a title change through the typed mover so the
    /// file, its `_assets/` folder and its refs move together. An inline rename
    /// in the tree would write the manifest title alone and leave the card's
    /// own heading behind. Move to would take the card OUT of the palette group,
    /// which is what makes it a card at all.
    @ViewBuilder
    private func paletteRowMenu(for card: PaletteCard) -> some View {
        // The whole selection when this row is inside one — the research rows'
        // rule, asked rather than re-spelled, so ⌘-clicking two cards and
        // deleting offers the same verb it does one section up.
        let acting = actions.selectionForRow(card.id)
        if acting.count > 1 {
            Button("Delete \(acting.count) Items", role: .destructive) {
                actions.deleteMany(acting)
            }
        } else {
            // The click's twin first (row 66).
            if let pullUp = actions.pullUp, let title = actions.pullUpTitle {
                Button(title(card.id)) { pullUp(card.id) }
                Divider()
            }
            Button("Duplicate") { actions.duplicate(card.id) }
            Button("Delete", role: .destructive) { actions.delete(card.id) }
        }
    }

    /// **The Palette row**: its live title and its `+` creation menu — the
    /// label of `paletteSection`'s group, whose triangle is the cards' fold.
    /// Selecting it is the click rule's `.palette` (the group carries the
    /// `.tag`), and the wall opens in the centre (tripwire 9: no gesture, the
    /// `List` selects it).
    ///
    /// "Open Wall" stays on its context menu, for the writer who right-clicks:
    /// it makes the same click a selection makes.
    private var paletteRow: some View {
        HStack {
            // The section-title look, so it reads as Research's sibling.
            Text(store.paletteGroupDisplayTitle)
                .treeSectionTitle(subject: .palette)
                .treeTravelOnDoubleClick(.palette)
            Spacer()
            SwiftUI.Menu(content: paletteCreationMenu) {
                Image(systemName: "plus.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Open Wall") {
                subject = ClickRule.resolve(
                    .palette, gesture: .click, current: subject,
                    structure: store.manifest.structure,
                    projectType: store.manifest.type)
            }
            Divider()
            paletteCreationMenu()
        }
    }

    @ViewBuilder
    private func paletteCreationMenu() -> some View {
        ForEach(PaletteCard.Kind.allCases, id: \.self) { kind in
            Button(kind.rawValue.capitalized) { addCard(kind: kind) }
        }
    }


    // MARK: - Shared row shapes

    /// A section header: its name, its `+` menu, and the SAME verbs on
    /// right-click.
    ///
    /// **Both, from one closure.** The `+` button is the shape both old panes
    /// use and is the discoverable one; the context menu is what a writer who
    /// right-clicks a header expects, and without it the click falls through to
    /// the binder's root menu and offers *New Document* under a heading that
    /// says Research.
    private func sectionHeader<Menu: View>(
        _ title: String, section: BinderTreeSection,
        @ViewBuilder menu: @escaping () -> Menu
    ) -> some View {
        HStack {
            // **The chevron leads its title** (D1) — `sectionChevron`'s comment
            // carries why.
            // On the outline's disclosure gutter, the title where a row's
            // starts (`TreeSectionColumn`).
            HStack(spacing: 0) {
                sectionChevron(title, section: section)
                Text(title).treeSectionTitle()
            }
            Spacer()
            SwiftUI.Menu(content: menu) {
                Image(systemName: "plus.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            // A section header runs wider than a row: without this its `+`
            // sits outside the Palette row's `+` (owner's hand check,
            // 2026-11-20). 14pt is the row's trailing inset, measured.
            .padding(.trailing, 14)
        }
        .contentShape(Rectangle())
        .contextMenu(menuItems: menu)
    }

    /// **The section's disclosure triangle, drawn rather than the system's**
    /// (Denver's smoke, 2026-08-10 — the second finding in this header, after
    /// the wall's door).
    ///
    /// What he reported: the affordance appears only on mouse-over, and when it
    /// materialises it shoves the `+` and Open Wall icons left. Both halves
    /// belong to `Section(isExpanded:)` under `.listStyle(.sidebar)`, which
    /// mounts a hover-revealed `NSButton` of its own — measured at
    /// `(295, y, 15, 19)` on this SDK, a sibling in front of the header's
    /// `NSHostingView` — and takes its width out of the trailing group when it
    /// arrives. **There is no API to make that chevron permanent**, so the fix
    /// is to stop the system drawing one at all: the two `Section`s go back to
    /// plain, their rows read the flag through an `if`, and this is the
    /// triangle. `SectionChevronTests` asserts no `NSButton` survives in either
    /// header, which is what keeps the two from ever being drawn at once.
    ///
    /// **Unconditional is the whole point.** A control that is only sometimes
    /// there is a control that moves its neighbours when it arrives; this one is
    /// in the `HStack` in every state, so the accessories beside it cannot
    /// shift. That is the property the test pins — an open→closed→open cycle
    /// with the `+` and the door at the same x throughout — because a hover is
    /// not synthesisable (`NSTrackingArea` wants the window server to move a
    /// real pointer) while the layout consequence of one is.
    ///
    /// **Leading, at the head of its own title** (D1, 2026-09-19) — Finder's
    /// and Xcode's convention, and the edge a writer reaches for.
    ///
    /// It was TRAILING for a year, where `Section(isExpanded:)` had put the
    /// system's own, and the reasoning then was that a header is a
    /// `ListTableHeaderView` rather than an outline row, so it has no gutter to
    /// sit in and a leading chevron would line up with nothing
    /// (`BinderTreeIndentationTests` measures the group rows' triangles at
    /// x=12). What that reasoning left out is the other edge: Denver's macOS 27
    /// smoke found the chevrons "very close to the scrollbar and hard to hit",
    /// which is what a trailing affordance in a narrow column costs. Lining up
    /// with nothing is a cosmetic price; sharing the scroller's column is a
    /// functional one, and the two headers now disclose from the same edge as
    /// every group beneath them.
    ///
    /// **Research's and Figures' only** since the owner's hand check of
    /// 2026-11-21: the Palette is a `DisclosureGroup` whose triangle is the
    /// outline's own, and this one is centred on that triangle's gutter and
    /// drawn to its size (`TreeSectionColumn`), so the three read as siblings.
    ///
    /// The frame and content shape are the door's own lesson one control over —
    /// a bare `Image` in a `Button(.plain)` hit-tests the box it draws in and
    /// nothing more (the old wall door's measured lesson).
    ///
    /// **The button's action is `BinderTreeSectionsState.toggleExpansion(of:)`
    /// and nothing else** (v0.41 release fix): which flag a header's triangle
    /// writes is decided by that method over a `BinderTreeSection`, pinned
    /// windowlessly in `SectionChevronTests`, because the mounted click that
    /// used to be the only witness was tripwire 33's click-then-wait shape and
    /// went red on the release runner.
    func sectionChevron(_ title: String,
                                section: BinderTreeSection) -> some View {
        let isExpanded = state.isExpanded(section)
        return Button {
            state.toggleExpansion(of: section)
        } label: {
            Image(systemName: "chevron.right")
                .treeSectionChevron()
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                // Centred on the outline's disclosure gutter, where every
                // top-level row's triangle sits, and clicking up to where the
                // title starts (`TreeSectionColumn`).
                .frame(width: TreeSectionColumn.chevronBox, height: 15)
                .padding(.trailing, TreeSectionColumn.chevronTrail)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Collapse \(title)" : "Expand \(title)")
        // Never "Open Wall": `PaletteWallDoorTests` finds the door in the
        // accessibility tree by that exact label, and this button shares its
        // header.
        .accessibilityLabel(isExpanded
                            ? "Collapse \(title)" : "Expand \(title)")
    }

    /// The one row an empty section shows.
    ///
    /// **It is a row rather than a section-level affordance because a drop on an
    /// empty `Section` never fires** — SwiftUI gives it no live drop region
    /// (`CollectionResearchPane.swift`'s measured lesson). Since Task 7 it is
    /// the Research section's full-width drop target — its `onDrop` is the
    /// section's, and the Palette's placeholder passes a refusal instead, since
    /// a card is made and never dragged into being.
    ///
    /// **It carries no `.tag`, and that is why the trees' selection binding
    /// refuses a `nil` write** (`BinderTreeSelection`). An untagged row is
    /// selected anyway and writes `nil` through the binding — measured on
    /// `BinderView`'s old empty-state row, macOS 26.5 — which would blank the
    /// centre column every time a writer clicked "No research yet."
    /// The empty Research section's line: none yet, or — every item being
    /// some piece's (shell p5 Task 4a) — none that is the whole book's, and
    /// where the notes went (shell closing A8).
    static func emptyResearchText(anyUnderAPiece: Bool, underAPiece: Int, noun: PieceNoun) -> String {
        guard anyUnderAPiece else { return "No research yet." }
        return (["No whole-book research."]
                + [researchElsewhereText(underAPiece: underAPiece, noun: noun)].compactMap { $0 })
            .joined(separator: " ")
    }

    /// **The Research section's foot: how many research items are in the folds**
    /// (shell closing A8) — in an older project every note linked to a
    /// chapter left the section for that chapter's fold, and nothing on
    /// screen said so. Nil with none; the project's noun (`PieceNoun`).
    static func researchElsewhereText(underAPiece count: Int, noun: PieceNoun) -> String? {
        switch count {
        case ..<1: return nil
        case 1:
            return "1 research item is with its \(noun.singular) \u{2014} open the \(noun.singular)\u{2019}s fold to see it."
        default:
            return "\(count) research items are with their \(noun.plural) \u{2014} open a \(noun.singular)\u{2019}s fold to see them."
        }
    }

    private func placeholder(
        _ text: String, onDrop: @escaping ([String]) -> Bool,
        onExternalDrop: @escaping ([NSItemProvider]) -> Bool,
        answers: @escaping () -> TreeDropAnswers = { .none }
    ) -> some View {
        TreeDropPlaceholder(text: text, onDrop: onDrop, onExternalDrop: onExternalDrop,
                            answers: answers)
    }

    // MARK: - Actions

    /// The tree's verbs. See `BinderTreeVerbs` — they are a value rather than
    /// something this view owns, because `BinderPieceFold` needs the same ones
    /// and reaching into a `View` for them would make every fold look like a
    /// fourth section host to `TripwireGrepTests`' pairing census.
    var verbs: BinderTreeVerbs {
        BinderTreeVerbs(store: store, state: state, subject: $subject)
    }

    /// The one `ResearchTreeActions` bundle in the app's binder trees.
    ///
    /// Not `private`: `BinderTreeSectionsTests` asks this bundle directly
    /// whether it accepts a drop. The drop verbs are the one thing here that a
    /// mounted test cannot drive — a real drag session is not synthesisable —
    /// so the refusal is asserted at the value the row actually returns.
    var actions: ResearchTreeActions { verbs.bundle }

    private func addCard(kind: PaletteCard.Kind) {
        verbs.create { try await store.addPaletteCard(
            title: "New \(kind.rawValue)", kind: kind) }
    }

    private func refuseDrop(_ target: String, payload: String?,
                            reason: TreeDropIntent.Reason? = nil) -> Bool {
        verbs.refuseDrop(target, payload: payload, reason: reason)
    }

    /// The Research section as a drop target — mounted twice, on its header and
    /// on the placeholder an empty section shows, because those are the two
    /// times exactly one of them is on screen.
    ///
    /// Not `private`: `BinderTreeSectionsTests` asks the section directly what
    /// a drop on it does, for the reason the drop verbs are reachable at all —
    /// a real drag session is not synthesisable headless.
    func sharedSectionDrop(_ ids: [String]) -> Bool {
        guard let id = ids.first else { return false }
        return verbs.routeSharedSectionDrop(draggedId: id)
    }

    /// The Research header's one drop (#109), routed by type the canvas's way.
    /// An internal drag's id is read **synchronously** off the drag pasteboard
    /// (`draggedId`), not loaded from its provider, because the answer is
    /// `sharedSectionDrop`'s accept-or-refuse and a refusal must still spring
    /// the drag back. No id readable: refused.
    ///
    /// Not `private`, for the reason `sharedSectionDrop` is not.
    func sharedSectionHeaderDrop(typeIdentifiers: [String],
                                 providers: [NSItemProvider],
                                 draggedId: () -> String?) -> Bool {
        switch ProviderDropRoute.route(typeIdentifiers: typeIdentifiers) {
        case .external:
            return sharedSectionExternalDrop(providers)
        case .internalPayload:
            guard let id = draggedId() else {
                return refuseDrop("research header", payload: nil)
            }
            return sharedSectionDrop([id])
        case .refuse:
            return false
        }
    }

    /// The id a binder drag carries: `.draggable(String)`'s text on `pasteboard`
    /// (the drag pasteboard in production), trimmed; nil when absent or blank.
    static func draggedId(on pasteboard: NSPasteboard) -> String? {
        guard let raw = pasteboard.string(forType: .string) else { return nil }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    /// The same two targets, for a Finder file or a browser bitmap (stage-2b
    /// Task 4). The section IS the shared root, so this is the plain import —
    /// and it is reachable for the same reason `sharedSectionDrop` is.
    func sharedSectionExternalDrop(_ providers: [NSItemProvider]) -> Bool {
        verbs.routeExternalDrop(providers: providers, position: .middle,
                                target: .sharedSection)
    }

    private func findParentId(of childId: String) -> String? {
        verbs.findParentId(of: childId)
    }

    /// What the Add Link sheet does with its answer — **a creation verb like any
    /// other here, so it points the window at what it made** (fix round 1).
    ///
    /// A `static` taking the binding rather than a closure inside the sheet,
    /// because the sheet's completion is not reachable from a test: the modifier
    /// is private, a `ViewModifier`'s body cannot be driven headless, and there
    /// is no synthesisable path from "the writer typed a URL and pressed Add" to
    /// this code. It shipped discarding the created link, and nothing could have
    /// caught that — this is the smallest shape that makes the write assertable
    /// (`BinderTreeSectionsTests.test_addLinkPointsTheWindowAtTheLinkItMade`).
    ///
    /// Deliberately sets no `pendingRenameId`: the sheet already asked for the
    /// title, and both old panes leave a new link out of rename mode for that
    /// reason.
    static func addLink(
        title: String, url: String, parentId: String?,
        store: ProjectStore, state: BinderTreeSectionsState,
        subject: Binding<WindowSubject>
    ) async {
        do {
            let link = try await store.addResearchLink(
                parentId: parentId, title: title, url: url)
            subject.navigate(to: .research(link.id), in: store)
        } catch {
            state.pendingError = error.localizedDescription
        }
    }
}

/// The subset of `NSOpenPanel`'s configuration the Add File verb cares about,
/// as a plain value. Exists so a test can assert what the panel is configured
/// to do without allocating a real `NSOpenPanel` — doing that in a unit test
/// stalls on the window server's XPC service under parallel-worker contention
/// (~64s, six sightings 2026-08-16..19 pinned as
/// `BinderTreeDropRoutingTests.test_theTreesAddFilePanelTakesFoldersAsWellAsFiles`).
struct AddFilePanelConfiguration: Equatable {
    let canChooseFiles: Bool
    let canChooseDirectories: Bool
    let allowsMultipleSelection: Bool

    func apply(to panel: NSOpenPanel) {
        panel.canChooseFiles = canChooseFiles
        panel.canChooseDirectories = canChooseDirectories
        panel.allowsMultipleSelection = allowsMultipleSelection
    }
}


// MARK: - The verbs

/// **The binder trees' research verbs, as a value.**
///
/// Every row in a tree's Research section — and, since Task 6, every row in a
/// piece's fold — acts through one `ResearchTreeActions` bundle wired to one
/// set of `ProjectStore` calls. Three copies of that wiring is exactly the
/// shape CLAUDE.md means by *a copy drifts*.
///
/// **Why it is not a computed property on `BinderTreeSections`, where it
/// started.** `BinderPieceFold` needs the same bundle, and the only way to ask
/// a view for it is to construct the view — which put a `BinderTreeSections(`
/// call in a file that mounts no section, and that is precisely the token
/// `TripwireGrepTests.test_everyBinderTreeMountsBothHalvesOfTheSections` reads
/// as *a host mounting rows without their presentations*. The census was right
/// and the shape was wrong: verbs are a value, mounting is a view, and now the
/// two cannot be confused for one another.
///
/// **Scope is shared, always, here.** A tree's Research section is the
/// project's shared research in every project type; a collection piece's own
/// research is the fold under its piece row, and creating from a section header
/// must not silently land there. `addResearchTextNote(parentId: nil)` is
/// exactly what `createResearchNote(scope: .shared)` routes to, so the two
/// surfaces cannot disagree. `BinderPieceFold` re-routes the one verb for which
/// that default is wrong — see its `actions`.
@MainActor
struct BinderTreeVerbs {
    let store: ProjectStore
    let state: BinderTreeSectionsState
    @Binding var subject: WindowSubject

    /// **"Pull Up" or "Put Away"** — what the row's click does now: put
    /// away only the one up AND on show (`TreeRowKeys.returned`'s rule).
    static func pullUpTitle(_ pulled: PulledUp, subject: WindowSubject, columnShowsPulledUp: Bool) -> String {
        subject.beside == pulled && columnShowsPulledUp ? putAwayTitle : pullUpTitle
    }
    static let pullUpTitle = "Pull Up"
    static let putAwayTitle = "Put Away"

    /// A row menu's Pull Up / Put Away: Return or Space's act on the row
    /// (`TreeRowKeys.returned`), the row staying the one selected.
    func pullUpOrPutAway(_ pulled: PulledUp) {
        let next = TreeRowKeys.returned(pulled, subject: subject, columnShowsPulledUp: state.columnShowsPulledUp)
        if let id = pulled.researchID { state.record(selection: [.research(id)], subject: next.subject) }
        state.pendingSettle = nil
        subject = next.subject
        if next.reveals { state.pulledUpRevealRequests += 1 }
    }

    var bundle: ResearchTreeActions {
        var bundle = ResearchTreeActions(
            rename: { id, newTitle in renameResearch(id, to: newTitle) },
            // **The tree's rows route by scope** (Task 7): what a drop MEANS is
            // `TreeDropIntent.classify`, what it DOES is `BinderTreeDrops`.
            // `inFoldOf: nil` — these are the shared section's rows;
            // `BinderPieceFold` re-routes this one verb with its document, for
            // the same reason it re-routes `newNote`.
            internalDrop: { draggedId, position, target in
                routeResearchRowDrop(draggedId: draggedId, position: position,
                                     target: target, inFoldOf: nil)
            },
            // **Routed since stage-2b Task 4**, and this is where 2a's one
            // declared gap closed. A Finder file dropped on a research row has
            // to land in a SCOPE, and the piece-root case looked like it had no
            // store API — `importResearchFiles(toParentId:)` reads `nil` as the
            // shared root, so a file dropped on a row at a Collection piece's
            // root would have imported to shared research silently. The rule
            // that fills it is `TreeDropIntent.container(ofRow:)`, which
            // already answers *"what does beside this row mean"* with a typed
            // scope; `importPieceResearchFiles` is the verb for its `.piece`
            // arm, and this is that store call's first caller outside the pane
            // stage 2b deletes. `inFoldOf` has its mirror here too —
            // `BinderPieceFold` re-routes this verb with its document.
            externalDrop: { providers, position, target in
                routeExternalDrop(providers: providers, position: position,
                                  target: .researchRow(target.id))
            },
            newNote: { parentId in
                create { try await store.addResearchTextNote(
                    parentId: parentId, title: "Untitled Note") }
            },
            // New Table (D8b-2): created as a note is — selected, so the
            // centre opens it in the grid, and in rename.
            newTable: state.offersNewTable ? { parentId in
                create { try await store.addResearchTable(parentId: parentId) }
            } : nil,
            newGroup: { parentId in
                create { try await store.addResearchItem(
                    parentId: parentId, title: "Untitled Group", kind: nil) }
            },
            addFile: { parentId in addFile(parentId: parentId) },
            addLink: { parentId in
                state.addLinkParentId = parentId
                state.showingAddLinkSheet = true
            },
            duplicate: { id in
                create { try await store.duplicateResearchItem(id: id) }
            },
            // **A section row acts on what the section draws under it** (fix
            // round 1, I2): over a piece's item beneath, the tree asks first.
            delete: { id in requestDelete([id]) },
            // **The whole selection when the row is inside one** (stage-2b Task
            // 3). 2a's `{ [$0] }` was the tree's one concession to being
            // single-select, and the batch verbs the old panes carry — "Delete N
            // Items", a multi "Move to ▸", a batch drag — are all built on this
            // one closure, so widening it is what carries them across.
            selectionForRow: { rowId in actingIds(forRow: rowId) },
            // Every legal target (closing round A), a chapter's group named
            // with its chapter, so going into one is never a surprise.
            moveTargets: { ids in
                let homes = state.researchHomes(in: store.manifest)
                // From a chapter's row, the book's targets say so too
                // (closing round A3): filing out of a chapter is never by
                // accident.
                let fromAChapter = ids.contains { !homes.homes(of: $0).isEmpty }
                return ResearchSelectionSync.moveTargets(forIds: ids, manifest: store.manifest)
                    .map { Self.labelled($0, homes: homes, fromAChapter: fromAChapter) }
            },
            move: { ids, target, fold in
                requestMove(ids, to: target, landing: .end, sources: sources(of: ids, fold: fold),
                            linkTo: nil, unlinks: nil)
            },
            deleteMany: { ids in requestDelete(ids) },
            // A drag out of a fold is an act in it (`TreeFoldAutoOpen`).
            dragStarted: { [state] id, fold in
                state.researchDragSource = (id, fold)
                if let fold { state.actedInFold(fold) }
            },
            homeMenu: { item, fold in homeMenu(for: item, inFold: fold) },
            // Research a chapter in read-through holds offers no Rename,
            // Delete, Move or link verb (closing round A, branch I2): a
            // lookup in the window's gate per row; the doors refuse behind it.
            offersChanging: { [state, store] item in
                Self.offersChanging(item, readThroughRefuses: state.figureReadThrough.refusesEdits(.research(item.id)),
                                    store: store)
            },
            performHome: { verb in performHome(verb) },
            // Use in Document / Bring Back to Figures (report plan 8b Task 4):
            // the Figures section's helper, its refusals in this tree's alert.
            figureVerb: { [figures = figures] item in figures.researchVerb(for: item) },
            performFigureVerb: { [figures = figures] item in figures.useInDocument(item) },
            figureVerbRefusal: { [figures = figures] item in figures.bringBackRefusal(for: item) },
            // Make Notebook / Not a Notebook (handwritten pages plan 1, D8).
            notebookVerb: { [store] ids in ResearchNotebookVerb.of(ids, in: store.manifest) },
            performNotebookVerb: { verb in performNotebookVerb(verb) },
            // Transcribe / Stop Reading / Read Again (handwritten pages plan
            // 2, D12): the window's cache answers; the door asks read-through.
            // Only a notebook or one of its pages reads the run's state, so
            // the other rows are not redrawn as a run moves.
            notebookReading: { [state] item in state.notebookReading.offer(for: item) },
            performNotebookReading: { verb in performNotebookReading(verb) },
            statusLine: { [state] item in state.notebookReading.line(for: item) })
        // A shared row's feedback: `internalDrop`/`externalDrop`'s own rule.
        bundle.dropAnswers = { item in dropAnswers(on: .researchRow(item.id)) }
        // The click's twin and ⌘↓'s (shell p5 Task 7, rows 64–66).
        bundle.pullUpTitle = { [state, subject] id in
            Self.pullUpTitle(.research(id), subject: subject, columnShowsPulledUp: state.columnShowsPulledUp)
        }
        bundle.pullUp = { id in pullUpOrPutAway(.research(id)) }

        bundle.openInCentre = { id in
            subject = TreeTravel.openInCentre(.research(id), current: subject,
                                              structure: store.manifest.structure,
                                              projectType: store.manifest.type)
        }
        return bundle
    }

    /// The Figures section's verbs, for a Research row's verb toward Figures.
    var figures: FigureSectionVerbs { FigureSectionVerbs(store: store, state: state) }

    // MARK: - A section row's Delete and Move (fix round 1, I2)

    /// A Move to ▸ target whose group a chapter holds, named with it:
    /// "Ships — Chapter One"; from a chapter's row, a target of the book's
    /// says so: "Characters — whole book".
    static func labelled(_ target: ResearchMoveMenuTarget, homes: ResearchHomes,
                         fromAChapter: Bool) -> ResearchMoveMenuTarget {
        let chapters: [String]
        switch target.target {
        case .group(let group):
            chapters = homes.homes(of: group).filter(homes.takesLinks).map { homes.pieceTitles[$0] ?? $0 }
        case .sharedRoot: chapters = []
        case .piece: return target
        }
        guard !chapters.isEmpty else {
            guard fromAChapter else { return target }
            return ResearchMoveMenuTarget(id: target.id, title: "\(target.title) — whole book",
                                          target: target.target)
        }
        return ResearchMoveMenuTarget(id: target.id,
                                      title: "\(target.title) — \(chapters.joined(separator: ", "))",
                                      target: target.target)
    }

    /// **A Delete's question**, when a chapter holds something beneath the
    /// rows; nil where the Delete is the plain one.
    func deleteAct(_ ids: [String]) -> HeldResearchAct? {
        Self.deleteAct(ids, store: store, state: state)
    }

    @MainActor
    static func deleteAct(_ ids: [String], store: ProjectStore,
                          state: BinderTreeSectionsState) -> HeldResearchAct? {
        HeldResearchAct.ofDelete(ids: ids, homes: state.researchHomes(in: store.manifest),
                                 research: store.manifest.research,
                                 noun: PieceNoun.of(nil, in: store.manifest))
    }

    /// **A move's plan on the manifest as it is** (`ResearchMovePlan`, the
    /// one oracle of what a move takes from whom).
    @MainActor
    static func plan(_ ids: [String], to target: ResearchMoveTarget?, linkTo: String?,
                     unlinks: [String: [String]]?, store: ProjectStore,
                     state: BinderTreeSectionsState) -> ResearchMovePlan {
        ResearchMovePlan.make(ids: ids, target: target, linkTo: linkTo, explicitUnlinks: unlinks,
                              liftsHeld: true,
                              homes: state.researchHomes(in: store.manifest),
                              structure: store.manifest.structure,
                              research: store.manifest.research, projectType: store.manifest.type)
    }

    /// A move's question over `plan`, or nil where it asks nothing.
    @MainActor
    static func moveAct(_ plan: ResearchMovePlan, landing: HeldResearchAct.Landing,
                        sources: [String: String], store: ProjectStore,
                        state: BinderTreeSectionsState) -> HeldResearchAct? {
        HeldResearchAct.ofMove(plan, landing: landing, sources: sources,
                               homes: state.researchHomes(in: store.manifest),
                               research: store.manifest.research,
                               structure: store.manifest.structure,
                               noun: PieceNoun.of(nil, in: store.manifest))
    }

    /// The fold each of `ids` was taken from: the menu's row's fold, else
    /// the drag's record (`dragSource`).
    func sources(of ids: [String], fold: String?) -> [String: String] {
        var out: [String: String] = [:]
        for id in ids { if let source = fold ?? state.dragSource(of: id) { out[id] = source } }
        return out
    }

    /// **Why the tree may not change research rows `ids`**, named, or nil
    /// (closing round A, branch I2): research a chapter in read-through holds
    /// is not renamed, deleted, moved out, reordered or unlinked — what the
    /// inspector and the centre already refuse (`ReadThroughGate`, the
    /// window's, on the state). Making something in that chapter, or moving
    /// something into it, is creation and refused by nothing.
    func readThroughRefusal(_ ids: [String]) -> String? {
        Self.readThroughRefusal(ids, store: store, state: state)
    }

    @MainActor
    static func readThroughRefusal(_ ids: [String], store: ProjectStore,
                                   state: BinderTreeSectionsState) -> String? {
        for id in ids {
            guard let refusal = state.figureReadThrough.refusal(.research(id)) else { continue }
            let title = TreeWalk.find(id: id, in: store.manifest.research)?.title ?? id
            return refusal.because("\u{201C}\(title)\u{201D}")
        }
        return nil
    }

    /// **The one door a tree research delete goes through** (counted:
    /// `test_everyTreeResearchDeleteGoesThroughTheHeldDoor`).
    func requestDelete(_ ids: [String]) {
        if let refusal = readThroughRefusal(ids) { state.pendingError = refusal; return }
        if let act = deleteAct(ids) {
            state.pendingAlert = .confirmHeld(act)
            return
        }
        perform { try await Self.performDelete(ids, store: store) }
    }

    /// **Whether a research row offers Rename, Delete, Move and the link
    /// verbs**: not while its chapter is in read-through (closing round A,
    /// branch I2).
    @MainActor
    static func offersChanging(_ item: ResearchItem, readThroughRefuses: Bool, store: ProjectStore) -> Bool {
        // …nor where this Mac may not change the chapter's research the row
        // holds (RULING-65 as amended 2026-11-30): its delete is refused.
        !readThroughRefuses
            && store.documentStore?.researchRemovalRefusal(itemIds: [item.id], in: store) == nil
    }

    /// **Make Notebook / Not a Notebook, through the read-through question**:
    /// the store asks this Mac's posture (RULING-65) and says a refusal once;
    /// a made notebook is selected.
    @discardableResult
    func performNotebookVerb(_ verb: ResearchNotebookVerb) -> Task<Void, Never>? {
        let ids: [String]
        switch verb {
        case .make(let acting): ids = acting
        case .unmake(let id): ids = [id]
        }
        if let refusal = readThroughRefusal(ids) { state.pendingError = refusal; return nil }
        return Task { @MainActor in
            do {
                switch verb {
                case .make(let acting):
                    let made = try await store.makeNotebook(ids: acting)
                    $subject.navigate(to: .research(made.id), in: store)
                case .unmake(let id):
                    try await store.setResearchGroupRole(id: id, to: nil)
                }
            } catch {
                state.pendingError = error.localizedDescription
            }
        }
    }

    /// **Transcribe, Stop Reading and Read Again, through the read-through
    /// question** (handwritten pages plan 2, D12): a refusal is said in the
    /// tree's alert; Read Again over the writer's edit asks first
    /// (`ReadAgainAsk`, D7). A run that ends is told by the window's wiring
    /// (`NotebookReadingModifier`), never here. Its work, which a test awaits.
    @discardableResult
    func performNotebookReading(_ verb: NotebookReadingOffer.Verb) -> Task<Void, Never>? {
        switch verb {
        case .stopReading:
            state.notebookReading.scribe?.cancel()
            return nil
        case .transcribe(let notebookId):
            if let refusal = readThroughRefusal([notebookId]) { state.pendingError = refusal; return nil }
            guard let scribe = state.notebookReading.scribe else {
                state.pendingError = NotebookReading.notWired
                return nil
            }
            return Task { @MainActor [state] in
                Self.say(await scribe.transcribe(notebookId: notebookId), state: state)
            }
        case .readAgain(let notebookId, let pageId):
            if let refusal = readThroughRefusal([notebookId, pageId]) { state.pendingError = refusal; return nil }
            return Self.readAgain(notebookId: notebookId, pageId: pageId, consentedHash: nil, state: state)
        }
    }

    /// **The inbox's Transcribe…, after its filing landed**: the notebook's
    /// desk takes the centre (plan 3, D1: the writer sees each page arrive
    /// beside its photograph), then it is read.
    @discardableResult
    func transcribeFiled(_ notebook: ResearchItem) -> Task<Void, Never>? {
        $subject.openInCentre(.research(notebook.id), in: store)
        return performNotebookReading(.transcribe(notebookId: notebook.id))
    }

    /// Read Again's Replace: the same page again, consenting to replace
    /// exactly the text the writer was asked about. Read-through is asked
    /// again: it may have begun while the question was up.
    @discardableResult
    static func confirmReadAgain(_ ask: ReadAgainAsk, store: ProjectStore,
                                 state: BinderTreeSectionsState) -> Task<Void, Never>? {
        if let refusal = readThroughRefusal([ask.notebookId, ask.pageId], store: store, state: state) {
            state.pendingError = refusal
            return nil
        }
        return readAgain(notebookId: ask.notebookId, pageId: ask.pageId, consentedHash: ask.consentedHash,
                         state: state)
    }

    private static func readAgain(notebookId: String, pageId: String, consentedHash: String?,
                                  state: BinderTreeSectionsState) -> Task<Void, Never>? {
        guard let scribe = state.notebookReading.scribe else {
            state.pendingError = NotebookReading.notWired
            return nil
        }
        return Task { @MainActor in
            let outcome = await scribe.readAgain(notebookId: notebookId, pageId: pageId,
                                                 consentedHash: consentedHash)
            if case .refused(.asksBeforeReplacing(let title, let hash, let standing)) = outcome {
                state.pendingAlert = .confirmReadAgain(
                    ReadAgainAsk(notebookId: notebookId, pageId: pageId, pageTitle: title,
                                 consentedHash: hash, standing: standing))
                return
            }
            say(outcome, state: state)
        }
    }

    /// A refused verb, said in the tree's alert; anything else is the run's.
    private static func say(_ outcome: ScribeOrchestrator.Outcome, state: BinderTreeSectionsState) {
        guard case .refused(let refusal) = outcome,
              let sentence = NotebookReading.sentence(for: refusal) else { return }
        state.pendingError = sentence
    }

    /// **A tree rename, through the read-through question** (closing round A).
    func renameResearch(_ id: String, to title: String) {
        if let refusal = readThroughRefusal([id]) { state.pendingError = refusal; return }
        performSaying { try await store.updateResearchItem(id: id, title: title) }
    }

    /// **Why a move is refused, named, or nil** — asked when the writer acts
    /// and again when they answer: a move into the moving rows' own group;
    /// research a chapter in read-through holds (the rows themselves, branch
    /// I2); and, from the plan's own diff, a losing chapter in read-through or
    /// a losing or gaining chapter whose links this Mac may not change (the
    /// posture's link door). No other work-out of who loses what.
    @MainActor
    static func moveRefusal(_ plan: ResearchMovePlan, store: ProjectStore,
                            state: BinderTreeSectionsState,
                            mayEditLinks: (String) -> Bool) -> String? {
        let research = store.manifest.research
        func title(_ id: String) -> String { TreeWalk.find(id: id, in: research)?.title ?? id }
        if case .group(let groupId)? = plan.target, let mover = plan.ids.compactMap({
            TreeWalk.find(id: $0, in: research)
        }).first(where: { $0.id == groupId || TreeWalk.contains(id: groupId, in: $0.children ?? []) }) {
            return "Couldn’t move “\(mover.title)” into “\(title(groupId))”: a group can’t go inside itself."
        }
        if let refusal = readThroughRefusal(plan.ids, store: store, state: state) { return refusal }
        let homes = state.researchHomes(in: store.manifest)
        for piece in homes.pieceOrder where plan.losingChapters.contains(piece) {
            guard let refusal = state.figureReadThrough.refusal(.piece(piece)) else { continue }
            let item = plan.losses.first { $0.value.contains(piece) }?.key ?? plan.ids[0]
            return refusal.because("\u{201C}\(title(item))\u{201D}")
        }
        for piece in homes.pieceOrder
        where plan.losingChapters.union(plan.gainingChapters).contains(piece)
            && homes.takesLinks(piece) && !mayEditLinks(piece) {
            let name = homes.pieceTitles[piece] ?? piece
            return "Couldn’t move “\(title(plan.ids[0]))”: this Mac may not change “\(name)”’s research."
        }
        return nil
    }

    /// **The one door a tree research move goes through** (fix rounds 2–3,
    /// closing rounds A–A3): the row menu's Move to ▸, and every drop that
    /// moves a row — a reorder, onto a group, onto Research, onto another
    /// chapter (`linkTo`, out of its group then linked), between chapters by
    /// their links (`unlinks`, no file move). The plan (`ResearchMovePlan`)
    /// says what it does and what it takes from each chapter; refused, named,
    /// only by `moveRefusal`; asked, in one sentence, when it takes anything
    /// but the one note the writer took out of the fold they took it from
    /// (`HeldResearchAct.ofMove`); else done, in one save, its landing shown.
    /// Counted: no other tree site calls the store's mover
    /// (`test_everyTreeResearchMoveGoesThroughTheHeldDoor`).
    @discardableResult
    func requestMove(_ ids: [String], to target: ResearchMoveTarget?,
                     landing: HeldResearchAct.Landing, sources: [String: String],
                     linkTo: String?, unlinks: [String: [String]]?) -> Bool {
        let plan = Self.plan(ids, to: target, linkTo: linkTo, unlinks: unlinks, store: store, state: state)
        if let refusal = Self.moveRefusal(plan, store: store, state: state,
                                          mayEditLinks: { mayEditResearchLinks(of: $0) }) {
            state.pendingError = refusal
            return false
        }
        if let act = Self.moveAct(plan, landing: landing, sources: sources, store: store, state: state) {
            state.pendingAlert = .confirmHeld(act)
            return true
        }
        state.showLanding(of: ids, inFoldOf: plan.landingPiece, to: target,
                          structure: store.manifest.structure, research: store.manifest.research)
        performSaying { try await Self.performPlan(plan, landing: landing, afterLift: "", store: store) }
        return true
    }

    /// **The question answered yes — over the manifest as it is now** (fix
    /// round 3, c; closing rounds A–A3): the plan is made again, and its
    /// refusals asked again; where what it takes or keeps has changed since
    /// the question, it is asked again; where it asks nothing any more, it is
    /// the plain move. Delete lifts what chapters hold out to where the group
    /// stood, then trashes the rows.
    @MainActor
    static func confirmHeld(_ act: HeldResearchAct, store: ProjectStore,
                            state: BinderTreeSectionsState) {
        state.dismissAlert(.confirmHeld(act))
        let ids = act.ids.filter { TreeWalk.contains(id: $0, in: store.manifest.research) }
        guard !ids.isEmpty else { return }
        switch act.verb {
        case .delete:
            let live = deleteAct(ids, store: store, state: state)
            if let live, live.take.held != act.take.held {
                state.pendingAlert = .confirmHeld(live)
                return
            }
            Task { @MainActor in
                let sentence = await said {
                    if let live { return try await performHeld(live, store: store) }
                    try await performDelete(ids, store: store)
                    return nil
                }
                if let sentence { state.pendingError = sentence }
            }
        case .move(_, let landing):
            guard let asked = act.plan else { return }
            let plan = Self.plan(ids, to: asked.target, linkTo: asked.linkTo,
                                 unlinks: asked.explicitUnlinks, store: store, state: state)
            let verbs = BinderTreeVerbs(store: store, state: state, subject: .constant(.book))
            if let refusal = moveRefusal(plan, store: store, state: state,
                                         mayEditLinks: { verbs.mayEditResearchLinks(of: $0) }) {
                state.pendingError = refusal
                return
            }
            let live = moveAct(plan, landing: landing, sources: act.sources, store: store, state: state)
            if let live, live.asked != act.asked || live.take.held != act.take.held {
                state.pendingAlert = .confirmHeld(live)
                return
            }
            state.showLanding(of: ids, inFoldOf: plan.landingPiece, to: plan.target,
                              structure: store.manifest.structure, research: store.manifest.research)
            Task { @MainActor in
                // What the move left is said as `performSaying` says it (#148 D2).
                let sentence = await said {
                    try await performPlan(plan, landing: landing, afterLift: live?.afterLift ?? "",
                                          store: store)
                }
                if let sentence { state.pendingError = sentence }
            }
        }
    }

    /// What `confirmHeld` performs, awaited (the store tests' door). It
    /// returns what it left (#148 D2): a move's, and a delete's lifts'.
    @MainActor @discardableResult
    static func performHeld(_ act: HeldResearchAct, store: ProjectStore) async throws -> ProjectStore.RenameOutcome? {
        switch act.verb {
        case .delete:
            // **No ghost group** (closing round A, branch M1): what chapters
            // hold is lifted out to where the group stood, keeping its homes
            // by id, then the rows go whole to the Trash.
            // The lifts moved notes: picture links they left are said.
            let liftLeft = try await performLifts(act.lifts, store: store)
            try await performDelete(act.ids, store: store)
            return ProjectStore.RenameOutcome(assetRefsLeftIn: liftLeft, act: .moved)
        case .move(_, let landing):
            guard let plan = act.plan else { return nil }
            return try await performPlan(plan, landing: landing, afterLift: act.afterLift, store: store)
        }
    }

    /// What chapters hold, lifted out to where each row stood; returns the
    /// notes whose picture links a lift could not rewrite (#148 D2).
    @MainActor @discardableResult
    private static func performLifts(_ lifts: [HeldResearchAct.Lift], store: ProjectStore) async throws -> [String] {
        var assetRefsLeftIn: [String] = []
        for lift in lifts {
            assetRefsLeftIn += try await store.moveResearchItems(ids: lift.ids, to: lift.to, atIndex: nil)
                .assetRefsLeftIn
        }
        return assetRefsLeftIn
    }

    /// The tree's one call of the store's research delete.
    @MainActor
    private static func performDelete(_ ids: [String], store: ProjectStore) async throws {
        try await store.deleteResearchItems(ids: ids)
    }

    /// **A plan, done** — the lifts, then the move and its link edits in ONE
    /// save (`moveResearchItems(…relinking:)`, closing round A3), at the
    /// landing as the tree stands after the lifts; a plan with no file move
    /// (a drop between chapters by their links) is one link save. Returns
    /// what the move (and its lifts) left: notes whose picture links could
    /// not be rewritten (#148 D2, RULING-52).
    @MainActor @discardableResult
    static func performPlan(_ plan: ResearchMovePlan, landing: HeldResearchAct.Landing,
                            afterLift: String, store: ProjectStore) async throws -> ProjectStore.RenameOutcome {
        let liftLeft = try await performLifts(plan.lifts, store: store)
        guard let target = plan.target else {
            let from = Array(Set(plan.unlinks.values.joined()))
            try await performRelink(plan.ids, from: from, to: plan.linkTo, store: store)
            return ProjectStore.RenameOutcome(assetRefsLeftIn: liftLeft, act: .moved)
        }
        let index = landing.index(movingIds: plan.ids, to: target, in: store.manifest.research)
        do {
            let moved = try await store.moveResearchItems(ids: plan.ids, to: target, atIndex: index,
                                                          relinking: plan.linkEdit)
            return ProjectStore.RenameOutcome(assetRefsLeftIn: liftLeft + moved.assetRefsLeftIn, act: .moved)
        } catch where !plan.lifts.isEmpty {
            // The lift stands: say so, then why the rest did not happen,
            // then the picture links the lift left (RULING-52: what failed
            // AND what it left).
            let said = afterLift + error.localizedDescription
            guard let refs = ProjectStore.RenameOutcome(assetRefsLeftIn: liftLeft, act: .moved)
                .assetRefsAfterAFailedSave else { throw TreeLinkError(message: said) }
            throw TreeLinkError(message: ProjectStore.saveFailure(said, thenSaying: refs))
        }
    }

    /// The tree's one call of the store's link edit (`relinkResearch`).
    @MainActor
    static func performRelink(_ ids: [String], from: [String], to: String?,
                              store: ProjectStore) async throws {
        try await store.relinkResearch(ids: ids, from: from, to: to)
    }

    // MARK: - Where research belongs (shell p5 Task 4a)

    /// **Every link edit the tree makes, through one door** (fix round 1,
    /// I4 + M7): each piece it touches asks the posture
    /// (`mayEditResearchLinks`, tripwire 51), and the edit is one manifest
    /// save (`ProjectStore.relinkResearch`) — a move between chapters is never
    /// half done. A refusal or a failure throws, saying what it was doing.
    func relink(_ ids: [String], from: [String], to: String?) async throws {
        let title = { (piece: String) in
            TreeWalk.find(id: piece, in: store.manifest.structure)?.title ?? piece
        }
        let what: String
        switch (from.isEmpty, to) {
        case (true, let to?): what = "add to “\(title(to))”"
        case (false, let to?): what = "move to “\(title(to))”"
        default: what = "remove from “\(from.map(title).joined(separator: "”, “"))”"
        }
        // Unlinking from a chapter in read-through changes what it holds.
        if !from.isEmpty, let refusal = readThroughRefusal(ids) { throw TreeLinkError(message: refusal) }
        for piece in from + (to.map { [$0] } ?? []) where !mayEditResearchLinks(of: piece) {
            throw TreeLinkError(message: "Couldn’t \(what): "
                                + TreeDropIntent.Reason.linksNotPermitted.explanation + ".")
        }
        do {
            try await Self.performRelink(ids, from: from, to: to, store: store)
        } catch {
            throw TreeLinkError(message: "Couldn’t \(what): \(error.localizedDescription)")
        }
    }

    /// **Whether this Mac may change `pieceId`'s research links** — what
    /// "Link Research…" asks (`TreeStructureVerbs.linkResearch`, the posture's
    /// one door). A piece the structure does not hold: no.
    func mayEditResearchLinks(of pieceId: String) -> Bool {
        guard let piece = TreeWalk.find(id: pieceId, in: store.manifest.structure) else { return false }
        return TreeStructureVerbs.decide(for: piece, in: store).linkResearch
    }

    /// A row's `ResearchHomeMenu`, in the project's own noun for a piece.
    func homeMenu(for item: ResearchItem, inFold fold: String?) -> ResearchHomeMenu? {
        ResearchHomeMenu.of(
            itemId: item.id, inFold: fold, homes: state.researchHomes(in: store.manifest),
            noun: PieceNoun.of(nil, in: store.manifest),
            mayLink: { mayEditResearchLinks(of: $0) })
    }

    /// **A menu's link edit**, landed where the row is then drawn
    /// (`showLanding`): the chapter it went to, or — once no chapter holds it
    /// — the Research section.
    func performHome(_ verb: ResearchHomeMenu.Verb) {
        let homes = state.researchHomes(in: store.manifest)
        let (structure, research) = (store.manifest.structure, store.manifest.research)
        switch verb {
        case .link(let id, let piece):
            state.showLanding(of: [id], inFoldOf: piece, structure: structure, research: research)
            perform { try await relink([id], from: [], to: piece) }
        case .move(let id, let from, let to):
            state.showLanding(of: [id], inFoldOf: to, structure: structure, research: research)
            perform { try await relink([id], from: [from], to: to) }
        case .makeWholeBook(let id, let pieces, let fold):
            // **Through the one oracle** (closing round A4): it asks when a
            // chapter other than the fold it was chosen from loses the note.
            requestMove([id], to: nil, landing: .end, sources: [id: fold],
                        linkTo: nil, unlinks: [id: pieces])
        case .unlink(let id, let pieces):
            let remaining = homes.homes(of: id).filter { !pieces.contains($0) }
            state.showLanding(of: [id], inFoldOf: remaining.first, structure: structure,
                              research: research)
            perform { try await relink([id], from: pieces, to: nil) }
        }
    }

    /// **What a verb aimed at `rowId` acts on** — the tree's whole selection
    /// when that row is in it, else the row alone (stage-2b Task 3).
    ///
    /// It reads the SHOWN selection rather than the stored one, which matters
    /// the moment the subject moved without a click: a note created from a
    /// section header collapses the tree onto itself, and a menu built from the
    /// stored set would still offer "Delete 3 Items" over rows the tree has
    /// stopped highlighting. One projection, both readers.
    ///
    /// Not `private`: `BinderTreeDrops` is a file over and a batch DRAG carries
    /// the same ids a batch menu verb does — a drag that moved only the row
    /// under the cursor while three were highlighted is the same defect wearing
    /// a different gesture.
    func actingIds(forRow rowId: String) -> [String] {
        BinderTreeSelection.actingResearchIds(
            forRow: rowId,
            selection: BinderTreeSelection.batch(state.selection, subject: subject,
                                                 clickedAt: state.subjectAtLastClick),
            research: store.manifest.research)
    }

    private func addFile(parentId: String?) {
        let panel = NSOpenPanel()
        Self.addFilePanelConfiguration.apply(to: panel)
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        perform { _ = try await store.importResearchFiles(urls, toParentId: parentId) }
    }

    /// **The Add File panel's configuration, and it takes folders**
    /// (stage-2b Task 4).
    ///
    /// `importResearchFiles` has always imported a folder as a group with its
    /// contents recursively under it, and `ResearchView`'s panel has always
    /// allowed one. Stage 2a's tree wrote `canChooseDirectories = false` with
    /// nothing said about it — an unflagged narrowing, harmless only for as
    /// long as the pane it copied from was still there to ask. Stage 2b deletes
    /// that pane, so the narrowing would have shipped as a capability the app
    /// simply lost.
    ///
    /// A pure value rather than a factory returning a live `NSOpenPanel`:
    /// allocating a real panel in a unit test stalls on the window server's
    /// XPC service under parallel-worker contention (~64s, six sightings
    /// 2026-08-16..19) — the configuration is assertable, the panel it's
    /// applied to is not.
    static let addFilePanelConfiguration = AddFilePanelConfiguration(
        canChooseFiles: true,
        canChooseDirectories: true,
        allowsMultipleSelection: true)

    /// Runs a store mutation, surfacing any failure in the alert the host
    /// attaches. Nothing here repairs the subject on a delete — the window's own
    /// sweep does that (`SubjectValidationModifier`, Task 2), and a second rule
    /// beside it is how the two come to disagree.
    ///
    /// Not `private`: `BinderTreeDrops` — the peer extension that performs what
    /// `TreeDropIntent` decided — is a file over, and a store failure it causes
    /// (the mover refusing to take a role-bearing item across scopes, a group
    /// into its own descendant) has to reach the same alert every other verb's
    /// does. A second error channel is how two surfaces come to disagree about
    /// whether anything went wrong.
    func perform(_ work: @escaping () async throws -> Void) {
        Task { @MainActor in
            do { try await work() }
            catch { state.pendingError = error.localizedDescription }
        }
    }

    /// A rename or move, run as `perform` runs it, whose outcome is said in
    /// the same alert when it left something behind: the verb stood, and the
    /// sentence names what it did and what it could not (RULING-52) — a
    /// note's picture links not rewritten (#148 D2), as the binder says the
    /// `[[links]]` a manuscript rename left (`BinderView.rename`).
    func performSaying(_ work: @escaping () async throws -> ProjectStore.RenameOutcome) {
        Task { @MainActor [state] in
            if let sentence = await Self.said(work) { state.pendingError = sentence }
        }
    }

    /// **What the writer is told after `work`**: its outcome's sentence (what
    /// it did and what it left, RULING-52), or what it threw; nil when there
    /// is nothing to say. The one rule `performSaying` and `confirmHeld` say
    /// a research move, rename or held delete by.
    @MainActor
    static func said(_ work: () async throws -> ProjectStore.RenameOutcome?) async -> String? {
        do { return try await work()?.sentence } catch { return error.localizedDescription }
    }

    /// Runs a store mutation that MAKES something, and points the window at it.
    ///
    /// **Creating from a header selects the new thing**, which is the whole
    /// reason these verbs live on the tree rather than in a menu somewhere: the
    /// writer asked for a note, so the note is what the window is now about. The
    /// rename is deferred rather than set here — the row does not exist until
    /// the manifest change arrives, and `pendingRenameId` is committed by the
    /// host's `.onChange` when it does (the shape both old panes use).
    ///
    /// Not `private`: `BinderPieceFold` re-routes exactly one creation verb
    /// (Task 6) and calls this for the rest of what creating means, so the
    /// tree's headers and its folds cannot come to disagree about what happens
    /// after something is made.
    @discardableResult
    func create(_ work: @escaping () async throws -> ResearchItem) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                let item = try await work()
                $subject.navigate(to: .research(item.id), in: store)
                state.pendingRenameId = item.id
            } catch {
                // A refusal the note door has said already is not said twice.
                state.pendingError = ResearchTextRefusedAndSaid.wasSaid(error) ? nil : error.localizedDescription
            }
        }
    }

    /// **A refused drop, said out loud.** The drag bounces back to where the
    /// writer took it from and the log says why (`reason`, since Task 7 —
    /// before it every refusal was the same sentence about unbuilt routing).
    ///
    /// This shipped wrong once and the fix is worth recording. The first version
    /// returned `Void` and only logged, on the reasoning that a `Void` closure
    /// has no other channel — but `ResearchRow`'s `.dropDestination` was
    /// returning `true` unconditionally, so "accepted" was a property of the row
    /// rather than of the handler: a note dragged onto a populated research row
    /// animated home as accepted and was then silently discarded. That is the
    /// exact silent-no-op the publishing-namespace finding says to fail loudly
    /// on. The drop closures now return `Bool` all the way down, so the row
    /// returns the handler's answer and the compiler asks every caller
    /// (fix round 1).
    ///
    /// Returns `false`, always, and says why in the log.
    func refuseDrop(_ target: String, payload: String?,
                    reason: TreeDropIntent.Reason? = nil) -> Bool {
        _binderTreeSectionsLog.warning(
            "binder tree refused a drop on \(target, privacy: .public) with payload \(payload ?? "external", privacy: .public): \(reason?.explanation ?? "no route", privacy: .public)")
        return false
    }

    func findParentId(of childId: String) -> String? {
        store.findResearchParentId(of: childId, in: store.manifest.research, parent: nil)
    }
}

// MARK: - State

/// The sections' mutable state, owned by the HOST rather than by the sections
/// themselves, because the presentations that read it are attached outside the
/// host's `List` while the rows that write it are inside one.
///
/// A reference type rather than a pile of `@Binding`s so that adding a piece of
/// state does not re-thread three call sites — and so the pairing a host has to
/// get right is one value in two places rather than five.
/// The tree's two collapsible sections — which header a chevron belongs to.
enum BinderTreeSection: CaseIterable {
    case figures, research, palette
}

@MainActor
@Observable
final class BinderTreeSectionsState {
    /// **Scribe as the tree draws it** (handwritten pages plan 2): each
    /// notebook's line and record, cached, and the run and toggle the offers
    /// read. Kept current by `NotebookReadingModifier`.
    let notebookReading = NotebookReading()
    /// The row currently showing its inline-rename `TextField` (tripwire 16 —
    /// `ResearchRow` owns the focus dance; nothing here touches it).
    var renamingItemId: String?
    /// A row that should go into rename mode as soon as it EXISTS. A freshly
    /// created item is not in the manifest the current body pass rendered, so
    /// setting `renamingItemId` directly names a row nobody drew.
    var pendingRenameId: String?
    /// **A binder piece or Part File ▸ New Chapter / New Part just made**
    /// (shell p5 Task 7): `BinderView` takes it into its own rename, as its
    /// root verbs always did.
    var pendingBinderRenameId: String?
    /// **Documents dropped on the manuscript**, for the import sheet
    /// (`ImportSheetModifier`, on the window, takes them).
    var pendingImport: [URL] = []
    var showingAddLinkSheet: Bool = false
    /// Which group the Add Link sheet's result belongs in; `nil` is the shared
    /// root.
    var addLinkParentId: String?
    /// **The document "Link Research…" is open for** (shell-finish stage-3b
    /// Task 9) — a document row's context menu sets this rather than owning a
    /// sheet of its own, for `showingAddLinkSheet`'s own reason: a sheet
    /// attached to a row inside a lazy `List` is presented from a view the
    /// list may unmount. `BinderTreeSectionsPresentations` is where it
    /// mounts. `nil` means closed; a document id names both that the picker
    /// is open and which document it is linking against.
    var linkPickerDocumentId: String?
    /// **The piece row sheet open now** — Tags…, Add Link… or Publishing…
    /// (shell p3 Task 8, `PieceRowMenus`), set by a row's menu or Brief's
    /// Details and presented by the window (`TreeWindowWiring`), which is
    /// mounted while the tree is hidden or replaced by find.
    var pieceRowSheet: PieceRowSheet?
    /// Whether the project has publishing set up — read with the Editions
    /// rows, once per manifest change, so a row menu never reads the disk.
    var publishingIsSetUp = false
    /// Palette cards, parsed from disk once per manifest change (tripwire 4).
    var cards: [PaletteCard] = []
    /// **The Editions rows** (shell p1 Task 3), read off disk once per
    /// manifest change or translation write (tripwire 4) — `TreeEditionRows`.
    var editionRows: [TreeEditionRows.Row] = []
    /// Bumped by each translation write this project hears; half of the
    /// Editions rows' load key.
    var translationRevision = 0
    /// Whether the project has a capture manifest — the Inbox row's cached
    /// half (`TreeTopRows.hasInbox`), read with the Editions rows.
    var projectHasInbox = false
    /// **The tree's `List` selection** (stage-2b Task 3) — every row of it, not
    /// just the sections': the whole tree is one `List`, and one selection is
    /// what a `List` has.
    ///
    /// It lives on the sections' state rather than in each host because that is
    /// where the verbs can already reach it. `BinderTreeVerbs` is handed this
    /// object, and *what a right-click acts on* is a verb's question
    /// (`selectionForRow`) — a selection held privately by each of the three
    /// hosts would have to be threaded back down to the bundle through three
    /// call sites and `BinderPieceFold`, and the copy that drifts is the one
    /// nobody has to keep in step.
    ///
    /// The window's subject is DERIVED from this and never stored twice — see
    /// `BinderTreeSelection`.
    var selection: Set<BinderSubject> = []
    /// The window subject the tree's last click produced: while the subject
    /// is still this, `selection` is what the `List` draws
    /// (`BinderTreeSelection.shown`).
    var subjectAtLastClick: WindowSubject?
    /// **The fold row the keys last landed on** (shell p4 Task 10), when the
    /// `List`'s last write was a pull-up row's tag: what the `List` draws
    /// selected while the subject is still the one that write made
    /// (`BinderTreeSelection.shownTags`). Nil after any other write. It names
    /// the fold too (p5 Task 4): a card listed in two open folds is two rows.
    var selectedFoldRow: TreeRowTag.FoldRow?
    /// What `selectedFoldRow` pulls up.
    var selectedPullUp: PulledUp? { selectedFoldRow?.pulled }
    /// **Which fold's row a selected research item is drawn selected in**
    /// (shell p5 Task 4a): a note two chapters link is a row under each, and
    /// the one the writer clicked (or a reveal opened) is the one the `List`
    /// draws selected — research id → that fold's piece. An id absent here is
    /// drawn in its preferred fold (`ResearchHomes.preferredFold`) or, being the
    /// book's, in the Research section.
    var researchRowFolds: [String: String] = [:]
    /// **The research drag in flight, and the fold it started in** — recorded
    /// as the drag begins (`ResearchRow`'s payload is built then), read by the
    /// drop's classifier as `sourcePiece`. Never drawn.
    @ObservationIgnored var researchDragSource: (id: String, piece: String?)?

    /// **A press anywhere in the app ends the last drag's record** (fix
    /// round 1, M9): a drag begins with a press, and records itself after it
    /// (`ResearchRow`'s payload), so a drag cancelled here, or one begun in
    /// another window, never lends this window an old source. Called from
    /// `TreeWindowWiring`'s press monitor; a drop clears it too.
    func pointerWentDown() {
        if researchDragSource != nil { researchDragSource = nil }
    }
    /// The app's press monitor that calls `pointerWentDown`, held while the
    /// window's wiring is mounted.
    @ObservationIgnored var pressMonitor: Any?

    /// The fold a drag of `id` started in, or nil (a Research-section row, or
    /// a drag this window did not start). **Every row of the drag** (fix
    /// round 1, I1): the row the drag began on recorded its fold; the others
    /// carried along with it are drawn selected in the fold each was chosen
    /// in (`researchRowFolds`).
    func dragSource(of id: String) -> String? {
        guard let source = researchDragSource else { return nil }
        if source.id == id { return source.piece }
        return researchRowFolds[id]
    }

    /// **The window's `ResearchHomes`** for `manifest`, derived once per
    /// change of its structure, research or kind (`ResearchHomesCache`) — what
    /// the Research section, the folds' rows, the selection and the menus ask.
    @ObservationIgnored let researchHomesCache = ResearchHomesCache()

    func researchHomes(in manifest: ProjectManifest) -> ResearchHomes {
        researchHomesCache.homes(structure: manifest.structure, research: manifest.research,
                                 projectType: manifest.type)
    }

    /// **The fold a host draws under `piece`** (fix round 1, I6): the built
    /// index, its research rows read from the homes the Research section
    /// draws from (`PieceFoldIndex.layout(of:homes:)`), so a note is never in
    /// neither place. Nil: no fold, no chevron.
    func foldLayout(of piece: String, in manifest: ProjectManifest) -> PieceFoldLayout? {
        foldIndex.layout(of: piece, homes: researchHomes(in: manifest))
    }

    /// **Where a link edit lands, opened** (shell p5 Task 4a): a note a drop
    /// or a menu gave a chapter shows in that chapter's fold, one made the
    /// book's in the Research section — never in a closed row, as if gone.
    /// Its row there is the one a selection draws. Only ever opens.
    ///
    /// **In sight, not merely open** (fix round 1, I5): what `reveal` opens
    /// for a row — the Parts above the chapter, the groups above the note —
    /// and a scroll to the first row landed.
    func showLanding(of ids: [String], inFoldOf piece: String?,
                     structure: [StructureItem], research: [ResearchItem]) {
        for id in ids { openAncestorGroups(of: id, in: research) }
        land(ids, inFoldOf: piece, structure: structure)
    }

    /// **Where a move lands, in sight** (closing rounds A–A3): the fold of
    /// the chapter the plan leaves the row with (`landingPiece`), opened for a
    /// while, or the Research section; the groups down to the destination
    /// opened.
    func showLanding(of ids: [String], inFoldOf piece: String?, to target: ResearchMoveTarget?,
                     structure: [StructureItem], research: [ResearchItem]) {
        if case .group(let group)? = target {
            expandedResearchGroups.insert(group)
            openAncestorGroups(of: group, in: research)
        }
        land(ids, inFoldOf: piece, structure: structure)
    }

    private func land(_ ids: [String], inFoldOf piece: String?, structure: [StructureItem]) {
        if let piece {
            openStructureAncestors(of: piece, in: structure)
            // Opened for a while, as a click opens one (`TreeFoldAutoOpen`):
            // the next chapter closes it unless the writer acts in it.
            if !folds.isOpen(piece) { autoOpenedFold = piece }
            expandedFoldGroups.insert(PieceFoldGroupKey(docId: piece, group: .research))
            for id in ids { researchRowFolds[id] = piece }
            if let first = ids.first { scrollRequest = .foldRow(researchId: first, piece: piece) }
        } else {
            researchSectionExpanded = true
            for id in ids { researchRowFolds[id] = nil }
            if let first = ids.first { scrollRequest = .row(.research(first)) }
        }
    }
    /// **Something the tree's Canvas row was handed waits on the canvas**
    /// (shell p4 Task 10): the row's dot, until the canvas is next opened
    /// (`TreeWindowWiring`), where the card is selected and in view.
    var canvasHasArrivals = false
    /// What the Canvas row's drop verdict reads off the project, cached per
    /// manifest stamp and canvas revision (`TreeCanvasRowDrop.facts`).
    @ObservationIgnored var canvasRowFacts: TreeCanvasRowDrop.Facts?

    /// What a write through the tree's `List` leaves behind.
    func record(selection: Set<BinderSubject>, subject: WindowSubject,
                foldRow: TreeRowTag.FoldRow? = nil) {
        self.selection = selection
        selectedFoldRow = foldRow
        subjectAtLastClick = subject
    }

    /// **Whether the Research section is open** (stage-3a Task 4), and its
    /// Palette twin below it.
    ///
    /// Until this task the tree's expansion state did not exist anywhere: both
    /// `Section`s and every research group took the no-binding initialisers, so
    /// SwiftUI held the flags privately and nothing outside a mouse click could
    /// move them. `ProjectWindow.openResearchItem` recorded that as its one
    /// declared gap — it could point the window at a note and not make the note's
    /// row visible.
    ///
    /// It lives here for `selection`'s reason exactly, and the reason is stronger
    /// for this one: the value has FOUR writers — the two `Section`s the writer
    /// clicks, the reveal, and the window that calls it — and three of them are
    /// in different files from the fourth. `true` is what SwiftUI drew before
    /// this existed, so a fresh window looks the same as it always did.
    var researchSectionExpanded: Bool = true
    var paletteSectionExpanded: Bool = true
    /// The Figures section's twin of the two above (report plan 8a Task 4).
    var figuresSectionExpanded: Bool = true

    // MARK: The Figures section (report plan 8a Task 4; FigureSection.swift)

    /// **The Figures section's rows, cached** (tripwire 4): the window's
    /// `FigureListingModel` rows with each figure's card tags, parked figures
    /// left out. Written only by `rebuildFigureRows` — on a listing change
    /// and on a card fill — never built in a body.
    var figureRows: [FigureTreeRow] = []
    /// Each piece's figure count, from `figureRows` and
    /// `legacyFigureRows`, rebuilt with them.
    var figureCounts: [String: FigureCount] = [:]
    /// **Lines that point into Research, as drawn** (report plan 8b Task 9,
    /// spec §4.4), cached like `figureRows`; written only by
    /// `refreshLegacyFigureRows`, and only when what a row draws moved.
    var legacyFigureRows: [LegacyFigureTreeRow] = []
    /// Those lines as last listed, by row id, line indexes current: what a
    /// row's *Move into Figures* and *Show in Text* act on when pressed.
    @ObservationIgnored var legacyFigureLines: [String: FigureListing.LegacyRow] = [:]
    /// Every label the book defines, read when *Move into Figures* is
    /// pressed (`FigureListingModel.definedLabels`, set by the wiring).
    @ObservationIgnored var definedFigureLabels: () -> Set<ManuscriptLabel> = { [] }
    /// **The figure a line's refused Move made**, by legacy row id: what Move
    /// again on that line reuses. Memory only — after a relaunch an
    /// unlabelled line's retry makes a new figure (the first stays, unused,
    /// in the section); a labelled one still finds its figure by name.
    @ObservationIgnored var figuresMadeByRefusedMoves: [String: String] = [:]
    /// **The piece the section is filtered to**, by document id; nil shows
    /// every figure. Set by a piece row's count, cleared by the header's chip.
    var pieceFilter: String?
    /// The tree's own figure cards (the `FigureWindowGrid.watchTheBook()`
    /// shape): what the rows' Research / changed tags and the parked test
    /// read, memory only. Attached by `FigureSectionWiring`.
    @ObservationIgnored let figureCards = FigureCardCache()
    /// **The tree's cards' version, observed** — moved by each fill that
    /// changed a card (`figureCardsChanged`), so a reader with no cache of
    /// its own re-asks at the cards' rate: the figure inspector's Reads
    /// from Research (final review I2). Nothing in the tree reads it.
    var figureCardsVersion = 0
    /// **The figures whose source data changed**, from these cards and the
    /// listing (`ResolveFigureChange.of`): what To resolve lists and the
    /// presence read marks (shell p5 Task 3). Written only by
    /// `rebuildFigureRows`, and only when it moved.
    var figureSourceChanges: [ResolveFigureChange] = []
    /// The listing as last told, so a card fill can rebuild the rows.
    @ObservationIgnored var figureListingRows: [FigureListing.Row] = []
    /// The store the cards are attached to, so a new one detaches the old.
    @ObservationIgnored weak var figureCardsStore: DocumentStore?
    /// The project's grids, for a row's Open in Window and Send to Research.
    @ObservationIgnored weak var figureWindows: FigureWindows?
    /// The editor's typography, handed to a figure window a row opens.
    @ObservationIgnored var figureTypography: TypographySettings = .defaults
    /// The window refuses figure writes (a view-only share), as the
    /// inspector asks it; asked by a row's menu builder.
    @ObservationIgnored var figureWritesRefused = false
    /// The window's read-through gate: a row's verbs refuse a figure one of
    /// whose pieces is in read-through (`FigureActions.refusesWrites`).
    @ObservationIgnored var figureReadThrough: ReadThroughGate = .writing
    /// **Research items that bring a parked figure back**, item id → figure
    /// id (`ProjectStore.figuresToBringBack`): what a Research row's menu and
    /// inspector read to say *Bring Back to Figures* (report plan 8b Task 4).
    /// Refilled by `FigureSectionWiring`, never asked in a body.
    var figureReturns: [String: String] = [:]
    /// The figures the cards say are parked, rewritten only when the set
    /// moves — the returns' key, so a cell commit asks nothing again.
    var parkedFigureIds: Set<String> = []
    /// A figure made from Research whose row has not been drawn yet: revealed
    /// when it is (`revealFigureWhenDrawn`).
    @ObservationIgnored var pendingFigureReveal: String?
    /// Which reveal request is the newest, so an older one's expiry never
    /// lets a newer request for the same figure go.
    @ObservationIgnored var pendingFigureRevealToken = 0
    /// **The tree's one alert** — an error, or a figure dropped on Research
    /// waiting on its confirmation (D8-2). One value drives one `.alert`, so a
    /// send that fails while its question is dismissing waits for the answer
    /// rather than racing a second alert (task 5 review M3).
    var pendingAlert: TreeAlert?
    /// An error that arrived while a send question was up: shown once the
    /// question is answered, never in its place (a question pre-empted would
    /// leave the drop unanswered and unsaid).
    @ObservationIgnored private(set) var queuedError: String?
    /// The error the alert shows. One arriving while a question is up waits
    /// for it (`queuedError`); clearing it leaves a question alone.
    var pendingError: String? {
        get { if case .error(let message)? = pendingAlert { return message } else { return nil } }
        set {
            if let newValue {
                if pendingAlert?.isQuestion == true { queuedError = newValue }
                else { pendingAlert = .error(newValue) }
            } else if case .error? = pendingAlert { pendingAlert = nil }
        }
    }
    /// The figure send the alert asks about; clearing it leaves an error
    /// alone, and shows one that waited on it.
    var pendingFigureSend: PendingFigureSend? {
        get { if case .confirmSend(let pending)? = pendingAlert { return pending } else { return nil } }
        set {
            if let newValue { pendingAlert = .confirmSend(newValue) }
            else if case .confirmSend? = pendingAlert { questionAnswered() }
        }
    }
    /// The alert `shown` dismissed: cleared only while it is still the one
    /// held — an error that arrived meanwhile stays to be shown.
    func dismissAlert(_ shown: TreeAlert?) {
        guard pendingAlert == shown else { return }
        if shown?.isQuestion == true { questionAnswered() } else { pendingAlert = nil }
    }
    /// The question is gone: an error that waited on it is the alert now.
    private func questionAnswered() {
        pendingAlert = queuedError.map(TreeAlert.error)
        queuedError = nil
    }
    /// **Whether Research offers New Table** (D8b-2): not on a view-only share,
    /// where the table could not be edited (`offersNewTable(…)`).
    /// False until the window's wiring says otherwise (`FigureSectionWiring`):
    /// a tree no window has told offers nothing it might not allow.
    var offersNewTable = false

    /// The one answer `FigureSectionWiring` keeps `offersNewTable` to: the
    /// research centre's own read-only rule (`ResearchSubjectCentre`).
    static func offersNewTable(shareIsReadOnly: Bool) -> Bool {
        !shareIsReadOnly
    }

    /// Whether `section` is open — the flag its header's chevron reads.
    func isExpanded(_ section: BinderTreeSection) -> Bool {
        switch section {
        case .figures: return figuresSectionExpanded
        case .research: return researchSectionExpanded
        case .palette: return paletteSectionExpanded
        }
    }

    /// **What a section header's chevron does when pressed**: flips THAT
    /// section's flag and no other. The chevron's `Button` action is this call
    /// alone, so this is where the header→flag wiring is decided and pinned
    /// (`SectionChevronTests`, windowless).
    func toggleExpansion(of section: BinderTreeSection) {
        switch section {
        case .figures: figuresSectionExpanded.toggle()
        case .research: researchSectionExpanded.toggle()
        case .palette: paletteSectionExpanded.toggle()
        }
    }
    /// **The research groups that are OPEN**, by id — never the closed ones.
    ///
    /// A set of open ids makes the empty set mean "everything closed", which is
    /// what a binding-less `DisclosureGroup` already did, so converting the rows
    /// changed nothing a writer sees. The inverse spelling would have had to
    /// enumerate every group in the manifest to say the same thing, and would
    /// have to be swept as groups come and go — this one lets a stale id sit
    /// harmlessly, exactly as `selection` does and for the same reason (a row
    /// nothing draws reads nothing).
    var expandedResearchGroups: Set<String> = []
    /// **The per-piece research FOLDS that are OPEN**, by DOCUMENT id — the
    /// same open-ids-only spelling as `expandedResearchGroups` above, and for
    /// the same reasons: an empty set is what a binding-less `DisclosureGroup`
    /// already meant, so binding the folds changed nothing a writer sees, and a
    /// stale id sits harmlessly because a row nothing draws reads nothing.
    ///
    /// It is separate from `expandedResearchGroups` because the two are keyed
    /// on different id spaces — a fold is a *document*, a group is a research
    /// item — and one set over both would make a collision between the spaces
    /// open the wrong row. Every fold `DisclosureGroup` in both hosts takes
    /// `foldExpansion(of:)` (stage-3b Task 7); before it, a fold's open/closed
    /// flag was SwiftUI's own private state and `reveal` could not open one.
    var expandedPieceFolds: Set<String> = []
    /// **Every piece's fold contents** (shell plan 3, Task 2), built in a tree
    /// host's `.task(id: PieceFoldIndex.key(…))` and read per row by lookup —
    /// never computed in a row (tripwire 4). Not persisted, as
    /// `expandedPieceFolds` is not.
    var foldIndex: PieceFoldIndex = .empty
    /// The index as its canvas-and-manifest key last built it, before the
    /// Scenes are merged in (`PieceFoldIndex.withScenes`) — so a script's
    /// re-parse lays its fold out again without re-reading the canvas.
    @ObservationIgnored var foldIndexBase: PieceFoldIndex = .empty
    /// Each Collection script's sluglines, read on their own key
    /// (`PieceFoldScenesKey`).
    @ObservationIgnored var foldScenes: [String: [PieceFoldEntry]] = [:]
    /// The window's count of `.maughamScriptDidUpdate` — the editor's own
    /// debounced re-parse — half of the Scenes' key.
    var scriptRevision = 0
    /// Whether `foldIndex` has been built at least once — so Brief's empty-fold
    /// hint never stands over the placeholder, or in a window whose tree
    /// draws no folds (a screenplay's navigator).
    var foldIndexIsBuilt = false
    /// The window's count of `.maughamCanvasNodesAdded` — the closed-canvas
    /// write that moves no manifest stamp and no live scene revision — counted
    /// by `TreeWindowWiring`, which is mounted whether or not the tree is, so
    /// the fold and the pulled-up views key on one count
    /// (`CanvasCardsRevision`).
    var closedCanvasWrites = 0
    /// **Which rows have something to resolve** (shell p4 Task 3), written
    /// by the window's `ResolvePresenceWatch` once per key and read by each
    /// row as a set lookup (`\.resolvePresence`, handed in at the `List`).
    var presence: ResolvePresence.Marks = .none
    /// **The pieces in read-through on this Mac**, written by the window's
    /// `ReadThroughModifier` from the session's store (guarded by `!=`) and
    /// looked up by each document row (`ReadThroughMark`).
    var readThrough: Set<String> = []
    /// **Each piece's open to-dos** (shell p4 Task 4), written by the same
    /// watch from the same read and looked up by Status's to-dos column.
    var openToDos: [String: Int] = [:]
    /// **The book's open questions and paragraph orders** (shell p4 Task 5
    /// fix round), written by the same watch from the same read: an edition's
    /// Status counts questions from it, and the edition's book tells a
    /// piece's own anchors from another piece's — neither loads a chapter.
    var bookReading = ResolvePresence.BookReading()
    /// The last press on a fold's pull-up row, for telling a double-click
    /// from two clicks (`BinderPieceFold.press`). A press record, never drawn.
    @ObservationIgnored var lastFoldPress: BinderPieceFold.LastPress?
    /// **Every press on a pull-up row, single or double** (shell p4 Task 10
    /// fix round 1): which row and when, so a `List` selection of the same
    /// row within the double-click interval is read as the same click's
    /// second arrival and waits for nothing (`BinderPieceFold.pressedJustNow`).
    @ObservationIgnored var lastRowPress: BinderPieceFold.RowPress?
    /// The last key-down type-select collected (system uptime), for a Space
    /// within its interval (`TreeTypeSelect`). Not observed: nothing draws it.
    @ObservationIgnored var lastTypeSelectKey: TimeInterval?
    /// **The row a key landing waits to pull up** (the controller's arrow
    /// ruling): set by the `List`'s setter, performed after the selection
    /// settles by `TreeWindowWiring` (`TreeRowSettle`), cleared by the next
    /// landing elsewhere and by a press on a row. Observed: it keys the wait.
    var pendingSettle: PulledUp?
    /// **The fold a click opened by itself** (`TreeFoldAutoOpen`): drawn
    /// open beside `expandedPieceFolds`, never written into it.
    var autoOpenedFold: String?
    /// **The folds the writer closed** (`TreeFoldAutoOpen`): no click
    /// reopens one until the writer does.
    var writerClosedFolds: Set<String> = []
    /// The folds' whole state, as `TreeFoldAutoOpen` reads and writes it;
    /// each part is written only when it changed.
    var folds: TreeFoldAutoOpen.Folds {
        get { TreeFoldAutoOpen.Folds(open: expandedPieceFolds, autoOpened: autoOpenedFold,
                                     writerClosed: writerClosedFolds) }
        set {
            if newValue.open != expandedPieceFolds { expandedPieceFolds = newValue.open }
            if newValue.autoOpened != autoOpenedFold { autoOpenedFold = newValue.autoOpened }
            if newValue.writerClosed != writerClosedFolds { writerClosedFolds = newValue.writerClosed }
        }
    }
    /// The writer opened or closed `piece`'s fold (its chevron, ⌘⌥E).
    func setFold(_ piece: String, open: Bool) {
        folds = TreeFoldAutoOpen.next(folds, on: .set(piece: piece, open: open))
    }
    /// The writer acted inside `piece`'s fold: one a click opened is theirs now.
    func actedInFold(_ piece: String) {
        guard autoOpenedFold == piece else { return }
        folds = TreeFoldAutoOpen.next(folds, on: .actedIn(piece: piece))
    }
    /// Whether the window's right column is showing the pulled-up position —
    /// mirrored by `TreeWindowWiring`, read by a settle and by Return.
    var columnShowsPulledUp = false
    /// Bumped by Return / Space on a row: the window shows the pulled-up
    /// position (`ProjectWindow.revealPulledUp`'s rule), even when what is
    /// beside did not change. Served by `TreeWindowWiring`.
    var pulledUpRevealRequests = 0
    /// **The groups of a grouped fold (past six entries) that are OPEN**,
    /// keyed per piece — the open-ids-only spelling `expandedPieceFolds` uses,
    /// for its reasons. Not persisted.
    var expandedFoldGroups: Set<PieceFoldGroupKey> = []
    /// **The region rows of a fold that are OPEN**, keyed per piece, the same
    /// spelling as the groups above. Not persisted.
    var expandedFoldRegions: Set<PieceFoldRegionKey> = []
    /// **The manuscript's structure groups (Parts) that are OPEN**, by group
    /// id — the open-ids-only spelling of the sets above, for their reasons
    /// (shell p3 final wave): every structure `DisclosureGroup` takes
    /// `groupExpansion(of:)`, so ⌘⌥E can open the Parts above a chapter it
    /// shows. Before, a Part's open/closed flag was SwiftUI's own and ⌘⌥E
    /// on a chapter inside a closed Part showed nothing. Not persisted, as
    /// the folds are not.
    var expandedStructureGroups: Set<String> = []

    /// **A one-shot scroll request** (stage-3b Task 8) — set by ⌘⌥R/⌘⌥P (a
    /// section header) and by the two forced-reveal entries plus a find
    /// research match (a row, from `reveal`'s own return), consumed by
    /// whichever tree host is MOUNTED and cleared back to `nil` immediately
    /// after.
    ///
    /// **Two consumption triggers, and both are required**
    /// (`consumePendingScroll(with:)`'s callers): a live `.onChange` while the
    /// tree is mounted, and the tree's own mount signal (`.task`/`.onAppear`).
    /// The find overlay REPLACES the column (`BinderPaneToggle.swift`'s `if
    /// treeFindActive`), so a request written while it covers the tree has no
    /// mounted `List` to scroll — the mount trigger is what picks it up once
    /// Escape brings the tree back.
    var scrollRequest: TreeScrollTarget?

    /// Scrolls `proxy` to `scrollRequest` and clears it — the one-shot itself.
    /// A no-op when nothing is pending, so every caller (an `.onChange` firing
    /// on an unrelated write, a mount with nothing queued) can call this
    /// unconditionally rather than re-deriving the guard.
    @MainActor
    func consumePendingScroll(with proxy: ScrollViewProxy) {
        guard let target = scrollRequest else { return }
        switch target {
        case .figuresHeader: proxy.scrollTo(TreeScrollTarget.figuresHeader, anchor: .center)
        case .researchHeader: proxy.scrollTo(TreeScrollTarget.researchHeader, anchor: .center)
        case .paletteHeader: proxy.scrollTo(TreeScrollTarget.paletteHeader, anchor: .center)
        case .row(let subject): proxy.scrollTo(subject, anchor: .center)
        case .foldRow(let id, let piece):
            proxy.scrollTo(TreeRowTag.inFold(.research(id), piece: piece), anchor: .center)
        }
        scrollRequest = nil
    }

    /// One fold's flag, projected out of the set of open ids — the shape
    /// `ResearchTreeNode.expansion(of:)` uses for a group, minus the optional:
    /// every fold has this state, where a group's set is the caller's to hold
    /// or not.
    func foldExpansion(of documentId: String) -> Binding<Bool> {
        Binding(
            get: { [weak self] in self?.folds.isOpen(documentId) ?? false },
            set: { [weak self] open in self?.setFold(documentId, open: open) })
    }

    /// One structure group's flag, projected out of the set of open ids
    /// (`foldExpansion(of:)`'s shape).
    func groupExpansion(of groupId: String) -> Binding<Bool> {
        Binding(
            get: { [weak self] in self?.expandedStructureGroups.contains(groupId) ?? false },
            set: { [weak self] open in
                guard let self else { return }
                if open { self.expandedStructureGroups.insert(groupId) }
                else { self.expandedStructureGroups.remove(groupId) }
            })
    }

    /// Every structure group between `itemId` and the top, opened — a group
    /// is an ancestor when it CONTAINS the item (`openAncestorGroups`' own
    /// spelling, over the manuscript). It only ever opens.
    func openStructureAncestors(of itemId: String, in structure: [StructureItem]) {
        for group in TreeWalk.collect(in: structure, where: { $0.type == .group })
        where TreeWalk.contains(id: itemId, in: group.children ?? []) {
            expandedStructureGroups.insert(group.id)
        }
    }

    /// **Open whatever it takes for `itemId`'s row to be on screen** — the
    /// section or the piece FOLD that holds it, and every group between it and
    /// that root — and answer with the row the tree can now show, to scroll to.
    ///
    /// The window's forced entries call this beside their subject write:
    /// **Open** on a promoted card, **Show** on Claude's banner, a Find result —
    /// each names an item the writer is not necessarily looking at, and
    /// selecting a row inside a closed section or fold highlights nothing.
    /// Everything else in the tree is already visible when it is clicked, which
    /// is why this is a call at those sites rather than an observer of the
    /// subject (a subject can also arrive from a restore, and a restore may not
    /// move the writer's tree).
    ///
    /// **It only ever opens.** A reveal is an addition to what is visible; a
    /// writer's other open groups are none of its business, and closing one
    /// stays the writer's own click.
    ///
    /// **Where the row is drawn is `ResearchHomes`' answer, and only its**
    /// (shell p5 Task 4a, either/or): the book's research in the Research
    /// section, a piece's in that piece's fold — and a note two chapters link
    /// in ONE fold, the open piece's when it is one of them, else the first in
    /// tree order (`preferredFold`), whose row is then the one drawn selected
    /// (`researchRowFolds`). The Parts above that piece open too, so its row,
    /// and the fold under it, are on screen.
    ///
    /// An id no tree holds names no row: nothing moves. A Show banner for a
    /// note that has since been deleted must not move a writer's tree.
    @discardableResult
    func reveal(_ itemId: String, structure: [StructureItem],
                research: [ResearchItem],
                projectType: ProjectType,
                openPiece: String?) -> TreeScrollTarget? {
        // A card is a research item under the palette group — but the Palette
        // section draws its cards FLAT, so the group is not an ancestor anything
        // shows. Role-first, through the one lookup `ResearchHomes` filters
        // with, so the two cannot disagree about what the palette group is.
        if let palette = PaletteLookup.paletteGroup(in: research),
           palette.id == itemId
            || TreeWalk.contains(id: itemId, in: palette.children ?? []) {
            paletteSectionExpanded = true
            return .row(.research(itemId))
        }
        let homes = researchHomesCache.homes(structure: structure, research: research,
                                             projectType: projectType)
        if homes.isWholeBook(itemId) {
            researchSectionExpanded = true
            openAncestorGroups(of: itemId, in: research)
            return .row(.research(itemId))
        }
        if let piece = homes.preferredFold(of: itemId, openPiece: openPiece) {
            openStructureAncestors(of: piece, in: structure)
            expandedPieceFolds.insert(piece)
            // A fold past six entries draws its research in a collapsed
            // group (shell p3 Task 7): the reveal opens that too.
            expandedFoldGroups.insert(PieceFoldGroupKey(docId: piece, group: .research))
            openAncestorGroups(of: itemId, in: research)
            researchRowFolds[itemId] = piece
            return .foldRow(researchId: itemId, piece: piece)
        }
        return nil
    }

    /// Every group between `itemId` and its root, opened. A group is an
    /// ancestor when it CONTAINS the item, which is
    /// `ResearchSelectionSync.moveTargets`' own spelling of the same question —
    /// no tree-walking code of its own lives here.
    private func openAncestorGroups(of itemId: String, in research: [ResearchItem]) {
        for group in TreeWalk.collect(in: research, where: { $0.type == .group })
        where TreeWalk.contains(id: itemId, in: group.children ?? []) {
            expandedResearchGroups.insert(group.id)
        }
    }

    init() {}
}

// MARK: - The host's half

extension View {
    /// The presentations `BinderTreeSections` needs, attached OUTSIDE the
    /// host's `List`. Every host that mounts the sections must also attach this
    /// — see `BinderTreeSections` for why the pairing is split, and
    /// `TripwireGrepTests` for the census that keeps a host from having one half
    /// without the other.
    ///
    /// It takes the subject binding as well as the state, because one of the
    /// presentations MAKES something: the Add Link sheet is a creation verb that
    /// happens to need a sheet, and creating from the tree selects the new thing
    /// like every other creation verb here (fix round 1).
    func binderTreeSections(store: ProjectStore,
                            state: BinderTreeSectionsState,
                            subject: Binding<WindowSubject>) -> some View {
        modifier(BinderTreeSectionsPresentations(
            store: store, state: state, subject: subject))
    }

    /// **Wires a tree host's `ScrollViewReader` proxy to `state`'s one-shot
    /// scroll request** (stage-3b Task 8) — one shared helper rather than
    /// three copies of the same two triggers, for `binderTreeSections`' own
    /// reason.
    ///
    /// Every host — `BinderView`, `CollectionPiecesPane`,
    /// `SceneNavigatorPane` — wraps its `List` in a `ScrollViewReader` and
    /// calls this once, right after it, handing back the proxy that
    /// `ScrollViewReader` produced. Both triggers matter and neither alone is
    /// enough: `.onChange` catches a request written WHILE this tree is the
    /// one on screen; `.task` catches a request written while it was NOT —
    /// the find overlay replaces the whole column, so a request queued
    /// underneath it (⌘⌥R pressed, then Escape) has no mounted `List` to
    /// reach until the tree remounts, which is exactly what `.task` observes.
    func consumingTreeScrollRequests(
        _ proxy: ScrollViewProxy, state: BinderTreeSectionsState
    ) -> some View {
        onChange(of: state.scrollRequest) { _, _ in
            state.consumePendingScroll(with: proxy)
        }
        .task {
            state.consumePendingScroll(with: proxy)
        }
    }
}

private struct BinderTreeSectionsPresentations: ViewModifier {
    @Bindable var store: ProjectStore
    @Bindable var state: BinderTreeSectionsState
    @Binding var subject: WindowSubject

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $state.showingAddLinkSheet) {
                AddResearchLinkSheet(
                    // **The new link becomes the subject** — creating from the
                    // tree selects the new thing, and a link is a creation verb
                    // like New Note and New Card. It shipped discarding the
                    // result, which made Add Link the one verb here that left
                    // the window pointed somewhere else (fix round 1); both old
                    // panes already select their new link, so it was a
                    // regression against the surfaces this one replaces.
                    //
                    // No `pendingRenameId`, deliberately, and this is where it
                    // differs from New Note: the sheet already asked for the
                    // title, so opening a rename field on top of the answer
                    // would be asking twice. Same reasoning as the old panes'.
                    onAdd: { title, url in
                        let parentId = state.addLinkParentId
                        state.showingAddLinkSheet = false
                        Task { @MainActor in
                            await BinderTreeSections.addLink(
                                title: title, url: url, parentId: parentId,
                                store: store, state: state,
                                subject: $subject)
                        }
                    },
                    onCancel: { state.showingAddLinkSheet = false })
            }
            // The tree's one alert: an error, or a dropped figure's
            // confirmation (D8-2) — `TreeAlertPresentation`.
            .modifier(TreeAlertPresentation(store: store, state: state))
            // **"Link Research…" returns** (stage-3b Task 9) — the tree drag
            // was the only in-app route to `linkResearch`/`unlinkResearch`
            // once `ResearchLinkPickerSheet`'s only host (`LinkedResearchPane`)
            // died in stage 3a's fix wave, narrowing the modality for a
            // keyboard/VoiceOver writer. A document row's context menu
            // (`BinderView.linkResearchVerb`) sets `linkPickerDocumentId`;
            // this is where it mounts, for the reason every presentation here
            // does. `perform` is `BinderTreeVerbs.perform` — no `try?`
            // survives from the deleted original, so a store failure reaches
            // `state.pendingError` and the alert above like any other verb's.
            .sheet(isPresented: Binding(
                    get: { state.linkPickerDocumentId != nil },
                    set: { if !$0 { state.linkPickerDocumentId = nil } })) {
                if let documentId = state.linkPickerDocumentId {
                    ResearchLinkPickerSheet(
                        store: store, documentId: documentId,
                        perform: BinderTreeVerbs(
                            store: store, state: state,
                            subject: $subject).perform)
                }
            }
            // A piece row's Tags…, Add Link… and Publishing… are presented
            // by the window (`TreeWindowWiring`), not here: Brief's Details
            // opens them with the tree hidden or under find.
            // **⌘V lands in shared research** (stage-2b Task 4) — the table is
            // `ResearchPasteImporter`'s, which is `ResearchView`'s moved, and
            // whether this window's paste is research's at all is
            // `TreePasteRouting`'s. Mounted here rather than in each host for
            // the reason every other presentation is: three copies of the same
            // wiring is the shape that drifts, and this modifier is what all
            // three trees already attach.
            .onPasteCommand(of: ResearchPasteImporter.acceptedTypeIdentifiers) { items in
                guard TreePasteRouting.acceptsPaste(subject: subject.lastClicked) else {
                    return
                }
                Task { @MainActor in
                    await ResearchPasteImporter(
                        store: store,
                        reportError: { state.pendingError = $0 }).paste(items)
                }
            }
            // One load per manifest change, never per row (tripwire 4).
            .task(id: store.manifest.modified) {
                state.cards = store.loadPaletteCards()
            }
            // The Editions rows: one disk read per manifest change or
            // translation write, never per row (tripwire 4).
            .task(id: EditionRowsKey(manifest: store.manifest.modified,
                                     translations: state.translationRevision,
                                     publishing: PublishStarter.isInitialized(in: store.url))) {
                state.editionRows = TreeEditionRows.rows(store: store)
                state.publishingIsSetUp = PublishStarter.isInitialized(in: store.url)
                state.projectHasInbox = InboxStore.projectHasInbox(projectURL: store.url)
            }
            // The Editions rows' three arrivals (a translation written,
            // publishing set up, a proposed brief) are heard by the window's
            // wiring on its own window (`TreeWindowWiring`): a receiver here
            // had no window and heard nothing (`MaughamEvent.isLive(nil)`).
            // The deferred rename, committed when the row it names exists. Both
            // triggers are needed and either alone is incomplete: the manifest
            // may arrive after the request, or the request after the manifest.
            .onChange(of: store.manifest.research) { _, _ in commitPendingRename() }
            .onChange(of: state.pendingRenameId) { _, _ in commitPendingRename() }
    }

    private func commitPendingRename() {
        guard let id = state.pendingRenameId,
              TreeWalk.contains(id: id, in: store.manifest.research) else { return }
        state.renamingItemId = id
        state.pendingRenameId = nil
    }
}

// MARK: - Selection

/// What a binder tree's `List` selection means for the window's subject
/// (shell p1 Task 3).
///
/// **A plain click is `ClickRule.resolve(_, .click, …)` and nothing else.** So
/// a click on a piece while the canvas is open moves the faces, and a click on
/// a note opens it beside.
///
/// **The `List`'s own selection is the row the writer last clicked** — and it
/// has to be, measured on macOS 26 (shell p1 Task 3): after a click the table
/// keeps the clicked row selected unless the binding's value CHANGES, so a
/// getter answering "what is open" left the clicked row filled and the open
/// row bare whenever the click rule kept the centre (a note beside, a piece
/// over the canvas). So the tree holds the clicked rows (`state.selection`)
/// for exactly as long as the subject is the one that click produced
/// (`state.subjectAtLastClick`); any other change of subject — a navigation,
/// a double-click, a restore, a dismissal — shows the row last clicked in the
/// window's terms (`WindowSubject.lastClicked`). The open row, when it is not
/// that row, is drawn with the open mark; the faces and what is beside, when
/// neither, with the outline (`TreeRowStateMark`).
///
/// **Untagged rows write nothing.** The empty sections' placeholders carry no
/// tag; an untagged row is selected anyway and the `List` writes an empty set
/// (measured on `BinderView`'s old empty-state message row, macOS 26.5). That
/// write moves nothing, so a writer clicking "No research yet." keeps the
/// editor.
///
/// **A research multi-selection is the one set** (stage-2b Task 3): the tree
/// carries the batch verbs the old research panes held, anchored on what is
/// beside. Structure has no plural verbs, so a modifier click on anything
/// else is a click on that row.
///
/// **There is no sweep here, deliberately.** A deleted note leaves its id in
/// the stored set; the two places the set is read for meaning — `ordered` and
/// `actingResearchIds` — walk the live manifest, so a ghost cannot come out
/// of either. `SubjectValidationModifier` is the one rule about dead ids.
enum BinderTreeSelection {

    /// Whether `stored` is a live research multi-selection: more than one row,
    /// anchored on what is opened beside.
    static func isBatch(_ stored: Set<BinderSubject>, subject: WindowSubject) -> Bool {
        guard stored.count > 1, let beside = subject.beside?.treeSubject else { return false }
        return stored.contains(beside)
    }

    /// The live multi-selection the `List` is drawing, or empty — what a
    /// research row's plural verbs may act on.
    static func batch(_ stored: Set<BinderSubject>, subject: WindowSubject,
                      clickedAt: WindowSubject?) -> Set<BinderSubject> {
        let drawn = shown(stored, subject: subject, clickedAt: clickedAt)
        return isBatch(drawn, subject: subject) ? drawn : []
    }

    /// **The rows the `List` draws selected**: the rows last clicked, while
    /// the subject is still the one that click made; otherwise the window's
    /// own last-clicked row.
    ///
    /// An EMPTY stored set the subject still matches is a dismissal's answer
    /// (`resolved`): the row put away is not drawn selected, and the getter's
    /// value changes, so the table lets go of it and the next click on it is a
    /// write the `List` delivers.
    static func shown(_ stored: Set<BinderSubject>, subject: WindowSubject,
                      clickedAt: WindowSubject?) -> Set<BinderSubject> {
        if clickedAt == subject { return stored }
        return [subject.lastClicked]
    }

    /// **The open row's mark**: what is open, when the `List` is not already
    /// drawing it selected.
    static func openMark(shown: Set<BinderSubject>, subject: WindowSubject) -> BinderSubject? {
        shown.contains(subject.open) ? nil : subject.open
    }

    /// **The rows drawn outlined**: the faces and what is beside, when the
    /// `List` draws neither selected and neither is what is open.
    static func outlined(shown: Set<BinderSubject>,
                         subject: WindowSubject) -> Set<BinderSubject> {
        Set([subject.faces] + (subject.beside?.treeSubject.map { [$0] } ?? []))
            .subtracting(shown).subtracting([subject.open])
    }

    /// The selection and the subject after the `List` writes `written`.
    ///
    /// - Parameter shown: what the `List` was drawing selected (`shown`).
    /// - Parameter accepts: whether this surface draws a row for a subject.
    ///   `SceneNavigatorPane` refuses an item that is not its script; the
    ///   other trees draw everything they tag.
    static func resolved(
        written: Set<BinderSubject>,
        stored: Set<BinderSubject>,
        shown shownNow: Set<BinderSubject>,
        subject: WindowSubject,
        structure: [StructureItem],
        research: [ResearchItem],
        figures: [String],
        projectType: ProjectType,
        accepts: (BinderSubject) -> Bool = { _ in true }
    ) -> (selection: Set<BinderSubject>, subject: WindowSubject) {
        let written = written.filter(accepts)
        func click(_ row: BinderSubject) -> WindowSubject {
            ClickRule.resolve(row, gesture: .click, current: subject,
                              structure: structure, projectType: projectType)
        }
        guard written.count > 1 else {
            // An untagged row (or a row this surface does not draw): nothing
            // moves, the selection included.
            guard let row = written.first else { return (stored, subject) }
            let next = click(row)
            // A click that put the row beside away (controller ruling 2)
            // leaves nothing selected: the note is neither open nor beside.
            if subject.beside?.treeSubject == row, next.beside == nil { return ([], next) }
            return ([row], next)
        }
        // A modifier click (or the `List` handing back what it was drawing,
        // which changes nothing).
        guard written != shownNow else { return (stored, subject) }
        if written.allSatisfy({ $0.researchID != nil }) {
            // The anchor survives a set it is still in.
            if let beside = subject.beside?.treeSubject, written.contains(beside) {
                return (written, subject)
            }
            // Otherwise the first of the set, in the order the tree draws it —
            // never `Set.first` — goes beside.
            guard let first = ordered(written, structure: structure,
                                      research: research, figures: figures).first
            else { return (stored, subject) }
            return (written, click(first))
        }
        // Not research: the one row the modifier click added is clicked alone.
        let added = written.subtracting(shownNow)
        if added.count == 1, let row = added.first { return ([row], click(row)) }
        return (stored, subject)
    }

    /// A selection in the order the tree draws it: the project row, then the
    /// structure in tree order, then the figures, then research — and nothing
    /// else, because it is built by walking those lists. That is what prunes a
    /// dead id.
    ///
    /// - Parameter figures: the figure ids in the order the Figures section
    ///   draws them (the section sits between the manuscript and Research).
    static func ordered(_ selection: Set<BinderSubject>,
                        structure: [StructureItem],
                        research: [ResearchItem],
                        figures: [String]) -> [BinderSubject] {
        var out: [BinderSubject] = []
        if selection.contains(.project) { out.append(.project) }
        out += TreeWalk.collect(in: structure, where: { selection.contains(.item($0.id)) })
            .map { BinderSubject.item($0.id) }
        out += figures.filter { selection.contains(.figure($0)) }.map(BinderSubject.figure)
        // The research half is `ResearchSelectionSync`'s, called rather than
        // restated — it is the ordering the two research panes have always used
        // and the one their batch verbs were built on.
        out += ResearchSelectionSync.orderedSelection(
            Set(selection.compactMap(\.researchID)), in: research)
            .map(BinderSubject.research)
        return out
    }

    /// **The ids a research row's verbs act on**: the whole selection when the
    /// row is inside one, else that row alone — `ResearchSelectionSync`'s
    /// shipped `expandedDragIds`, which is what both old panes' "Delete N
    /// Items", multi "Move to ▸" and batch drag are built on.
    ///
    /// **Only a homogeneous research selection batches.** Structure has no
    /// plural verbs — no batch delete, no batch move — so a set holding the
    /// project row or a chapter degrades every research verb to the row it was
    /// aimed at rather than inventing one for the manuscript.
    static func actingResearchIds(forRow rowId: String,
                                  selection: Set<BinderSubject>,
                                  research: [ResearchItem]) -> [String] {
        guard selection.count > 1,
              selection.allSatisfy({ $0.researchID != nil }) else { return [rowId] }
        return ResearchSelectionSync.expandedDragIds(
            draggedId: rowId,
            selection: Set(selection.compactMap(\.researchID)),
            in: research)
    }

    /// The figure ids in the order the tree draws them, for `ordered`: the
    /// Figures section's drawn rows (a parked figure, or one the piece filter
    /// hides, draws none).
    @MainActor
    static func drawnFigureOrder(_ state: BinderTreeSectionsState) -> [String] {
        state.drawnFigureRows.map(\.id)
    }

    // MARK: - Tree-local tags (shell p4 Task 10)

    /// **What the `List` draws selected, as tags**: the fold row the keys
    /// last landed on (or put away with Return) while the subject is still
    /// the one that key made; otherwise `shown`, every row a subject's tag.
    ///
    /// `rowFold`: the fold whose row draws a subject, or nil for a row of its
    /// own (`rowFold(of:chosen:homes:openPiece:)`, shell p5 Task 4a) — a note
    /// two chapters link is drawn selected in ONE of its folds.
    static func shownTags(_ stored: Set<BinderSubject>, foldRow: TreeRowTag.FoldRow?,
                          subject: WindowSubject,
                          clickedAt: WindowSubject?,
                          rowFold: (BinderSubject) -> String?) -> Set<TreeRowTag> {
        if clickedAt == subject, let foldRow {
            return [.pullUp(foldRow)]
        }
        return Set(shown(stored, subject: subject, clickedAt: clickedAt).map { row in
            rowFold(row).map { TreeRowTag.inFold(row, piece: $0) } ?? .subject(row)
        })
    }

    /// **Which fold's row draws `row` selected** (shell p5 Task 4a): the fold
    /// the writer clicked it in or a reveal opened (`chosen`) while that fold
    /// still draws it; else, for research no section draws, its preferred
    /// fold (`ResearchHomes.preferredFold` — the open piece's, else the first);
    /// nil for every row of its own. A chosen piece that keeps no fold of its
    /// own (a single-document project's) draws everything, so it stands. Pure.
    static func rowFold(of row: BinderSubject, chosen: [String: String],
                        homes: ResearchHomes, openPiece: String?) -> String? {
        guard let id = row.researchID else { return nil }
        if let piece = chosen[id], homes.homes(of: id).contains(piece) || !homes.isAHome(piece) {
            return piece
        }
        return homes.preferredFold(of: id, openPiece: openPiece)
    }

    /// The research rows a write selected inside a fold, by the fold — what
    /// `researchRowFolds` holds after it.
    static func rowFolds(of written: Set<TreeRowTag>,
                         selecting selection: Set<BinderSubject>) -> [String: String] {
        var out: [String: String] = [:]
        for case .inFold(let row, let piece) in written where selection.contains(row) {
            if let id = row.researchID { out[id] = piece }
        }
        return out
    }

    /// What a write of tags leaves behind: the subjects' selection, the
    /// fold row selected (or nil), the subject, and the row a key landing
    /// waits to pull up once the selection settles (`TreeRowSettle`).
    struct TagWrite: Equatable {
        let selection: Set<BinderSubject>
        let foldRow: TreeRowTag.FoldRow?
        let subject: WindowSubject
        /// The selected research rows' folds (`researchRowFolds`).
        let rowFolds: [String: String]
        var settle: PulledUp? = nil
    }

    /// **The selection and the subject after the `List` writes `written`**
    /// (shell p4 Task 10, fix round 1 — the controller's ruling on arrows).
    ///
    /// - **A pull-up row's tag** (a fold's card, picture, region, palette pin,
    ///   figure) only SELECTS: the subject does not move. From the keys, the
    ///   row waits to be pulled up once the selection settles (`settle`,
    ///   performed by `TreeRowSettle` outside this setter). From the pointer —
    ///   the table selecting on a click — nothing waits: the row's own button
    ///   is the click's one act (`BinderPieceFold.buttonPress`), so the order
    ///   in which the two arrive cannot matter. A press on this row within the
    ///   double-click interval (`recentPress`, the pairing's own clock) also
    ///   waits for nothing: that selection is the same click's second arrival.
    /// - **A research row from the keys** selects alike and waits to settle, so
    ///   a walk through a fold or the Research section is one rule.
    /// - Every other write is a subject write, today's `resolved` unchanged.
    static func resolvedTags(
        written: Set<TreeRowTag>,
        stored: Set<BinderSubject>,
        storedFoldRow: TreeRowTag.FoldRow?,
        storedRowFolds: [String: String],
        shown shownNow: Set<TreeRowTag>,
        subject: WindowSubject,
        structure: [StructureItem],
        research: [ResearchItem],
        figures: [String],
        projectType: ProjectType,
        gesture: TreeSelectionGesture = .pointer,
        recentPress: (PulledUp) -> Bool = { _ in false },
        accepts: (BinderSubject) -> Bool = { _ in true }
    ) -> TagWrite {
        let pulls = written.compactMap(\.foldRow)
        let added = written.subtracting(shownNow).compactMap(\.foldRow)
        if let one = (written.count == 1 ? pulls.first : nil) ?? (added.count == 1 ? added.first : nil) {
            let waits = gesture == .keys && !recentPress(one.pulled)
            return TagWrite(selection: [], foldRow: one, subject: subject, rowFolds: [:],
                            settle: waits ? one.pulled : nil)
        }
        // A set holding a pull-up row with nothing new: the `List` handing
        // back what it drew. Nothing moves.
        if !pulls.isEmpty, written == shownNow {
            return TagWrite(selection: stored, foldRow: storedFoldRow, subject: subject,
                            rowFolds: storedRowFolds)
        }
        // A research row the keys land on — in a section or a fold: selected,
        // waiting to settle.
        if gesture == .keys, written.count == 1, let row = written.first?.subject,
           let id = row.researchID, accepts(row) {
            return TagWrite(selection: [row], foldRow: nil, subject: subject,
                            rowFolds: rowFolds(of: written, selecting: [row]),
                            settle: recentPress(.research(id)) ? nil : .research(id))
        }
        let next = resolved(
            written: Set(written.compactMap(\.subject)), stored: stored,
            shown: Set(shownNow.compactMap(\.subject)), subject: subject,
            structure: structure, research: research, figures: figures,
            projectType: projectType, accepts: accepts)
        // An untagged (or refused) write moves nothing — the fold row still
        // drawn selected included.
        let movesNothing = next.selection == stored && next.subject == subject
        return TagWrite(selection: next.selection,
                        foldRow: movesNothing ? storedFoldRow : nil, subject: next.subject,
                        rowFolds: movesNothing ? storedRowFolds
                            : rowFolds(of: written, selecting: next.selection))
    }

    /// The tree's `List(selection:)` binding, for the two hosts whose rows are
    /// all their own. `SceneNavigatorPane` builds its own out of the same parts
    /// — see its `listSelection`.
    @MainActor
    static func binding(subject: Binding<WindowSubject>,
                        state: BinderTreeSectionsState,
                        store: ProjectStore) -> Binding<Set<TreeRowTag>> {
        Binding(
            get: { drawnTags(state: state, subject: subject.wrappedValue, store: store) },
            set: { written in
                write(written, state: state, subject: subject, store: store)
            })
    }

    /// What the tree's `List` draws selected now.
    @MainActor
    static func drawnTags(state: BinderTreeSectionsState,
                          subject: WindowSubject, store: ProjectStore) -> Set<TreeRowTag> {
        shownTags(state.selection, foldRow: state.selectedFoldRow, subject: subject,
                  clickedAt: state.subjectAtLastClick,
                  rowFold: rowFold(state: state, subject: subject, store: store))
    }

    /// The window's `rowFold` — its chosen folds, its homes, its open piece.
    @MainActor
    static func rowFold(state: BinderTreeSectionsState, subject: WindowSubject,
                        store: ProjectStore) -> (BinderSubject) -> String? {
        let homes = state.researchHomes(in: store.manifest)
        let chosen = state.researchRowFolds
        let openPiece = subject.openPieceId
        return { rowFold(of: $0, chosen: chosen, homes: homes, openPiece: openPiece) }
    }

    /// **The binding's setter, whole** — `resolvedTags`, then the record; it
    /// calls nothing else (tripwire 3). `accepts` is a surface's refusal
    /// (`SceneNavigatorPane`).
    @MainActor
    static func write(_ written: Set<TreeRowTag>, state: BinderTreeSectionsState,
                      subject: Binding<WindowSubject>, store: ProjectStore,
                      accepts: (BinderSubject) -> Bool = { _ in true }) {
        let current = subject.wrappedValue
        let now = ProcessInfo.processInfo.systemUptime
        let lastPress = state.lastRowPress
        let gesture = TreeSelectionGesture.current
        let next = resolvedTags(
            written: written, stored: state.selection, storedFoldRow: state.selectedFoldRow,
            storedRowFolds: state.researchRowFolds,
            shown: drawnTags(state: state, subject: current, store: store).filter {
                $0.subject.map(accepts) ?? true
            },
            subject: current,
            structure: store.manifest.structure,
            research: store.manifest.research,
            figures: drawnFigureOrder(state),
            projectType: store.manifest.type,
            gesture: gesture,
            recentPress: { BinderPieceFold.pressedJustNow($0, last: lastPress, now: now) },
            accepts: accepts)
        // An untagged write moves nothing, the record included.
        if next.selection != state.selection || next.subject != current
            || next.foldRow != state.selectedFoldRow {
            state.record(selection: next.selection, subject: next.subject, foldRow: next.foldRow)
        }
        if state.researchRowFolds != next.rowFolds { state.researchRowFolds = next.rowFolds }
        // A click on a chapter opens its fold, the next closes it again
        // (`TreeFoldAutoOpen`): pure, a lookup per landing, no timer.
        let folds = TreeFoldAutoOpen.afterWrite(
            state.folds, written: written, from: current, to: next.subject, gesture: gesture,
            holdsAnything: { state.foldLayout(of: $0, in: store.manifest) != nil })
        if folds != state.folds { state.folds = folds }
        if state.pendingSettle != next.settle { state.pendingSettle = next.settle }
        subject.wrappedValue = next.subject
    }
}

/// **The tree's keys for the row the `List` has selected** (shell p4 Task
/// 10). The arrows are the `List`'s own (a landing selects, and a pull-up
/// or research row settles — `TreeRowSettle`); these are the explicit acts:
/// - **Return or Space** on a fold's pull-up row or a research row pulls it
///   up NOW and shows the column on the pulled-up position; on the row
///   already up and shown it puts it away. The row stays selected, so a
///   second press brings it back. On any other row nothing: landing on it
///   already did what its click does.
/// - **⌘↓** on any one row is its double-click — Open in Centre (Finder's
///   Open; the tree had no key for it before).
/// Ignored while a row is being renamed, so a rename's Return is its own.
enum TreeRowKeys {
    enum Key: Equatable { case returnOrSpace, openInCentre }

    enum Act: Equatable {
        /// Pull up (or put away) what the row names; `row` is the fold row
        /// that stays selected, nil for a research row.
        case click(PulledUp, row: TreeRowTag.FoldRow?)
        case openInCentre(TreeRowTag)
    }

    /// The key a press is, or nil. A Space while the `List`'s type-select is
    /// collecting (`TreeTypeSelect`) is the search's, never the row's. Pure.
    static func key(_ key: KeyEquivalent, modifiers: EventModifiers,
                    typeSelecting: Bool) -> Key? {
        let mods = modifiers.subtracting([.numericPad, .function, .capsLock])
        if mods.isEmpty, key == .space, typeSelecting { return nil }
        if mods.isEmpty, key == .return || key == .space { return .returnOrSpace }
        if mods == .command, key == .downArrow { return .openInCentre }
        return nil
    }

    /// What `key` does with `drawn` selected. Pure.
    static func act(_ key: Key, drawn: Set<TreeRowTag>) -> Act? {
        guard drawn.count == 1, let row = drawn.first else { return nil }
        switch key {
        case .returnOrSpace:
            if let foldRow = row.foldRow { return .click(foldRow.pulled, row: foldRow) }
            if let id = row.subject?.researchID { return .click(.research(id), row: nil) }
            return nil
        case .openInCentre: return .openInCentre(row)
        }
    }

    /// **Open in Centre for one tree row** — ⌘↓'s, and View ▸ Open in
    /// Centre's (shell p5 Task 7, row 41), one body: a fold's pull-up row as
    /// its double-click opens it, any other row through the click rule.
    @MainActor
    static func openInCentre(_ row: TreeRowTag, subject: Binding<WindowSubject>,
                             store: ProjectStore, windowCanvas: CanvasModel?) {
        switch row {
        case .pullUp(let foldRow):
            BinderPieceFold.openInCentre(foldRow.pulled, subject: subject, store: store,
                                         windowCanvas: windowCanvas)
        case .subject(let clicked), .inFold(let clicked, _):
            subject.wrappedValue = TreeTravel.openInCentre(clicked, current: subject.wrappedValue,
                                                           structure: store.manifest.structure,
                                                           projectType: store.manifest.type)
        }
    }

    /// **What View ▸ Open in Centre opens** (row 41): the binder's one
    /// selected row, else what is pulled up; nil — the item disabled — with
    /// neither. Pure.
    enum CentreOpening: Equatable {
        case row(TreeRowTag)
        case pulledUp(PulledUp)
    }

    static func centreOpening(drawn: Set<TreeRowTag>, beside: PulledUp?) -> CentreOpening? {
        if case .openInCentre(let row)? = act(.openInCentre, drawn: drawn) { return .row(row) }
        return beside.map(CentreOpening.pulledUp)
    }

    /// The subject after a Return or Space on `pulled`, and whether the
    /// column is to show the pulled-up position: put away only when it is
    /// the one up AND on show; otherwise pulled up and shown. Pure.
    static func returned(_ pulled: PulledUp, subject: WindowSubject,
                         columnShowsPulledUp: Bool) -> (subject: WindowSubject, reveals: Bool) {
        if subject.beside == pulled, columnShowsPulledUp {
            return (ClickRule.putAway(current: subject), false)
        }
        return (ClickRule.pullUp(pulled, current: subject), true)
    }
}

/// **Whether the `List`'s type-select is collecting** (shell p5 Task 4): a
/// printable key typed into the tree starts or extends AppKit's type-select
/// search, and a Space within its interval of the last one is part of the
/// search ("The C…"), not `TreeRowKeys`' Return-or-Space. AppKit publishes no
/// interval and no API saying a search is live; `interval` is measured on
/// the tree's own `List` (macOS 27, real time — event timestamps play no
/// part): a letter 1.22 s after the last extends the search, one at 1.25 s
/// starts afresh; an arrow ends it, and a lone Space starts none
/// (`BinderTreeSelectionTests.test_aSpaceStraightAfterALetterIsTheRealTreesTypeSelect`).
/// Pure, the time injected; no timer (tripwire 33).
enum TreeTypeSelect {
    static let interval: TimeInterval = 1.2

    /// Whether a key-down at `now` falls inside a search the last
    /// collected key (`lastKey`) started or extended.
    static func isCollecting(at now: TimeInterval, lastKey: TimeInterval?,
                             interval: TimeInterval) -> Bool {
        guard let lastKey, now >= lastKey else { return false }
        return now - lastKey <= interval
    }

    /// Whether this key-down is type-select's: a printable character with no
    /// ⌘ or ⌃, and a Space only while a search is collecting (a lone Space
    /// is the row's).
    static func collects(_ characters: String, modifiers: EventModifiers,
                         collecting: Bool) -> Bool {
        guard modifiers.isDisjoint(with: [.command, .control]),
              let scalar = characters.unicodeScalars.first,
              characters.unicodeScalars.count == 1 else { return false }
        if scalar == " " { return collecting }
        let props = scalar.properties
        return !props.isWhitespace && scalar.value >= 0x20 && scalar.value != 0x7F
            && !(0xF700...0xF8FF).contains(scalar.value)
    }
}

/// `TreeRowKeys` on a tree's `List`, one modifier for the three hosts.
struct TreeRowKeysModifier: ViewModifier {
    let store: ProjectStore
    @Bindable var state: BinderTreeSectionsState
    @Binding var subject: WindowSubject
    /// The host's own rename in flight (`BinderView`'s structure rename);
    /// the sections' is read off `state`.
    let hostIsRenaming: Bool
    @Environment(\.windowCanvas) private var windowCanvas

    func body(content: Content) -> some View {
        // Every key-down passes here so type-select's collecting is known
        // (`TreeTypeSelect`); only Return, Space and ⌘↓ are ever handled.
        content.onKeyPress(phases: .down) { press in
            // A rename's keys are its own, and start no search.
            guard !hostIsRenaming, state.renamingItemId == nil else { return .ignored }
            let now = ProcessInfo.processInfo.systemUptime
            let typeSelecting = TreeTypeSelect.isCollecting(
                at: now, lastKey: state.lastTypeSelectKey, interval: TreeTypeSelect.interval)
            if TreeTypeSelect.collects(press.characters, modifiers: press.modifiers,
                                       collecting: typeSelecting) {
                state.lastTypeSelectKey = now
            } else {
                // Any other key (an arrow, Return) ends AppKit's search.
                state.lastTypeSelectKey = nil
            }
            guard let key = TreeRowKeys.key(press.key, modifiers: press.modifiers,
                                            typeSelecting: typeSelecting),
                  let act = TreeRowKeys.act(key, drawn: BinderTreeSelection.drawnTags(
                    state: state, subject: subject, store: store))
            else { return .ignored }
            switch act {
            case .click(let pulled, let foldRow):
                let next = TreeRowKeys.returned(pulled, subject: subject,
                                                columnShowsPulledUp: state.columnShowsPulledUp)
                // The row stays the one selected, so Return again brings it back.
                if let foldRow {
                    state.record(selection: [], subject: next.subject, foldRow: foldRow)
                } else if let id = pulled.researchID {
                    state.record(selection: [.research(id)], subject: next.subject)
                }
                state.pendingSettle = nil
                subject = next.subject
                if next.reveals { state.pulledUpRevealRequests += 1 }
            case .openInCentre(let row):
                TreeRowKeys.openInCentre(row, subject: $subject, store: store, windowCanvas: windowCanvas)
            }
            return .handled
        }
    }
}

extension View {
    /// The tree's Return, Space and ⌘↓ (`TreeRowKeys`).
    func treeRowKeys(store: ProjectStore, state: BinderTreeSectionsState,
                     subject: Binding<WindowSubject>, hostIsRenaming: Bool = false) -> some View {
        modifier(TreeRowKeysModifier(store: store, state: state, subject: subject,
                                     hostIsRenaming: hostIsRenaming))
    }
}

/// **What made a `List` selection write**: the keys (an arrow, type-select —
/// a key-down being dispatched) or anything else, read as the pointer (the
/// table selecting on a click, a selection set in code). Read off the event
/// being dispatched, at the write — a cheap read the setter may make
/// (tripwire 3).
enum TreeSelectionGesture: Equatable {
    case pointer, keys

    static func of(_ type: NSEvent.EventType?) -> TreeSelectionGesture {
        type == .keyDown ? .keys : .pointer
    }

    @MainActor static var current: TreeSelectionGesture { of(NSApp.currentEvent?.type) }
}

/// **The arrow ruling's second half** (shell p4 Task 10 fix round 1): a row
/// the keys landed on is pulled up once the selection has settled —
/// `delay` with no further landing — and only where the right column is
/// already showing the pulled-up position. Anywhere else the selection alone
/// moved: an arrow never opens a hidden column nor swaps To resolve or Brief
/// away. Return / Space is the explicit act (`TreeRowKeys`).
enum TreeRowSettle {
    static let delay: Duration = .milliseconds(300)

    /// Whether the column is on the pulled-up position and drawn.
    static func columnShowsPulledUp(showInspector: Bool, position: RightColumnPosition) -> Bool {
        showInspector && position == .pulledUp
    }

    /// The subject after `pulled` settles, or nil when nothing moves. Pure.
    static func settled(_ pulled: PulledUp, subject: WindowSubject,
                        columnShowsPulledUp: Bool) -> WindowSubject? {
        guard columnShowsPulledUp, subject.beside != pulled else { return nil }
        return ClickRule.pullUp(pulled, current: subject)
    }
}

/// **A click on a chapter opens its fold — for a while** (shell p5 Task 4a;
/// the owner's ruling of 2026-11-25, fix round 1). One pure rule over the
/// folds' state, no timer:
/// - A **pointer** click that lands the tree on a piece opens its fold when
///   the fold holds anything. The arrows never do: ⌘⌥E opens one from the
///   keyboard.
/// - A fold opened that way is **transient**: the next chapter the selection
///   lands on (pointer or keys) closes it — unless the writer opened it by
///   hand or acted inside it (selected a row, pulled one up, dragged one,
///   made one there), which makes it theirs.
/// - A fold the writer **closed** stays closed for that piece, return after
///   return, until they open it.
/// - The open itself writes nothing of the writer's own fold state (`open`);
///   a restore, a Find or navigation lands no fold (only the tree's `List`
///   setter asks, `afterWrite`).
enum TreeFoldAutoOpen {
    /// Which folds are open: the writer's own, the one a click opened by
    /// itself, and the ones the writer closed.
    struct Folds: Equatable {
        /// Opened by the writer (the chevron, ⌘⌥E) or by an act that puts
        /// something in sight (a reveal, a drop's landing).
        var open: Set<String> = []
        /// Opened by a click, and the writer has neither opened it nor acted
        /// in it: the next landing elsewhere closes it.
        var autoOpened: String?
        /// Closed by the writer: no click reopens it.
        var writerClosed: Set<String> = []

        func isOpen(_ piece: String) -> Bool { open.contains(piece) || autoOpened == piece }
    }

    enum Event: Equatable {
        /// The selection landed on `piece`, a piece it was not already on.
        case landed(piece: String, gesture: TreeSelectionGesture, holdsAnything: Bool)
        /// The writer opened or closed `piece`'s fold.
        case set(piece: String, open: Bool)
        /// The writer acted inside `piece`'s fold.
        case actedIn(piece: String)
    }

    /// The rule. Pure.
    static func next(_ folds: Folds, on event: Event) -> Folds {
        var out = folds
        switch event {
        case .landed(let piece, let gesture, let holdsAnything):
            if out.autoOpened != piece { out.autoOpened = nil }
            if gesture == .pointer, holdsAnything, !out.open.contains(piece),
               !out.writerClosed.contains(piece) {
                out.autoOpened = piece
            }
        case .set(let piece, let open):
            if open {
                out.open.insert(piece)
                out.writerClosed.remove(piece)
            } else {
                out.open.remove(piece)
                out.writerClosed.insert(piece)
            }
            if out.autoOpened == piece { out.autoOpened = nil }
        case .actedIn(let piece):
            if out.autoOpened == piece {
                out.open.insert(piece)
                out.autoOpened = nil
            }
        }
        return out
    }

    /// **What one `List` write does to the folds**: a row chosen inside a
    /// fold acts in it; then a landing on a piece the write moved to.
    static func afterWrite(_ folds: Folds, written: Set<TreeRowTag>, from current: WindowSubject,
                           to next: WindowSubject, gesture: TreeSelectionGesture,
                           holdsAnything: (String) -> Bool) -> Folds {
        var out = folds
        for tag in written {
            switch tag {
            case .inFold(_, let piece): out = self.next(out, on: .actedIn(piece: piece))
            case .pullUp(let row): out = self.next(out, on: .actedIn(piece: row.piece))
            case .subject: break
            }
        }
        if case .item(let piece) = next.open, next.open != current.open {
            out = self.next(out, on: .landed(piece: piece, gesture: gesture,
                                             holdsAnything: holdsAnything(piece)))
        }
        return out
    }
}

/// **A row's tag in the tree's `List`** (shell p4 Task 10, plan call 5).
/// Every row that is a subject of the window carries `.subject`; a fold's
/// card, region, palette pin and figure — which are pulled up beside, never
/// opened — carry `.pullUp`, so the arrow keys reach them without a
/// `BinderSubject` case for each (the persisted `WindowSubject` is
/// untouched). Link and scene rows travel and carry no tag.
///
/// **A pull-up tag names its fold** (shell p5 Task 4): a palette card pinned
/// to two chapters is two rows when both folds are open, and one shared tag
/// had the `List` select both. Never persisted (no `Codable`): nothing on
/// disk carries the old shape.
enum TreeRowTag: Hashable {
    case subject(BinderSubject)
    case pullUp(FoldRow)
    /// **A research row inside a piece's fold** (shell p5 Task 4a): the
    /// subject it is, and the piece whose fold lists it. A note two chapters
    /// link is a row under each, and one shared tag had the `List` select
    /// both; each fold's row is its own.
    case inFold(BinderSubject, piece: String)

    /// A fold row: what it pulls up, and the piece whose fold lists it.
    struct FoldRow: Hashable {
        let pulled: PulledUp
        let piece: String
    }

    /// The subject a row is — a section's row or a fold's research row.
    var subject: BinderSubject? {
        switch self {
        case .subject(let row), .inFold(let row, _): return row
        case .pullUp: return nil
        }
    }

    /// The piece whose fold draws a research row; nil for any other row.
    var foldPiece: String? {
        if case .inFold(_, let piece) = self { return piece }
        return nil
    }

    var foldRow: FoldRow? {
        if case .pullUp(let row) = self { return row }
        return nil
    }

    /// What the row pulls up, whichever fold lists it.
    var pullUp: PulledUp? { foldRow?.pulled }
}

extension WindowSubject {
    /// The piece open in the centre, if a piece is — a research row two
    /// chapters link is revealed and drawn in this one's fold first.
    var openPieceId: String? {
        if case .item(let id) = open { return id }
        return nil
    }
}

extension Binding where Value == WindowSubject {
    /// **A verb pointing the window at what it touched** — a creation selecting
    /// what it made, a link, a navigation: `ClickRule.navigate`, over this
    /// store's structure.
    @MainActor
    func navigate(to target: BinderSubject, in store: ProjectStore) {
        let next = ClickRule.navigate(to: target, current: wrappedValue,
                                      structure: store.manifest.structure,
                                      projectType: store.manifest.type)
        if next != wrappedValue { wrappedValue = next }
    }

    /// **A verb opening what it names in the centre** — the double-click's
    /// rule (`TreeTravel.openInCentre`): a notebook's desk, from the inbox's
    /// Transcribe… and the reading banner's Show (handwritten pages plan 3, D1).
    @MainActor
    func openInCentre(_ target: BinderSubject, in store: ProjectStore) {
        let next = TreeTravel.openInCentre(target, current: wrappedValue,
                                           structure: store.manifest.structure,
                                           projectType: store.manifest.type)
        if next != wrappedValue { wrappedValue = next }
    }
}

/// **The one row an empty section shows** (`BinderTreeSections.placeholder`'s
/// body): the section's drop target while it has no rows, and, since shell p4
/// Task 10, the feedback its drop's own rule gives (the Palette's refuses, so
/// it shows nothing).
///
/// **It carries no `.tag`, and that is why the trees' selection binding
/// refuses a `nil` write** (`BinderTreeSelection`). An untagged row is
/// selected anyway and writes `nil` through the binding — measured on
/// `BinderView`'s old empty-state row, macOS 26.5 — which would blank the
/// centre column every time a writer clicked "No research yet."
private struct TreeDropPlaceholder: View {
    let text: String
    let onDrop: ([String]) -> Bool
    let onExternalDrop: ([NSItemProvider]) -> Bool
    let answers: () -> TreeDropAnswers
    @State private var internalTargeted = false
    @State private var externalTargeted = false

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            // **`-> Bool` and an explicit `return`, both deliberately** (fix
            // round 2). Written without them, this closure bound to a
            // Void-returning `dropDestination` overload, so `refuseDrop`'s
            // `false` went nowhere and the placeholder accepted the drag and
            // discarded it — the round-1 defect again, one layer out.
            .dropDestination(for: String.self) { ids, _ -> Bool in
                return onDrop(ids)
            } isTargeted: { internalTargeted = $0 }
            // The section's other drop kind, mounted AFTER the string one: a
            // List row's drops are dispatched by the table, where this pair
            // takes every drag kind (Denver's #109 table); outside a row only
            // the innermost modifier is offered the drag. An empty Research
            // section is exactly where a writer drags their first file.
            .onDrop(of: [.fileURL, .image], isTargeted: $externalTargeted) { providers in
                return onExternalDrop(providers)
            }
            .treeDropHover(internalTargeted: internalTargeted,
                           externalTargeted: externalTargeted, answers: answers)
    }
}

/// A link edit the tree refused or could not finish, in the writer's words
/// (`BinderTreeVerbs.relink`).
struct TreeLinkError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}
