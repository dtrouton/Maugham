import Foundation

/// **What this device's own hand may write into one stream** (P3a Task 8).
///
/// Every other permit question in this milestone is asked of a line that
/// already exists: a seal names a key, the key names a person, the person's
/// timeline says what they could write when they wrote it. This one is asked
/// BEFORE a line exists — by the load seam, which must not mint a `bootstrap`
/// this device may not sign, and by P3c's membrane, which must not let a
/// keystroke become an op the next read sets aside. It is the same table
/// (`Permit.allows`); what differs is that the answer is wanted in advance.
///
/// **Resolved once and carried**, rather than asked per op. The two inputs are
/// a folder read (the registry, behind `OpLogStore`'s own cached table) and a
/// manifest decode (the document class), and one document emits many lines. A
/// `Document` stamps one of these at load and every later question is a switch.
///
/// **The neutral case costs nothing at all.** A book with no permit events —
/// which is every book written before P3, every keyless book, and every book
/// this Mac roots — answers `PermitTimeline.bookAuthor`, and the writer's own
/// hand under that permit may write every class, so the document class is never
/// resolved and no manifest is read. That is what makes this behaviour-neutral
/// for every project already on disk rather than merely equivalent.
public struct LocalWritePermit: Equatable, Sendable {

    /// This device's own permit in this book, as of the load.
    public let permit: Permit

    /// **The key this value answers for.** A device is four writers and they do
    /// not share a permit (spec §2), so the narrowing is part of the question
    /// rather than an argument to it — which is what lets `documentClass` be
    /// nil safely: *nil* means *no question THIS value can be asked turns on
    /// where the stream sits*, and that is only decidable once the actor is
    /// fixed.
    public let actor: DeviceActor

    /// Where this stream sits — resolved ONLY when an answer could turn on it.
    public let documentClass: DocumentClass?

    /// **Whether this Mac started the piece** (P3c plan 2, Option A; rulings
    /// OA-1 and OA-2; RULING-71 for a book nobody is narrowed in) — `true`
    /// where this very device is the piece's recorded starter, `false` where
    /// some other device is (this writer's other device, somebody else, or a
    /// device this register cannot place), and **nil where the starter rule
    /// does not bind**: a book with no register, a piece with no starter
    /// recorded (made before starters were recorded), a starter the register
    /// shows revoked or retired, or a stream that is not a piece. Nil is
    /// today's rule, exactly.
    ///
    /// In a narrowed book it is decided on every ask. In a book with a
    /// register that nobody is narrowed in it is decided only where the
    /// caller asks about the piece's OPENING (`forItsOpening`, which the load
    /// passes when the chapter has no history), so a chapter with a history —
    /// and every surface that asks a posture — pays no manifest read for it.
    ///
    /// Read by `mayMintOpening`, `waitsOnlyForItsStarter` and the Mac's
    /// waiting sentence.
    public let startedHere: Bool?

    /// **Who started the piece, as this register places them** — set exactly
    /// where `startedHere` is (nil where it is nil). The one answer a surface
    /// reads to say who a locked chapter is waiting for (RULING-71); it is
    /// `TrustTable.starter(ofPieceStartedBy:)` and `starterStanding` asked
    /// once, here, so no surface classifies a starter of its own.
    public let starter: Starter?

    /// Whether anybody in this book is narrowed (`TrustTable
    /// .hasNarrowingPermits`) — Option A's starter rule then binds, and no
    /// surface offers *Edit Anyway* over it (R-D).
    public let somebodyIsNarrowed: Bool

    /// Where a piece's recorded starter stands, for the words a locked
    /// chapter says.
    public enum Starter: Equatable, Sendable {
        /// This very device started it: it mints the opening.
        case thisDevice
        /// Another of this writer's own devices, still admitted: the chapter
        /// waits for its history from there.
        case anotherOfThisWritersDevices
        /// Somebody else, admitted here — named as the register names them
        /// (their label, else their four-character code); nil where it cannot.
        case somebodyElse(name: String?)
        /// A device this register cannot place: one no record here names yet,
        /// a stranger, another root's member, a Mac on no chain, a contested
        /// key, or a key that is not a writer's hand (`StarterStanding.unknown`).
        case cannotBePlaced
    }

    /// **Option A's arm** (ruling OA-3): an author of some pieces, in a piece
    /// one of her own devices started, which is outside her scope and which
    /// no book author has written a word of. Her manuscript text there is
    /// `.yes` on her own Mac — the same line the partition applies on her Mac
    /// and holds on every other one — until the root says whose it is.
    ///
    /// Decided once, by `OpLogStore.localWritePermit`, from the three facts
    /// the partition's arm asks (`PermitPartition.appliesOnItsWritersOwnMac`),
    /// and false everywhere else — every book nobody is narrowed in included.
    public let writesAsItsStarter: Bool

