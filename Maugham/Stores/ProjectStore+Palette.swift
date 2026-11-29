import Foundation
import AppKit
import MaughamCore

/// Sensory-palette store seam. Palette cards are ordinary research `.document`
/// assets under the `research/palette/` group, so rename/move/trash ride the
/// existing typed-mover machinery (tripwire 14) and the binder tree's research
/// affordances.
extension ProjectStore {

    public static let paletteFolderPath = PaletteConvention.folderPath
    public static let paletteGroupTitle = PaletteConvention.groupTitle

    /// The palette group in the research tree, if it exists. Role-first
    /// (survives rename/move); falls back to the legacy `research/palette` path.
    /// A fallback hit lazily heals the manifest — see `stampRole`.
    public func paletteGroup() -> ResearchItem? {
        guard let group = PaletteLookup.paletteGroup(in: manifest.research) else { return nil }
        healRole(of: group, to: .paletteGroup)
        return group
    }

    /// The palette group's live title, falling back to the default when no
    /// group exists yet. Pure read (no lazy stamp) so SwiftUI headers can call
    /// it every body pass without firing heal Tasks.
    public var paletteGroupDisplayTitle: String {
        PaletteLookup.paletteGroup(in: manifest.research)?.title ?? Self.paletteGroupTitle
    }

    /// Find-or-create the `research/palette/` group (idempotent). Stamps
    /// `role = .paletteGroup` on create, and heals a legacy path-identified
    /// group on find.
    @discardableResult
    public func ensurePaletteGroup() async throws -> ResearchItem {
        if let existing = paletteGroup() {
            if existing.role != .paletteGroup {
                try await stampRole(itemId: existing.id, role: .paletteGroup)
                return findResearchItem(id: existing.id, in: manifest.research) ?? existing
            }
            return existing
        }
        // addResearchItemUnchecked(kind: nil) creates a group folder from the
        // slugified title — "Palette" → research/palette. Calls the UNCHECKED
        // core directly: this is the one legitimate minter of that exact
        // path, and the guarded `addResearchItem` would refuse it.
        let created = try await addResearchItemUnchecked(
            parentId: nil, title: Self.paletteGroupTitle, kind: nil)
        try await stampRole(itemId: created.id, role: .paletteGroup)
        return findResearchItem(id: created.id, in: manifest.research) ?? created
    }

    /// Create a new palette card seeded from the template, under the palette group.
    @discardableResult
    public func addPaletteCard(title: String, kind: PaletteCard.Kind) async throws -> ResearchItem {
        let group = try await ensurePaletteGroup()
        let item = try await addResearchTextNote(parentId: group.id, title: title)
        if let rel = item.path {
            let template = PaletteCardParser.template(title: title, kind: kind)
            try await paletteCoordinatedWrite(template, to: rel, itemId: item.id, by: .writer, typed: false)
            // The template is nobody's text: the first save over exactly
            // these bytes keeps nothing (#141 N8). Told to `documentStore`'s
            // door, which is the door that wrote them: this write never
            // passes `through:`, so `paletteCoordinatedWrite` used that same
            // store. With none, the raw write records nothing.
            documentStore?.researchCardTemplateWritten(itemId: item.id, bytes: Data(template.utf8))
        }
        return item
    }

    /// Document assets under the palette group, in manifest (wall) order.
    /// Delegates to the shared `PaletteLookup.paletteCards` filter so the
    /// group-lookup-then-document-child predicate stays single-sourced across
    /// Mac + phone (tripwire 19). Role identity is stamped eagerly at load
    /// (`healPaletteRolesEagerly`) and by `paletteGroup()`, so this pure read
    /// needs no lazy heal of its own.
    public func paletteCardItems() -> [ResearchItem] {
        PaletteLookup.paletteCards(in: manifest.research)
    }

    /// Every palette card's swatches, flattened in card order then swatch
    /// order. The canvas ground washes itself 3–5% with these (spec §7.1).
    ///
    /// A FUNCTION, not a computed property: `loadPaletteCards()` reads every
    /// card off disk, and a property would invite a call from inside
    /// `ProjectWindow.body`. `CanvasView` calls it once, on appear.
    public func paletteSwatchHexes() -> [String] {
        loadPaletteCards().flatMap(\.swatches)
    }

