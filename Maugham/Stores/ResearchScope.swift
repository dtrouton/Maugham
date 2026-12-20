import Foundation
import MaughamCore

/// Where a new research item lands (typed cross-area seam, ADR 0010 pattern).
/// `.document` routes by project type — collection loose piece → the piece's
/// research/ folder (containment: travels on promotion, ADR-free portability);
/// novel chapter → shared research + `linkedResearchIds`; single-doc types →
/// shared research (derivation already surfaces everything as the document's).
/// Spec: docs/superpowers/specs/2026-07-07-scoped-research-design.md
public enum ResearchScope: Equatable {
    case shared
    case document(String)
}

extension ProjectStore {

    /// How `.document(id)` routes for this project. Throws on ids that are
    /// not valid targets (unknown, groups, collection reference pieces) —
    /// never falls back to `.shared` silently.
    enum ResearchRouting: Equatable {
        case pieceFolder(pieceId: String)
        case sharedPlusLink(documentId: String)
        case sharedOnly
    }

    func researchRouting(forDocumentId docId: String) throws -> ResearchRouting {
        guard let item = TreeWalk.collect(
            in: manifest.structure, where: { $0.id == docId }).first else {
            throw ProjectStoreError.fileSystemError(
                "Unknown research target document: \(docId)")
        }
        return try researchRouting(for: item)
    }

    /// The routing rule itself, over an item the caller already has.
    ///
    /// **Split out so `researchScopeTargets` stops being quadratic.** That
    /// function collects every `.document` and then asked `isResearchScopeTarget`
    /// per id, and each of those re-ran `TreeWalk.collect` over the whole
    /// structure to find the item it had just been handed — one walk became N.
    /// It went unnoticed while the only caller was a picker opened by hand;
    /// 1C-c2a put it on the window's body path, which is what made it worth
    /// fixing. The by-id spelling above is unchanged and is still what every
    /// other caller uses.
    func researchRouting(for item: StructureItem) throws -> ResearchRouting {
        try Self.researchRouting(for: item, projectType: manifest.type)
    }

    /// The pure core of the routing decision, `projectType` passed as a value
    /// rather than read off `self.manifest`. Extracted (not restated) so
    /// `TreeSectionDerivation` — stage-2a Task 3's store-free binder tree
    /// layer — can ask the same question a per-piece research fold needs
    /// without a `ProjectStore`. The instance method above remains
    /// production's only entry point for a caller that already has a store.
    nonisolated static func researchRouting(
        for item: StructureItem, projectType: ProjectType
    ) throws -> ResearchRouting {
        let docId = item.id
        guard item.type == .document else {
            throw ProjectStoreError.fileSystemError(
                "Research target must be a document, not a group: \(docId)")
        }
        switch projectType {
        case .collection:
            guard item.pieceKind == .loose else {
                throw ProjectStoreError.fileSystemError(
                    "Referenced pieces keep research in their own project: \(docId)")
            }
            return .pieceFolder(pieceId: docId)
        case .novel:
            return .sharedPlusLink(documentId: docId)
        case .shortStory, .screenplay:
            return .sharedOnly
        case .unknown:
            throw ProjectStoreError.fileSystemError(
                "Cannot scope research in a project of unknown type")
        }
    }

    /// True when `docId` is a valid `.document` research-scope target.
    public func isResearchScopeTarget(_ docId: String) -> Bool {
        (try? researchRouting(forDocumentId: docId)) != nil
    }

    /// All valid `.document` scope targets (drives the promote-target picker,
    /// and since 1C-c2a both of the canvas's piece pickers).
    ///
    /// Tests each collected item directly rather than re-walking the structure
    /// by its id — see `researchRouting(for:)`.
    public func researchScopeTargets() -> [StructureItem] {
        TreeWalk.collect(in: manifest.structure, where: { $0.type == .document })
            .filter { (try? researchRouting(for: $0)) != nil }
    }

    // MARK: - Scoped creation

    private func route(
        _ scope: ResearchScope,
        shared: () async throws -> ResearchItem,
        piece: (String) async throws -> ResearchItem
    ) async throws -> ResearchItem {
        switch scope {
        case .shared:
            return try await shared()
        case .document(let docId):
            switch try researchRouting(forDocumentId: docId) {
            case .pieceFolder(let pieceId):
                return try await piece(pieceId)
            case .sharedPlusLink(let documentId):
                let item = try await shared()
                try await linkResearch(researchId: item.id, toDocumentId: documentId)
                return item
            case .sharedOnly:
                return try await shared()
            }
        }
    }

    @discardableResult
    public func createResearchNote(
        scope: ResearchScope, title: String = "Untitled Note"
    ) async throws -> ResearchItem {
        try await route(scope,
            shared: { try await addResearchTextNote(parentId: nil, title: title) },
            piece: { try await addPieceResearchNote(pieceId: $0, title: title) })
    }

    /// **A new Research table under `scope`** (D8b-2), blank or holding
    /// `content` (report plan 9d Task 5) — routed as a note is:
    /// `addResearchTable` / `addPieceResearchTable`.
    @discardableResult
    public func createResearchTable(
        scope: ResearchScope, title: String = "Untitled Table", content: ResearchTableContent? = nil
    ) async throws -> ResearchItem {
        try await route(scope,
            shared: { try await addResearchTable(parentId: nil, title: title, content: content) },
            piece: { try await addPieceResearchTable(pieceId: $0, title: title, content: content) })
    }

    @discardableResult
    public func createResearchAsset(
        scope: ResearchScope, fromURL sourceURL: URL
    ) async throws -> ResearchItem {
        try await route(scope,
            shared: { try await addResearchAsset(parentId: nil, fromURL: sourceURL) },
            piece: { try await addPieceResearchAsset(pieceId: $0, fromURL: sourceURL) })
    }

