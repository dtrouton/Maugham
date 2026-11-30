import XCTest
import MaughamCore
@testable import Maugham

/// RULING-33 as amended 2026-11-30: the automatic repair stands down once any
/// line other than the accept's own wrote the paragraph after it. The text
/// being equal to the accept's is not proof that the accept put it there.
/// `AnnotationConvergenceTests` holds the plain race, which still converges.
@MainActor
final class RejectRepairStandsDownTests: XCTestCase {

    private static let original = "The night was very dark and cold."
    private static let applied = "The night was pitch black and cold."
    private static let span = SpanAnchor(quote: "very dark", prefix: "was ", suffix: " and", posHint: 14)

    private struct Note { let dir: URL; let doc: Document; let pid: String; let id: String }

    private func accepted(_ prefix: String) async throws -> Note {
        let (dir, url) = try makeTestProject(prefix: prefix, initialMd: "\(Self.original)\n")
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: nil)
        let pid = try XCTUnwrap(doc.sequence.first)
        let id = try await doc.addAnnotation(kind: .suggestedChange, paragraphId: pid, body: "b",
                                             suggestedText: "pitch black", span: Self.span)
        try await doc.acceptAnnotation(id: id)
        XCTAssertEqual(doc.paragraph(id: pid), Self.applied, "premise")
        return Note(dir: dir, doc: doc, pid: pid, id: id)
    }

    private func peer(_ kind: OpKind, _ id: String, _ n: Note) async throws {
        try await OpLogStore(projectURL: n.dir).append(Op(
            opId: ULID.generate(), docId: n.doc.docId, at: Date(), device: "peer", session: "p",
            kind: kind, changes: [], sequence: nil,
            provenance: Op.Provenance(sessionId: "p", sourceAnnotationId: id)))
        try await n.doc.handleExternalLogChange()
    }

    private func type(_ text: String, _ n: Note) async throws {
        n.doc.setParagraph(id: n.pid, text: text)
        try await n.doc.flushBurstNow()
    }

    /// Accept → a peer's archive → Reopen → the writer puts the old words back.
    private func refusedNote(_ prefix: String) async throws -> Note {
        let n = try await accepted(prefix)
        try await peer(.claudeArchive, n.id, n)
        try await n.doc.reopenAnnotation(id: n.id)
        try await type(Self.original, n)
        return n
    }

    private func assertTypedWordsStand(_ n: Note, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(n.doc.paragraph(id: n.pid), Self.applied, "the writer's typing stands", file: file, line: line)
        XCTAssertFalse(n.doc.opLogSnapshot.contains { $0.provenance?.synthesisSource == .rejectConvergence },
                       "and no repair was written", file: file, line: line)
        XCTAssertEqual(n.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == n.id }?.status,
                       .rejected, file: file, line: line)
    }

    func test_typedByHand_thenRejected_theNextSyncKeepsTheTyping() async throws {
        let n = try await refusedNote("RRSD-type-reject")
        try await type(Self.applied, n)
        try await n.doc.rejectAnnotation(id: n.id)
        try await peer(.claudeArchive, "01UNRELATED", n)
        assertTypedWordsStand(n)
        await n.doc.close()
    }

    func test_rejected_thenTypedByHand_theNextSyncKeepsTheTyping() async throws {
        let n = try await refusedNote("RRSD-reject-type")
        try await n.doc.rejectAnnotation(id: n.id)
        try await type(Self.applied, n)
        try await peer(.claudeArchive, "01UNRELATED", n)
        assertTypedWordsStand(n)
        await n.doc.close()
    }

    func test_typedByHand_thenThePhonesRejectMerges_keepsTheTyping() async throws {
        let n = try await refusedNote("RRSD-phone-reject")
        try await type(Self.applied, n)
        try await peer(.claudeReject, n.id, n)
        assertTypedWordsStand(n)
        await n.doc.close()
    }

    /// What an ordinary Mac accept writes: its own line, then a burst on the
    /// same device carrying the text the accept just wrote. That echo is not
    /// a later write: with it in the log, the plain race still converges.
    func test_theAcceptsOwnBurstIsNotALaterWrite_andThePlainRaceStillConverges() async throws {
        let n = try await accepted("RRSD-echo")
        try await n.doc.flushBurstNow()
        let accept = try XCTUnwrap(n.doc.opLogSnapshot.last { $0.kind == .claudeAccept })
        let after = n.doc.opLogSnapshot.filter {
            $0.opId > accept.opId && $0.changes.contains { $0.paragraphId == n.pid }
        }
        XCTAssertEqual(after.map(\.kind), [.typingBurst], "an accept's later lines on the Mac")
        XCTAssertEqual(after.first?.device, accept.device)
        XCTAssertEqual(after.first?.changes.first?.next, accept.changes.first?.next)
        try await peer(.claudeReject, n.id, n)
        XCTAssertEqual(n.doc.paragraph(id: n.pid), Self.original, "the repair took the splice out")
        await n.doc.close()
    }

    /// Unflushed typing folded into the accept's `prior` is not a later write
    /// either: the accept, its echo, the peer's reject.
    func test_anAcceptOverUnflushedTyping_stillConverges() async throws {
        let (dir, url) = try makeTestProject(prefix: "RRSD-unflushed", initialMd: "\(Self.original)\n")
        let doc = try await Document.load(url: url, device: "test", session: "s", presenter: nil)
        let pid = try XCTUnwrap(doc.sequence.first)
        let id = try await doc.addAnnotation(kind: .suggestedChange, paragraphId: pid, body: "b",
                                             suggestedText: "pitch black", span: Self.span)
        doc.setParagraph(id: pid, text: Self.original + " Rain fell.")
        try await doc.acceptAnnotation(id: id)
        let n = Note(dir: dir, doc: doc, pid: pid, id: id)
        try await peer(.claudeReject, id, n)
        XCTAssertEqual(doc.paragraph(id: pid), Self.original + " Rain fell.")
        await doc.close()
    }
}