    /// Read + parse every card. Unreadable files are skipped, not fatal.
    public func loadPaletteCards() -> [PaletteCard] {
        paletteCardItems().compactMap { parsedPaletteCard($0)?.card }
    }

    /// **Card `cardId` as its file holds it now, and what was read**: the
    /// expectation a read-modify-write passes the note door (#154 R5). Nil
    /// for an id that is not a palette card, or a file that will not read.
    func readPaletteCard(_ cardId: String) -> (card: PaletteCard, read: ResearchNoteExpectation)? {
        guard let item = paletteCardItems().first(where: { $0.id == cardId }),
              let parsed = parsedPaletteCard(item) else { return nil }
        return (parsed.card, .of(parsed.bytes))
    }

    /// One card's file, read and parsed: the one read `loadPaletteCards` and
    /// `readPaletteCard` share.
    private func parsedPaletteCard(_ item: ResearchItem) -> (card: PaletteCard, bytes: Data)? {
        guard let rel = item.path,
              let cardURL = try? resolvedProjectPath(rel),
              let bytes = try? Data(contentsOf: cardURL), // adr-0018-ok: palette card read, not manuscript
              let md = String(data: bytes, encoding: .utf8)
        else { return nil }
        return (PaletteCardParser.parse(
            markdown: md, itemId: item.id, fallbackTitle: item.title,
            cardDirectory: (rel as NSString).deletingLastPathComponent), bytes)
    }

    /// Persist a palette card model back to its canonical `.md` file (the model
    /// owns the file — `parse(render(card)) == card`). A changed `title` first
    /// routes through `updateResearchItem(id:title:)` — the typed mover renames
    /// the file, migrates the sibling `<slug>_assets/` folder, and rewrites its
    /// `./<slug>_assets/` refs (tripwire 14). Title dedupe can alter the final
    /// slug, so the new path/slug is re-derived from the manifest after the
    /// rename, and `imagePaths` are remapped from the OLD/NEW paths (not titles).
    ///
    /// **The text goes through the note door** (`paletteCoordinatedWrite`),
    /// so what it replaces is kept as a version. `typed` is the card editor's
    /// own save — the writer's typing, one version per editing run; anything
    /// else (`by` the writer: a canvas promotion, the inbox pane; `by` the
    /// assistant: `promote_inbox_entry`) always keeps what it replaces and
    /// ends the run. Throws `researchTextNotSaved` when the door wrote
    /// nothing (it has said why).
    ///
    /// `through`: the one `DocumentStore` this write must go through (a
    /// canvas Rewrite holds it from its check): the write never takes the
    /// raw no-store fallback, so what it replaces is always kept first.
    ///
    /// `reading`: what a read-modify-write caller read (`readPaletteCard`)
    /// and how to make its card again (#154 R5). The door writes only over
    /// those bytes; a card changed since is settled, read and remade once,
    /// and a second change throws `researchTextNotSaved`. Returns the card
    /// written (the card as it is, when a remake found nothing to change).
    @discardableResult
    func updatePaletteCard(_ card: PaletteCard, by writer: ResearchWriter = .writer,
                                  typed: Bool = false, through door: DocumentStore? = nil,
                                  reading: PaletteCardReading? = nil) async throws -> PaletteCard {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard let oldItem = findResearchItem(id: card.researchItemId, in: manifest.research),
              let oldPath = oldItem.path else {
            throw ProjectStoreError.structureMissing
        }
        // Before the rename too: the typed mover would move the file it names.
        try refuseUnlessInsideResearch(oldPath, title: oldItem.title)

        var writePath = oldPath
        var remapped = card
        if card.title != oldItem.title {
            try await updateResearchItem(id: card.researchItemId, title: card.title)
            // Re-fetch: dedupe may have altered the slug from the raw title.
            guard let newItem = findResearchItem(id: card.researchItemId, in: manifest.research),
                  let newPath = newItem.path else {
                throw ProjectStoreError.structureMissing
            }
            writePath = newPath
            let oldSlug = Self.paletteSlug(ofPath: oldPath)
            let newSlug = Self.paletteSlug(ofPath: newPath)
            if oldSlug != newSlug {
                let remappedPaths = card.imagePaths.map {
                    $0.replacingOccurrences(
                        of: "\(oldSlug)_assets/", with: "\(newSlug)_assets/")
                }
                remapped = PaletteCard(
                    researchItemId: card.researchItemId, title: card.title, kind: card.kind,
                    swatches: card.swatches, notes: card.notes,
                    imagePaths: remappedPaths, body: card.body)
            }
        }

        let written = try await writePaletteCard(remapped, to: writePath, by: writer, typed: typed,
                                                 through: door, reading: reading)

        manifest.modified = Date()   // drives `.task(id:)` reloads
        try await saveManifest()
        return written
    }

