import AppKit
import MaughamCore
import Foundation

// MARK: - StructureItem CRUD, move, rename, duplicate, tidy

extension ProjectStore {

    /// Add a new document or group beneath a parent (or at root if `parentId` is nil).
    /// Creates the file/folder on disk and saves the manifest atomically.
    ///
    /// `bytes` is a new document's first text (`addPieceHolding`), written
    /// before the manifest names it, as Duplicate's copy is; empty for every
    /// other creation. `linkedResearchIds` rides the same manifest save. `id`
    /// is for a caller that must know the item again if this throws. `landing`
    /// holds the new document from before the binder lists it
    /// (`DocumentStore.withdrawForLanding`); whoever passes it gives it back.
    public func addStructureItem(
        parentId: String?,
        title: String,
        kind: StructureItemKind,
        holding bytes: Data = Data(),
        linkedResearchIds: [String]? = nil,
        id: String? = nil,
        landing: UUID? = nil
    ) async throws -> StructureItem {
        // 1. Resolve parent path for the new item
        let parentPath: String
        if let parentId {
            guard let parent = findItem(id: parentId, in: manifest.structure),
                  parent.type == .group else {
                throw ProjectStoreError.parentNotFound(parentId)
            }
            parentPath = parent.path ?? ""
        } else {
            parentPath = "manuscript"
        }

        // 2. Make sure the parent folder exists on disk
        let parentURL = try resolvedProjectPathToChange(parentPath, isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: parentURL.path) {
            try fm.createDirectory(at: parentURL, withIntermediateDirectories: true)
        }

        // 3. Compute filename based on existing siblings
        let siblingNames = (try? fm.contentsOfDirectory(atPath: parentURL.path)) ?? []
        let filename: String
        switch kind {
        case .document(let format):
            filename = FileNaming.nextDocumentFilename(
                title: title, extension: format.fileExtension, siblingFilenames: siblingNames)
        case .group:
            filename = FileNaming.nextGroupFolderName(
                title: title, siblingFilenames: siblingNames)
        }
        let newURL = parentURL.appendingPathComponent(filename) // local-path: FileNaming mints it from the title
        let relativePath = "\(parentPath)/\(filename)"

        // 4. Create file or folder on disk
        let isVacant = !Self.isAnythingAt(newURL)
        do {
            switch kind {
            case .document:
                try bytes.write(to: newURL, options: .withoutOverwriting) // a link already there (even a dangling one) refuses rather than being followed
            case .group:
                try fm.createDirectory(at: newURL, withIntermediateDirectories: false)
            }
        } catch {
            // A full disk can leave the first part of a file no row will name.
            if isVacant { try? fm.removeItem(at: newURL) } // raw-delete: what this call began to write a moment ago, never listed
            throw ProjectStoreError.fileSystemError(error.localizedDescription)
        }

        // 5. Build the new StructureItem. A document records THIS Mac as its
        // starter (P3c plan 2, Option A — `StructureItem.startedBy`); a group
        // holds no text of its own, so nothing asks who started it.
        let item = StructureItem(
            id: id ?? Self.newId(prefix: kind.idPrefix),
            title: title,
            type: kind.itemType,
            path: relativePath,
            children: kind.itemType == .group ? [] : nil,
            linkedResearchIds: kind.itemType == .document ? linkedResearchIds : nil,
            startedBy: kind.itemType == .document ? Self.thisMacAsAStarter : nil)

        // 6. Mutate manifest: append to parent's children or to root structure
        if let landing { documentStore?.withdrawForLanding(path: relativePath, by: landing) }
        if let parentId {
            mutateItem(id: parentId) { parent in
                var children = parent.children ?? []
                children.append(item)
                parent.children = children
            }
        } else {
            manifest.structure.append(item)
        }
        manifest.modified = Date()
        try await saveManifest()
        return item
    }

