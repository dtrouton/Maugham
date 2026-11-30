import Foundation

/// **What this Mac may OFFER for the document shown** (P3 spec §8; P3c Task 1).
///
/// P3a enforced the permit where lines are READ: a line its signer could not
/// write is set aside, whoever's Mac it came from. That makes the book safe and
/// leaves the writer's own Mac rude — a reviewer can still press Accept, and the
/// next read quietly sets her own act aside. `Posture` is the other half: the
/// one value every Mac surface asks *may I draw this verb?*, so a verb the table
/// would refuse is never offered in the first place.
///
/// **Asked of the permit, never re-derived.** A posture is built from a
/// `LocalWritePermit` — `OpLogStore.localWritePermit` is the one answer to *may
/// this device's actor write here* (tripwire 46) — and every verb is answered
/// by that permit's own `allows`, which is `Permit.allows`, the one table
/// (tripwire 44). What lives here is ONE switch from a surface's verb to the
/// line that verb would write, and nothing else. No rung is compared to decide
/// a verb (tripwire 47); the rung is read once, in `reason`, only to NAME why.
///
/// **Behaviour-neutral where nothing is narrowed.** `.unrestricted` — every book
/// on disk before P3, every keyless book, every book this Mac roots — allows
/// every verb, so `Posture.author` is P1's posture exactly.
///
/// **What it is not.** It is not a storage guard: *roles guard the words, not
/// the binder* (ADR 0032's limits), so the structural verbs are hidden
/// COOPERATIVELY and nothing at storage refuses a reviewer's manifest write.
/// And it is not a sharing role — an iCloud read-only share is a separate,
/// OS-level lock that claims no role.
public struct Posture: Equatable, Sendable {

    /// The permit the posture was built from. Private on purpose: a surface
    /// that could read it could ask it a question of its own, which is the
    /// second table this type exists to prevent.
    private let permit: LocalWritePermit

    /// **The root's cooperative review posture** (spec §2, §8): the name of the
    /// person whose piece this is, when this Mac — a whole-book author — has
    /// chosen to yield to them. Or (Ruling U) the name of a piece's STARTER,
    /// where somebody else started it and nobody has claimed it — `reason`
    /// tells the two apart from the permit's own `unsettledStarter`. While it is set every verb but `annotate`
    /// answers false. The Mac's override (plan ruling R2) builds the posture
    /// WITHOUT it; nothing here knows about the override.
    public let yieldingTo: String?

    /// True only for `settling`: nothing is decided yet, and only the
    /// reviewer row is offered.
    private let undecided: Bool

    public init(_ permit: LocalWritePermit, yieldingTo: String? = nil) {
        self.permit = permit
        self.yieldingTo = yieldingTo
        self.undecided = false
    }

    private init(undecidedOver permit: LocalWritePermit) {
        self.permit = permit
        self.yieldingTo = nil
        self.undecided = true
    }

    /// The writer's own hand, author of the whole book: every verb.
    public static let author = Posture(.unrestricted)

    /// **Not yet decided** (P3c Task 2, fix round 1) — the Mac's door's answer
    /// for a document it has never answered, in a book that HAS a register,
    /// in the moments before its off-main table lands. Only `annotate` is
    /// offered, because the reviewer row is every rung's: a verb appearing a
    /// frame late is fine, and a verb appearing that must not is not. `reason`
    /// is nil — nothing is known to name — and `isSettling` says so. Never
    /// the answer in a book with no register, and never the answer a verb's
    /// own door acts on (`settledPosture` does not return it).
    public static let settling = Posture(undecidedOver: .unrestricted)

    /// This is `settling`: an answer still on its way, not a refusal.
    public var isSettling: Bool { undecided }

    // MARK: - The verbs