    /// **The group a filing lands in under `scope`, found or made**
    /// (`InboxStore.fileAsNotebook`): routed as `createResearchAsset` is — the
    /// top of shared Research, a collection piece's research folder, or
    /// shared plus a link from the chapter to the GROUP (never to its pages).
    /// A group already at that place that `reusing` accepts is returned
    /// instead of a new one, so a retried filing converges on one group; the
    /// chapter link is asked again either way (`linkResearch` is idempotent).
    func findOrCreateResearchGroup(
        scope: ResearchScope, title: String, role: ResearchRole?,
        reusing: (ResearchItem) -> Bool
    ) async throws -> ResearchItem {
        func groups(in folder: String) -> [ResearchItem] {
            manifest.research.filter {
                $0.type == .group && ($0.path as NSString?)?.deletingLastPathComponent == folder
            }
        }
        func shared() async throws -> ResearchItem {
            if let found = groups(in: "research").first(where: reusing) { return found }
            return try await addResearchGroup(parentId: nil, title: title, role: role)
        }
        guard case .document(let docId) = scope else { return try await shared() }
        switch try researchRouting(forDocumentId: docId) {
        case .pieceFolder(let pieceId):
            let (_, _, folder) = try resolveLoosePiece(pieceId)
            if let found = groups(in: folder).first(where: reusing) { return found }
            return try await addPieceResearchGroup(pieceId: pieceId, title: title, role: role)
        case .sharedPlusLink(let documentId):
            let group = try await shared()
            try await linkResearch(researchId: group.id, toDocumentId: documentId)
            return group
        case .sharedOnly:
            return try await shared()
        }
    }

    @discardableResult
    public func createResearchLink(
        scope: ResearchScope, title: String, url linkURL: String
    ) async throws -> ResearchItem {
        try await route(scope,
            shared: { try await addResearchLink(parentId: nil, title: title, url: linkURL) },
            piece: { try await addPieceResearchLink(pieceId: $0, title: title, url: linkURL) })
    }

    // MARK: - Derived (structural) association

    /// Path prefix under which a collection loose piece's research lives, or
    /// nil for anything else. THE containment predicate — CollectionResearchPane
    /// and derivedResearchItems must both use this (spec: derivation agreement).
    public nonisolated static func pieceResearchPrefix(for piece: StructureItem) -> String? {
        ResearchRoots.pieceResearchPrefix(for: piece)
    }

    /// Section roots for the binder pane's tree rendering: the top-level
    /// manifest research nodes whose path sits under this collection loose
    /// piece's folder (the current path-prefix filter). The binder pane renders
    /// these as disclosure trees, so a group moved into the piece stays a single
    /// expandable node. This is DELIBERATELY different from
    /// `derivedResearchItems`, which flattens each root to its contained assets
    /// for association semantics — the two must agree on which roots belong to
    /// the piece (path prefix), then diverge on presentation (tree vs. flat).
    public func pieceResearchSectionRoots(forDocumentId docId: String) -> [ResearchItem] {
        Self.pieceResearchSectionRoots(
            forDocumentId: docId, structure: manifest.structure,
            research: manifest.research, projectType: manifest.type)
    }

    /// The pure core of `pieceResearchSectionRoots(forDocumentId:)` — manifest
    /// values passed in rather than read off `self`, so `TreeSectionDerivation`
    /// can call the identical filter without a store. Do not restate this
    /// elsewhere; both the instance method and the tree derivation call this.
    nonisolated static func pieceResearchSectionRoots(
        forDocumentId docId: String, structure: [StructureItem],
        research: [ResearchItem], projectType: ProjectType
    ) -> [ResearchItem] {
        guard projectType.holdsPieces,
              let piece = structure.first(where: { $0.id == docId }),
              let prefix = Self.pieceResearchPrefix(for: piece) else { return [] }
        return research.filter { $0.path?.hasPrefix(prefix) == true }
    }

    /// Research items structurally associated with a document — no link record.
    /// Collection loose piece → containment, FLATTENED to contained assets: each
    /// piece section root contributes itself (if an asset) or its subtree's
    /// assets (if a group). Flattening is by SUBTREE MEMBERSHIP, not path, so a
    /// pathless link (`path == nil`) nested in a piece group still counts as
    /// contained — a path-prefix filter would miss it. Single-doc project types
    /// → every research asset; multi-doc (novel) → none (chapters associate via
    /// linkedResearchIds only).
    public func derivedResearchItems(forDocumentId docId: String) -> [ResearchItem] {
        switch manifest.type {
        case .collection:
            return pieceResearchSectionRoots(forDocumentId: docId).flatMap { root -> [ResearchItem] in
                if root.type == .asset { return [root] }
                return TreeWalk.collect(in: root.children ?? [], where: { $0.type == .asset })
            }
        case .shortStory, .screenplay:
            return TreeWalk.collect(in: manifest.research, where: { $0.type == .asset })
        case .novel, .unknown:
            return []
        }
    }

    /// Items the link picker offers: everything except what is already
    /// structurally associated (linking those would be redundant). Leads
    /// with shared items (path not under `pieces/`), then piece-scoped
    /// items, preserving relative order within each group (spec §3).
    public func linkableResearchItems(forDocumentId docId: String) -> [ResearchItem] {
        let derivedIds = Set(derivedResearchItems(forDocumentId: docId).map(\.id))
        let candidates = TreeWalk.collect(in: manifest.research, where: { _ in true })
            .filter { !derivedIds.contains($0.id) }
        let shared = candidates.filter { $0.path?.hasPrefix("pieces/") != true }
        let pieceScoped = candidates.filter { $0.path?.hasPrefix("pieces/") == true }
        return shared + pieceScoped
    }
}