    /// **Somebody else started this piece and nobody has claimed it** (P3c
    /// plan 2 fix wave, Ruling U) — the other side of OA-3, on a book
    /// author's Mac. Nil everywhere else.
    ///
    /// Set only where the writer's own hand here is a book author's (whose
    /// manuscript text would CLAIM the piece — `Permit
    /// .claimsAPieceByWritingItsText`), the piece's recorded starter is
    /// somebody else and still standing (`TrustTable.starter(ofPieceStartedBy:)`
    /// answers `.somebodyElse`; a revoked or retired starter binds nothing),
    /// the starter's own permit does not author the piece (`TrustTable
    /// .starterAuthors` — false until *Theirs*, and for a starter this register
    /// cannot name yet), and no book author has written its text
    /// (`LocalWritePermitBuilder.unownedPiece`). One keystroke there would
    /// set the starter's words aside on every Mac (§4.5), so the Mac's
    /// posture door YIELDS to the starter cooperatively — the root's *Edit Anyway*
    /// (plan 1's) is how a book author who means it claims the piece. It is a
    /// fact about the piece, and it is true whether or not this Mac has any
    /// of its ops — the manifest can sync before the `.md` and the op log.
    ///
    /// It widens nothing and refuses nothing: `allows` answers exactly as it
    /// would without it. What a surface may OFFER is the posture's, which
    /// reads the yield the Mac hands it.
    public let unsettledStarter: UnsettledStarter?

    /// Who started a piece nobody has claimed, as the register names them.
    public struct UnsettledStarter: Equatable, Sendable {
        /// The recorded starter — `StructureItem.startedBy`, an author device
        /// id.
        public let deviceId: String
        /// What this register calls its writer: their label, else their
        /// four-character code (`TrustTable.label(forDeviceSlug:)`, the
        /// waiting sentence's own resolution). Nil where the register cannot
        /// name the device at all — its record has not synced here yet.
        public let name: String?

        public init(deviceId: String, name: String?) {
            self.deviceId = deviceId
            self.name = name
        }

        /// **What a yield to them calls them** — `name`, else, for a device
        /// whose record has not synced here, what it is. The one spelling on
        /// both surfaces (the Mac's standing line, the phone's refusal —
        /// tripwire 19).
        public var yieldName: String { name ?? "Somebody else" }
    }

    public init(
        permit: Permit, actor: DeviceActor, documentClass: DocumentClass?,
        startedHere: Bool? = nil, writesAsItsStarter: Bool = false,
        unsettledStarter: UnsettledStarter? = nil,
        starter: Starter? = nil, somebodyIsNarrowed: Bool = false
    ) {
        self.permit = permit
        self.actor = actor
        self.documentClass = documentClass
        self.startedHere = startedHere
        self.starter = starter
        self.somebodyIsNarrowed = somebodyIsNarrowed
        self.writesAsItsStarter = writesAsItsStarter
        self.unsettledStarter = unsettledStarter
    }

    /// The answer every book already on disk gives the writer's own hand:
    /// author of the whole book, from the start, with nothing to place.
    public static let unrestricted = LocalWritePermit(
        permit: .bookAuthor, actor: .author, documentClass: nil)

    /// **The most restrictive class there is.**
    ///
    /// A project statement is the book author's alone (spec §2): `authors` is
    /// true for `.author(.book)` and false for every other permit, and no other
    /// class refuses anything this one allows. So it is the class to stand in
    /// when there is none — and for the one permit the nil arm is ever built
    /// under, the whole book's, it gives the same answer every class does.
    /// Pinned by `LocalWritePermitTests`.
    public static let hardestClass: DocumentClass = .projectStatement

    /// May this device's own `actor` key write `what` here?
    public func allows(_ what: Written) -> Allowed {
        answer(what, signedBy: actor)
    }

    /// **The table's answer, and Option A's one widening of it.**
    ///
    /// The widening moves a `.no` to `.yes` and nothing else, and only where
    /// `writesAsItsStarter` AND the permit layer's own §4.5 shape
    /// (`Permit.startsAPieceNobodyHasClaimed`) both say so — so it reaches
    /// manuscript text signed by her own hand and never a disposition, a
    /// checkpoint, a task, a translation, or any key but the author's.
    private func answer(_ what: Written, signedBy key: DeviceActor) -> Allowed {
        let cls = documentClass ?? Self.hardestClass
        let answer = permit.allows(what, in: cls, actor: key)
        guard writesAsItsStarter, case .no = answer,
              permit.startsAPieceNobodyHasClaimed(what, in: cls, actor: key)
        else { return answer }
        return .yes
    }

