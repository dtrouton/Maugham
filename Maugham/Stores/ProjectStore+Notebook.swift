import Foundation
import MaughamCore
import os

private let notebookLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham", category: "Notebook")

/// **What Make Notebook would make of a selection** (handwritten pages plan 1,
/// D8), or nil where it is not offered. The research tree's menu offers the
/// verb exactly where this answers, and `ProjectStore.makeNotebook` acts on
/// the same answer: one home for the two shapes.
enum NotebookShape: Equatable {
    /// Where a notebook's pages sit: inside a group, or at the top of a scope
    /// (shared Research: `piece` nil; a collection piece's research folder).
    enum Parent: Hashable {
        case group(String)
        case root(piece: String?)
    }

    /// Two or more photographs sharing one parent: a new notebook there,
    /// holding them in binder order (`ids`).
    case pages(parent: Parent, ids: [String])
    /// A plain group whose children are all photographs: it gains the role.
    case group(String)

    static func of(
        _ ids: [String], in research: [ResearchItem], structure: [StructureItem]
    ) -> NotebookShape? {
        let unique = Array(Set(ids))
        if unique.count == 1, let only = TreeWalk.find(id: unique[0], in: research),
           only.type == .group {
            // D13 (plan 2): a group's own notes (its transcription) do not
            // stop it being a notebook's shape; it holds photographs and
            // notes, at least one photograph.
            guard only.role == nil, let children = only.children,
                  children.contains(where: isPhotograph),
                  children.allSatisfy({ isPhotograph($0) || isNote($0) }) else { return nil }
            return .group(only.id)
        }
        guard unique.count >= 2 else { return nil }
        let ordered = TreeWalk.collect(in: research) { unique.contains($0.id) }
        guard ordered.count == unique.count, ordered.allSatisfy(isPhotograph) else { return nil }
        let parents = Set(ordered.map { parent(of: $0, in: research, structure: structure) })
        guard parents.count == 1, let parent = parents.first else { return nil }
        // Never inside a group with a fixed home (the Palette).
        if case .group(let gid) = parent,
           TreeWalk.find(id: gid, in: research)?.role?.hasAFixedHome == true { return nil }
        return .pages(parent: parent, ids: ordered.map(\.id))
    }

    /// A photograph: an image asset, carrying no role.
    static func isPhotograph(_ item: ResearchItem) -> Bool {
        item.type == .asset && item.kind == .image && item.role == nil
    }

    /// A text note carrying no role (a notebook's `Transcription`).
    static func isNote(_ item: ResearchItem) -> Bool {
        item.kind == .document && item.isTheWritersText && item.role == nil
    }

    private static func parent(
        of item: ResearchItem, in research: [ResearchItem], structure: [StructureItem]
    ) -> Parent {
        if let group = TreeWalk.first(in: research, where: {
            ($0.children ?? []).contains { $0.id == item.id }
        }) {
            return .group(group.id)
        }
        return .root(piece: ProjectStore.researchScopePieceId(ofPath: item.path, structure: structure))
    }

    /// **A page title that is still a file's name** (D8: never rename a page
    /// the writer named). A rename renames the file too, so the two cannot be
    /// told apart by the path alone; a name is taken as the file's when it has
    /// no space, carries a digit, and slugs to the file's stem (`IMG_0412`,
    /// a phone capture's id, `scan-003`). `Harbour` and `Page 2` are kept.
    static func titleIsAFileName(_ item: ResearchItem) -> Bool {
        guard let path = item.path,
              !item.title.contains(where: \.isWhitespace),
              item.title.contains(where: \.isNumber) else { return false }
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let slug = Slugifier.slug(from: item.title)
        guard !slug.isEmpty else { return false }
        if stem == slug { return true }
        // The store's de-duplicated name, `<slug>-N`.
        guard stem.hasPrefix(slug + "-") else { return false }
        return stem.dropFirst(slug.count + 1).allSatisfy(\.isNumber)
    }
}

extension ProjectStore {

    /// Test-only: thrown with `"place"` before the new notebook is placed and
    /// with a page's id before it is retitled. Nil in production.
    static var notebookFinishingFailsForTesting: ((String) throws -> Void)?

