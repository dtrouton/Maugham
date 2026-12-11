import Foundation
import MaughamCore
import os

private let netLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "UnexplainedLoss")

/// **The safety net** (told-not-silent design Part 5, RULING-69; plan 5
/// Task 7). At each merge into this open document, and at the adoption that
/// follows a merge's burst, the page before is compared with the page after
/// (`UnexplainedLoss.judge`); words that left it with nothing to explain them
/// go to `unexplainedLossSink` and are logged as a fault, by id, never words.
///
/// Watches merges, not loads (the plan's ruling R-F): at a load the only
/// "before" is the `.md`, which other devices also write. Both points are
/// taken inside one main-actor turn, so no keystroke falls between them.
extension Document {

    /// Test-observable: how many pages the net has judged, so a suite that
    /// asserts it recorded nothing can show it looked.
    static var netWatchesForTesting = 0
    /// Test-observable: paragraphs whose words left the page in a way only a
    /// line, a note or Core explained (they survived the words check).
    static var netExplainedForTesting = 0

    /// The page as the writer reads it now, for the net; nil when nothing
    /// is listening, so a Document with no sink pays nothing.
    func pageForTheNet() -> [UnexplainedLoss.Paragraph]? {
        guard unexplainedLossSink != nil else { return nil }
        return sequence.map { UnexplainedLoss.Paragraph(id: $0, text: Deriver.visibleText(paragraphs[$0] ?? "")) }
    }

    /// Judges the page now against `before`, the lines `arrived` and the log
    /// `ops` this Document now holds; `departed` are paragraphs that left
    /// with their lines (RULING-67). Records and logs what it finds.
    func watchTheNet(
        before: [UnexplainedLoss.Paragraph], arrived: [Op], ops: [Op], departed: Set<String>,
        departedLines: [Op] = []
    ) {
        guard let sink = unexplainedLossSink, let after = pageForTheNet() else { return }
        Document.netWatchesForTesting += 1
        let (lost, explained) = UnexplainedLoss.judgeCounting(
            docId: docId, before: before, after: after, arrived: arrived,
            departedLines: departedLines, aliases: aliases,
            witnessLine: { id in ops.last { $0.opId == id } },
            notes: { self.maughamNotes() },
            absences: {
                // An all-old log's page is its newest order line alone: what
                // that line leaves out is out of play, and the net cannot tell
                // more. A step-2 log asks Core.
                guard ops.contains(where: { $0.orderRule != nil }) else { return Set(before.map(\.id)) }
                return Deriver.departedOrOutOfPlay(ops: ops).union(departed)
            },
            at: Date())
        Document.netExplainedForTesting += explained
        guard !lost.isEmpty else { return }
        for loss in lost {
            netLog.fault(
                "words left the page with nothing to explain it: doc \(loss.docId, privacy: .public) paragraph \(loss.paragraphId, privacy: .public) after \(loss.afterParagraphId ?? "the top", privacy: .public)")
        }
        sink(lost)
    }
}