    /// **The card editor's rename** (`PaletteCardEditor`): the typed mover
    /// renames the file and its `<slug>_assets/` and rewrites its refs (any
    /// edit pending in the door is saved first), the card is settled, and
    /// what is on disk THEN is written back under the new title, through the
    /// door as the writer's typing. Reading after the settle, with no await
    /// before the write, means no edit pending or in flight is written over
    /// (the editor's draft waits in the door, not in the view).
    public func renamePaletteCard(_ cardId: String, to title: String) async throws {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard let item = findResearchItem(id: cardId, in: manifest.research), let oldPath = item.path else {
            throw ProjectStoreError.structureMissing
        }
        try refuseUnlessInsideResearch(oldPath, title: item.title)
        guard title != item.title else { return }
        try await updateResearchItem(id: cardId, title: title)
        await documentStore?.settleResearchNoteEdits(itemId: cardId)
        guard let renamed = findResearchItem(id: cardId, in: manifest.research), let path = renamed.path,
              case let (card, read)? = readPaletteCard(cardId) else {
            throw ProjectStoreError.structureMissing
        }
        // An edit the editor queued during the rename was rendered from the
        // old folder and may have landed after the mover rewrote the refs
        // (the settle above saved it): the image paths follow the move.
        let oldSlug = Self.paletteSlug(ofPath: oldPath), newSlug = Self.paletteSlug(ofPath: path)
        let titled = { (card: PaletteCard) -> PaletteCard in
            let images = oldSlug == newSlug ? card.imagePaths : card.imagePaths.map {
                $0.replacingOccurrences(of: "\(oldSlug)_assets/", with: "\(newSlug)_assets/")
            }
            return PaletteCard(researchItemId: cardId, title: renamed.title, kind: card.kind,
                               swatches: card.swatches, notes: card.notes, imagePaths: images,
                               body: card.body)
        }
        try await writePaletteCard(titled(card), to: path, by: .writer, typed: true,
                                   reading: PaletteCardReading(read: read, remake: { titled($0) }))
        manifest.modified = Date()
        try await saveManifest()
    }

    /// Save `image` into the card's `<slug>_assets/` folder, append the resolved
    /// project-relative path to the model, and persist. Returns the updated card.
    /// `by`/`typed` as `updatePaletteCard`'s.
    @discardableResult
    public func addImage(toPaletteCard cardId: String, image: NSImage,
                         by writer: ResearchWriter = .writer, typed: Bool = false) async throws -> PaletteCard {
        // The card is read and written back whole: any edit pending or in
        // flight in the door lands first, so it is in what is read.
        await documentStore?.settleResearchNoteEdits(itemId: cardId)
        let (item, card, read) = try paletteCard(for: cardId)
        let ref = try ImagePasteHandler.saveAndReference(
            image: image, forNoteAt: item.path!, in: url)
        return try await appendImage(fromRef: ref, to: card, read: read, cardDirectory: item.path!,
                                     by: writer, typed: typed)
    }

    /// Copy an existing image file into the card's `<slug>_assets/` folder
    /// (extension preserved), append it to the model, and persist.
    /// `by`/`typed` as `updatePaletteCard`'s.
    @discardableResult
    public func addImage(toPaletteCard cardId: String, fileURL: URL,
                         by writer: ResearchWriter = .writer, typed: Bool = false) async throws -> PaletteCard {
        await documentStore?.settleResearchNoteEdits(itemId: cardId)
        let (item, card, read) = try paletteCard(for: cardId)
        let ref = try ImagePasteHandler.saveAndReferenceFile(
            from: fileURL, forNoteAt: item.path!, in: url)
        return try await appendImage(fromRef: ref, to: card, read: read, cardDirectory: item.path!,
                                     by: writer, typed: typed)
    }

