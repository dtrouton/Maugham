import Foundation
import CryptoKit

/// **One of Maugham's notes** (told-not-silent plan 2, Part 2; plan 5,
/// Part 4): something the history shows that the writer should be told,
/// worked out from the log and never written. Two kinds, each with its own
/// facts (`Kind`): a version of a paragraph that another device's change
/// replaced without seeing it (`ReplacedVersion`), and a paragraph a re-mint
/// copied and could not match to an original (`UnmatchedCopy`).
///
/// Not an `Annotation`: it has no creation line, so nothing that walks the
/// annotation projection (the orphan sweep, Accept, the stet undo) can see it
/// or answer it by accident. The only line about it is the writer's answer, a
/// stet (or a reopen) naming its `id`.
///
/// **A reader of the kind's facts switches on `kind`**: the facts live only in
/// its payload, so a third kind is a compile error at every reader, never a
/// note drawn as another kind.
public struct MaughamNote: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        /// "A later edit replaced this version."
        case replacedVersion(Replaced)
        /// "This paragraph may appear twice."
        case possibleDuplicate(PossibleDuplicate)

        public static let replacedVersionName = "replaced_version"
        public static let possibleDuplicateName = "possible_duplicate"

        /// The kind's name on the wire (MCP's `kind`).
        public var name: String {
            switch self {
            case .replacedVersion: return Self.replacedVersionName
            case .possibleDuplicate: return Self.possibleDuplicateName
            }
        }
    }

    /// A replaced version's facts.
    public struct Replaced: Equatable, Sendable {
        /// The visible text of the version that was replaced.
        public let replacedText: String
        /// The visible text of the version that replaced it, as typed on since
        /// by changes whose writer had it in front of them (`replacingText`).
        public let standingText: String
        /// The opId of the change that replaced it (never moves: the id hashes it).
        public let replacedBy: String
        /// The page still shows `standingText` for the paragraph, so Use The
        /// Other would put back exactly the version this note is about.
        /// Always false for words a join held (nothing swaps them in).
        public let canUseTheOther: Bool
        /// The writer deleted the paragraph since (the owner's ruling,
        /// 2026-12-17): the note stays, its words to read and copy, and says
        /// `MaughamNotes.deletedSinceLine`.
        public let paragraphDeleted: Bool

        public init(replacedText: String, standingText: String, replacedBy: String, canUseTheOther: Bool,
                    paragraphDeleted: Bool = false) {
            self.replacedText = replacedText
            self.standingText = standingText
            self.replacedBy = replacedBy
            self.canUseTheOther = canUseTheOther
            self.paragraphDeleted = paragraphDeleted
        }
    }

    /// A possible duplicate's facts: the copy paragraph (`paragraphId`) a
    /// words-only re-mint could not match to an original (RULING-72).
    public struct PossibleDuplicate: Equatable, Sendable {
        /// The copy paragraph's visible words as they stand now.
        public let text: String
        /// The re-mint that copied it (never moves: the id hashes it).
        public let reMintOpId: String

        public init(text: String, reMintOpId: String) {
            self.text = text
            self.reMintOpId = reMintOpId
        }
    }

    public enum Status: String, Sendable { case open, settled }

    /// "mn-" + 26 lowercase hex digits (`MaughamNotes.id`,
    /// `MaughamNotes.duplicateId`): the same on every device that holds the
    /// same lines.
    public let id: String
    public let kind: Kind
    /// The paragraph on the page.
    public let paragraphId: String
    /// The causing line's `at` (display only): the replacing change, or the
    /// re-mint.
    public let createdAt: Date
    public let status: Status
    /// The settling stet's `at`; nil while open.
    public let answeredAt: Date?

    public init(id: String, kind: Kind, paragraphId: String, createdAt: Date,
                status: Status, answeredAt: Date?) {
        self.id = id
        self.kind = kind
        self.paragraphId = paragraphId
        self.createdAt = createdAt
        self.status = status
        self.answeredAt = answeredAt
    }
}

/// Works out Maugham's notes from a log and its derived state. Pure: it reads
/// what it is handed and hands back notes.
public enum MaughamNotes {

