import Foundation
import MaughamCore

/// Hands a project to the compilers as a `ProjectASTBuilder.Source`.
///
/// Walks `manifest.structure` in display order, treats every leaf
/// (`StructureItem.type == .document`) as a piece, and resolves
/// `ProjectAST.Mode` from the file extension at `path` (`.fountain` →
/// `.fountain`, everything else → `.prose`).
///
/// Anchor stripping (`<!-- ¶id -->`) happens inside `ProjectASTBuilder.build`
/// so this adapter passes the raw file contents through unchanged.
///
/// Collection references (`pieceKind == .reference`) are skipped in v1 —
/// publishing a project that references other projects produces only the
/// loose pieces' content. Cross-project recursion is a follow-up.
///
/// **The book as it stood when a publish began.** Made once on the main actor,
/// from the store, and plain values afterwards: the manifest, the text of each
/// open document, and what the store already holds of the closed ones. The
/// compilers read it on their own threads, however often they ask, while the
/// writer goes on typing; nothing here goes back to the store.
///
/// The compiler holds this to it. `ProjectASTBuilder.Source` is `Sendable`, and
/// a type that conforms on the main actor (`: @MainActor ProjectASTBuilder.Source`,
/// which this was) can't conform to such a protocol. An isolated conformance is
/// checked where the existential is made and not where it is called: carried
/// across an `await`, this one read the store from a background thread.
///
/// A closed document is read from its op log off the main actor, when it is
/// first asked for, so a long book costs the window nothing (`PublishedText`).
public struct ProjectStoreASTSource: LanguageRebindableSource {

    private let manifest: ProjectManifest
    private let text: PublishedText

    /// The project on disk, whatever directory a compiler was handed.
    let projectURL: URL

    /// When non-nil, `orderedPieces()` substitutes the merged translation
    /// sidecar for this language edition into each piece's display text; when
    /// nil, the source-language materialize path is byte-untouched.
    public let language: String?

    /// The book's figures as this publish snapshotted them
    /// (`ProjectStore.publishFigures()`), handed through `publishContext()`.
    /// Required, so every door that builds a source takes the snapshot first:
    /// this is synchronous and cannot gather it itself.
    public let figures: PublishFigures

    @MainActor
    public init(projectStore: ProjectStore, figures: PublishFigures, language: String? = nil) {
        self.manifest = projectStore.manifest
        self.text = PublishedText(projectStore)
        self.projectURL = projectStore.url
        self.figures = figures
        self.language = language
    }

    private init(_ book: ProjectStoreASTSource, language: String?) {
        self.manifest = book.manifest
        self.text = book.text
        self.projectURL = book.projectURL
        self.figures = book.figures
        self.language = language
    }

    public func orderedPieces() throws -> [ProjectASTBuilder.PieceRef] {
        try publishablePieces().compactMap { try pieceRef(for: $0) }
    }

    /// **Which structure items this source will turn into sections** — the
    /// question "is there a book here at all" answered without materializing
    /// one.
    ///
    /// Extracted from `orderedPieces()` (publish-department P4 Task 4) so the
    /// department desk can pre-flight a design round: `DesignerEnvironment`'s
    /// briefing refuses a project whose AST has no sections, and it refuses
    /// *silently* — so the desk has to ask the same question before the click
    /// vanishes into an abandoned round.
    ///
    /// Every item here yields exactly one section: `ProjectASTBuilder.build`
    /// maps one-to-one, and `pieceRef` cannot answer nil for an item that
    /// passed these two guards. So `publishablePieces().count ==
    /// build(from:).sections.count`, which is what `TranslationRunTests
    /// .test_thePublishablePiecesAreExactlyTheSectionsTheASTWouldBuild` pins —
    /// the desk's cheap question and the briefing's expensive one must not
    /// drift.
    ///
    /// Reading it costs a walk of the manifest's structure and nothing else: no
    /// op log, no derived cache, no disk.
    public func publishablePieces() -> [StructureItem] {
        Self.publishablePieces(in: manifest.structure)
    }

