import Foundation
@testable import MaughamCore

/// An offline editor has seen one sealed seed and no other editor's burst.
/// Verify each device's physical chain before reconstructing that local view.
enum PassageForkEvidence {
    typealias Mode = PassageCrossBurstEvidence.Mode
    typealias Outcome = PassageCrossBurstEvidence.Outcome
    private typealias History = PassageBurstEvidence.History
    private enum Invalid: Error { case seed, branch }

    struct Seed {
        let ops: [Op]
        let state: Deriver.DerivedState
        let markID: String
        let quote: String
        let seedRange: Range<Int>
        let head: String

        fileprivate let stream: Data
        fileprivate let entries: [PassageBurstEvidence.History.Entry]
        fileprivate let docID: String
        fileprivate let signer: String

        init(stream: Data, docID: String, authorFingerprint: String) throws {
            let entries = try History.verifiedEntries(stream: stream, docID: docID, authorFingerprint: authorFingerprint)
            let device = DeviceIdentity.deviceId(actor: DeviceActor.author.rawValue, fingerprint: authorFingerprint)
            guard entries.count == 2, entries.allSatisfy({ $0.op.device == device }),
                  entries[0].op.opId < entries[1].op.opId else { throw Invalid.seed }
            let timeline = try PassageCrossBurstEvidence.Timeline(verifiedEntries: entries, authorFingerprint: authorFingerprint)
            self.stream = stream
            self.entries = entries
            self.docID = docID
            signer = authorFingerprint
            ops = entries.map(\.op)
            state = Deriver.deriveWithSequenceFallback(ops: ops)
            markID = timeline.markID
            quote = timeline.quote
            seedRange = timeline.seedRange
            head = MerkleBuilder.sha256Hex(stream)
        }
    }

    struct Branch {
        let seed: Seed
        let burst: Op
        let signer: String
        let state: Deriver.DerivedState
        private let timeline: PassageCrossBurstEvidence.Timeline

        /// The caller obtains the allowed device fingerprint from the project.
        /// The root continues its existing stream. A peer's first op starts its
        /// own chain at genesis; its signed companion supplies the shared base.
        init(seed: Seed, stream: Data, authorFingerprint: String) throws {
            let entries = try History.verifiedEntries(stream: stream, docID: seed.docID, authorFingerprint: authorFingerprint)
            guard let entry = entries.last, entry.op.kind == .typingBurst,
                  seed.markID < entry.op.opId else { throw Invalid.branch }
            if authorFingerprint == seed.signer {
                guard stream.starts(with: seed.stream), entries.count == seed.ops.count + 1 else { throw Invalid.branch }
            } else {
                guard entries.count == 1, entry.baseHead == OpLogChain.genesis else { throw Invalid.branch }
            }
            // A stale before-image cannot justify treating this burst as an
            // edit of the seed. Compare exact code units, including nil for insertions.
            var writes: Set<String> = []
            for change in entry.op.changes {
                guard writes.insert(change.paragraphId).inserted else { throw Invalid.branch }
                switch (seed.state.paragraphs[change.paragraphId], change.prior) {
                case (nil, nil): break
                case let (original?, prior?) where original.utf16.elementsEqual(prior.utf16): break
                default: throw Invalid.branch
                }
            }
            timeline = try PassageCrossBurstEvidence.Timeline(verifiedEntries: seed.entries + [entry],
                authorFingerprint: authorFingerprint, seedCommitment: seed.head)
            self.seed = seed
            burst = entry.op
            signer = authorFingerprint
            state = Deriver.deriveWithSequenceFallback(ops: seed.ops + [entry.op])
        }

        func encode(_ edits: [PassageBurstEvidence.Edit], mode: Mode, identity: DeviceIdentity) throws -> Data {
            try PassageCrossBurstEvidence.append(edits, to: timeline, mode: mode, identity: identity) { _ in nil }
        }

        func proof(_ bytes: Data?, mode: Mode) -> Proof {
            let outcome = PassageCrossBurstEvidence.recover(timeline, mode: mode) { id in
                id == burst.opId ? bytes : nil
            }
            return Proof(branch: self, outcome: outcome, mode: mode)
        }
    }

    struct Proof {
        let branch: Branch
        let outcome: Outcome
        let mode: Mode

        fileprivate init(branch: Branch, outcome: Outcome, mode: Mode) {
            self.branch = branch
            self.outcome = outcome
            self.mode = mode
        }
    }
}
