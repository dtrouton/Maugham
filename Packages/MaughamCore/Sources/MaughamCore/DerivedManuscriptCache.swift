import Foundation

/// Per-project in-memory cache fronting `DerivedManuscript` for CLOSED
/// documents (the ADR 0018 read path). Generalises the Tasks pane's
/// op-log-mtime cache (`ProjectStore+Tasks.swift`) to the derived manuscript
/// state so the hot closed-doc readers — cross-document search, project-open
/// word counts, the wiki-rename pre-check, and the link/reference tools — pay
/// the JSONL-decode cost once per (doc, op-log-file-set) rather than once per
/// call.
///
/// The cached value is the derived STATE (`paragraphs` + `sequence`); each
/// adopter materialises or strips from it on demand, so a single derive serves
/// both the anchored form (compile / wiki tokens) and the display form
/// (search / scene parsing). Materialize + stripAnchors are cheap relative to
/// the log decode, so they are NOT cached.
///
/// Validity token: the sorted `(path, mtime, size)` of the doc's op-log file
/// set (`OpLogStore.opLogFileURLs`). Any append, seal, or cross-device sync
/// changes a file's size and/or mtime, so the token invalidates exactly the
/// docs whose files changed — per-doc, not project-wide.
///
/// Open docs never route through here: their live `Document` is fresher than
/// the op log (which lags an actively-edited doc by the burst window). Adopters
/// take the live `Document` when the doc is open and only fall through to this
/// cache for closed docs.
///
/// One per project, and the main actor's: a reader on another thread takes
/// `held`, a copy. Kept Foundation-only so it lives in MaughamCore alongside the
/// primitives it composes.
@MainActor
public final class DerivedManuscriptCache {

    /// Op-log file-set fingerprint. Two tokens compare equal iff the doc's
    /// op-log files, their sizes, and their mtimes all match.
    public struct Token: Equatable, Sendable {
        struct Entry: Equatable, Sendable {
            let path: String
            let mtime: TimeInterval
            let size: Int
        }
        let entries: [Entry]
    }

    fileprivate struct Line: Sendable {
        let token: Token
        let state: Deriver.DerivedState
    }

    private var lines: [String: Line] = [:]

    /// Number of times a derive actually ran (a cache miss). Test-visible so
    /// perf guards assert cache hits by counting derives instead of timing
    /// wall-clock (which would flake in CI).
    public private(set) var deriveCount: Int = 0

    public init() {}

    /// What is held now, to read off the main actor. Copying it costs nothing
    /// (one reference), and a later change here is not seen there.
    public struct Held: Sendable {
        fileprivate let lines: [String: Line]

        /// What was derived of `docId`, where its op log hasn't changed since;
        /// nil where there is nothing to go by.
        public func state(forDocId docId: String, in projectURL: URL) -> Deriver.DerivedState? {
            guard let line = lines[docId],
                  line.token == DerivedManuscriptCache.token(forDocId: docId, in: projectURL) else { return nil }
            return line.state
        }
    }

    public var held: Held { Held(lines: lines) }

    /// Derived `paragraphs` + `sequence` for a CLOSED doc — cached when the
    /// op-log file set is unchanged since the last derive, else derived fresh
    /// (via `DerivedManuscript.derivedState`) and stored.
    ///
    /// `trust` is handed to the derive on a miss (see
    /// `DerivedManuscript.derivedState`). The token does not cover it: a caller
    /// whose trust CHANGED — an admission, a revocation, a record syncing in —
    /// must `invalidateAll()`, because no op-log file moved.
    public func state(
        forDocId docId: String, in projectURL: URL, trust: TrustTable? = nil
    ) throws -> Deriver.DerivedState {
        let token = Self.token(forDocId: docId, in: projectURL)
        if let line = lines[docId], line.token == token {
            return line.state
        }
        let state = try DerivedManuscript.derivedState(
            forDocId: docId, in: projectURL, trust: trust)
        deriveCount &+= 1
        lines[docId] = Line(token: token, state: state)
        return state
    }

    /// Anchored (materialised) text for a CLOSED doc — the `<!-- ¶id -->`
    /// form the compile + wiki-token readers want. See `DerivedManuscript.materialize`.
    public func materialize(forDocId docId: String, in projectURL: URL) throws -> String {
        let s = try state(forDocId: docId, in: projectURL)
        return Materializer.materialize(paragraphs: s.paragraphs, sequence: s.sequence)
    }

    /// Display (anchor-stripped) form for a CLOSED doc — what search and the
    /// Fountain scene parser want, matching an open doc's `displayText`.
    public func displayText(forDocId docId: String, in projectURL: URL) throws -> String {
        MarkdownDisplayFilter.stripAnchors(try materialize(forDocId: docId, in: projectURL))
    }

    /// Drop a single doc's cached line. The mtime/size token already
    /// self-invalidates on disk changes; this is for callers that mutate a
    /// closed doc's log and want a guaranteed re-derive without racing mtime
    /// resolution.
    public func invalidate(docId: String) {
        lines[docId] = nil
    }

    /// Drop the entire cache.
    public func invalidateAll() {
        lines.removeAll()
    }

    /// The doc's op-log file-set fingerprint, without deriving anything: a
    /// directory listing plus a stat per file. Public so a reader that keeps
    /// its own product of a closed doc's text (the editor's reference index)
    /// can ask "has this doc changed?" before paying for its text again.
    public nonisolated static func token(forDocId docId: String, in projectURL: URL) -> Token {
        token(of: OpLogStore.opLogFileURLs(forDocId: docId, in: projectURL))
    }

    /// Many docs' tokens from ONE listing of `.maugham/ops`, each equal to
    /// what `token(forDocId:in:)` answers for it, plus a stat per matching
    /// file. A reader asking about every piece of a project (the editor's
    /// reference index) lists the directory once, not once per piece — the
    /// per-doc listing would make its cost grow with the square of the
    /// project. Foundation-only and stateless: safe off the main actor.
    /// `list` is the directory listing (`OpLogFiles.opsDirectoryListing`);
    /// tests count it.
    public nonisolated static func tokens(
        forDocIds docIds: [String], in projectURL: URL,
        list: (URL) -> [URL] = OpLogFiles.opsDirectoryListing(in:)
    ) -> [String: Token] {
        guard !docIds.isEmpty else { return [:] }
        let listing = list(projectURL)
        var out: [String: Token] = [:]
        for docId in docIds {
            out[docId] = token(of: OpLogFiles.opLogFileURLs(forDocId: docId, among: listing))
        }
        return out
    }

    private nonisolated static func token(of urls: [URL]) -> Token {
        let fm = FileManager.default
        let entries = urls
            .map { url -> Token.Entry in
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let size = (attrs?[.size] as? Int) ?? 0
                return Token.Entry(path: url.path, mtime: mtime, size: size)
            }
            .sorted { $0.path < $1.path }
        return Token(entries: entries)
    }
}