    /// **Make Notebook** (D8): the shape `NotebookShape.of` answers for `ids`,
    /// refused, said once, where this Mac may not put a note there (RULING-65:
    /// a notebook holds its transcription) before anything changes. Photographs
    /// become a new notebook where the first of them stood, holding them in
    /// binder order; a group of photographs gains the role in place. Either
    /// way a page whose title is still its file's name becomes `Page N`.
    @discardableResult
    public func makeNotebook(ids: [String]) async throws -> ResearchItem {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard let shape = NotebookShape.of(ids, in: manifest.research, structure: manifest.structure) else {
            throw ProjectStoreError.fileSystemError(
                "Make Notebook takes photographs that share a group, or a group of photographs")
        }
        switch shape {
        case .group(let groupId):
            try await refuseNotebookChange(at: .group(groupId))
            try await writeGroupRole(id: groupId, to: .notebook)
            await retitlePages(in: groupId)
            return try notebook(groupId)
        case .pages(let parent, let pageIds):
            try await refuseNotebookChange(at: parent)
            guard let first = findResearchItem(id: pageIds[0], in: manifest.research) else {
                throw ProjectStoreError.structureMissing
            }
            let place = siblings(in: parent).firstIndex { $0.id == first.id } ?? 0
            let title = InboxStore.filingTitle(for: first.addedAt ?? Date(), role: .notebook)
            let group: ResearchItem
            switch parent {
            case .group(let gid): group = try await addResearchGroup(parentId: gid, title: title, role: .notebook)
            case .root(let piece?): group = try await addPieceResearchGroup(pieceId: piece, title: title, role: .notebook)
            case .root(nil): group = try await addResearchGroup(parentId: nil, title: title, role: .notebook)
            }
            do {
                try await moveResearchItems(ids: pageIds, to: .group(group.id))
            } catch {
                // Nothing moved (the move validates the batch first): the
                // empty notebook goes, so a refused move leaves no trace.
                if TreeWalk.find(id: group.id, in: manifest.research)?.children?.isEmpty ?? true {
                    try? await deleteResearchItems(ids: [group.id])
                }
                throw error
            }
            // The notebook exists and holds its pages: from here a failure is
            // not a failed Make Notebook. Where it stands and what its pages
            // are called are best-effort; the notebook is returned either way.
            do {
                try await placeGroup(group.id, at: place, in: parent)
            } catch {
                notebookLog.error("Make Notebook made the notebook but could not place it: \(error.localizedDescription, privacy: .public)")
            }
            await retitlePages(in: group.id)
            return try notebook(group.id)
        }
    }

    /// **The role of a research group, set or cleared** — Make Notebook's
    /// in-place arm and Not a Notebook (`role: nil`). Touches nothing but the
    /// role. Refuses a group whose role has a fixed home (the Palette, a
    /// legacy craft intent, a newer build's role), a role with one, and
    /// anything but a group; then asks what Make Notebook asks (RULING-65).
    public func setResearchGroupRole(id: String, to role: ResearchRole?) async throws {
        beginStructuralVerb(); defer { endStructuralVerb() }
        try await refuseNotebookChange(at: .group(id))
        try await writeGroupRole(id: id, to: role)
    }

    /// The role written, after the refusals that need no posture.
    private func writeGroupRole(id: String, to role: ResearchRole?) async throws {
        guard let item = findResearchItem(id: id, in: manifest.research) else {
            throw ProjectStoreError.structureMissing
        }
        if item.role?.hasAFixedHome == true || role?.hasAFixedHome == true {
            throw ProjectStoreError.fileSystemError(
                "\u{201C}\(item.title)\u{201D} has a fixed role, so it stays as it is")
        }
        guard item.type == .group else {
            throw ProjectStoreError.fileSystemError("\u{201C}\(item.title)\u{201D} is not a group")
        }
        guard item.role != role else { return }
        mutateResearchItem(id: id) { $0.role = role }
        manifest.modified = Date()
        try await saveManifest()
    }

    /// RULING-65: the question a note made at `parent` asks, thrown once.
    private func refuseNotebookChange(at parent: NotebookShape.Parent) async throws {
        guard let ds = documentStore else { return }
        let refusal: ResearchTextRefusal?
        switch parent {
        case .group(let gid):
            refusal = await ds.settledResearchTextRefusal(forANewNoteIn: gid, in: self)
        case .root(let piece):
            refusal = await ds.settledResearchTextRefusal(
                forANewNoteIn: piece.map { .document($0) } ?? .shared, in: self)
        }
        if let refusal { throw ProjectStoreError.researchNotThisMacs(lockLine: refusal.lockLine) }
    }

    /// The rows beside a notebook's pages (the top level holds every scope's
    /// roots; an index into it is an index among them all).
    private func siblings(in parent: NotebookShape.Parent) -> [ResearchItem] {
        switch parent {
        case .group(let gid): return findResearchItem(id: gid, in: manifest.research)?.children ?? []
        case .root: return manifest.research
        }
    }

    /// The new notebook moved to `index` among its siblings: where its first
    /// page stood (no page stood before it, so the index has not shifted).
    private func placeGroup(_ groupId: String, at index: Int,
                            in parent: NotebookShape.Parent) async throws {
        try Self.notebookFinishingFailsForTesting?("place")
        func reorder(_ siblings: inout [ResearchItem]) -> Bool {
            guard let from = siblings.firstIndex(where: { $0.id == groupId }) else { return false }
            let group = siblings.remove(at: from)
            let at = min(index, siblings.count)
            siblings.insert(group, at: at)
            return at != from
        }
        var changed = false
        switch parent {
        case .group(let gid):
            mutateResearchItem(id: gid) { var c = $0.children ?? []; changed = reorder(&c); $0.children = c }
        case .root:
            var top = manifest.research; changed = reorder(&top); manifest.research = top
        }
        if changed {
            manifest.modified = Date()
            try await saveManifest()
        }
    }