    /// **The rule itself**, over any structure: every document in binder
    /// order (depth first) that has a path and is not a reference piece.
    /// Screenplays are in; they print no figure, table or citation. Pure, so
    /// the editor's `ReferenceIndex` numbers figures and tables over exactly
    /// these pieces, off the main thread, rather than over a second copy of
    /// the rule.
    public static func publishablePieces(in structure: [StructureItem]) -> [StructureItem] {
        ProjectStore.collectDocuments(in: structure)
            .filter { $0.pieceKind != .reference && $0.path != nil }
    }

    /// The project's publish context, read off the manifest and the project's
    /// own URL — the real project, whatever directory a compiler was handed
    /// (`SampleCompiler`'s scratch).
    ///
    /// - The library is `manifest.research`: trashing a research item moves it
    ///   out of the manifest into the Trash (`trashResearchItemCore` →
    ///   `removeResearchItem`), so only live sources are citable.
    /// - Piece paths come from the SAME `publishablePieces()` walk that
    ///   `orderedPieces()` makes, so every section has its path. A language
    ///   rebinding (`rebound(toLanguage:)`) keeps the book and the figure
    ///   snapshot, so a translated body answers the same context.
    public func publishContext() -> PublishContext {
        let switches = manifest.effectiveSwitches
        var piecePaths: [String: String] = [:]
        for item in publishablePieces() {
            if let path = item.path, piecePaths[item.id] == nil { piecePaths[item.id] = path }
        }
        return PublishContext(
            library: CitationLibrary(items: manifest.research),
            profile: manifest.profile,
            switches: (numberSections: switches.numberSections,
                       listOfFigures: switches.listOfFigures,
                       listOfTables: switches.listOfTables),
            projectURL: projectURL,
            piecePaths: piecePaths,
            projectTitle: manifest.title,
            figures: figures)
    }

    private func pieceRef(for item: StructureItem) throws -> ProjectASTBuilder.PieceRef? {
        guard let path = item.path else { return nil }
        let mode = ProjectAST.Mode(DocumentFormat.ofManuscript(path: path))
        // Both paths hand the builder the SAME `(¶id, text)` pairs they build
        // their display text out of, so every paragraph's anchor can ride the
        // first AST node it produces (P3 Task 1). The text itself is unchanged
        // on either path — the paragraphs are additional, never a substitute.
        let text: String
        let paragraphs: [(id: String, text: String)]
        if let language {
            paragraphs = try translatedParagraphs(
                of: item, language: language, mode: mode)
            text = paragraphs.map(\.text).joined(separator: "\n\n")
        } else {
            let state = try sourceText(of: item)
            // `Materializer.materialize` over the same `(sequence, paragraphs)`
            // IS what both former branches returned — `Document.materialize()`
            // and `derivedCache.materialize` are each exactly this call.
            text = Materializer.materialize(
                paragraphs: state.paragraphs, sequence: state.sequence)
            // Sequence entries missing from the paragraph map are skipped, as
            // `Materializer` skips them, so the join reproduces `text`.
            paragraphs = state.sequence.compactMap { id in
                state.paragraphs[id].map { (id: id, text: $0) }
            }
        }
        return ProjectASTBuilder.PieceRef(
            pieceID: item.id,
            title: item.title,
            mode: mode,
            displayText: text,
            paragraphs: paragraphs)
    }

    /// A piece's text in the book's own language, `(sequence, paragraphs)`: the
    /// one reading its body prints and the coverage gate judges.
    func sourceText(of item: StructureItem) throws -> PublishedText.State { try text.state(of: item) }

    /// Who this publish trusts, resolved once for the whole of it.
    /// `TranslationStore.loadMerged` resolves its own when handed none, and that
    /// is a verified read of the registry folder plus a reconcile — once per
    /// piece. A registry this Mac cannot read throws, the refusal D0 makes over
    /// an unreadable actor file: a body emitted under a registry nobody could
    /// verify would put source text where translations belong.
    func trust() throws -> TrustTable { try text.trust() }