    /// "mn-" + the first 26 hex digits of SHA-256 over `docId`, `paragraphId`,
    /// `replaced`, `replacedBy` joined by "\n".
    public static func id(docId: String, paragraphId: String, replaced: String, replacedBy: String) -> String {
        let digest = SHA256.hash(data: Data([docId, paragraphId, replaced, replacedBy]
            .joined(separator: "\n").utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return idPrefix + hex.prefix(26)
    }

    /// A possible duplicate's id: "mn-" + the first 26 hex digits of SHA-256
    /// over "possible_duplicate", `docId`, `paragraphId` (the copy's) and
    /// `reMint` (the re-mint's opId) joined by "\n". The kind's name leads, so
    /// it never meets a replaced version's id over the same strings.
    public static func duplicateId(docId: String, paragraphId: String, reMint: String) -> String {
        let digest = SHA256.hash(data: Data([MaughamNote.Kind.possibleDuplicateName, docId, paragraphId, reMint]
            .joined(separator: "\n").utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return idPrefix + hex.prefix(26)
    }

    /// **A held version's id** (RULING-75; close-out piece A): "mn-" + the
    /// first 26 hex digits of SHA-256 over "held_version", `docId`,
    /// `absorbed` (the paragraph the join took off, which never moves),
    /// `other` (the line that wrote the held words) and `join` (the join's
    /// opId) joined by "\n". Its own name leads, so it never meets a
    /// replaced version's id over the same strings, and a Keep This of one
    /// never settles the other.
    public static func heldId(docId: String, absorbed: String, other: String, join: String) -> String {
        let digest = SHA256.hash(data: Data([heldVersionKey, docId, absorbed, other, join]
            .joined(separator: "\n").utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return idPrefix + hex.prefix(26)
    }

    static let heldVersionKey = "held_version"

    /// What every note's id begins with. An annotation's id is an op id (a
    /// ULID, upper-case), so it never does.
    public static let idPrefix = "mn-"

    /// The sentence a Keep This stet carries as its `userResponse`: the
    /// version on the page stands. Both apps write it, so it lives here.
    public static let keptResponse = "Kept the version on the page."

    /// The sentence a Keep Both stet carries as its `userResponse`: the copy
    /// stays beside the paragraph it may repeat. Both apps write it.
    public static let keptBothResponse = "Kept both."

    /// What a possible duplicate says (plan 5, Part 4). Both apps draw it.
    public static let mayAppearTwiceLine = "This paragraph may appear twice."

    /// What a note says when its paragraph has changed since the version
    /// that replaced the other one (`MaughamNote.canUseTheOther` false): Use
    /// The Other is not offered. Both apps draw it, so it lives here.
    public static let changedSinceLine = "This paragraph has changed since."

    /// What a note says in that place when the writer deleted its paragraph
    /// since (`MaughamNote.Replaced.paragraphDeleted`). Both apps draw it.
    public static let deletedSinceLine = "This paragraph was deleted since."

    /// Whether `id` — a stet's or a reopen's `sourceAnnotationId` — names one
    /// of Maugham's notes rather than an annotation.
    public static func isNoteId(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// An answer that settles a note: Keep This (a replaced version) or Keep
    /// Both (a possible duplicate). Both write a stet naming the note.
    public enum Answer: Sendable {
        case keepThis, keepBoth
    }

    /// Why a note may not take an answer.
    public enum AnswerRefusal: Error, Equatable, Sendable {
        /// No such note, or a note of the other kind.
        case unknownNote
        /// Answered already (on this device or another).
        case alreadySettled
    }

    /// **Whether `note` may be answered with `answer`** (#170 N6), or why
    /// not: it exists (as the log now derives it), it is open, and it is of
    /// the answer's kind. Both apps' Keep This and Keep Both ask it (tripwire
    /// 19), so a stet is never written for a note that is gone, settled or of
    /// the other kind. Nil: answerable.
    public static func refusal(answering note: MaughamNote?, with answer: Answer) -> AnswerRefusal? {
        guard let note else { return .unknownNote }
        switch (answer, note.kind) {
        case (.keepThis, .replacedVersion), (.keepBoth, .possibleDuplicate): break
        case (.keepThis, .possibleDuplicate), (.keepBoth, .replacedVersion): return .unknownNote
        }
        return note.status == .open ? nil : .alreadySettled
    }

    /// One note per record in `state.replaced` (a deleted paragraph's too:
    /// `paragraphDeleted`), one per word a join held
    /// (`state.absorbedVersions`: a replaced version on the survivor, by
    /// `heldId`, its words the held ones, `canUseTheOther` false), and one per copy in
    /// `state.unmatchedCopies` or `state.guessedCopies`. A note is settled when the latest honoured
    /// stet-or-reopen line naming its id (`provenance.sourceAnnotationId`)
    /// is a stet; open when there is none or the latest is a reopen.
    /// Honoured is `AnnotationDeriver`'s own predicate
    /// (`isHonouredLifecycleOp`, which never asks for a creation op), judged
    /// by `amendments`. Newest first by `createdAt`, then `id`.
    public static func derive(
        ops: [Op], state: Deriver.DerivedState, docId: String,
        amendments: AnnotationAmendments = .honourEverything
    ) -> [MaughamNote] {
        // A guessed copy (the fallback's crossing duplicate, plan 2a Task 3)
        // is told exactly as an unmatched copy: "may appear twice".
        let unmatched = state.unmatchedCopies + state.guessedCopies
        guard !state.replaced.isEmpty || !unmatched.isEmpty || !state.absorbedVersions.isEmpty else { return [] }
        var replacedRecords: [String: ReplacedVersion] = [:]
        for record in state.replaced {
            let id = id(docId: docId, paragraphId: record.paragraphId,
                        replaced: record.replaced, replacedBy: record.replacedBy)
            replacedRecords[id] = record
        }
        var heldRecords: [String: AbsorbedVersion] = [:]
        for held in state.absorbedVersions {
            heldRecords[heldId(docId: docId, absorbed: held.absorbed, other: held.other, join: held.join)] = held
        }
        var copies: [String: UnmatchedCopy] = [:]
        for copy in unmatched {
            copies[duplicateId(docId: docId, paragraphId: copy.paragraphId, reMint: copy.reMintOpId)] = copy
        }
        var at: [String: Date] = [:]
        let causes = Set(state.replaced.map(\.replacedBy)).union(unmatched.map(\.reMintOpId))
            .union(state.absorbedVersions.map(\.join))
        var answer: [String: Op] = [:]
        for op in ops {
            if causes.contains(op.opId), at[op.opId] == nil { at[op.opId] = op.at }
            guard op.kind == .annotationStet || op.kind == .annotationReopen,
                  let src = op.provenance?.sourceAnnotationId,
                  replacedRecords[src] != nil || copies[src] != nil || heldRecords[src] != nil,
                  AnnotationDeriver.isHonouredLifecycleOp(op, amendments: amendments)
            else { continue }
            if let latest = answer[src], latest.opId >= op.opId { continue }
            answer[src] = op
        }
        func note(_ id: String, _ kind: MaughamNote.Kind, paragraphId: String, cause: String) -> MaughamNote {
            let settled = answer[id].flatMap { $0.kind == .annotationStet ? $0 : nil }
            return MaughamNote(
                id: id, kind: kind, paragraphId: paragraphId,
                createdAt: at[cause] ?? .distantPast,
                status: settled == nil ? .open : .settled,
                answeredAt: settled?.at)
        }
        let replacedNotes = replacedRecords.map { id, record in
            let standing = Deriver.visibleText(record.replacingText)
            let onThePage = state.paragraphs[record.paragraphId].map(Deriver.visibleText)
            return note(id, .replacedVersion(MaughamNote.Replaced(
                replacedText: Deriver.visibleText(record.replacedText),
                standingText: standing, replacedBy: record.replacedBy,
                canUseTheOther: onThePage == standing, paragraphDeleted: onThePage == nil)),
                paragraphId: record.paragraphId, cause: record.replacedBy)
        }
        let heldNotes = heldRecords.map { id, held in
            note(id, .replacedVersion(MaughamNote.Replaced(
                replacedText: Deriver.visibleText(held.otherText),
                standingText: Deriver.visibleText(held.joinedText), replacedBy: held.join,
                canUseTheOther: false)),
                paragraphId: held.survivor, cause: held.join)
        }
        let duplicateNotes = copies.map { id, copy in
            note(id, .possibleDuplicate(MaughamNote.PossibleDuplicate(
                text: state.paragraphs[copy.paragraphId].map(Deriver.visibleText) ?? "",
                reMintOpId: copy.reMintOpId)),
                paragraphId: copy.paragraphId, cause: copy.reMintOpId)
        }
        return (replacedNotes + heldNotes + duplicateNotes)
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }
}