    // MARK: - Helpers

    /// **Write `card`, rendered, to `path` — only over what `reading` read,
    /// when it is given** (#154 R5): a card changed between that read and
    /// the door's is settled, read again and remade once (`remake` nil:
    /// nothing left to change, the card as it is is returned); a second
    /// change throws `researchTextNotSaved`. Returns the card written.
    @discardableResult
    private func writePaletteCard(_ card: PaletteCard, to path: String, by writer: ResearchWriter,
                                  typed: Bool, through door: DocumentStore? = nil,
                                  reading: PaletteCardReading?) async throws -> PaletteCard {
        let cardDirectory = (path as NSString).deletingLastPathComponent
        var card = card, read = reading?.read
        for attempt in 1...2 {
            switch try await paletteCoordinatedWrite(
                PaletteCardRenderer.render(card, cardDirectory: cardDirectory), to: path,
                itemId: card.researchItemId, by: writer, typed: typed, through: door, expecting: read) {
            case .written:
                return card
            case .changedSinceRead:
                let title = findResearchItem(id: card.researchItemId, in: manifest.research)?.title ?? card.title
                guard attempt == 1, let reading else { throw ProjectStoreError.researchTextNotSaved(title: title) }
                await (door ?? documentStore)?.settleResearchNoteEdits(itemId: card.researchItemId)
                guard case let (now, nowRead)? = readPaletteCard(card.researchItemId) else {
                    throw ProjectStoreError.researchTextNotSaved(title: title)
                }
                guard let remade = reading.remake(now) else { return now }
                (card, read) = (remade, nowRead)
            }
        }
        throw ProjectStoreError.researchTextNotSaved(title: card.title)   // not reached: the loop returns or throws
    }

    /// What one funnel write did.
    private enum PaletteWrite { case written, changedSinceRead }

    /// **Write card `itemId`'s text through the note door** (Denver,
    /// 2026-11-11: cards keep versions as notes do): what it replaces is kept
    /// as a version first, and the door's own coordinated save
    /// (`DocumentStore.performFileSave`) keeps the write off iCloud's toes
    /// (tripwire 17 / A1-High). `typed` is the card editor's own save
    /// (`saveTypedResearchText`); anything else is `by` its writer. The door
    /// writing nothing throws `ResearchTextRefusedAndSaid` when it has said
    /// why (shown nowhere else), `researchTextNotSaved` when it has not;
    /// `expecting` (what the caller read) answers `.changedSinceRead` when
    /// the card holds anything else, writing nothing. Falls back to a direct
    /// write, keeping nothing, only when this store was never given a
    /// `documentStore` (unit-test contexts with no store wiring;
    /// `rawNoteWriteWithNoDoor`) — mirrors `saveManifest`'s
    /// documentStore-present/absent split. This is the ONE allowed write
    /// spelling in this file; `TripwireGrepTests.test_noRawWriteInPaletteStore`
    /// enforces it.
    @discardableResult
    private func paletteCoordinatedWrite(_ text: String, to path: String, itemId: String,
                                         by writer: ResearchWriter, typed: Bool,
                                         through door: DocumentStore? = nil,
                                         expecting: ResearchNoteExpectation? = nil) async throws -> PaletteWrite {
        let title = findResearchItem(id: itemId, in: manifest.research)?.title
            ?? (path as NSString).lastPathComponent
        try refuseUnlessInsideResearch(path, title: title)
        if let documentStore = door ?? self.documentStore {
            let saved = typed
                ? await documentStore.saveTypedResearchText(itemId: itemId, text: text,
                                                            expecting: expecting, from: self)
                : await documentStore.saveResearchNote(itemId: itemId, text: text, by: writer,
                                                       expecting: expecting, from: self)
            switch saved {
            case .saved: return .written
            case .changedSinceTheCallerRead: return .changedSinceRead
            // The door's notice is the refusal: nothing more is said.
            case .notSaved: throw ResearchTextRefusedAndSaid(title: title)
            case .notSavedSilently: throw ProjectStoreError.researchTextNotSaved(title: title)
            }
        }
        // A store that had a DocumentStore and lost it (teardown) refuses
        // rather than write raw (#141 N6).
        guard rawNoteWriteWithNoDoor() == .allowed else {
            throw ProjectStoreError.noteWriteRefusedAsTheProjectCloses
        }
        try text.write(  // palette-coordinated-write: fallback direct write for unit-test contexts (never given a documentStore); raw-research-text: no-door fallback
            to: try resolvedProjectPathToChange(path), atomically: true, encoding: .utf8)
        return .written
    }

