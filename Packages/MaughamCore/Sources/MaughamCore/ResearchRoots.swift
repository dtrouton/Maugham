import Foundation

/// **Where Research lives, spelled once for both apps** (tripwire 19; #156 N9).
/// The shared `research/` folder, and each loose piece's own `research/` folder
/// beside its file. The Mac's `ResearchTextRole` / `ProjectStore` statics and the
/// phone's reader all ask these; none restates the rule.
public enum ResearchRoots {

    /// Path prefix under which a collection loose piece's research lives, or
    /// nil for anything else. THE containment predicate.
    public static func pieceResearchPrefix(for piece: StructureItem) -> String? {
        guard piece.pieceKind == .loose, let piecePath = piece.path else { return nil }
        return "\((piecePath as NSString).deletingLastPathComponent)/research/"
    }

    /// Each loose piece's research folder prefix and its id, worked out once so
    /// a caller asking of many paths walks the structure once.
    public static func researchFolders(
        in structure: [StructureItem]
    ) -> [(prefix: String, pieceId: String)] {
        structure.compactMap { piece in
            guard piece.pieceKind == .loose else { return nil }
            return pieceResearchPrefix(for: piece).map { ($0, piece.id) }
        }
    }

    /// The owning loose piece's id for a path under `pieces/<NN>-<slug>/research/`,
    /// nil for shared (or any other) path.
    public static func researchScopePieceId(
        ofPath path: String?, in folders: [(prefix: String, pieceId: String)]
    ) -> String? {
        guard let path, path.hasPrefix("pieces/") else { return nil }
        return folders.first { path.hasPrefix($0.prefix) }?.pieceId
    }

    /// `researchScopePieceId(ofPath:in:)` over a structure.
    public static func researchScopePieceId(
        ofPath path: String?, structure: [StructureItem]
    ) -> String? {
        researchScopePieceId(ofPath: path, in: researchFolders(in: structure))
    }

    /// **Whether `path` sits inside a research root** — the shared `research/`
    /// folder, or a loose piece's own research folder — with no component that
    /// is empty or starts with "." (so nothing under `.maugham/` or `.trash/`,
    /// no dotfile, no `..`). Compared by component, so `research-old/x.md` is
    /// not inside `research/`; case as written. The manifest is synced,
    /// untrusted input: a `.document` item naming the manuscript or the op log
    /// is never Research text.
    public static func isInsideAResearchRoot(_ path: String, structure: [StructureItem]) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 2,
              components.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return false }
        if components[0] == "research" { return true }
        return researchScopePieceId(ofPath: path, structure: structure) != nil
    }
}