    /// Whether a file, a folder or a link, dangling ones included, is at `url`.
    static func isAnythingAt(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// Move an item to a new position. `toParentId` of nil means root. The
    /// destination index is into the children array of the new parent (or
    /// root structure if nil). Filename NN values renumber to keep contiguous
    /// 01, 02, 03 ordering within the destination parent.
    public func moveStructureItem(
        id: String, toParentId: String?, atIndex destIndex: Int
    ) async throws {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard let item = findItem(id: id, in: manifest.structure),
              item.path != nil else {
            throw ProjectStoreError.structureMissing
        }
        let oldParentId = findParentId(of: id, in: manifest.structure, parent: nil)
        let oldIndex = currentIndex(of: id, parentId: oldParentId)

        if let toParentId, item.type == .group {
            if Self.isDescendant(
                ancestorId: id,
                candidateId: toParentId,
                in: manifest.structure)
            {
                throw ProjectStoreError.cycle
            }
            if toParentId == id {
                throw ProjectStoreError.cycle
            }
        }

        if let toParentId {
            guard let parent = findItem(id: toParentId, in: manifest.structure),
                  parent.type == .group else {
                throw ProjectStoreError.parentNotFound(toParentId)
            }
            _ = parent
        }

        if oldParentId == toParentId, oldIndex == destIndex {
            return
        }

        var destSiblings = childrenOf(parentId: toParentId)
        destSiblings.removeAll(where: { $0.id == id })
        let clampedIndex = max(0, min(destIndex, destSiblings.count))
        destSiblings.insert(item, at: clampedIndex)

        let destParentPath: String
        if let toParentId {
            destParentPath = findItem(id: toParentId, in: manifest.structure)?.path ?? "manuscript"
        } else {
            destParentPath = "manuscript"
        }

        var renameSteps: [RenamePlan.Step] = []
        var newPaths: [String: String] = [:]
        for (i, sibling) in destSiblings.enumerated() {
            let newNN = String(format: "%02d", i + 1)
            let originalFilename = (sibling.path as NSString?)?.lastPathComponent ?? ""
            let slug: String
            let ext: String
            switch sibling.type {
            case .document:
                let stem = (originalFilename as NSString).deletingPathExtension
                slug = FileNaming.withoutNumber(stem)
                ext = (originalFilename as NSString).pathExtension
            case .group:
                slug = FileNaming.withoutNumber(originalFilename)
                ext = ""
            }
            let newFilename: String
            if sibling.type == .document {
                newFilename = "\(newNN)-\(slug).\(ext)"
            } else {
                newFilename = "\(newNN)-\(slug)"
            }
            let newPath = "\(destParentPath)/\(newFilename)"
            if sibling.path != newPath, let oldP = sibling.path {
                renameSteps.append(.init(
                    oldRelativePath: oldP,
                    newRelativePath: newPath))
                newPaths[sibling.id] = newPath
            }
        }

        let plan = try RenamePlan(steps: renameSteps)
        guard let documentStore else {
            throw ProjectStoreError.fileSystemError("DocumentStore not available")
        }
        try await documentStore.relocate(plan: plan)

        // The moved row as it is now, put among the rows that are there now.
        let moved = findItem(id: id, in: manifest.structure)
        removeFromStructure(id: id)
        let rows = childrenOf(parentId: toParentId) + [moved].compactMap { $0 }
        replaceChildren(parentId: toParentId, with: Self.rows(rows, inOrder: destSiblings.map(\.id)))
        takeNewPaths(newPaths, under: toParentId)
        manifest.modified = Date()
        try await saveManifest()
    }

    // MARK: - Reorder helpers

    /// **The rows that are there now, in the order a reorder chose before it
    /// waited for its files** — never the rows read before the wait. One added
    /// meanwhile (an import's) stays, after the rest; one trashed stays out.
    static func rows(_ live: [StructureItem], inOrder ids: [String]) -> [StructureItem] {
        let place = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return live.enumerated()
            .sorted { (place[$0.element.id] ?? .max, $0.offset) < (place[$1.element.id] ?? .max, $1.offset) }
            .map(\.element)
    }

    /// The rows under `parentId` whose files moved take their new paths, by id,
    /// each with what is in it. `newPaths` names those rows only: one whose
    /// file stayed may have been renamed during the wait.
    private func takeNewPaths(_ newPaths: [String: String], under parentId: String?) {
        replaceChildren(parentId: parentId, with: childrenOf(parentId: parentId).map { live in
            guard let newPath = newPaths[live.id], let oldPath = live.path else { return live }
            var row = live
            row.path = newPath
            if var children = row.children {
                Self.rewriteChildPaths(in: &children, oldPrefix: oldPath, newPrefix: newPath)
                row.children = children
            }
            return row
        })
    }

    func findParentId(
        of childId: String,
        in items: [StructureItem],
        parent: String?
    ) -> String? {
        for item in items {
            if item.id == childId { return parent }
            if let children = item.children,
               let nested = findParentId(of: childId, in: children, parent: item.id) {
                return nested
            }
        }
        return nil
    }

    func currentIndex(of id: String, parentId: String?) -> Int {
        let siblings = childrenOf(parentId: parentId)
        return siblings.firstIndex(where: { $0.id == id }) ?? 0
    }

    func childrenOf(parentId: String?) -> [StructureItem] {
        if let parentId {
            return findItem(id: parentId, in: manifest.structure)?.children ?? []
        }
        return manifest.structure
    }

    static func isDescendant(
        ancestorId: String,
        candidateId: String,
        in items: [StructureItem]
    ) -> Bool {
        guard let ancestor = TreeWalk.find(id: ancestorId, in: items) else { return false }
        return TreeWalk.contains(id: candidateId, in: ancestor.children ?? [])
    }

    func replaceChildren(
        parentId: String?,
        with newChildren: [StructureItem]
    ) {
        if let parentId {
            mutateItem(id: parentId) { parent in
                parent.children = newChildren
            }
        } else {
            manifest.structure = newChildren
        }
    }

    // MARK: - Tree helpers

    func findItem(
        id: String, in items: [StructureItem]
    ) -> StructureItem? {
        TreeWalk.find(id: id, in: items)
    }

    /// Mutate the item with the given id in place. The closure receives an
    /// inout reference and can change any field.
    func mutateItem(
        id: String,
        transform: (inout StructureItem) -> Void
    ) {
        manifest.structure = TreeWalk.mutate(id: id, in: manifest.structure) { node in
            var node = node
            transform(&node)
            return node
        }
    }

    func saveManifest() async throws {
        manifestSaveCount += 1
        // A save is a structural verb of its own: a manifest arriving across
        // its `await` is held and settled after the write, never adopted over
        // the copy being written (F7 fix round, I1).
        beginStructuralVerb(); defer { endStructuralVerb() }
        // What this save puts on disk, captured before the write so a mutation
        // landing across its `await` is not counted as settled with it (F7).
        let saving = manifest
        let data: Data
        do {
            data = try ProjectManifest.encodeForDisk(saving)
        } catch {
            throw ProjectStoreError.manifestUnwritable(error.localizedDescription)
        }

        if let documentStore {
            // Route through DocumentStore for coordinated write.
            do {
                try await documentStore.writeManifest(data)
            } catch {
                throw ProjectStoreError.manifestUnwritable(error.localizedDescription)
            }
            settledManifest = saving
            return
        }

        // Legacy direct path used during initial load before DocumentStore exists.
        //
        // **It obeys the same raise-only rule as the coordinated door** (P3b
        // fix round 1, Critical 1) — `ProjectManifest.raising`, the one
        // spelling, asked of the file it is about to replace. It matters here
        // for a narrower reason than at the door but a real one: this path runs
        // during `ProjectStore.load`, so it is what a migration saving through
        // it (`adoptLegacyCraftIntentIfNeeded`, the palette heal) writes, and a
        // manifest that iCloud brought down gated while this open was in flight
        // must not be lowered by a migration that read the file a moment
        // earlier. For every un-narrowed book `raising` hands back these exact
        // bytes, so nothing about an ordinary save moves.
        let manifestURL = url.appendingPathComponent(ProjectManifest.fileName)
        let tmpURL = manifestURL.appendingPathExtension("tmp")
        do {
            let bytes = ProjectManifest.raising(
                data, toAtLeast: ProjectManifest.schemaVersion(ofFileAt: manifestURL))
            try bytes.write(to: tmpURL, options: [.atomic])
            _ = try FileManager.default.replaceItemAt(manifestURL, withItemAt: tmpURL)
            settledManifest = saving
            // Capped at this build's own number, the coordinated door's rule
            // and for its reason (fix round 2).
            if let floor = ProjectManifest.schemaVersion(of: bytes) {
                let capped = min(floor, ProjectManifest.currentSchemaVersion)
                if manifest.schemaVersion < capped {
                    manifest.schemaVersion = capped
                }
            }
        } catch {
            throw ProjectStoreError.manifestUnwritable(error.localizedDescription)
        }
    }

    /// Rename an item: updates manifest title and moves the file or folder
    /// to a new slug while preserving the NN prefix. For groups, recursively
    /// updates child paths.
    ///
    /// **Returns the pieces whose `[[links]]` were left on the old title**
    /// (controller ruling AH): a rename by a device that may not write every
    /// linking piece renames what it may, skips the wiki-link rewrite in the
    /// pieces it may not write, and the caller SAYS which — those links now
    /// dangle, on every Mac, until somebody who may write there fixes them.
    @discardableResult
    public func renameStructureItem(
        id: String, newTitle: String
    ) async throws -> RenameOutcome {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard let item = findItem(id: id, in: manifest.structure),
              let oldPath = item.path else {
            throw ProjectStoreError.structureMissing
        }
        let oldTitle = item.title

        // Compute new slug. The number is kept from the old path.
        let oldFilename = (oldPath as NSString).lastPathComponent
        let number = FileNaming.numbered(oldFilename).map { "\($0.digits)-" } ?? ""

        let parentPath = (oldPath as NSString).deletingLastPathComponent
        // The manifest's path is synced: resolved inside the project before
        // any file call (tripwire 58), and the parent follows from it.
        let oldDocURL = try resolvedProjectPathToChange(oldPath)
        let parentURL = oldDocURL.deletingLastPathComponent()

        let fm = FileManager.default
        let siblingNames = ((try? fm.contentsOfDirectory(atPath: parentURL.path)) ?? [])
            .filter { $0 != oldFilename }  // exclude self

        let newFilename: String
        switch item.type {
        case .document:
            let ext = (oldFilename as NSString).pathExtension
            let baseSlug = Slugifier.slug(from: newTitle)
            let dedupedSlug = Self.dedupeSlug(
                base: baseSlug, ext: ext, isFolder: false,
                siblings: siblingNames)
            newFilename = "\(number)\(dedupedSlug).\(ext)"
        case .group:
            let baseSlug = Slugifier.slug(from: newTitle)
            let dedupedSlug = Self.dedupeSlug(
                base: baseSlug, ext: nil, isFolder: true,
                siblings: siblingNames)
            newFilename = "\(number)\(dedupedSlug)"
        }

        let newPath = parentPath.isEmpty ? newFilename : "\(parentPath)/\(newFilename)"
        let newURL = try resolvedProjectPathToChange(newPath)

        // Move on disk through the typed user-content mover. It runs the
        // close-before-FS-surgery discipline (close+unregister the open
        // Document at oldPath so its 750ms autosave can't re-create a phantom
        // at the pre-rename name; flush the research-note debounce) INTERNALLY
        // before the coordinated move (tripwire 14, enforce-by-construction).
        do {
            if let ds = documentStore {
                try await ds.relocateUserContent(affectedPaths: [oldPath]) {
                    try await ds.coordinatedMove(from: oldDocURL, to: newURL)
                }
            } else {
                // No DocumentStore (load-only context, e.g. a unit test): no
                // registry and no debounced research saves exist, so the
                // close+flush discipline is a provable no-op and the move is
                // safe to run directly. (TripwireGrepTests exclusion)
                try fm.moveItem(at: oldDocURL, to: newURL) // internal-move: no DocumentStore (no registry to race)
            }
        } catch {
            throw ProjectStoreError.fileSystemError(error.localizedDescription)
        }

        // Update manifest: title and path on the item, plus recursive child
        // path updates for groups (their relative locations within the group
        // are unchanged, but the absolute prefix changes).
        mutateItem(id: id) { mutable in
            mutable.title = newTitle
            mutable.path = newPath
            if mutable.type == .group, var children = mutable.children {
                Self.rewriteChildPaths(
                    in: &children, oldPrefix: oldPath, newPrefix: newPath)
                mutable.children = children
            }
        }
        manifest.modified = Date()
        try await saveManifest()

        // Wiki-link propagation: rewrite [[oldTitle]] occurrences in every
        // OTHER manuscript document body. The renamed doc is excluded from
        // the scan since its body could contain self-references in either
        // form, and the resolver's case-insensitive title match handles
        // those naturally on the next render.
        if oldTitle != newTitle, item.type == .document {
            return await propagateWikiLinkRename(
                excludeId: id, oldTitle: oldTitle, newTitle: newTitle)
        }
        return RenameOutcome(linksLeftIn: [])
    }

    /// What a rename — or a Research move — could not do (controller ruling
    /// AH; RULING-52: the verb stands, and says what it left).
    public struct RenameOutcome: Equatable {
        /// Which verb the sentence names.
        public enum Act: Equatable { case renamed, moved }

        /// Titles of the pieces (and statements) whose `[[old title]]` links
        /// were left, because this Mac may not write their text.
        public let linksLeftIn: [String]
        /// Titles of the pieces a promotion was moving to their own project
        /// just then, whose links were left (shell p4 Task 11 fix round 1, I1).
        public var linksLeftWhilePromoting: [String] = []
        /// Titles of the Research notes whose `./<old>_assets/` picture links
        /// could not be rewritten after the note was renamed or moved
        /// (`rewriteMovedNoteAssetRefs`, #148 D2): they point at a folder
        /// that is gone.
        public let assetRefsLeftIn: [String]
        public let act: Act

        public init(linksLeftIn: [String] = [], linksLeftWhilePromoting: [String] = [],
                    assetRefsLeftIn: [String] = [], act: Act = .renamed) {
            self.linksLeftIn = linksLeftIn
            self.linksLeftWhilePromoting = linksLeftWhilePromoting
            self.assetRefsLeftIn = assetRefsLeftIn
            self.act = act
        }

        /// The sentence the tree says, or nil when everything was rewritten.
        public var sentence: String? {
            let said = [linksSentence, promotingSentence, assetRefsSentence].compactMap { $0 }
            return said.isEmpty ? nil : said.joined(separator: " ")
        }

        private var linksSentence: String? {
            guard !linksLeftIn.isEmpty else { return nil }
            return "Links to the old title were left in "
                + linksLeftIn.joined(separator: ", ")
                + " — this Mac may not change their text, so those links no "
                + "longer point anywhere until someone who may fixes them."
        }

        private var promotingSentence: String? {
            guard !linksLeftWhilePromoting.isEmpty else { return nil }
            return "Links to the old title were left in "
                + linksLeftWhilePromoting.joined(separator: ", ")
                + " — it was being promoted to its own project just then."
        }

        private var assetRefsSentence: String? {
            guard !assetRefsLeftIn.isEmpty else { return nil }
            let verb = act == .renamed ? "Renamed" : "Moved"
            return "\(verb) \(Self.prose(assetRefsLeftIn)), but the picture links in "
                + (assetRefsLeftIn.count == 1 ? Self.prose(assetRefsLeftIn) : "\(assetRefsLeftIn.count) notes")
                + " could not be updated."
        }

        /// The stale picture links said on their own, for when the manifest
        /// save after the rewrite throws and its error replaces this outcome
        /// (RULING-52: what failed AND what it left). No "Renamed …, but":
        /// the verb did not land cleanly. Nil when nothing was left.
        var assetRefsAfterAFailedSave: String? {
            guard !assetRefsLeftIn.isEmpty else { return nil }
            let which = assetRefsLeftIn.count == 1
                ? Self.prose(assetRefsLeftIn)
                : "\(assetRefsLeftIn.count) notes, \(Self.prose(assetRefsLeftIn)),"
            return "The picture links in \(which) could not be updated."
        }

        /// Titles as prose: “A”; “A” and “B”; “A”, “B” and “C”.
        private static func prose(_ titles: [String]) -> String {
            let quoted = titles.map { "“\($0)”" }
            guard let last = quoted.last, quoted.count > 1 else { return quoted.first ?? "" }
            return quoted.dropLast().joined(separator: ", ") + " and " + last
        }
    }

    /// The sweep's door (C1, ruling AH): the ACTING answer for one document
    /// — never the drawn one (controller ruling I). No `DocumentStore` behind
    /// this store answers yes here; the loaded Document's own stamp is then
    /// the door (`Document.mayWriteItsText`).
    private func sweepMayWrite(docId: String, verb: Posture.Verb) async -> Bool {
        await sweepDoorAnswer(docId: docId)?.allows(verb) ?? true
    }

    /// The same acting answer, whole — nil where no `DocumentStore` stands
    /// behind this store (the loaded Document's stamp is then the door).
    private func sweepDoorAnswer(docId: String) async -> Posture? {
        guard let documentStore else { return nil }
        return await documentStore.settledPosture(forDocId: docId)
    }

    /// Thrown inside the statement dance when the loaded statement's stamp
    /// refuses its text; caught below and named.
    private struct SweepRefused: Error {}

    /// Walk every other manuscript document; if its body references
    /// `[[oldTitle]]`, rewrite to `[[newTitle]]` THROUGH THE OP LOG.
    ///
    /// The op log is the source of truth for manuscripts; the `.md` on disk is
    /// derived (hard invariant #1). So this rewrite must produce ops, not raw
    /// bytes — the same discipline as `ProjectStore+Search.swift`'s
    /// `replaceInManuscript`. A raw `String.write(to:)` here (the historical
    /// shape) corrupted manuscripts on every rename: for a CLOSED doc the `.md`
    /// diverged from its op log (the reconciler had to guess on the next load);
    /// for an OPEN doc the live `Document` re-materialized and clobbered the
    /// raw write (tripwires 14 + 20, finding 0.1).
    ///
    /// Per-doc failures (a transient load or close that throws) are logged via
    /// `projectStoreLog` and skipped — one bad doc must not abort propagation
    /// to the rest — never swallowed by a bare `try?`. The method stays
    /// non-throwing so a single I/O hiccup can't unwind the whole rename.
    @discardableResult
    func propagateWikiLinkRename(
        excludeId: String, oldTitle: String, newTitle: String
    ) async -> RenameOutcome {
        var linksLeftIn: [String] = []
        var linksLeftWhilePromoting: [String] = []
        // One rename moves more than one title. The document's own is the
        // obvious one; the other is the COMPOSED title of every statement
        // scoped to it — `ArtifactIndex.statementTitle` names a statement after
        // the document it is about (M1A), so `[[Craft Intent · Alpha]]` stops
        // resolving the moment `Alpha` becomes `Omega`.
        //
        // The manifest has ALREADY been renamed by the time this runs, so the
        // "before" title is composed with a closure answering the OLD name
        // rather than by reading the structure back.
        let composedPairs: [(old: String, new: String)] = manifest.statements
            .compactMap { statement in
                guard case .document(let docId) = statement.scope,
                      docId == excludeId else { return nil }
                return (old: ArtifactIndex.statementTitle(
                            statement, documentTitle: { _ in oldTitle }),
                        new: ArtifactIndex.statementTitle(
                            statement, documentTitle: { _ in newTitle }))
            }
        let pairs = [(old: oldTitle, new: newTitle)] + composedPairs

        for doc in Self.collectDocuments(in: manifest.structure) {
            // **The renamed document is excluded from the DOCUMENT-title pair
            // only.** Its own `[[Alpha]]` self-references are left to the
            // resolver's case-insensitive title match on the next render — an
            // argument about the document's own name, which says nothing about
            // the name of a statement about it. `[[Craft Intent · Alpha]]`
            // written in the chapter it is the intent for resolves to nothing
            // at all once the rename lands, so the composed pairs apply here
            // too. With no statements scoped to it there is nothing to rewrite
            // and the document is skipped outright rather than loaded to be
            // told so.
            let docPairs = doc.id == excludeId ? composedPairs : pairs
            if docPairs.isEmpty { continue }
            guard let path = doc.path else { continue }

            // Obtain the Document — the live registry instance if this doc is
            // open, else a transient load. The wiki link appears identically
            // in display form (it isn't an anchor), so we compute the rewrite
            // on `displayText`.
            let docURL: URL
            do { docURL = try resolvedProjectPath(path) } catch {
                projectStoreLog.error(
                    "Wiki-rename: piece path \(path, privacy: .public) refused: \(error.localizedDescription, privacy: .public)")
                continue
            }
            let openDoc = documentStore?.document(for: path)
            let isTransient = (openDoc == nil)

            // **The door, before any load** (ruling AH): a piece this Mac may
            // not write keeps its link, and is NAMED when it is known to hold
            // one — the open text, or a non-empty derived body with a match.
            // An empty derived body proves nothing either way; on a Mac that
            // may not write the piece the load would refuse anyway.
            //
            // **One refusal still loads: the yield to a piece's STARTER** (fix
            // wave, Ruling U). Such a piece's text on this Mac is her held
            // words, or words that have not arrived — an empty derived body
            // there proves nothing, and the load is what says *waiting* (M4).
            // Loading it cannot mint (this Mac did not start it, so
            // `LocalWritePermit.mayMintOpening` is false), and the write below
            // asks the door's answer again, so nothing is rewritten.
            let door = await sweepDoorAnswer(docId: doc.id)
            let mayWrite = door?.allows(.writeText) ?? true
            let yieldsToItsStarter: Bool
            if case .yieldingToItsStarter? = door?.reason {
                yieldsToItsStarter = true
            } else {
                yieldsToItsStarter = false
            }
            if !mayWrite, !yieldsToItsStarter {
                let known: String? = openDoc?.displayText
                    ?? (try? derivedCache.materialize(forDocId: doc.id, in: url))
                if let known, !known.isEmpty,
                   WikiLinkRewriter.rewriteAll(body: known, pairs: docPairs) != nil {
                    linksLeftIn.append(doc.title)
                }
                continue
            }

            let resolved: Document
            if let openDoc {
                resolved = openDoc
            } else {
                // Cheap pre-check from the op log (ADR 0018 — op log is source
                // of truth for manuscript content): skip loading a doc whose
                // derived content has no occurrence of oldTitle at all.
                // Guard on !isEmpty: an unbootstrapped doc has no op log yet
                // and materialises to ""; skipping it would silently miss the
                // rename, so we fall through to Document.load which bootstraps.
                // RULING-54 lenient, reason recorded: unreadable reads as
                // nil and falls THROUGH to Document.load below, which throws
                // loudly — never as "no occurrence", which would silently
                // skip the rename and leave a stale link.
                let preCheckBody = (try? derivedCache.materialize(
                    forDocId: doc.id, in: url)) ?? ""
                if !preCheckBody.isEmpty,
                   WikiLinkRewriter.rewriteAll(
                       body: preCheckBody, pairs: docPairs) == nil {
                    continue
                }
                do {
                    // Propagating a rename through the writer's own links is
                    // an automation of their hand, not an act of its own —
                    // `.author`, like search-and-replace (constraint 6).
                    resolved = try await DocumentStore.loadManuscript(
                        path: path, title: doc.title,
                        url: docURL,
                        actor: .author,
                        session: "wiki-rename-\(UUID().uuidString.prefix(8))",
                        presenter: documentStore?.presenter,
                        through: documentStore)
                } catch is ManuscriptBeingPromoted {
                    // Moving to its own project now: its links are left, and
                    // the rename says why (shell p4 Task 11 fix round 1, I1).
                    linksLeftWhilePromoting.append(doc.title)
                    continue
                } catch DocumentLoadError.waitingForPiece(_, _, let locked) {
                    // A piece this Mac may not open yet (its ops have not
                    // arrived — since Option A, the root's own Mac waits for a
                    // piece a collaborator started): its links cannot be
                    // rewritten here, so the rename SAYS so rather than leaving
                    // an old link silently (fix round 1, M4). A locked chapter
                    // whose words, as its pane shows them, hold no link is not
                    // named (fix wave M3); a narrowed refusal carries no words
                    // and is named.
                    if let locked, WikiLinkRewriter.rewriteAll(
                        body: locked.paragraphs.joined(separator: "\n\n"), pairs: docPairs) == nil {
                        continue
                    }
                    linksLeftIn.append(doc.title)
                    continue
                } catch {
                    projectStoreLog.error(
                        "Wiki-rename: failed to load \(path, privacy: .public) for propagation: \(error.localizedDescription, privacy: .public)")
                    continue
                }
            }

            // Rewrite on display form. nil → no occurrence; nothing to do.
            // Close a transiently-loaded doc on this early-out path too.
            guard case let (rewritten, linkEdits)? = WikiLinkRewriter.rewriteAllReporting(
                body: resolved.displayText, pairs: docPairs) else {
                if isTransient { await resolved.close() }
                continue
            }

            // The Document's own stamp — the door where no `DocumentStore`
            // stands behind this store, and the answer the load just made —
            // and the door's own answer, for the one refusal that loaded.
            guard mayWrite, resolved.mayWriteItsText else {
                linksLeftIn.append(doc.title)
                if isTransient { await resolved.close() }
                continue
            }

            // Commit through the same path normal typing uses (appends an op),
            // naming each link rewritten for the identity door.
            resolved.setFullText(rewritten, reporting: .edits(linkEdits))

            // Refresh per-doc word-count cache since the body changed. A
            // burst pending for this piece holds the text before the rewrite;
            // settled first, so it cannot land on top of this count later.
            documentStore?.settleWordCount()
            let count = WritingModeFactory.mode(for: path)
                .wordCount(rewritten)
            recordWordCount(forDocumentId: doc.id, wordCount: count)

            // Persist + tear down a transiently-loaded doc, AWAITED exactly
            // once. close() flushes the burst so the `.md` + op log are durable.
            // An already-open doc is left to its live schedulers (its editor
            // binding already reflects the new displayText) — do NOT close it.
            if isTransient { await resolved.close() }
        }

        // **Statements are `Document`s too** (M1A), so the same op-log
        // discipline applies and the same failure — a rename that leaves
        // `[[oldTitle]]` behind — is silent in exactly the same way: the link
        // stops resolving while `list_all_links` goes on reporting it (S2).
        //
        // The open/gate/transient dance is `withStatementDocument`'s rather
        // than a second copy here, because a statement's live `Document` is in
        // no `DocumentStore` registry and the loop above's `document(for:)`
        // cannot see one.
        //
        // The pre-check mirrors the manuscript loop's, with the live text
        // preferred where there is any: the pane's `Document` is fresher by up
        // to one debounce window, so deciding off the derived text alone would
        // skip a link the writer typed a moment ago.
        //
        // **Empty is not the same as nothing to do, and the manuscript loop
        // above has always known it.** A statement whose op log has not been
        // written yet derives to "" while its file holds prose — which is
        // exactly the state a freshly promoted project's intent arrives in
        // (`stagePromotedIntent` moves the `.md` and leaves `.maugham/` behind;
        // see this area's guide). So an empty preview falls through to the
        // dance anyway when the file has bytes, and `Document.load` bootstraps
        // them into ops on the way — a `stat` of the file's SIZE, never a read
        // of its content, which would be the manuscript-as-truth read tripwire
        // 20 forbids.
        for statement in manifest.statements {
            // RULING-54 lenient, reason recorded: an unreadable statement is
            // SKIPPED — never classified as empty, which is what this loop
            // acts on.
            guard let derived = try? derivedCache.displayText(
                forDocId: statement.id, in: url) else { continue }
            let liveText = openStatementDocument(id: statement.id)?.displayText
            let preview = liveText ?? derived
            if preview.isEmpty {
                guard statementFileHasBytes(statement) else { continue }
            } else if WikiLinkRewriter.rewriteAll(body: preview, pairs: pairs) == nil {
                continue
            }
            let statementTitle = ArtifactIndex.statementTitle(
                statement,
                documentTitle: { findItem(id: $0, in: manifest.structure)?.title })
            // The door (ruling AH), as for a piece: a statement this Mac may
            // not edit keeps its link, named where the preview shows one.
            if !(await sweepMayWrite(docId: statement.id, verb: .editStatement)) {
                if !preview.isEmpty { linksLeftIn.append(statementTitle) }
                continue
            }
            do {
                try await withStatementDocument(
                    statement,
                    session: "wiki-rename-\(UUID().uuidString.prefix(8))"
                ) { document in
                    // Re-read inside the dance rather than reusing `preview`:
                    // the transient arm loads the `Document` itself, and a pane
                    // can have bound while we queued on the gate.
                    if case let (rewritten, linkEdits)? = WikiLinkRewriter.rewriteAllReporting(
                        body: document.displayText, pairs: pairs) {
                        guard document.mayWriteItsText else { throw SweepRefused() }
                        document.setFullText(rewritten, reporting: .edits(linkEdits))
                    }
                }
            } catch is SweepRefused {
                linksLeftIn.append(statementTitle)
            } catch {
                projectStoreLog.error(
                    "Wiki-rename: statement \(statement.id, privacy: .public) skipped: \(error.localizedDescription, privacy: .public)")
            }
        }

        // **Research notes hold `[[…]]` too, and since 1C-c2 they are where
        // promotion PUTS them** — a promoted card writes its link into a
        // research note and never into a manuscript, so a rename left exactly
        // the links the writer had just made pointing nowhere. `list_all_links`
        // and `find_references` have scanned note bodies since the same slice,
        // which is what makes the omission the S2 shape: a graph the tools
        // describe and the file contradicts.
        //
        // A note is NOT op-logged (no `¶id` anchors, no second representation),
        // so the rewrite is a whole-file write (the note door's) rather than
        // an op. The flush first means the bodies read below hold every
        // queued edit.
        try? await documentStore?.flushPendingSave()
        // Chapters whose research this Mac may not change (RULING-65) whose
        // notes held a renamed link: said once each after the sweep, never
        // once per note, and the door is not asked for them.
        var researchLeftIn: [ResearchTextRefusal] = []
        for item in TreeWalk.collect(in: manifest.research,
                                     where: { $0.kind == .document && $0.isTheWritersText }) {
            guard let path = item.path else { continue }
            // Only a note or a palette card inside a research root is
            // Research text: a synced manifest's `.document` naming the
            // manuscript or a `.maugham/` file is never read or written here.
            guard ResearchTextRole.of(item, structure: manifest.structure, research: manifest.research) != nil else {
                projectStoreLog.error(
                    "Wiki-rename: \(path, privacy: .public) is not inside a research root, skipped")
                continue
            }
            let noteURL: URL
            do { noteURL = try resolvedProjectPathToChange(path) } catch {
                projectStoreLog.error(
                    "Wiki-rename: research note \(path, privacy: .public) refused: \(error.localizedDescription, privacy: .public)")
                continue
            }
            // Read-modify-write, compare-and-swap (#154 R5): the door writes
            // only over the bytes read here, and a note changed between this
            // read and the door's is read and renamed again, once; a second
            // change is this loop's per-item failure, logged and skipped.
            var rewrite: (text: String, read: ResearchNoteExpectation)?
            // Asked before the read, so the read still reaches the door with
            // no await between.
            let refused = await documentStore?.settledResearchTextRefusal(itemId: item.id, in: self)
            for attempt in 1...2 {
                // An edit typed during this loop's earlier awaits is saved
                // before the read, which reaches the door with no await between.
                await documentStore?.settleResearchNoteEdits(itemId: item.id)
                rewrite = Self.wikiRenameRead(noteURL, path: path, pairs: pairs)
                guard let found = rewrite, let ds = documentStore else { break }
                if let refused {
                    if !researchLeftIn.contains(refused) { researchLeftIn.append(refused) }
                    break
                }
                // A note or a palette card goes through the note door: what
                // it held is kept as a version, and an editor open on it
                // reloads rather than typing over the rewrite. Not saved is
                // this loop's per-item failure — logged (the door says why,
                // or names nothing to say), and the sweep goes on.
                switch await ds.saveResearchNote(itemId: item.id, text: found.text,
                                                 expecting: found.read, from: self) {
                case .saved:
                    break
                case .notSaved, .notSavedSilently:
                    projectStoreLog.error(
                        "Wiki-rename: research note \(path, privacy: .public) not saved, skipped")
                case .changedSinceTheCallerRead:
                    if attempt == 1 { continue }
                    projectStoreLog.error(
                        "Wiki-rename: research note \(path, privacy: .public) changed twice while it was being renamed, skipped")
                }
                break
            }
            guard let rewritten = rewrite?.text, documentStore == nil else { continue }
            // No DocumentStore: the one no-door writer. Never given one (a
            // load-only context such as a unit test): no presenter, no
            // debounced save to race and no door. Given one and lost it
            // (teardown): it refuses, and the throw is logged.
            do {
                try writeResearchTextWithoutDoor(rewritten, toPath: path, kind: .noteText)
            } catch {
                projectStoreLog.error(
                    "Wiki-rename: research note \(path, privacy: .public) skipped: \(error.localizedDescription, privacy: .public)")
            }
        }
        for refusal in researchLeftIn {
            MaughamEvent.postNotice(
                "The links in \u{201C}\(refusal.chapter)\u{201D}\u{2019}s research weren\u{2019}t updated: \(refusal.reason).",
                projectURL: url)
        }
        return RenameOutcome(linksLeftIn: linksLeftIn,
                             linksLeftWhilePromoting: linksLeftWhilePromoting)
    }

    /// **What the rename sweep reads of one note**: its text with `pairs`
    /// renamed, and the expectation of the bytes it was made from (the
    /// door's compare-and-swap, #154 R5); nil when there is nothing to write.
    /// Absent and unreadable are not the same answer, and a bare `try?`
    /// cannot tell them apart. No file is a note with no body: nothing to
    /// rewrite, nothing to say (the link-append makes the opposite choice,
    /// `PromotionPerformer.readBody`: a destination with no file is refused,
    /// because appending to nothing would write the link alone). A file that
    /// exists and will not read is manifest/disk drift or an iCloud
    /// materialise we lost a race with: the writer's link is left on the old
    /// title, skipped like any other per-item failure here, and logged.
    private static func wikiRenameRead(_ noteURL: URL, path: String,
                                       pairs: [(old: String, new: String)])
        -> (text: String, read: ResearchNoteExpectation)? {
        guard FileManager.default.fileExists(atPath: noteURL.path) else { return nil }
        guard let data = try? Data(contentsOf: noteURL),  // adr-0018-ok: a research note is not manuscript — no op log, no second representation to drift from
              let body = String(data: data, encoding: .utf8) else {
            projectStoreLog.error(
                "Wiki-rename: research note \(path, privacy: .public) unreadable, skipped")
            return nil
        }
        guard let rewritten = WikiLinkRewriter.rewriteAll(body: body, pairs: pairs) else { return nil }
        return (rewritten, .of(data))
    }

    /// Whether a statement's file holds any bytes at all — a `stat`, never a
    /// read. The pre-check above uses it to tell "this statement has no prose"
    /// apart from "this statement's prose has not reached its op log yet";
    /// reading the file to answer that would be the manuscript-as-truth read
    /// ADR 0018 forbids, and the content still arrives the sanctioned way,
    /// through `Document.load`'s bootstrap inside the dance.
    ///
    /// **Internal, not private, because `rollbackUnusedStatement` asks the same
    /// question with the opposite polarity** (issue #35). Two `stat`s of one
    /// path, one saying "bootstrap it" and one saying "this is not an unused
    /// mint", are one rule that RULING-8 says must not be able to disagree.
    func statementFileHasBytes(_ statement: Statement) -> Bool {
        guard let path = try? resolvedProjectPath(statement.path).path else { return false }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return ((attributes?[.size] as? Int) ?? 0) > 0
    }

    /// Static slug-deduper used by rename (since we already know NN).
    /// Mirrors FileNaming's collision logic but without computing a new NN.
    static func dedupeSlug(
        base: String, ext: String?, isFolder: Bool, siblings: [String]
    ) -> String {
        let regex = try? NSRegularExpression(pattern: #"^\d{2,9}-(.+?)(\.[^.]+)?$"#)
        var existing = Set<String>()
        for name in siblings {
            let r = NSRange(name.startIndex..., in: name)
            guard let regex,
                  let m = regex.firstMatch(in: name, range: r),
                  let slugRange = Range(m.range(at: 1), in: name) else { continue }
            let extPart = m.range(at: 2).location != NSNotFound
                ? Range(m.range(at: 2), in: name).map { String(name[$0]) }
                : nil
            if isFolder {
                if extPart == nil { existing.insert(String(name[slugRange])) }
            } else if let ext, extPart == ".\(ext)" {
                existing.insert(String(name[slugRange]))
            }
        }
        return dedupedName(base) { existing.contains($0) }
    }

    /// Rewrites the path prefix of every child item recursively.
    /// Thin forwarder to `TreeWalk.rewritePaths` (the reconciled prefix rule).
    static func rewriteChildPaths(
        in children: inout [StructureItem],
        oldPrefix: String,
        newPrefix: String
    ) {
        children = TreeWalk.rewritePaths(
            in: children, replacingPrefix: oldPrefix, with: newPrefix,
            path: { $0.path }, setPath: { $0.path = $1 })
    }

    /// Duplicate a structure item. For a document, copies the file and
    /// produces a sibling with title "Copy of <original>". For a group,
    /// recursively copies the folder and all descendants with fresh ids.
    public func duplicateStructureItem(
        id: String
    ) async throws -> StructureItem {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard let source = findItem(id: id, in: manifest.structure),
              let sourcePath = source.path else {
            throw ProjectStoreError.structureMissing
        }
        guard let documentStore else {
            throw ProjectStoreError.fileSystemError("DocumentStore not available")
        }

        let parentId = findParentId(of: id, in: manifest.structure, parent: nil)
        let parentPath: String
        if let parentId {
            parentPath = findItem(id: parentId, in: manifest.structure)?.path
                ?? "manuscript"
        } else {
            parentPath = "manuscript"
        }
        let newTitle = "Copy of " + source.title

        let parentURL = try resolvedProjectPath(parentPath, isDirectory: true)
        let siblingNames = (try? FileManager.default
            .contentsOfDirectory(atPath: parentURL.path)) ?? []
        let newFilename: String
        switch source.type {
        case .document:
            let ext = (sourcePath as NSString).pathExtension
            newFilename = FileNaming.nextDocumentFilename(
                title: newTitle, extension: ext, siblingFilenames: siblingNames)
        case .group:
            newFilename = FileNaming.nextGroupFolderName(
                title: newTitle, siblingFilenames: siblingNames)
        }
        let newPath = "\(parentPath)/\(newFilename)"
        let sourceFullURL = try resolvedProjectPath(sourcePath)
        let newFullURL = try resolvedProjectPathToChange(newPath)

        try await documentStore.executeCopy(from: sourceFullURL, to: newFullURL)

        let copy = duplicatedItemTree(
            from: source,
            newTitle: newTitle,
            newPath: newPath,
            newPrefixForChildren: newPath,
            startedBy: Self.thisMacAsAStarter)

        let sourceIndex = currentIndex(of: id, parentId: parentId)
        var siblings = childrenOf(parentId: parentId)
        siblings.insert(copy, at: sourceIndex + 1)
        replaceChildren(parentId: parentId, with: siblings)

        manifest.modified = Date()
        try await saveManifest()
        await mintOpenings(of: copy)
        return copy
    }

    /// **A new piece holding `text`** (handwritten pages plan 3, D7: a
    /// notebook's checked pages placed as a new chapter or story), made by
    /// Duplicate's route: the bytes are written first, the row records this
    /// Mac as its starter, the manifest is saved, then `mintOpenings` loads it
    /// once through `Document.load`, whose bootstrap puts the words in the op
    /// log as the author's on this Mac. No manuscript writer is added
    /// (tripwire 52): the load is the one door, as for a copy.
    ///
    /// A binder book's piece goes at the end of the manuscript; a Collection's
    /// is a new piece in `format`. A project with one document (a screenplay)
    /// takes none, and a binder book's pieces are all in its own format.
    /// Linked to `researchId` in the same manifest save. Asks no posture: the
    /// caller asks `.startAPiece` first (`StartAPieceDoor`).
    ///
    /// The mint is best-effort, as a copy's is: if the load refuses, the
    /// words are in the `.md`, the row names this Mac as starter, and the
    /// piece's first open here mints them exactly as `mintOpenings` would.
    ///
    /// **With a `landing` it is not** (import): the piece is made whole, its
    /// words read back from its op log, or it is taken back and this throws.
    /// Until then nobody else opens it (`DocumentStore.withdrawForLanding`).
    /// `id` is for a caller that must know what was the piece's if this throws.
    func addPieceHolding(_ text: String, title: String, format: DocumentFormat = .markdown,
                         linkedTo researchId: String?, id: String? = nil, landing: NewPieceLanding? = nil) async throws -> StructureItem {
        let id = id ?? Self.newId(prefix: "doc")
        // Once it is taken back too: an editor let in before then would hold it.
        defer { if let landing { documentStore?.landingIsOver(landing.hold) } }
        let item: StructureItem
        do {
            item = try await makePiece(id, holding: text, title: title, format: format, linkedTo: researchId, landing: landing?.hold)
        } catch {
            // In the binder already where only the manifest could not be saved.
            guard landing != nil, let item = findItem(id: id, in: manifest.structure) else { throw error }
            throw await takeBackNewPiece(item, isSaved: false, landing: landing?.hold, because: error)
        }
        guard let landing else {
            await mintOpenings(of: item)
            return item
        }
        do { try await openNewPiece(item, holding: text, landing) } catch {
            throw await takeBackNewPiece(item, isSaved: true, landing: landing.hold, because: error)
        }
        return item
    }

    private func makePiece(_ id: String, holding text: String, title: String, format: DocumentFormat,
                           linkedTo researchId: String?, landing: UUID?) async throws -> StructureItem {
        let bytes = Data(text.utf8)
        let links = researchId.map { [$0] }
        if manifest.type.holdsPieces {
            return try await addLoosePiece(title: title, format: format,
                                           holding: bytes, linkedResearchIds: links, id: id, landing: landing)
        } else if !manifest.type.primaryFormat.isScreenplay {
            return try await addStructureItem(parentId: nil, title: title,
                                              kind: .document(manifest.type.primaryFormat),
                                              holding: bytes, linkedResearchIds: links, id: id, landing: landing)
        } else {
            throw ProjectStoreError.fileSystemError(Self.oneDocumentTakesNoNewPiece)
        }
    }

    /// `openNewPiece` for the piece a new project was made with, which is in the
    /// binder already: its landing holds it from here.
    func openFirstPiece(_ item: StructureItem, holding text: String, _ landing: NewPieceLanding) async throws {
        if let path = item.path { documentStore?.withdrawForLanding(path: path, by: landing.hold) }
        defer { documentStore?.landingIsOver(landing.hold) }
        try await openNewPiece(item, holding: text, landing)
    }

    /// **The first opening of a piece whose file holds `text`**, for a caller
    /// that must know its words landed: `landing.text` may change them first,
    /// the load puts them in the op log, `landing.whileOpen` has the open
    /// document, and once closed what the log derives is compared with them.
    /// Throws where any of it fails, leaving the piece as it then is.
    func openNewPiece(_ item: StructureItem, holding text: String, _ landing: NewPieceLanding) async throws {
        guard let documentStore, let path = item.path else {
            throw ProjectStoreError.fileSystemError("DocumentStore not available")
        }
        let words = try await landing.text(item)
        if words != text { try await documentStore.performFileSave(path: path, text: words) }
        let document = try await loadNewPiece(item, at: path, landing: landing.hold)
        guard document.displayText.utf8.elementsEqual(words.utf8) else {
            await document.close()
            throw ProjectStoreError.fileSystemError(Self.newPieceReadsOtherwise)
        }
        await landing.whileOpen(document)
        await renderNewPiece(document, at: path)
        let kept = try derivedCache.displayText(forDocId: item.id, in: url)
        guard kept.utf8.elementsEqual(words.utf8) else {
            throw ProjectStoreError.fileSystemError(Self.newPieceReadsOtherwise)
        }
    }

    private static let newPieceReadsOtherwise = "Its text was not kept as it was written."

    /// A new piece that did not land leaves the binder, its file for the
    /// project's Trash; ⌘⌥Z is not armed, for the writer deleted nothing.
    /// Answers `error`, saying what is left where anything is. `isSaved` is
    /// whether the manifest on disk names the piece.
    private func takeBackNewPiece(_ item: StructureItem, isSaved: Bool, landing: UUID?, because error: Error) async -> Error {
        beginStructuralVerb(); defer { endStructuralVerb() }
        let armed = lastDeletion
        defer { lastDeletion = armed }
        var left = ""
        do { try await deleteStructureItem(id: item.id, landing: landing) } catch {
            projectStoreLog.error(
                "The new piece \(item.id, privacy: .public) was not taken back whole: \(error.localizedDescription, privacy: .public)")
            if findItem(id: item.id, in: manifest.structure) != nil {
                if isSaved {
                    left = "What there is of it is still in the project."
                } else {
                    // No manifest on disk names it, so only this Mac's copy has to go.
                    removeFromStructure(id: item.id)
                    if let file = try? resolvedProjectPathToChange(item.path ?? "") {
                        try? FileManager.default.removeItem(at: file) // raw-delete: the new piece's file this verb just wrote, closed by the trash that failed
                    }
                }
            } else if isSaved {
                left = "Its file is in the project’s Trash, but the project may still list it when it is next opened."
            }
        }
        return NewPieceNotLanded(reason: left.isEmpty
            ? error.localizedDescription : Self.saveFailure(error.localizedDescription, thenSaying: left), isStillThere: !left.isEmpty)
    }

    static let oneDocumentTakesNoNewPiece = "This project has one document, so it takes no new piece."

    /// **A creation that yields a piece WITH content mints its opening here,
    /// on the starter's Mac** (controller Ruling L (a), P3c plan 2 Task 4 fix
    /// round 1).
    ///
    /// The starter rule lets only the Mac that started a piece mint its
    /// opening. A copy is started here and arrives with its source's words in
    /// its `.md` — and a copy nobody on this Mac opens (a group's children,
    /// a duplicate made from Plan, a Mac that quits first) would otherwise
    /// wait on every other Mac for an opening that is never coming. So each
    /// document in the copy is loaded once, through the ONE minting door
    /// (`Document.load`, which runs `Bootstrap` and nothing else does), and
    /// closed. The manifest recording this Mac as starter is already on disk,
    /// so the load mints as that starter. An EMPTY piece mints nothing — the
    /// load's `needsBootstrap` is false — and loads on every Mac as before.
    ///
    /// Best-effort, in the direction that keeps the copy: the manifest and the
    /// copied `.md` are already written, so a load that refuses is logged and
    /// the copy stays, openable exactly as it was before this rule.
    func mintOpenings(of item: StructureItem) async {
        let documents = TreeWalk.collect(in: [item]) {
            $0.type == .document && $0.pieceKind != .reference
        }
        for document in documents {
            guard let path = document.path else { continue }
            do {
                await renderNewPiece(try await loadNewPiece(document, at: path), at: path)
            } catch {
                projectStoreLog.error(
                    "Creation: the opening of \(path, privacy: .public) was not minted: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func loadNewPiece(_ item: StructureItem, at path: String, landing: UUID? = nil) async throws -> Document {
        try await DocumentStore.loadManuscript(
            path: path, title: item.title,
            url: try resolvedProjectPath(path),
            actor: .author,
            session: "created-\(UUID().uuidString.prefix(8))",
            presenter: documentStore?.presenter,
            landing: landing,
            through: documentStore)
    }

    /// The bootstrap writes an anchored `.md` for the op log to join on; the
    /// render the book keeps on disk is the clean one (ADR 0019), written here
    /// exactly as a restore writes its first render (`renderRestoredPiece`).
    private func renderNewPiece(_ document: Document, at path: String) async {
        do { try await document.performAutosave() } catch {
            projectStoreLog.error(
                "Creation: the render of \(path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
        await document.close()
    }

    /// Recursively rebuild a StructureItem tree with fresh ids and rewritten
    /// paths. The top-level copy gets `newTitle` and `newPath`; descendants
    /// keep their titles and have their paths rewritten via `newPrefixForChildren`.
    ///
    /// **A copy is a new piece, started on this Mac** (P3c plan 2, Option A):
    /// every document in it records `startedBy` — never the source's, which
    /// names whoever started the ORIGINAL and would have that Mac mint an
    /// opening it has never seen. A group records none, as in
    /// `addStructureItem`.
    func duplicatedItemTree(
        from source: StructureItem,
        newTitle: String,
        newPath: String,
        newPrefixForChildren: String,
        startedBy: String
    ) -> StructureItem {
        var copy = source
        copy.id = Self.newDuplicateId(prefix: source.type == .group ? "grp" : "doc")
        copy.title = newTitle
        copy.path = newPath
        copy.startedBy = source.type == .document ? startedBy : nil
        if let children = source.children {
            var copiedChildren: [StructureItem] = []
            for child in children {
                guard let childPath = child.path else { continue }
                let childRelativeFromOldParent = childPath.dropFirst(
                    (source.path?.count ?? 0) + 1)
                let childNewPath = "\(newPrefixForChildren)/\(childRelativeFromOldParent)"
                copiedChildren.append(duplicatedItemTree(
                    from: child,
                    newTitle: child.title,
                    newPath: childNewPath,
                    newPrefixForChildren: childNewPath,
                    startedBy: startedBy))
            }
            copy.children = copiedChildren
        }
        return copy
    }

    /// **Who a piece made on this Mac records as its starter** (P3c plan 2,
    /// Option A, ruling OA-1): this Mac's AUTHOR device id, through the same
    /// identity seam the load asks (`Document.loadIdentities`), so the piece a
    /// creation records and the Mac the load recognises as its starter are
    /// one answer. Asked by every creation site and by nothing else — a
    /// rename, a move, a tidy and a trash restore carry the field as it is.
    static var thisMacAsAStarter: String {
        Document.loadIdentities.author.deviceId
    }

    static func newDuplicateId(prefix: String) -> String {
        let suffix = UUID().uuidString.prefix(8).lowercased()
        return "\(prefix)-\(suffix)"
    }

    /// Compact NN sequence gaps within a parent's children (or root if nil).
    /// Idempotent: running on an already-contiguous group is a no-op. A
    /// Collection's pieces are numbered by their folders, so there it is their
    /// folders that are renumbered, as a reorder does (#150: their files were
    /// planned into `manuscript/`).
    public func tidyFilenames(parentId: String?) async throws {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard let documentStore else {
            throw ProjectStoreError.fileSystemError("DocumentStore not available")
        }

        if parentId == nil, manifest.type.holdsPieces {
            try await renumberPieceFolders(inOrder: manifest.structure)
            return
        }

        let siblings = childrenOf(parentId: parentId)
        let parentPath: String
        if let parentId {
            parentPath = findItem(id: parentId, in: manifest.structure)?.path
                ?? "manuscript"
        } else {
            parentPath = "manuscript"
        }

        var renameSteps: [RenamePlan.Step] = []
        var newPaths: [String: String] = [:]
        for (i, sibling) in siblings.enumerated() {
            guard let oldP = sibling.path else { continue }
            let stem = FileNaming.withoutNumber((oldP as NSString).lastPathComponent)
            let newPath = "\(parentPath)/\(String(format: "%02d", i + 1))-\(stem)"
            guard oldP != newPath else { continue }
            renameSteps.append(.init(oldRelativePath: oldP, newRelativePath: newPath))
            newPaths[sibling.id] = newPath
        }

        let plan = try RenamePlan(steps: renameSteps)
        try await documentStore.relocate(plan: plan)
        takeNewPaths(newPaths, under: parentId)
        manifest.modified = Date()
        try await saveManifest()
    }

    /// Walk the structure tree post-order, calling tidyFilenames at every
    /// group level. Single batched manifest save at the end.
    public func tidyAllFilenames() async throws {
        var groupIds: [String?] = []
        Self.collectGroupIds(in: manifest.structure, into: &groupIds)
        groupIds.append(nil)  // root last

        for parentId in groupIds {
            try await tidyFilenames(parentId: parentId)
        }
    }

    /// Link a research item to a manuscript document. Idempotent.
    public func linkResearch(
        researchId: String, toDocumentId documentId: String
    ) async throws {
        var changed = false
        Self.applyLinkMutation(
            documentId: documentId,
            in: &manifest.structure
        ) { item in
            var ids = item.linkedResearchIds ?? []
            if !ids.contains(researchId) {
                ids.append(researchId)
                item.linkedResearchIds = ids
                changed = true
            }
        }
        if changed {
            manifest.modified = Date()
            try await saveManifest()
        }
    }

    /// **Several research items' links, edited in one manifest save** (shell
    /// p5 Task 4a fix round 1, M7): each of `ids` is unlinked from every
    /// piece in `from`, then linked to `to` — a move between chapters is one
    /// write, never an unlink that saved and a link that did not. Idempotent.
    public func relinkResearch(ids: [String], from: [String], to: String?) async throws {
        var structure = manifest.structure
        var changed = false
        for documentId in from {
            Self.applyLinkMutation(documentId: documentId, in: &structure) { item in
                guard var links = item.linkedResearchIds else { return }
                let before = links.count
                links.removeAll { ids.contains($0) }
                if links.count != before {
                    item.linkedResearchIds = links.isEmpty ? nil : links
                    changed = true
                }
            }
        }
        if let to {
            Self.applyLinkMutation(documentId: to, in: &structure) { item in
                var links = item.linkedResearchIds ?? []
                for id in ids where !links.contains(id) {
                    links.append(id)
                    changed = true
                }
                item.linkedResearchIds = links.isEmpty ? nil : links
            }
        }
        guard changed else { return }
        manifest.structure = structure
        manifest.modified = Date()
        try await saveManifest()
    }

    /// Remove a research link. Idempotent.
    public func unlinkResearch(
        researchId: String, fromDocumentId documentId: String
    ) async throws {
        var changed = false
        Self.applyLinkMutation(
            documentId: documentId,
            in: &manifest.structure
        ) { item in
            if var ids = item.linkedResearchIds, let idx = ids.firstIndex(of: researchId) {
                ids.remove(at: idx)
                item.linkedResearchIds = ids.isEmpty ? nil : ids
                changed = true
            }
        }
        if changed {
            manifest.modified = Date()
            try await saveManifest()
        }
    }

    /// IDs of research items linked to the given document.
    public func linkedResearchIds(forDocumentId documentId: String) -> [String] {
        Self.findItemLinks(documentId: documentId, in: manifest.structure) ?? []
    }

    /// Resolve a research-id list to actual ResearchItems, skipping orphans.
    public func resolveResearchLinks(_ ids: [String]) -> [ResearchItem] {
        ids.compactMap { id in findResearchItem(id: id, in: manifest.research) }
    }

    static func applyLinkMutation(
        documentId: String,
        in items: inout [StructureItem],
        transform: (inout StructureItem) -> Void
    ) {
        items = TreeWalk.mutate(id: documentId, in: items) { node in
            var node = node
            transform(&node)
            return node
        }
    }

    nonisolated static func findItemLinks(
        documentId: String, in items: [StructureItem]
    ) -> [String]? {
        TreeWalk.find(id: documentId, in: items).map { $0.linkedResearchIds ?? [] }
    }

    /// NOT a clean `TreeWalk.collectIds` fit: filters to `.group` AND emits
    /// POST-order (deepest groups first) — `tidyAllFilenames` depends on that
    /// ordering. Left hand-rolled deliberately.
    static func collectGroupIds(
        in items: [StructureItem],
        into result: inout [String?]
    ) {
        for item in items where item.type == .group {
            if let children = item.children {
                collectGroupIds(in: children, into: &result)
            }
            result.append(item.id)
        }
    }

    /// Move the item's file or folder into the project's .trash/ folder and
    /// remove its manifest entry. The original file is recoverable via
    /// restoreLastDeletion() or restoreTrashEntry(id:) within 30 days.
    /// `landing` is for the landing that takes its own new piece back.
    public func deleteStructureItem(id: String, landing: UUID? = nil) async throws {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard let item = findItem(id: id, in: manifest.structure) else {
            throw ProjectStoreError.structureMissing
        }
        let path = item.path ?? ""
        let parentId = findParentId(of: id, in: manifest.structure, parent: nil)
        let index = currentIndex(of: id, parentId: parentId)
        let metadata = try JSONEncoder().encode(item)

        // Trash through the typed user-content mover. It closes+unregisters the
        // open Document and flushes the research-note debounce INTERNALLY before
        // the move, so the 750ms autosave can't re-create a phantom alongside
        // the trashed copy (tripwire 14, enforce-by-construction). With no
        // DocumentStore (load-only context) the discipline is a provable no-op,
        // so the trash move runs directly via the TrashStore.
        let entry: TrashEntry
        if let ds = documentStore {
            entry = try await ds.trash(
                relativePath: path,
                using: trashStore,
                itemMetadata: metadata,
                originalParentId: parentId,
                originalIndex: index,
                displayTitle: item.title,
                subject: .manuscriptItem,
                landing: landing)
        } else {
            entry = try await trashStore.moveToTrash( // internal-move: no DocumentStore (no registry to race)
                fileRelativePath: path,
                itemMetadata: metadata,
                originalParentId: parentId,
                originalIndex: index,
                displayTitle: item.title,
                subject: .manuscriptItem,
                trashedBy: await DocumentStore.trashedByLabel(in: url))
        }

        removeFromStructure(id: id)
        manifest.modified = Date()
        // Armed before the save (#154 R1): a save that fails still leaves ⌘⌥Z.
        armDeletion(trashIds: [entry.id], label: item.title)
        try await saveManifestAfterDeleting(trashed: [item.title])
        trashEntries = (try? await trashStore.list()) ?? trashEntries
    }

    /// Wrap NSWorkspace.recycle's callback API in async/await.
    func recycleURLs(_ urls: [URL]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.recycle(urls) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    func removeFromStructure(id: String) {
        manifest.structure = TreeWalk.remove(id: id, in: manifest.structure)
    }
}

/// What a caller that must know a new piece landed does with it
/// (`ProjectStore.openNewPiece`).
struct NewPieceLanding {
    /// What holds the piece's path until the landing is over
    /// (`DocumentStore.withdrawForLanding`).
    let hold = UUID()
    /// The words it opens with, asked once it has an id and a path: a figure in
    /// them is made with both.
    let text: @MainActor (StructureItem) async throws -> String
    /// While it is open for the first time, its words in the op log.
    let whileOpen: @MainActor (Document) async -> Void
}

/// A new piece did not land and was taken back, as far as `reason` says.
struct NewPieceNotLanded: LocalizedError {
    let reason: String
    /// The project has it, or may list it again: another would be a second.
    let isStillThere: Bool
    var errorDescription: String? { reason }
}

// MARK: - StructureItemKind helpers

private extension StructureItemKind {
    var itemType: StructureItem.ItemType {
        switch self {
        case .document: return .document
        case .group: return .group
        }
    }

    var idPrefix: String {
        switch self {
        case .document: return "doc"
        case .group: return "grp"
        }
    }
}