    /// **Every verb a Mac surface gates on.** Count the cases, not a comment.
    ///
    /// A new surface verb joins by adding a case here and an arm to `probe`,
    /// whose switch carries no `default:` so the compiler asks which line the
    /// new verb would write.
    public enum Verb: CaseIterable, Sendable {
        /// Typing in the editor.
        case writeText
        /// Accepting or rejecting a suggestion — moves the words.
        case acceptOrReject
        /// Stet, archive, triage, reopen — settling somebody's note.
        case dispose
        /// A review pass's state on a piece (a manifest field; plan ruling R3).
        case setPassState
        /// Editing a statement's prose — intent, visual language, lessons, a
        /// first reader, an edition brief, a piece's own intent.
        case editStatement
        /// Rename, reorder, move, trash in the tree (cooperative; ruling R3).
        case restructure
        /// New Document / New Group at the root of the tree (ruling R3).
        case startAPiece
        /// Review's Run — a round, which stamps a pass and moves its lane
        /// (ruling R4). Author's check is not gated: it writes the reviewer row.
        case runRound
        /// ⌘S's labelled checkpoint (ruling R5 — ⌘S still flashes).
        case checkpoint
        /// Making or changing a task.
        case task
        /// Writing a translation.
        case translate
        /// Changing a figure's content — a cell, its structure, its settings,
        /// its image (report plan 6a). Asked of the FIGURE's posture, whose
        /// class carries the piece it belongs to.
        case editFigure
        /// Rewriting a chapter's Research note: asked of each owning piece's
        /// posture (Denver's ruling RULING-65).
        case editResearch
        /// Leaving a note: comment, query, suggestion, craft note. The reviewer
        /// row — everybody's.
        case annotate
    }

    /// Why a posture refuses the words of the document it was built for.
    public enum Reason: Equatable, Sendable {
        /// A reviewer: notes, never the manuscript. Also the answer where the
        /// ACTOR key narrows a permit that would otherwise write here — the
        /// assistant is the reviewer row on every device, and the translator
        /// reads `.reviewer` for the manuscript too (controller ruling F): its
        /// own words are the translation, never the piece's text.
        case reviewer
        /// An author of some pieces, and this is not one of them.
        case notYourPiece
        /// The root, yielding cooperatively to the person whose piece it is.
        case yielding(to: String)
        /// **A book author, yielding cooperatively to a piece's STARTER** (P3c
        /// plan 2 fix wave, Ruling U): somebody else started this piece and
        /// nobody has said whose it is. Her words in it are held on this Mac
        /// and asked about, and a line of this Mac's text would claim the
        /// piece and set them aside on every Mac — so, like `yielding`, every
        /// verb but `annotate` waits for *Edit Anyway*. The associated name
        /// is the starter's, as the Mac decided it.
        case yieldingToItsStarter(String)
        /// A permit this build cannot read (a later build's rung or scope), or a
        /// statement it cannot place. Nothing is decided about the words.
        case cannotJudge
        /// **Not a refusal** (P3c plan 2, Option A; ruling OA-3): an author of
        /// some pieces, writing in a piece she started that nobody has claimed.
        /// Every writing verb is offered — the words are hers on her own Mac —
        /// and this names the one thing still open: the root has not yet said
        /// whose the piece is. The standing line's sentence (*Waiting for
        /// <root> to say this piece is yours*) is the Mac's to write; the root's
        /// label is read where the waiting sentence already reads it.
        case waitingToBeClaimed
    }

    // MARK: - The one switch

    /// What a verb would write, and where it is asked.
    private struct Probe {
        let what: Written
        /// Asked of `LocalWritePermit.allowsStartingAPiece` instead of this
        /// document's class: starting a piece is not about the document shown
        /// (ruling R3), and since plan 2's Option A an author of some pieces
        /// may start one of her own as well as the book author.
        let asAnyNewPiece: Bool
    }

    /// **The ONE verb → line table.** No `default:`. Pass state, structure and a
    /// round are not ops; each is probed as *may you write this piece's text*
    /// (ruling R3/R4), because that is what a pass state and a structural verb
    /// are ABOUT and there is no op a later build could disagree with.
    private static func probe(_ verb: Verb) -> Probe {
        switch verb {
        case .writeText, .setPassState, .restructure, .runRound, .editStatement, .editResearch:
            return Probe(what: .op(.typingBurst), asAnyNewPiece: false)
        case .acceptOrReject:
            return Probe(what: .op(.claudeAccept), asAnyNewPiece: false)
        case .dispose:
            return Probe(what: .op(.annotationStet), asAnyNewPiece: false)
        case .startAPiece:
            return Probe(what: .op(.typingBurst), asAnyNewPiece: true)
        case .checkpoint:
            return Probe(what: .op(.checkpoint), asAnyNewPiece: false)
        case .task:
            return Probe(what: .op(.taskCreate), asAnyNewPiece: false)
        case .translate:
            return Probe(what: .translationRecord, asAnyNewPiece: false)
        case .editFigure:
            return Probe(what: .op(.figureCellSet), asAnyNewPiece: false)
        case .annotate:
            return Probe(what: .op(.claudeComment), asAnyNewPiece: false)
        }
    }

