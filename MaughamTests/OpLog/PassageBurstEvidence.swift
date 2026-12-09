import Foundation
@testable import MaughamCore

/// Test-only companion to one typing burst in a single author's physical stream.
/// The opener supplies the enrolled author's key and the real log independently.
enum PassageBurstEvidence {
    private enum Invalid: Error {
        case history, signer, sampleSeal, binding, mark, editRange, removedText, command, finalText
    }

    struct History {
        let baseOps: [Op]
        let burst: Op
        let burstLine: Data
        let baseHead: String
        let authorFingerprint: String
        let baseDraft: String
        let finalDraft: String

        init(stream: Data, docID: String, burstID: String, authorFingerprint: String) throws {
            let chain = OpLogChain.verify(bytes: stream, trusted: { $0 == authorFingerprint }, rememberedHead: nil)
            guard chain.breakReason == nil, chain.lines.allSatisfy({ $0.state == .verified }) else {
                throw Invalid.history
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
            var ops: [Op] = []
            var target: (index: Int, row: Int)?
            var seen: Set<String> = []
            for (row, line) in chain.lines.enumerated() where line.kind == .op {
                let op = try decoder.decode(Op.self, from: line.bytes)
                guard op.docId == docID, seen.insert(op.opId).inserted else { throw Invalid.history }
                if op.opId == burstID { target = (ops.count, row) }
                ops.append(op)
            }
            guard let target, target.index > 0, ops.first?.kind == .bootstrap,
                  ops[target.index].kind == .typingBurst else { throw Invalid.history }
            burst = ops[target.index]
            let authorDevice = DeviceIdentity.deviceId(actor: DeviceActor.author.rawValue, fingerprint: authorFingerprint)
            guard burst.device == authorDevice else { throw Invalid.signer }
            self.authorFingerprint = authorFingerprint
            burstLine = chain.lines[target.row].bytes
            baseHead = OpLogChain.lineHash(chain.lines[target.row - 1].bytes)
            guard let prev = OpLogChain.prev(ofLine: burstLine), prev == baseHead else { throw Invalid.history }
            baseOps = Array(ops[..<target.index])
            baseDraft = Self.displayDraft(baseOps)
            finalDraft = Self.displayDraft(baseOps + [burst])
        }

        /// Mirror Document.recomputeDisplayText's sequence walk, including task
        /// anchor removal. The native specimen also compares both strings to the
        /// display actually seen on opening the seed and the completed project.
        private static func displayDraft(_ ops: [Op]) -> String {
            let state = Deriver.deriveWithSequenceFallback(ops: ops)
            var text = ""
            for id in state.sequence {
                guard let paragraph = state.paragraphs[id] else { continue }
                if !text.isEmpty { text.append("\n\n") }
                text.append(MarkdownDisplayFilter.stripTaskAnchorsInline(paragraph))
            }
            return text
        }
    }

    struct Edit: Equatable, Codable {
        enum Kind: String, Codable { case replace, cut, paste }
        let kind: Kind
        let location: Int  // UTF-16, in the draft immediately before this edit
        let removed: String
        let inserted: String
        let token: String?

        init(kind: Kind, location: Int, removed: String, inserted: String, token: String? = nil) {
            self.kind = kind
            self.location = location
            self.removed = removed
            self.inserted = inserted
            self.token = token
        }
    }

    struct Result {
        let placement: PassageIndex.Placement
        let rangeOnly: PassageIndex.Placement
        let edits: [Edit]
    }

    private struct Sample: Codable {
        let docID: String
        let baseHead: String
        let burstHash: String
        let edits: [Edit]
    }

    static func encode(_ edits: [Edit], history: History, identity: DeviceIdentity) throws -> Data {
        guard identity.fingerprint == history.authorFingerprint, identity.deviceId == history.burst.device
        else { throw Invalid.signer }
        _ = try evaluate(edits, history: history, mark: nil)
        let sample = Sample(docID: history.burst.docId, baseHead: history.baseHead,
                            burstHash: OpLogChain.lineHash(history.burstLine), edits: edits)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let line = OpLogChain.chainedLine(elementJSON: try encoder.encode(sample), prev: history.baseHead)
        let seal = try OpLogChain.Seal.line(head: OpLogChain.lineHash(line), identity: identity, at: history.burst.at)
        return line + Data([0x0A]) + seal + Data([0x0A])
    }

