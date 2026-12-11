import Foundation
import MaughamCore

/// **A piece this device may not write, opened before it has arrived**
/// (signed op log P3a Task 8, spec §4.6).
///
/// `Document.load` runs `Bootstrap` on a document with no op log, because the
/// ordinary meaning of *no history* is *a new or imported file whose `.md` is
/// the seed*. On a Mac whose writer is a reviewer, or an author of some pieces
/// and this is not one of them, that meaning is wrong: the far likelier reading
/// is *this piece's ops have not synced yet*, and minting a `bootstrap` would
/// put a line in the book that the permit partition sets aside on the next read
/// — a document whose opening op leaves the book derives EMPTY, and the first
/// autosave writes the empty render over the manuscript.
///
/// So the load refuses, and it refuses in a word of its own. It is an `Error`
/// because that is the channel `EditorHost.loadDocumentIfNeeded` already has
/// and a second one would be the parallel state tripwire 6 is about — but it is
/// not a failure, and nothing on the way to the writer treats it as one: no
/// notice is posted, no recovery ladder is offered, and the pane says what is
/// happening rather than what went wrong.
///
/// **It reads nothing from the `.md` as truth** (tripwire 20): the file on
/// disk is a derived render of a history this device has not got. The one
/// thing it carries from those bytes is RULING-71's preview (`LockedChapter`),
/// taken from the load's one sanctioned read and drawn read-only — never a
/// `Document`, never an annotation target, never a word to Claude.
public enum DocumentLoadError: Error, Equatable {
    /// This device may not mint this piece's opening, and the piece has no
    /// history here yet. `from` names who the wait is for: the STARTER's name
    /// as the permit places it (`LocalWritePermit.starter`) where the piece
    /// records a starter and this Mac is not it (P3c plan 2, Option A), else
    /// the root that would add it to this device's pieces — or nobody, where
    /// the register cannot name one, where the starter is this writer's own
    /// other device, and on the root's own Mac.
    ///
    /// `locked` is RULING-71's chapter: in a book with a register that nobody
    /// is narrowed in, a chapter another device started whose history has not
    /// arrived. Nil everywhere else — a narrowed book keeps Option A's wait,
    /// its sentences and no way past it.
    case waitingForPiece(docId: String, from: String?, locked: LockedChapter? = nil)

    /// Whether the pane may offer *Edit Anyway* (R-D): only over a locked
    /// chapter whose starter is the one thing in the way.
    public var mayEditAnyway: Bool {
        guard case .waitingForPiece(_, _, let locked) = self else { return false }
        return locked?.mayEditAnyway ?? false
    }
}

/// **What a locked chapter shows, and who it waits for** (RULING-71).
///
/// `paragraphs` is the `.md`'s text, split as the load already split it
/// (`ParagraphParser`), shown as plain paragraphs under the sentence — a
/// preview, never truth. **Its own descriptions never print the words**, so an
/// error interpolated into a log line or an MCP payload's fallback cannot carry
/// the writer's text out of the pane.
public struct LockedChapter: Equatable, Sendable,
    CustomStringConvertible, CustomDebugStringConvertible {
    public let paragraphs: [String]
    /// Who started the chapter, as the permit placed them — the sentence's
    /// one input (`Document.lockedSentence`), so the Mac keeps no classifier
    /// of its own.
    public let starter: LocalWritePermit.Starter
    /// `LocalWritePermit.waitsOnlyForItsStarter`, asked by the refusing load.
    public let mayEditAnyway: Bool

    public init(paragraphs: [String], starter: LocalWritePermit.Starter, mayEditAnyway: Bool) {
        self.paragraphs = paragraphs
        self.starter = starter
        self.mayEditAnyway = mayEditAnyway
    }

    public var description: String {
        "LockedChapter(\(paragraphs.count) paragraphs, starter: \(starter), "
            + "mayEditAnyway: \(mayEditAnyway))"
    }
    public var debugDescription: String { description }
}