    /// Every child still titled by its file's name, renamed `Page N` by its
    /// place. Best-effort per page: one that refuses keeps its name (logged)
    /// and the rest are still retitled.
    private func retitlePages(in groupId: String) async {
        // Pages are the photographs, numbered among themselves (D13: a
        // note in the group is not a page).
        let pages = (findResearchItem(id: groupId, in: manifest.research)?.children ?? [])
            .filter(NotebookShape.isPhotograph)
        for (index, page) in pages.enumerated() where NotebookShape.titleIsAFileName(page) {
            do {
                try Self.notebookFinishingFailsForTesting?(page.id)
                _ = try await updateResearchItem(id: page.id, title: "Page \(index + 1)")
            } catch {
                notebookLog.error("Make Notebook kept a page's name; retitling it failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func notebook(_ id: String) throws -> ResearchItem {
        guard let item = findResearchItem(id: id, in: manifest.research) else {
            throw ProjectStoreError.structureMissing
        }
        return item
    }
}

extension ProjectStore {

    /// **A page renamed inside a notebook carries its marker line** (review
    /// wave F4): `[[old]]` becomes `[[new]]` in that one notebook's
    /// `Transcription` note, through the note door Scribe's ingest uses,
    /// only when exactly one section names the old title and none the new
    /// (`TranscriptionSections.renamingSection`). Best effort: the rename
    /// stands whatever happens here, and nothing is said. A note this Mac may
    /// not change, or one that will not read, is left; Scribe then finds the
    /// page's text unrecorded and Read Again asks before replacing it.
    ///
    /// To the title the page has when the note is written, so two renames of
    /// one page close together both end at the last. Until it is carried the
    /// rename waits in `markerCarries`, where a landing reads it.
    func carryTranscriptionMarker(ofPage pageId: String, from oldTitle: String) async {
        await Self.beforeMarkerCarryForTesting?()
        guard let ds = documentStore,
              let notebook = TreeWalk.first(in: manifest.research, where: { group in
                  group.isNotebook && (group.children ?? []).contains { $0.id == pageId }
              }),
              let note = ScribeIngest.transcriptionNote(in: notebook.id, store: self) else { return }
        if await ds.settledResearchTextRefusal(itemId: note.id, in: self) != nil { return }
        await ds.settleResearchNoteEdits(itemId: note.id)
        guard let current = ScribeIngest.body(of: note, store: self),
              let newTitle = findResearchItem(id: pageId, in: manifest.research)?.title,
              let renamed = TranscriptionSections(parsing: current.text)
                .renamingSection(from: oldTitle, to: newTitle) else { return }
        // Whoever's words the note was stays so: a marker line is the
        // note's bookkeeping, not anybody's writing.
        let whose = (try? ResearchNoteRecord.read(forItem: note.id, in: url))?.writtenBy ?? .writer
        let saved = await ds.saveResearchNote(itemId: note.id, text: renamed, by: whose,
                                              expecting: current.bytes, notesOnly: true, from: self)
        if case .saved = saved { return }
        notebookLog.error("A renamed page's marker was not carried into its transcription")
    }
    /// Test-only: awaited as a renamed page's marker is about to be carried.
    static var beforeMarkerCarryForTesting: (@MainActor () async -> Void)?

    /// **`item`'s rename to `title` may move a marker line**: noted before the
    /// manifest names the new title, and given back (`markerCarried`) once the
    /// note names it too. Nil for anything but a photograph given another title.
    func markerCarryBegins(_ item: ResearchItem, to title: String?) -> MarkerCarry? {
        guard let title, title != item.title, item.type == .asset, item.kind == .image else { return nil }
        let carry = MarkerCarry(pageId: item.id, oldTitle: item.title)
        markerCarries.append(carry)
        return carry
    }

    func markerCarried(_ carry: MarkerCarry) {
        markerCarries.removeAll { $0.token == carry.token }
    }

    /// **A `Transcription` note's text as its pages are titled now** (#176 S1):
    /// every rename in `notebookId` whose marker is not carried into the file
    /// yet, applied. The manifest names a page's new title some awaits before
    /// the note does; read between the two, the page seems to have no section.
    func carryingMarkers(in text: String, ofNotebook notebookId: String) -> String {
        guard !markerCarries.isEmpty,
              let pages = findResearchItem(id: notebookId, in: manifest.research)?.children else { return text }
        return markerCarries.reduce(text) { text, carry in
            guard let page = pages.first(where: { $0.id == carry.pageId }) else { return text }
            return TranscriptionSections(parsing: text)
                .renamingSection(from: carry.oldTitle, to: page.title) ?? text
        }
    }
}

/// A page's rename on its way into its notebook's `Transcription` note.
struct MarkerCarry {
    let token = UUID()
    let pageId: String
    let oldTitle: String
}