    static func replay(_ bytes: Data, history: History, mark: Range<Int>) throws -> Result {
        var rows = bytes.split(separator: 0x0A, omittingEmptySubsequences: false)
        if rows.last?.isEmpty == true { rows.removeLast() }
        guard rows.count == 2, let seal = OpLogChain.Seal.parse(Data(rows[1])) else { throw Invalid.sampleSeal }
        let line = Data(rows[0])
        guard seal.key == history.authorFingerprint, seal.head == OpLogChain.lineHash(line),
              seal.verifies() else { throw Invalid.sampleSeal }
        let sample = try JSONDecoder().decode(Sample.self, from: line)
        guard let prev = OpLogChain.prev(ofLine: line), prev == history.baseHead,
              sample.baseHead == history.baseHead, sample.docID == history.burst.docId,
              sample.burstHash == OpLogChain.lineHash(history.burstLine) else { throw Invalid.binding }
        return try evaluate(sample.edits, history: history, mark: mark)
    }

    /// NSTextView coordinates may separate a combining mark from its base.
    /// Splitting a surrogate pair, however, cannot produce a Swift string that
    /// preserves those code units through JSON encoding.
    private static func scalarBoundary(_ offset: Int, in text: NSString) -> Bool {
        guard offset >= 0, offset <= text.length else { return false }
        return offset == text.length || !(0xDC00...0xDFFF).contains(text.character(at: offset))
    }

    private static func evaluate(_ edits: [Edit], history: History, mark: Range<Int>?) throws -> Result {
        let commands = PassageIndex()
        let ranges = PassageIndex()
        var draft = history.baseDraft as NSString
        if let mark {
            guard !mark.isEmpty, scalarBoundary(mark.lowerBound, in: draft), scalarBoundary(mark.upperBound, in: draft)
            else { throw Invalid.mark }
            commands.register(0, range: mark)
            ranges.register(0, range: mark)
        }
        guard !edits.isEmpty else { throw Invalid.command }
        // Swift String keys compare canonically equivalent spellings as equal.
        // Preserve the observed token bytes too: an opaque token must match exactly.
        var cuts: [String: (token: String, payload: String)] = [:]
        for edit in edits {
            let start = edit.location
            let length = edit.removed.utf16.count
            guard scalarBoundary(start, in: draft), length <= draft.length - start,
                  scalarBoundary(start + length, in: draft) else { throw Invalid.editRange }
            let range = start..<(start + length)
            let removed = draft.substring(with: NSRange(range))
            guard removed.utf16.elementsEqual(edit.removed.utf16) else { throw Invalid.removedText }
            let insertedLength = edit.inserted.utf16.count
            switch edit.kind {
            case .replace:
                guard edit.token == nil, length > 0 || insertedLength > 0 else { throw Invalid.command }
                commands.replace(range, insertedLength: insertedLength)
            case .cut:
                guard length > 0, insertedLength == 0, let token = edit.token, !token.isEmpty,
                      cuts[token] == nil else { throw Invalid.command }
                cuts[token] = (token, edit.removed)
                commands.cut(range, text: edit.removed, token: token)
            case .paste:
                guard length == 0, insertedLength > 0 else { throw Invalid.command }
                if let token = edit.token {
                    guard let cut = cuts[token], cut.token.utf8.elementsEqual(token.utf8),
                          cut.payload.utf16.elementsEqual(edit.inserted.utf16)
                    else { throw Invalid.command }
                }
                // PassageIndex consumes its pending transfer at the first paste.
                // A repeated paste of the same board payload is a fresh insertion.
                commands.paste(at: start, text: edit.inserted, token: edit.token)
            }
            ranges.replace(range, insertedLength: insertedLength)
            draft = draft.replacingCharacters(in: NSRange(range), with: edit.inserted) as NSString
        }
        guard (draft as String).utf16.elementsEqual(history.finalDraft.utf16) else { throw Invalid.finalText }
        return Result(placement: commands.placement(0), rangeOnly: ranges.placement(0), edits: edits)
    }
}