    /// The table's answer for `verb`, handed to `read`. The permit layer alone
    /// PRODUCES an `Allowed` (tripwire 44); this file only reads one.
    private func withAnswer<T>(to verb: Verb, _ read: (Allowed) -> T) -> T {
        let probe = Self.probe(verb)
        if probe.asAnyNewPiece {
            return read(permit.allowsStartingAPiece())
        }
        return read(permit.allows(probe.what))
    }

    // MARK: - Asking

    /// **May a surface offer this verb?**
    ///
    /// - `.yes` offers it, unless the root is yielding (then only `annotate`).
    /// - `.no` never does.
    /// - `.cannotJudge` offers `annotate` alone: a permit this build cannot
    ///   read still lets her leave a note — the reviewer row, which every rung
    ///   contains — and NEVER lets her change text.
    public func allows(_ verb: Verb) -> Bool {
        if undecided { return verb == .annotate }
        return withAnswer(to: verb) { answer in
            switch answer {
            case .yes: return verb == .annotate || yieldingTo == nil
            case .no: return false
            case .cannotJudge: return verb == .annotate
            }
        }
    }

    /// Any verb refused. NB: an author of some pieces, inside her own piece,
    /// is unrestricted since Option A (she may start a piece of her own), and
    /// in a piece she started that nobody has claimed she is restricted while
    /// `reason` is `.waitingToBeClaimed` rather than a refusal of her words.
    ///
    /// **What she may do there** (Ruling V, P3c plan 2 fix wave — the words
    /// widened to match the table, not the table narrowed): write, accept or
    /// reject a suggestion (a `claudeAccept` is manuscript text — applied on
    /// her Mac, held elsewhere, exactly like her typing), set a pass state,
    /// restructure, run a round and rewrite the piece's research (each probed
    /// as her words, rulings R3/R4 and RULING-65), and edit a figure (a figure of that piece answers exactly as the
    /// piece's text does, starter yield included — Denver's ruling R-D4,
    /// `Permit.startersPiece(of:)`).
    /// What waits for *Theirs*: `.dispose` (stet, archive, triage, reopen),
    /// ⌘S's checkpoint, tasks and translation. `.editStatement` answers yes on
    /// the PIECE's posture and is unreachable there: the statement pane asks
    /// the statement document's own posture, whose class
    /// (`.pieceStatement`) takes no Option A arm and refuses.
    public var isRestricted: Bool {
        !Verb.allCases.allSatisfy { allows($0) }
    }

    /// **Why the words of this document are not hers to change**, or nil when
    /// they are. Derived here and nowhere else; the rung is read only to NAME
    /// the reason, never to decide a verb.
    public var reason: Reason? {
        if undecided { return nil }
        if let yieldingTo {
            // Which yield it is, from the permit's own fact: the Mac hands one
            // name, and names the starter wherever the permit carries one
            // (`DocumentStore+Posture.assemble`).
            return permit.unsettledStarter != nil
                ? .yieldingToItsStarter(yieldingTo)
                : .yielding(to: yieldingTo)
        }
        let text = Self.probe(.writeText).what
        return withAnswer(to: .writeText) { answer -> Reason? in
            switch answer {
            case .yes:
                // Hers — by her scope, or (Option A) by having started a
                // piece nobody has claimed yet, which the permit decided.
                return permit.isWaitingToBeClaimed ? .waitingToBeClaimed : nil
            case .cannotJudge:
                return .cannotJudge
            case .no:
                // The writer's own hand would be allowed: the refusal is the
                // ACTOR's narrowing, which is at most the reviewer row.
                if permit.allows(text, signedBy: .author) == .yes { return .reviewer }
                // Otherwise it is the rung's. A whole-book author's hand is
                // refused nothing, and an unreadable rung answered
                // `.cannotJudge` above, so those two arms name what they would
                // mean rather than a case `PostureTests` can build.
                switch Permit.rung(of: permit.permit) {
                case .somePieces: return .notYourPiece
                case .reviewer, .wholeBook: return .reviewer
                case nil: return .cannotJudge
                }
            }
        }
    }
}