    /// Locate a palette card item, its parsed model and what was read
    /// (`readPaletteCard`), or throw `structureMissing`; `outsideResearch`
    /// for a card whose path is outside every research root (nothing is
    /// copied beside it).
    private func paletteCard(for cardId: String) throws -> (ResearchItem, PaletteCard, ResearchNoteExpectation) {
        guard let item = findResearchItem(id: cardId, in: manifest.research), let path = item.path,
              case let (card, read)? = readPaletteCard(cardId) else {
            throw ProjectStoreError.structureMissing
        }
        try refuseUnlessInsideResearch(path, title: item.title)
        return (item, card, read)
    }

    /// **A palette card's file is written only inside a research root** —
    /// the one question (`ResearchTextRole.isInsideAResearchRoot`) the note
    /// door and the table door ask too. The palette group is found by role,
    /// so a synced manifest (untrusted input, tripwire 58's reason) can file a
    /// card, or the group itself, at the manuscript or under `.maugham/`;
    /// `SafeRelativePath` confines a path to the project, not to research.
    /// Every palette writer asks this before it writes, renames or copies (a
    /// new card's path is minted under `research/`, so `addPaletteCard` is
    /// guarded by the funnel alone).
    private func refuseUnlessInsideResearch(_ path: String, title: String) throws {
        guard ResearchTextRole.isInsideAResearchRoot(path, structure: manifest.structure) else {
            throw ProjectStoreError.outsideResearch(title: title)
        }
    }

    /// Resolve an `ImagePasteHandler` `![](./<assets>/<file>)` ref to a
    /// project-relative path, append it to `card`, and persist via `updatePaletteCard`.
    /// `read`: what `card` was parsed from; a card changed since is read
    /// again and the picture appended to it (#154 R5).
    private func appendImage(
        fromRef ref: String, to card: PaletteCard, read: ResearchNoteExpectation,
        cardDirectory notePath: String, by writer: ResearchWriter, typed: Bool
    ) async throws -> PaletteCard {
        let dir = (notePath as NSString).deletingLastPathComponent
        let projectRelative = Self.resolveImageRef(ref, relativeTo: dir)
        let appended = { (card: PaletteCard) -> PaletteCard in
            PaletteCard(researchItemId: card.researchItemId, title: card.title, kind: card.kind,
                        swatches: card.swatches, notes: card.notes,
                        imagePaths: card.imagePaths + [projectRelative], body: card.body)
        }
        return try await updatePaletteCard(appended(card), by: writer, typed: typed,
                                           reading: PaletteCardReading(read: read, remake: { appended($0) }))
    }

    /// Extract the inner path from `![](...)` and resolve its leading `./`
    /// against the directory the ref was written *in*, yielding a
    /// project-relative path.
    ///
    /// **Shared with `ProjectStore+CanvasAssets`**, which needs the identical
    /// resolution over the identical saver — hence the neutral `relativeTo:`
    /// label rather than the card-shaped one it started with. Nothing here is
    /// palette-specific: it lives in this file because this is where it was
    /// first needed, not because it belongs to the palette. A second spelling
    /// of ref→path is the drift this is shared to prevent.
    static func resolveImageRef(_ ref: String, relativeTo directory: String) -> String {
        var inner = ref
        if let open = ref.range(of: "]("), let close = ref.range(of: ")", range: open.upperBound..<ref.endIndex) {
            inner = String(ref[open.upperBound..<close.lowerBound])
        }
        while inner.hasPrefix("./") { inner = String(inner.dropFirst(2)) }
        return directory.isEmpty ? inner : "\(directory)/\(inner)"
    }

