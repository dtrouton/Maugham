import Foundation
import MaughamCore

public struct Publication: Codable, Equatable, Sendable {
    public let publicationID: String
    public let version: String
    public let label: String?
    public let format: PublishConfig.Format
    public let outputPath: String           // relative to project root
    public let snapshotID: String
    public let checkpointID: String
    public let republishedFrom: String?     // prior publication version, if any
    public let compiledAt: Date
    public let maughamVersion: String
    public let tectonicVersion: String
    /// The edition's language tag, when this publication is a translated
    /// edition. `nil` for source-language publications (and any record written
    /// before this field existed — synthesized `decodeIfPresent`).
    public let language: String?
    /// Whether the compile that produced this publication ran under
    /// `allow_stale` (translation gaps demoted to warnings with source-text
    /// fallback, rather than blocking). `false` for a strict-gated compile
    /// AND for any record written before this field existed (ADR 0015
    /// additive pattern — `decodeIfPresent ?? false`; see `TranslationRecord
    /// .verbatim` for the template). `Republisher` reads this to decide
    /// whether a republish should re-run the coverage gate in allow-stale
    /// mode (Task 9 F1 round 3) or block unconditionally.
    public let allowStale: Bool
    /// The name of the imprint this publication was compiled from, when the
    /// compile resolved an imprint (`PublishConfig.resolved(imprint:pieceIDs:)`).
    /// `nil` for a book-level compile (and for any record written before this
    /// field existed — `decodeIfPresent`, same pattern as `language`).
    public let imprint: String?

    public init(
        publicationID: String,
        version: String,
        label: String?,
        format: PublishConfig.Format,
        outputPath: String,
        snapshotID: String,
        checkpointID: String,
        republishedFrom: String?,
        compiledAt: Date,
        maughamVersion: String,
        tectonicVersion: String,
        language: String? = nil,
        allowStale: Bool = false,
        imprint: String? = nil
    ) {
        self.publicationID = publicationID
        self.version = version
        self.label = label
        self.format = format
        self.outputPath = outputPath
        self.snapshotID = snapshotID
        self.checkpointID = checkpointID
        self.republishedFrom = republishedFrom
        self.compiledAt = compiledAt
        self.maughamVersion = maughamVersion
        self.tectonicVersion = tectonicVersion
        self.language = language
        self.allowStale = allowStale
        self.imprint = imprint
    }

    /// Whether this record is a SOURCE publication — the thing a language
    /// edition renders and pins its version to.
    ///
    /// `language == nil` is the plain source edition. A multi-language compile
    /// (P2) writes a joined identity instead — `"en+sr"` — and one of those
    /// components can be the source language, in which case this publication
    /// contains the source book as surely as a `nil` record does. Reading
    /// `language == nil` alone told a writer whose only compile was "en+sr"
    /// that they had no source edition at all and must compile one first.
    ///
    /// Two translations joined (`"sr+fr"`) are NOT a source edition — nothing
    /// in that document is the source text.
    ///
    /// - Parameter sourceTag: how this project spells its own language
    ///   (`config.metadata.language`); an identity component matching it IS the
    ///   source body, which is the same substitution `LanguageSet` performs.
    public func isSourceEdition(sourceTag: String) -> Bool {
        guard let language else { return true }
        return language.split(separator: "+").contains { $0 == sourceTag }
    }

    /// Whether a language edition may render THIS row's version: a source
    /// edition (`isSourceEdition`) that is a book version. A Word export is a
    /// draft (R-4-1) — its `draft-N` is a Word export's number, not a version
    /// — so a draft row is never an edition's source, latest or pinned, however
    /// recently it was sent (whole-branch C1). The one predicate both of the
    /// edition door's lookups ask, so the latest and the pin cannot disagree.
    public func isVersionSource(sourceTag: String) -> Bool {
        isSourceEdition(sourceTag: sourceTag) && !format.mintsDrafts
    }

    enum CodingKeys: String, CodingKey {
        case publicationID = "publication_id"
        case version, label, format
        case outputPath = "output_path"
        case snapshotID = "snapshot_id"
        case checkpointID = "checkpoint_id"
        case republishedFrom = "republished_from"
        case compiledAt = "compiled_at"
        case maughamVersion = "maugham_version"
        case tectonicVersion = "tectonic_version"
        case language
        case allowStale = "allow_stale"
        case imprint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        publicationID = try c.decode(String.self, forKey: .publicationID)
        version = try c.decode(String.self, forKey: .version)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        format = try c.decode(PublishConfig.Format.self, forKey: .format)
        outputPath = try c.decode(String.self, forKey: .outputPath)
        snapshotID = try c.decode(String.self, forKey: .snapshotID)
        checkpointID = try c.decode(String.self, forKey: .checkpointID)
        republishedFrom = try c.decodeIfPresent(String.self, forKey: .republishedFrom)
        compiledAt = try c.decode(Date.self, forKey: .compiledAt)
        maughamVersion = try c.decode(String.self, forKey: .maughamVersion)
        tectonicVersion = try c.decode(String.self, forKey: .tectonicVersion)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        allowStale = try c.decodeIfPresent(Bool.self, forKey: .allowStale) ?? false
        imprint = try c.decodeIfPresent(String.self, forKey: .imprint)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(publicationID, forKey: .publicationID)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encode(format, forKey: .format)
        try c.encode(outputPath, forKey: .outputPath)
        try c.encode(snapshotID, forKey: .snapshotID)
        try c.encode(checkpointID, forKey: .checkpointID)
        try c.encodeIfPresent(republishedFrom, forKey: .republishedFrom)
        try c.encode(compiledAt, forKey: .compiledAt)
        try c.encode(maughamVersion, forKey: .maughamVersion)
        try c.encode(tectonicVersion, forKey: .tectonicVersion)
        try c.encodeIfPresent(language, forKey: .language)
        try c.encode(allowStale, forKey: .allowStale)
        try c.encodeIfPresent(imprint, forKey: .imprint)
    }
}

extension Publication {
    /// **The one door from a record's `outputPath` to a file** (#158 P1): the
    /// record is synced, so it may name any path. A relative path resolves
    /// through `SafeRelativePath`; an absolute one, which a record written
    /// before the field was normalised carries, is accepted only when it lies
    /// textually inside `projectURL` (D6), and is then
    /// re-relativised and resolved the same way. Anything else is nil. Both
    /// `read_publication_page` and `PublishPreviewResolver` ask it.
    nonisolated func resolvedFile(under projectURL: URL) -> URL? {
        guard outputPath.hasPrefix("/") else {
            return try? ProjectStore.resolvedProjectPath(outputPath, under: projectURL)
        }
        // One rule for both spellings: links are compared as written, never
        // resolved (a link inside the project is the writer's own setup), so
        // the absolute path is cut at the project's prefix and the remainder
        // goes through the relative branch.
        let absolute = URL(fileURLWithPath: outputPath).standardizedFileURL.path
        for root in [projectURL, projectURL.resolvingSymlinksInPath()] {
            var prefix = root.standardizedFileURL.path
            if !prefix.hasSuffix("/") { prefix += "/" }
            if absolute.hasPrefix(prefix), absolute.count > prefix.count {
                return try? ProjectStore.resolvedProjectPath(
                    String(absolute.dropFirst(prefix.count)), under: projectURL)
            }
        }
        return nil
    }
}
