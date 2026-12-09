import Foundation
@testable import MaughamCore

/// Test-only, single-author comparison. Each record covers one physical burst
/// and links to the last record in its own history. The shipping log supplies
/// the list of required records, including bursts with no effect on the mark.
enum PassageCrossBurstEvidence {
    enum Mode: String, Codable, CaseIterable { case full, sparse }

    enum Outcome: Equatable {
        case exact(Range<Int>), changed(Range<Int>), detached, fragmented, missing, unknown
    }

    private enum Invalid: Error {
        case history, seed, missingRecord, signature, binding, content, checkpoint
    }

    typealias History = PassageBurstEvidence.History
    typealias Edit = PassageBurstEvidence.Edit

    struct Timeline {
        let bursts: [History]
        let markID: String
        let quote: String
        let seedRange: Range<Int>
        fileprivate let seedHead: String

        init(stream: Data, docID: String, authorFingerprint: String) throws {
            let entries = try History.verifiedEntries(stream: stream, docID: docID, authorFingerprint: authorFingerprint)
            try self.init(verifiedEntries: entries, authorFingerprint: authorFingerprint)
        }

        /// Entries have already passed verification in their own physical streams.
        /// A fork's first companion commits to the complete shared seed, including its seals.
        init(verifiedEntries entries: [History.Entry], authorFingerprint: String, seedCommitment: String? = nil) throws {
            // Limit this experiment to one mark and typing after its creation.
            // An unhandled operation is a gap in the provenance.
            guard entries.count >= 2, entries[0].op.kind == .bootstrap, entries[1].op.kind == .claudeSuggestion,
                  entries.dropFirst(2).allSatisfy({ $0.op.kind == .typingBurst }) else { throw Invalid.history }
            let creation = entries[1].op
            markID = creation.opId
            seedHead = seedCommitment ?? OpLogChain.lineHash(entries[1].line)
            guard creation.provenance?.spanPosHint != nil,
                  let span = SuggestionSplice.spanAnchor(from: creation.provenance), !span.quote.isEmpty,
                  creation.changes.count == 1, let pid = creation.changes.first?.paragraphId else { throw Invalid.seed }
            quote = span.quote
            var ops = [entries[0].op, creation]
            let seed = Deriver.deriveWithSequenceFallback(ops: ops)
            guard let position = seed.sequence.firstIndex(of: pid), let paragraph = seed.paragraphs[pid] else {
                throw Invalid.seed
            }
            let text = MarkdownDisplayFilter.stripTaskAnchorsInline(paragraph)
            // The creation op contains the selected offset in graphemes. A
            // fuzzy re-find (or another occurrence with the same quotation)
            // cannot establish which characters were selected at birth.
            guard span.posHint >= 0, span.posHint <= text.count, quote.count <= text.count - span.posHint else {
                throw Invalid.seed
            }
            let start = text.index(text.startIndex, offsetBy: span.posHint)
            let end = text.index(start, offsetBy: quote.count)
            guard text[start..<end].utf16.elementsEqual(quote.utf16) else { throw Invalid.seed }
            var prefix = ""
            for id in seed.sequence[..<position] {
                guard let prior = seed.paragraphs[id] else { throw Invalid.seed }
                if !prefix.isEmpty { prefix += "\n\n" }
                prefix += MarkdownDisplayFilter.stripTaskAnchorsInline(prior)
            }
            let base = prefix.isEmpty ? 0 : prefix.utf16.count + 2
            let local = NSRange(start..<end, in: text)
            seedRange = (base + local.location)..<(base + NSMaxRange(local))

            var histories = [History]()
            for entry in entries.dropFirst(2) {
                histories.append(try History(baseOps: ops, entry: entry, authorFingerprint: authorFingerprint))
                ops.append(entry.op)
            }
            bursts = histories
        }
    }

    private struct Record: Codable {
        let mode: Mode
        let docID: String
        let markID: String
        let burstHash: String
        let previousRecord: String
        let edits: [Edit]?
        let checkpoint: PassageIndex.Checkpoint?
    }

    private struct Cursor {
        var index: PassageIndex
        var head: String
    }

