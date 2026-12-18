import Foundation
@testable import MaughamCore
@testable import Maugham

/// **A hand-stamped pending file stamps what a Document would have** (fix
/// round 2, I3): the lines it had taken in (`seen`, `basis`) and the order
/// they derive (`orderTakenIn`), read off the log as it stood when the file
/// was written, before any peer line a test plants after it. So a test that
/// means a stale file exercises the one question (`sawEveryLine(of:)`)
/// rather than a missing field.
extension PendingBuffer.Stamp {
    /// What a Document that had taken in exactly `lines` stamps.
    static func takenIn(_ lines: [Op]) -> Self {
        PendingBuffer.Stamp(
            basis: lines.map(\.opId).max(),
            seen: PendingBuffer.SeenLines(opIds: lines.map(\.opId)),
            orderTakenIn: Deriver.deriveWithSequenceFallback(ops: lines).sequence,
            witnesses: [:])
    }

    /// `takenIn(_:)` over the document's log as it stands now.
    @MainActor
    static func takenIn(project: URL, docId: String) async throws -> Self {
        takenIn(try await OpLogStore(projectURL: project).load(docId: docId))
    }

    /// A file an older build wrote: a basis and nothing else.
    static func olderBuild(basis: String?) -> Self {
        PendingBuffer.Stamp(basis: basis, seen: nil, orderTakenIn: nil, witnesses: nil)
    }
}