extension DocumentLoadError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        // Claude's and the logs' copy, where the project's kind is not to
        // hand; the pane says the project's word (`waitingSentence(noun:)`).
        // Never the locked chapter's words.
        case .waitingForPiece(_, _, let locked?):
            return Document.lockedSentence(starter: locked.starter, noun: .piece)
        case .waitingForPiece(_, let root, nil):
            return Document.arrivalSentence(root: root, noun: .piece)
        }
    }
}

extension Document {

    /// **Where a stream sits, for the permit check** (spec §4.1).
    ///
    /// Reached only where the permit is narrow enough for the answer to turn on
    /// it (`OpLogStore.localWritePermit` calls this as a closure), so a book
    /// with no permit events never decodes a manifest for it.
    ///
    /// **A manifest that will not read must never make a load refuse that did
    /// not refuse before.** `try?` throughout: a nil manifest is no statements,
    /// and no statements resolves every id to `.piece(docId)`, which is the
    /// WIDENING direction — a piece is the class an author-of-some-pieces can
    /// actually hold, where `.projectStatement` would refuse her. The load is
    /// not the right place to discover a broken manifest; `ProjectStore.load`
    /// is, and it says so in its own words.
    ///
    /// **One spelling** (P3a Task 5): the rule above is
    /// `OpLogStore.documentClass(forDocId:in:)`'s, because the permit PARTITION
    /// asks the same question of the same file on the read side and two answers
    /// about where a stream sits is two answers about who may write it.
    internal static func documentClass(
        forDocId docId: String, in projectURL: URL
    ) -> DocumentClass {
        OpLogStore.documentClass(forDocId: docId, in: projectURL)
    }

    /// **The sentence the PANE shows, which knows one thing the error does
    /// not** (P3b Task 7, spec §4.5's other half).
    ///
    /// `DocumentLoadError.waitingForPiece` says *waiting for this piece to
    /// arrive*, which is the whole truth on a REVIEWER's Mac: she may write no
    /// piece of this book, so no piece is ever going to become hers and what
    /// she is waiting for is the ops. On the Mac of somebody who may write
    /// SOME of it, that sentence is misleading in the direction that matters —
    /// she is not waiting for a file, she is waiting for a person, and the
    /// thing that would end the wait is the root saying this piece is hers.
    ///
    /// **Why the error keeps its own words.** It is a generic channel: MCP
    /// returns it over a socket, a log records it, and neither knows whether
    /// anybody is looking. The PANE is the one place that knows the writer is
    /// reading the sentence right now, so it is the one place worth spending a
    /// registry read on to make it exact. `EditorHost` asks; nothing else does.
    ///
    /// **It reads nothing from the `.md`** (tripwire 20) and it asks the
    /// PERMIT LAYER rather than comparing a rung (tripwire 47):
    /// `Permit.mayStartAPieceOfTheirOwn` is the question *may this person open
    /// a piece of their own at all*, and it is spelled once, there.
    ///
    /// Only ever called on the refusing path, which is what licenses a second
    /// registry read — the ordinary load has gone past this point and paid
    /// nothing.
    @MainActor
    internal static func waitingSentence(
        _ error: DocumentLoadError, docId: String, in projectURL: URL, noun: PieceNoun
    ) -> String {
        // RULING-71's locked chapter carries its own answer — who started it,
        // as the refusing load's permit placed them — so it asks nothing more.
        if case .waitingForPiece(_, _, let locked?) = error {
            return lockedSentence(starter: locked.starter, noun: noun)
        }
        guard case .waitingForPiece(_, let root, _) = error else {
            return error.localizedDescription
        }
        let opStore = OpLogStore(
            projectURL: projectURL, identities: loadIdentities,
            state: loadDeviceState, cache: loadRegistryCache)
        // The refusing load asked about the opening, so this asks the same.
        let permit = opStore.localWritePermit(
            placement: ManifestPlacement(docId: docId, in: projectURL),
            forItsOpening: true)
        guard permit.permit.mayStartAPieceOfTheirOwn else {
            return arrivalSentence(root: root, noun: noun)
        }
        // **A piece somebody STARTED is waiting for its ops, not for a person**
        // (P3c plan 2, Option A; fix round 1, M2). Where the starter rule bound
        // and this Mac did not start the piece (`startedHere == false`), the
        // load has already named the starter (or nobody, for her own other
        // Mac), and so has the error — the same sentence a reviewer reads. Her
        // OWN piece by name is the same case: nobody is deciding anything
        // about it. Only a piece outside her pieces that nobody is recorded as
        // starting is waiting for the ROOT.
        if permit.startedHere == false || permit.permit.namesPiece(docId)
            || permit.writesAsItsStarter {
            return arrivalSentence(root: root, noun: noun)
        }
        return Self.waitingToBeToldItIsYours(root: root, noun: noun)
    }