    /// Recover only from the mode being written. In particular, the sparse
    /// writer can continue from its own saved state after the process exits.
    static func append(_ edits: [Edit], to timeline: Timeline, mode: Mode, identity: DeviceIdentity,
                       load: (String) throws -> Data?) throws -> Data {
        guard let history = timeline.bursts.last, history.authorFingerprint == identity.fingerprint,
              history.burst.device == identity.deviceId else { throw Invalid.signature }
        let cursor = try walk(timeline.bursts.dropLast(), timeline: timeline, mode: mode, load: load)
        let before = cursor.index.checkpoint(0)
        try apply(edits, history: history, index: cursor.index)
        guard let after = cursor.index.checkpoint(0) else { throw Invalid.checkpoint }
        let record = Record(mode: mode, docID: history.burst.docId, markID: timeline.markID,
                            burstHash: OpLogChain.lineHash(history.burstLine), previousRecord: cursor.head,
                            edits: mode == .full ? edits : nil,
                            checkpoint: mode == .sparse && before != after ? after : nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let line = OpLogChain.chainedLine(elementJSON: try encoder.encode(record), prev: history.baseHead)
        let seal = try OpLogChain.Seal.line(head: OpLogChain.lineHash(line), identity: identity, at: history.burst.at)
        return line + Data([0x0A]) + seal + Data([0x0A])
    }

    static func recover(_ timeline: Timeline, mode: Mode, load: (String) throws -> Data?) -> Outcome {
        do {
            let cursor = try walk(timeline.bursts[...], timeline: timeline, mode: mode, load: load)
            switch cursor.index.placement(0) {
            case .exact(let range): return .exact(range)
            case .changed(let range): return .changed(range)
            case .missing:
                guard let snapshot = cursor.index.checkpoint(0) else { throw Invalid.checkpoint }
                if !snapshot.live.isEmpty { return .fragmented }
                return snapshot.pending == nil ? .missing : .detached
            }
        } catch {
            return .unknown
        }
    }

    private static func walk(_ histories: ArraySlice<History>, timeline: Timeline, mode: Mode,
                             load: (String) throws -> Data?) throws -> Cursor {
        var cursor = Cursor(index: PassageIndex(), head: timeline.seedHead)
        cursor.index.register(0, range: timeline.seedRange)
        for history in histories {
            guard let bytes = try load(history.burst.opId) else { throw Invalid.missingRecord }
            let rows = bytes.split(separator: 0x0A, omittingEmptySubsequences: false)
            guard rows.count == 3, rows[2].isEmpty,
                  let seal = OpLogChain.Seal.parse(Data(rows[1])) else { throw Invalid.signature }
            let line = Data(rows[0])
            let hash = OpLogChain.lineHash(line)
            guard seal.key == history.authorFingerprint, seal.head == hash, seal.verifies() else { throw Invalid.signature }
            let record = try JSONDecoder().decode(Record.self, from: line)
            guard let previous = OpLogChain.prev(ofLine: line), previous == history.baseHead,
                  record.mode == mode, record.docID == history.burst.docId, record.markID == timeline.markID,
                  record.burstHash == OpLogChain.lineHash(history.burstLine),
                  record.previousRecord == cursor.head else { throw Invalid.binding }
            switch mode {
            case .full:
                guard let edits = record.edits, record.checkpoint == nil else { throw Invalid.content }
                try apply(edits, history: history, index: cursor.index)
            case .sparse:
                guard record.edits == nil,
                      let checkpoint = record.checkpoint ?? cursor.index.checkpoint(0) else { throw Invalid.content }
                cursor.index = try restore(checkpoint, quote: timeline.quote, draft: history.finalDraft)
            }
            cursor.head = hash
        }
        return cursor
    }

    private static func apply(_ edits: [Edit], history: History, index: PassageIndex) throws {
        // A clipboard may carry a stale or foreign ID. The index moves a mark
        // only on the first paste with the active ID and matching payload.
        try PassageBurstEvidence.apply(edits, history: history, commands: index) { edit in
            if let token = edit.token, token.isEmpty { throw Invalid.content }
        }
    }

    private static func restore(_ checkpoint: PassageIndex.Checkpoint, quote: String, draft: String) throws -> PassageIndex {
        let original = quote as NSString
        let final = draft as NSString
        let index = try PassageIndex.restoring(checkpoint, id: 0, originalLength: original.length, draft: draft)
        for piece in checkpoint.live + (checkpoint.pending?.pieces ?? []) {
            guard let source = piece.source else { continue }
            let end = source + (piece.upper - piece.lower)
            for offset in [source, end] where offset < original.length {
                guard !(0xDC00...0xDFFF).contains(original.character(at: offset)) else { throw Invalid.checkpoint }
            }
        }
        // Bounds and overlap were checked by restoring. Verify all fragments
        // that still claim original characters against the actual derived text.
        for piece in checkpoint.live {
            guard let source = piece.source else { continue }
            let count = piece.upper - piece.lower
            let current = final.substring(with: NSRange(location: piece.lower, length: count))
            let quoted = original.substring(with: NSRange(location: source, length: count))
            guard current.utf16.elementsEqual(quoted.utf16) else { throw Invalid.checkpoint }
        }
        return index
    }
}
