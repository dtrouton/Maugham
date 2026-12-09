import Foundation
import CryptoKit

/// **One of Maugham's notes** (told-not-silent plan 2, Part 2): something the
/// history shows that the writer should be told, worked out from the log and
/// never written. Today one kind: a version of a paragraph that another
/// device's change replaced without seeing it (`ReplacedVersion`).
///
/// Not an `Annotation`: it has no creation line, so nothing that walks the
/// annotation projection (the orphan sweep, Accept, the stet undo) can see it
/// or answer it by accident. The only line about it is the writer's answer, a
/// stet (or a reopen) naming its `id`.
public struct MaughamNote: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case replacedVersion }
    public enum Status: String, Sendable { case open, settled }

    /// "mn-" + 26 lowercase hex digits (`MaughamNotes.id`): the same on every
    /// device that holds the same lines.
    public let id: String
    public let kind: Kind
    /// The paragraph on the page.
    public let paragraphId: String
    /// The visible text of the version that was replaced.
    public let replacedText: String
    /// The visible text of the version that replaced it, as typed on since
    /// by changes whose writer had it in front of them (`replacingText`).
    public let standingText: String
    /// The opId of the change that replaced it (never moves: the id hashes it).
    public let replacedBy: String
    /// The replacing change's `at` (display only).
    public let createdAt: Date
    public let status: Status
    /// The settling stet's `at`; nil while open.
    public let answeredAt: Date?
    /// The page still shows `standingText` for the paragraph, so Use The
    /// Other would put back exactly the version this note is about.
    public let canUseTheOther: Bool

    public init(
        id: String, kind: Kind, paragraphId: String, replacedText: String,
        standingText: String, replacedBy: String, createdAt: Date,
        status: Status, answeredAt: Date?, canUseTheOther: Bool
    ) {
        self.id = id
        self.kind = kind
        self.paragraphId = paragraphId
        self.replacedText = replacedText
        self.standingText = standingText
        self.replacedBy = replacedBy
        self.createdAt = createdAt
        self.status = status
        self.answeredAt = answeredAt
        self.canUseTheOther = canUseTheOther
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

    /// What every note's id begins with. An annotation's id is an op id (a
    /// ULID, upper-case), so it never does.
    public static let idPrefix = "mn-"

    /// The sentence a Keep This stet carries as its `userResponse`: the
    /// version on the page stands. Both apps write it, so it lives here.
    public static let keptResponse = "Kept the version on the page."

    /// What a note says when its paragraph has changed since the version
    /// that replaced the other one (`MaughamNote.canUseTheOther` false): Use
    /// The Other is not offered. Both apps draw it, so it lives here.
    public static let changedSinceLine = "This paragraph has changed since."

    /// Whether `id` — a stet's or a reopen's `sourceAnnotationId` — names one
    /// of Maugham's notes rather than an annotation.
    public static func isNoteId(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// One note per record in `state.replaced`. A note is settled when the
    /// latest honoured stet-or-reopen line naming its id
    /// (`provenance.sourceAnnotationId`) is a stet; open when there is none
    /// or the latest is a reopen. Honoured is `AnnotationDeriver`'s own
    /// predicate (`isHonouredLifecycleOp`, which never asks for a creation
    /// op), judged by `amendments`. Newest first by `createdAt`, then `id`.
    public static func derive(
        ops: [Op], state: Deriver.DerivedState, docId: String,
        amendments: AnnotationAmendments = .honourEverything
    ) -> [MaughamNote] {
        guard !state.replaced.isEmpty else { return [] }
        var records: [String: ReplacedVersion] = [:]
        for record in state.replaced {
            let id = id(docId: docId, paragraphId: record.paragraphId,
                        replaced: record.replaced, replacedBy: record.replacedBy)
            records[id] = record
        }
        var at: [String: Date] = [:]
        let replacing = Set(state.replaced.map(\.replacedBy))
        var answer: [String: Op] = [:]
        for op in ops {
            if replacing.contains(op.opId), at[op.opId] == nil { at[op.opId] = op.at }
            guard op.kind == .annotationStet || op.kind == .annotationReopen,
                  let src = op.provenance?.sourceAnnotationId, records[src] != nil,
                  AnnotationDeriver.isHonouredLifecycleOp(op, amendments: amendments)
            else { continue }
            if let latest = answer[src], latest.opId >= op.opId { continue }
            answer[src] = op
        }
        return records.map { id, record in
            let standing = Deriver.visibleText(record.replacingText)
            let settled = answer[id].flatMap { $0.kind == .annotationStet ? $0 : nil }
            return MaughamNote(
                id: id, kind: .replacedVersion, paragraphId: record.paragraphId,
                replacedText: Deriver.visibleText(record.replacedText),
                standingText: standing, replacedBy: record.replacedBy,
                createdAt: at[record.replacedBy] ?? .distantPast,
                status: settled == nil ? .open : .settled,
                answeredAt: settled?.at,
                canUseTheOther: state.paragraphs[record.paragraphId].map(Deriver.visibleText) == standing)
        }
        .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }
}