    /// The paragraphs of a translated edition, `(¶id, text)` in `sequence`
    /// order. Takes the SAME `(sequence, paragraphs)` source-of-truth split as
    /// the nil-language path (`sourceText(of:)`). Overlays the merged translation
    /// sidecar and emits, per paragraph, `translatedText ?? sourceText`; the
    /// caller joins them with the blank-line block separator that
    /// `stripAnchors(materialize())` yields.
    /// Consequence: an all-verbatim (identity) translation reproduces the
    /// source-language AST exactly — pinned by `ASTTranslationSubstitutionTests`.
    ///
    /// A fountain piece's entries go through `TranslatedFountainStructure`
    /// first, so the source paragraph's element — not whatever the translated
    /// line happens to re-parse as — is what the emitter renders (a Cyrillic
    /// slugline is a scene heading, not a cue). `TranslationCoverage` reads the
    /// same preserved text for its drift warning.
    private func translatedParagraphs(
        of item: StructureItem, language: String, mode: ProjectAST.Mode
    ) throws -> [(id: String, text: String)] {
        let state = try sourceText(of: item)
        // P2a D0: an unreadable actor file refuses the body rather than
        // emitting source text where its translations would have been.
        let records = try TranslationStore.loadMerged(
            forDocId: item.id, language: language, in: projectURL, trust: try trust())
        let derived = TranslationDeriver.derive(
            records: records, sequence: state.sequence,
            paragraphs: state.paragraphs, language: language)
        // Task 9's coverage gate guards this fallback: a paragraph with no
        // translation (or a stale one) falls back to its source text so the join
        // never drops a block; un-gated stale/missing compiles are refused
        // upstream, so a mixed-language render can only reach here under
        // `allow_stale`.
        switch mode {
        case .fountain:
            return derived.entries.map {
                (id: $0.paragraphId, text: TranslatedFountainStructure.displayText(for: $0))
            }
        case .prose:
            return derived.entries.map {
                (id: $0.paragraphId, text: $0.translatedText ?? $0.sourceText)
            }
        }
    }

    /// P2: a multi-language compile renders one body per language, each reading
    /// its own text. `BodyPlan` asks the source it was handed for those siblings
    /// rather than constructing them, so it never learns what a store is. All of
    /// them are the same book, read once.
    public func rebound(toLanguage tag: String?) -> ProjectASTBuilder.Source {
        ProjectStoreASTSource(self, language: tag)
    }
}

/// Every piece's source text as one publish reads it, each once.
///
/// An OPEN document's text is taken when this is made, on the main actor: the op
/// log lags an actively-edited document by the burst window (30s idle / 90s
/// cap), since the 750ms autosave appends no ops (ADR 0018). A closed one is
/// derived from its op log on the caller's thread, or taken from what the store
/// had derived already where its files haven't changed since. Reading the `.md`
/// stays forbidden — it can be a stale artifact (tripwire 20).
///
/// `@unchecked`: `lock` guards what is read after `init`.
final class PublishedText: @unchecked Sendable {
    typealias State = (sequence: [String], paragraphs: [String: String])

    private let projectURL: URL
    private let held: DerivedManuscriptCache.Held
    private let lock = NSLock()
    /// By document id.
    private var read: [String: State] = [:]
    private var table: TrustTable?

    @MainActor
    init(_ store: ProjectStore) {
        projectURL = store.url
        held = store.derivedCache.held
        guard let documents = store.documentStore else { return }
        for item in ProjectStoreASTSource.publishablePieces(in: store.manifest.structure) {
            guard let path = item.path, let document = documents.document(for: path) else { continue }
            read[item.id] = (document.sequence, document.paragraphs)
        }
    }

    func state(of item: StructureItem) throws -> State {
        try lock.withLock {
            if let state = read[item.id] { return state }
            let derived = try held.state(forDocId: item.id, in: projectURL)
                ?? DerivedManuscript.derivedState(forDocId: item.id, in: projectURL, trust: try resolvedTrust())
            let state = (derived.sequence, derived.paragraphs)
            read[item.id] = state
            return state
        }
    }

    func trust() throws -> TrustTable { try lock.withLock { try resolvedTrust() } }

    /// Under `lock`.
    private func resolvedTrust() throws -> TrustTable {
        if let table { return table }
        let resolved = try TrustResolution.resolve(projectURL: projectURL, identities: .current)
        table = resolved
        return resolved
    }
}
