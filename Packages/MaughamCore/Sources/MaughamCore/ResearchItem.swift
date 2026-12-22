import Foundation

/// Marks items with app-level meaning that must survive rename/move.
///
/// ADR-0015 safe round-trip: `role` is *identity-bearing*, so — unlike the
/// tolerant `ItemType`/`AssetKind` decoders that degrade to a benign default —
/// an unrecognised (future) value is preserved verbatim in `.unknown(raw)` and
/// re-encoded as that same raw string. This keeps a cross-version round-trip
/// lossless: an OLD build that decodes a NEWER build's role and later re-saves
/// the manifest (including a lazy heal) does NOT clobber the newer identity
/// marker down to the literal `"unknown"`. No lookup matches `.unknown`, so it
/// remains semantically equivalent to nil for old readers.
///
/// Not a `String`-raw enum: the associated value can't ride on `rawValue`, so
/// the conformance is hand-written. `Equatable`/`Sendable` synthesise (the
/// payload is `String`); no `CaseIterable` is declared (it would not synthesise
/// with an associated value, and nothing enumerates the cases).
public enum ResearchRole: Codable, Equatable, Sendable {
    case paletteGroup
    case craftIntent
    /// A group holding the pages of a handwritten sitting. An ordinary group
    /// everywhere but its glyph and the desk; never the Palette.
    case notebook
    /// The file an import was made from, kept as it was: nothing in Maugham
    /// writes it, and its words are not a note's (`isTheWritersText`). A role
    /// and not a field, because a build that has never heard of it keeps a
    /// role it cannot name and would drop a field.
    case keptOriginal
    /// A role written by a newer build. Carries the original raw string so
    /// re-encode is lossless (see type doc).
    case unknown(String)

    private static let paletteGroupRaw = "palette_group"
    private static let craftIntentRaw = "craft_intent"
    private static let notebookRaw = "notebook"
    private static let keptOriginalRaw = "kept_original"

    /// The stable on-disk string. Known cases emit their canonical value; an
    /// `.unknown` emits the preserved original raw.
    public var rawValue: String {
        switch self {
        case .paletteGroup: return Self.paletteGroupRaw
        case .craftIntent: return Self.craftIntentRaw
        case .notebook: return Self.notebookRaw
        case .keptOriginal: return Self.keptOriginalRaw
        case .unknown(let raw): return raw
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case Self.paletteGroupRaw: self = .paletteGroup
        case Self.craftIntentRaw: self = .craftIntent
        case Self.notebookRaw: self = .notebook
        case Self.keptOriginalRaw: self = .keptOriginal
        default: self = .unknown(raw)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A node in a project's research tree.
/// Either a `group` (with `children`) or an `asset` (image, document, pdf, audio, link, table).
public struct ResearchItem: Codable, Equatable, Identifiable, Sendable, TreeNode {
    public enum ItemType: String, Codable, Sendable {
        case group, asset

        /// Cross-version forward-tolerance (ADR 0015): an unknown `type` from a
        /// newer build decodes to `.asset` (a benign leaf) rather than throwing
        /// and making the whole manifest unopenable. Defaulting (not a third
        /// case) preserves the binary group/asset invariant the research-tree
        /// switches rely on. See `StructureItem.ItemType` and the schemaVersion
        /// gate (`ProjectManifest.load`).
        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = ItemType(rawValue: raw) ?? .asset
        }
    }

    public enum AssetKind: String, Codable, CaseIterable, Sendable {
        case image, document, pdf, audio, link
        /// **A `.csv` / `.tsv` file** (report plan 6b, ruling P-4, schema 10):
        /// a Research table a formula may read (`research:<title>!B9`) and
        /// *Use in document* turns into a figure. An older build decodes the
        /// word as `.document` (below); a manifest holding one is raised to
        /// schema 10 (`contentSchemaFloor`), so no older build re-saves it so.
        case table

        /// Cross-version forward-tolerance (ADR 0015): an unknown asset `kind`
        /// from a newer build decodes to `.document` (a generic, previewable
        /// kind) rather than throwing. `kind` is optional and every consumer
        /// already handles the full set; degrading to `.document` keeps the
        /// manifest decodable without threading a new case through ~15 view
        /// switches. The schemaVersion gate handles genuinely-newer projects.
        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = AssetKind(rawValue: raw) ?? .document
        }
    }

    public var id: String
    public var title: String
    public var type: ItemType
    public var kind: AssetKind?
    public var path: String?
    public var url: String?
    public var caption: String?
    public var tags: [String]?
    public var links: [String]?
    public var addedAt: Date?
    public var children: [ResearchItem]?
    /// App-level identity that survives rename/move (see `ResearchRole`).
    /// Optional so legacy manifests decode with `nil`; a nil or `.unknown`
    /// role means "no durable marker" and falls back to path/filename.
    public var role: ResearchRole?
    /// Optional citation details (`[@key]`); absent in legacy manifests.
    public var citation: CitationInfo?

    public init(
        id: String,
        title: String,
        type: ItemType,
        kind: AssetKind? = nil,
        path: String? = nil,
        url: String? = nil,
        caption: String? = nil,
        tags: [String]? = nil,
        links: [String]? = nil,
        addedAt: Date? = nil,
        children: [ResearchItem]? = nil,
        role: ResearchRole? = nil,
        citation: CitationInfo? = nil
    ) {
        self.id = id
        self.title = title
        self.type = type
        self.kind = kind
        self.path = path
        self.url = url
        self.caption = caption
        self.tags = tags
        self.links = links
        self.addedAt = addedAt
        self.children = children
        self.role = role
        self.citation = citation
    }

    /// A group carrying `ResearchRole.notebook`.
    public var isNotebook: Bool { type == .group && role == .notebook }

    /// The file an import was made from.
    public var isKeptOriginal: Bool { type == .asset && role == .keptOriginal }

    /// **Whether this is text the writer works on**: the one answer for the
    /// Mac, the phone and MCP. A text document that is not a kept original, by
    /// its file's extension as well as its kind, so a Word file is no note even
    /// where a build that did not know the mark has lost it. A legacy item has
    /// no kind.
    public var isTheWritersText: Bool {
        guard type == .asset, kind == .document || kind == nil, !isKeptOriginal else { return false }
        return hasATextExtension
    }

    /// Whether the item's file is plain text by its extension.
    public var hasATextExtension: Bool {
        guard let path else { return false }
        return ["md", "markdown", "txt", "text", DocumentFormat.fountain.fileExtension].contains((path as NSString).pathExtension.lowercased())
    }
}