    /// The file slug (basename without extension) of a card's project-relative path.
    static func paletteSlug(ofPath path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    // MARK: - Role healing (shared by palette + craft-intent lookups)

    /// Fire-and-forget lazy heal: when a role-first lookup fell back to
    /// path/filename identity (the found item's role isn't the durable marker
    /// yet), stamp it so the next lookup is role-first. Keeps the synchronous
    /// read-shaped lookup signature; the guard in `stampRole` makes repeated
    /// calls before the stamp lands idempotent. Mac only — the phone never
    /// writes the manifest.
    func healRole(of item: ResearchItem, to role: ResearchRole) {
        guard item.role != role else { return }
        Task { [weak self] in try? await self?.stampRole(itemId: item.id, role: role) }
    }

    /// One-shot EAGER role heal, run at PROJECT LOAD (`ProjectStore.load`)
    /// before any rename affordance is reachable. The lazy heal only fires when
    /// a role-first lookup runs; but renames happen from the Research binder,
    /// which never calls `paletteGroup()`. So on a legacy (role == nil) project,
    /// renaming the palette group away from `research/palette` BEFORE the
    /// palette wall is ever opened would defeat BOTH the role check and the path
    /// fallback, permanently orphaning the cards (a later `ensurePaletteGroup()`
    /// mints a fresh empty group). Stamping the durable role at load closes that
    /// window. The craft-intent arm below is here for a different reader now —
    /// see its own comment.
    ///
    /// Identifies legacy items by the same path/filename identity the lookups
    /// fall back to: the `research/palette` group, and every `craft-intent.md`
    /// research asset (all scopes — project + per-piece for collections).
    /// Idempotent and cheap: the `role != …` predicate makes it a pure
    /// in-memory scan with ZERO writes once every convention item is stamped.
    /// Mac-only (the phone never writes the manifest).
    func healPaletteRolesEagerly() async {
        let legacyGroups = TreeWalk.collect(in: manifest.research) {
            $0.type == .group
                && $0.role != .paletteGroup
                && $0.path == PaletteConvention.folderPath
        }
        for group in legacyGroups {
            try? await stampRole(itemId: group.id, role: .paletteGroup)
        }
        // **This arm looks like dead code after M1A Task 8 and is not.** The
        // craft-intent seam it was written for is gone, and `ResearchRole
        // .craftIntent` now has exactly one reader left: `adoptLegacyCraftIntent
        // IfNeeded`, which runs from `ProjectStore.load` IMMEDIATELY AFTER this
        // and detects a writer's legacy notes role-first. Delete the stamp and
        // adoption falls back to matching `craft-intent.md` by filename, which
        // misses every note the writer ever renamed — their intent then stays in
        // the research tree while the new pane shows them nothing.
        // `StatementAdoptionTests.test_theLoadTimeRoleHealStillStampsALegacy
        // CraftIntentNote` is the guard.
        let legacyIntents = TreeWalk.collect(in: manifest.research) {
            $0.type == .asset
                && $0.role != .craftIntent
                && ($0.path as NSString?)?.lastPathComponent
                    == PaletteConvention.craftIntentFileName
        }
        for intent in legacyIntents {
            try? await stampRole(itemId: intent.id, role: .craftIntent)
        }
    }

    /// Persist a durable `role` onto a research item. Idempotent: a no-op when
    /// the item is gone or already carries `role`. Deliberately does NOT bump
    /// `manifest.modified` — healing is invisible and must not churn the wall.
    func stampRole(itemId: String, role: ResearchRole) async throws {
        guard let item = findResearchItem(id: itemId, in: manifest.research),
              item.role != role else { return }
        mutateResearchItem(id: itemId) { $0.role = role }
        try await saveManifest()
    }
}

/// **What a read-modify-write of a palette card read** (#154 R5): the
/// expectation of the bytes its card was parsed from (`readPaletteCard`),
/// and how to make its card again from the card as it is now — nil when
/// there is nothing left to change. `ProjectStore.updatePaletteCard`'s
/// `reading`.
struct PaletteCardReading {
    let read: ResearchNoteExpectation
    let remake: @MainActor (PaletteCard) -> PaletteCard?
}