    /// **Who the wait is for, named from the permit's own placing of the
    /// starter** (fix round 1, M2; RULING-71) — the label of somebody else,
    /// or nil where the starter is this writer's own other device (she is not
    /// waiting for anybody) or this register cannot place it. One classifier:
    /// `LocalWritePermit.starter`, never a second reading of the register here.
    nonisolated static func starterName(_ starter: LocalWritePermit.Starter?) -> String? {
        guard case .somebodyElse(let name)? = starter else { return nil }
        return name
    }

    /// **RULING-71's words for a locked chapter**, in the project's word:
    /// "This chapter's history hasn't arrived from your other device yet." —
    /// from a named somebody else, or from nobody this Mac can place.
    nonisolated static func lockedSentence(
        starter: LocalWritePermit.Starter, noun: PieceNoun
    ) -> String {
        let opening = "This \(noun.singular)'s history hasn't arrived"
        switch starter {
        case .anotherOfThisWritersDevices:
            return opening + " from your other device yet."
        case .somebodyElse(let name?):
            return opening + " from \(name) yet."
        case .somebodyElse(nil), .cannotBePlaced, .thisDevice:
            return opening + " yet."
        }
    }

    /// **Denver's words for a piece that is not hers yet** (P3c plan 2,
    /// Option A): the pane's waiting sentence and her standing line over a
    /// piece she started and nobody has claimed say the same thing, so they
    /// are spelled once. `root` nil names the root by what it is.
    nonisolated static func waitingToBeToldItIsYours(root: String?, noun: PieceNoun = .piece) -> String {
        "Waiting for \(root ?? "the book\u{2019}s author") to say this \(noun.singular) is yours."
    }

    /// "Waiting for this chapter to arrive from Sam." — in the project's word.
    nonisolated static func arrivalSentence(root: String?, noun: PieceNoun) -> String {
        guard let root else { return "Waiting for this \(noun.singular) to arrive." }
        return "Waiting for this \(noun.singular) to arrive from \(root)."
    }

    /// The label of the root this device is on, for the waiting sentence — or
    /// nil, which is the sentence without its last clause.
    ///
    /// **Only ever called on the refusing path**, which is why it is allowed to
    /// read the registry a second time: the ordinary load has already gone past
    /// this point and paid nothing.
    internal static func rootLabelForWaiting(in projectURL: URL) -> String? {
        rootLabel(in: projectURL, identities: loadIdentities, cache: loadRegistryCache)
    }

    /// `rootLabelForWaiting`'s body, callable OFF the main actor — the
    /// standing line reads the same label from a detached task
    /// (`PostureStandingLine.rootLabel`), so the two cannot name two roots.
    ///
    /// **Nil on a root's own Mac** (P3c plan 2, OA-2). The root waits too now,
    /// for a piece somebody else started; *waiting for this piece to arrive
    /// from Denver* on Denver's own Mac names the one person who is certainly
    /// not what the wait is for. `Registry.holdsARootRecord` is the one test of
    /// who is a root (Ruling AA).
    nonisolated static func rootLabel(
        in projectURL: URL, identities: LocalIdentities, cache: RegistryCache
    ) -> String? {
        guard let registry = try? TrustResolution.verifiedRegistry(
            projectURL: projectURL, cache: cache) else { return nil }
        guard !registry.holdsARootRecord(identities.author.fingerprint) else {
            return nil
        }
        let table = TrustTable.resolve(
            registry: registry, mine: identities,
            joinedRoot: cache.joinedRoot(for: projectURL))
        guard let root = table.myRoot else { return nil }
        return registry.roots.first { $0.person == root }?.label
    }
}