    /// **Is the `.yes` for her words here Option A's, rather than her scope's?**
    /// — what makes a posture say *waiting for the root to say this piece is
    /// yours* while every writing verb is offered. Asked of the one line
    /// typing writes, so it is true exactly where the widening decided it.
    public var isWaitingToBeClaimed: Bool {
        guard writesAsItsStarter else { return false }
        let cls = documentClass ?? Self.hardestClass
        let text = Written.op(.typingBurst)
        return permit.allows(text, in: cls, actor: actor) != .yes
            && answer(text, signedBy: actor) == .yes
    }

    /// **May this Mac mint the piece's opening?** — the ONE predicate the
    /// load's bootstrap guard asks (P3c plan 2, Option A; rulings OA-1, OA-2).
    ///
    /// - **The starter rule, in a narrowed book**: only the device the piece
    ///   records as its starter mints its opening — the root included (OA-2),
    ///   and her own OTHER Mac included (Review Focus 1: it waits, then
    ///   applies her lines when they arrive). And even there only where this
    ///   Mac may write the opening at all, so a reviewer named as a starter
    ///   by an unsigned manifest mints nothing.
    /// - **The same rule in a book nobody is narrowed in** (RULING-71): a
    ///   chapter another device started waits for its history rather than
    ///   minting a second copy, where the caller asked about its opening.
    /// - **No starter recorded, a starter revoked or retired, or no register**:
    ///   today's rule exactly — whoever may write the piece's text mints it.
    public var mayMintOpening: Bool {
        let opening = allows(.op(.bootstrap)) == .yes
        guard let startedHere else { return opening }
        return startedHere && opening
    }

    /// **Is the starter the ONE thing in the way of the opening?** (RULING-71,
    /// R-D) — this Mac did not start the piece, it may otherwise write the
    /// opening, and nobody in the book is narrowed. Exactly where a surface may
    /// offer *Edit Anyway* (`mintingAnyway()`); a narrowed book keeps Option
    /// A's wait with no way past it.
    public var waitsOnlyForItsStarter: Bool {
        startedHere == false
            && allows(.op(.bootstrap)) == .yes
            && !somebodyIsNarrowed
    }

    /// **The same permit with the starter question dropped** — *Edit Anyway*
    /// over a chapter whose history has not arrived (RULING-71): the opening
    /// is minted as today. Only where `waitsOnlyForItsStarter`; anywhere else
    /// it is this permit unchanged, so it can never lift a narrowed book's
    /// wait or widen what the table allows.
    public func mintingAnyway() -> LocalWritePermit {
        guard waitsOnlyForItsStarter else { return self }
        return LocalWritePermit(
            permit: permit, actor: actor, documentClass: documentClass,
            startedHere: nil, writesAsItsStarter: writesAsItsStarter,
            unsettledStarter: unsettledStarter,
            starter: nil, somebodyIsNarrowed: somebodyIsNarrowed)
    }

    /// **May this key start a piece at all?** — the `.startAPiece` verb's
    /// question (P3c plan 2, Option A widens ruling R3).
    ///
    /// The table's answer in the hardest class says *yes* for a book author's
    /// hand, whose every piece is already theirs. An author of some pieces is
    /// refused there, and she may now open a piece of her own
    /// (`Permit.mayOpenAPieceOfTheirOwn`, the permit layer's one spelling of
    /// which key on which rung may): that is a `.yes`. A reviewer, a narrowed
    /// actor and a permit this build cannot read keep the table's answer.
    public func allowsStartingAPiece() -> Allowed {
        let answer = permit.allows(
            .op(.typingBurst), in: Self.hardestClass, actor: actor)
        guard case .no = answer, permit.mayOpenAPieceOfTheirOwn(actor: actor)
        else { return answer }
        return .yes
    }

    /// **The same question of another of this device's keys.**
    ///
    /// For the one caller that signs with a key other than the one the permit
    /// was resolved under: the task rebalance is `maugham`'s act, on a document
    /// the writer's hand opened. Only the VERDICT is reliable here — where the
    /// class was not resolved, a refusal's NOUN is computed against the stand-in
    /// class and could name *a statement* where *the manuscript* is the truer
    /// word — so no surface reads this; its caller compares against `.yes`.
    public func allows(_ what: Written, signedBy other: DeviceActor) -> Allowed {
        answer(what, signedBy: other)
    }

    /// **Whether the class need not be resolved at all** — asked of a bare
    /// permit, because the caller that asks it (`OpLogStore.localWritePermit`)
    /// is deciding whether to PAY for a manifest decode and has no class yet.
    ///
    /// One condition, and deliberately not a per-kind probe: the writer's own
    /// hand under a whole-book permit gives the same answer in every class, for
    /// every kind, so nothing that can be asked of the resulting value can be
    /// answered wrongly by the stand-in class. A narrowed actor is excluded
    /// even under that permit — the assistant's refusals name a NOUN, and the
    /// noun is the one thing the class still changes.
    public static func answersWithoutTheClass(
        _ permit: Permit, as actor: DeviceActor
    ) -> Bool {
        permit == .bookAuthor && actor == .author
    }
}
