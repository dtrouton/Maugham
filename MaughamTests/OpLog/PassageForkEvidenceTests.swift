import Foundation
import XCTest
@testable import MaughamCore

/// A two-paragraph common opening, sealed by the original device. Each offline
/// device signs its own real chained rows. Used for reader-side controls.
struct PassageSignedForkFixture {
    let docID = "fork-draft"
    let sourceID = "ab12"
    let middleID = "ef56"
    let destinationID = "cd34"
    let root: DeviceIdentity
    let peer: DeviceIdentity
    let seedStream: Data
    let seed: PassageForkEvidence.Seed

    init(source: String = "key.", destination: String = "Jon .", middle: String? = nil, firstParagraphRange: Range<Int> = 0..<3,
         root: DeviceIdentity = .softwareForTesting(), peer: DeviceIdentity = .softwareForTesting()) throws {
        self.root = root
        self.peer = peer
        var changes = [Op.ParagraphChange(paragraphId: sourceID, prior: nil, next: source)]
        if let middle { changes.append(.init(paragraphId: middleID, prior: nil, next: middle)) }
        changes.append(.init(paragraphId: destinationID, prior: nil, next: destination))
        let opening = Op(opId: "01HQ8K2M9N4P5R6S8T0V2W3X41", docId: docID,
            at: Date(timeIntervalSince1970: 1), device: root.deviceId, session: "seed", kind: .bootstrap,
            changes: changes, sequence: changes.map(\.paragraphId))
        let anchor = SpanAnchorResolver.capture(in: source, range: firstParagraphRange)
        let note = Op(opId: "01HQ8K2M9N4P5R6S8T0V2W3X42", docId: docID,
            at: Date(timeIntervalSince1970: 2), device: root.deviceId, session: "seed", kind: .claudeSuggestion,
            changes: [.init(paragraphId: sourceID, prior: source, next: "latch")],
            provenance: .init(spanQuote: anchor.quote, spanPrefix: anchor.prefix, spanSuffix: anchor.suffix,
                              spanPosHint: anchor.posHint))
        let first = try Self.append(opening, identity: root, to: Data())
        seedStream = try Self.append(note, identity: root, to: first)
        seed = try .init(stream: seedStream, docID: docID, authorFingerprint: root.fingerprint)
    }

    func stream(_ author: DeviceIdentity, id: String, changes: [Op.ParagraphChange], sequence: [String]? = nil,
                claimedDevice: String? = nil) throws -> Data {
        let burst = Op(opId: id, docId: docID, at: Date(timeIntervalSince1970: 3),
            device: claimedDevice ?? author.deviceId, session: "offline", kind: .typingBurst, changes: changes, sequence: sequence)
        return try Self.append(burst, identity: author, to: author.fingerprint == root.fingerprint ? seedStream : Data())
    }

    func branch(_ author: DeviceIdentity, id: String, changes: [Op.ParagraphChange], sequence: [String]? = nil) throws
        -> PassageForkEvidence.Branch {
        try .init(seed: seed, stream: stream(author, id: id, changes: changes, sequence: sequence),
                  authorFingerprint: author.fingerprint)
    }

    private static func append(_ op: Op, identity: DeviceIdentity, to prefix: Data) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        let previous = prefix.split(separator: 10).last.map { OpLogChain.lineHash(Data($0)) } ?? OpLogChain.genesis
        let line = OpLogChain.chainedLine(elementJSON: try encoder.encode(op), prev: previous)
        let seal = try OpLogChain.Seal.line(head: OpLogChain.lineHash(line), identity: identity, at: op.at)
        return prefix + line + Data([10]) + seal + Data([10])
    }
}

final class PassageForkEvidenceTests: XCTestCase {
    func test_peerCompanionBindsTheSharedSnapshotEvenThoughItsPhysicalStreamStartsAtGenesis() throws {
        let fixture = try PassageSignedForkFixture()
        let other = try PassageSignedForkFixture(destination: "Other .", root: fixture.root, peer: fixture.peer)
        XCTAssertEqual(other.seed.markID, fixture.seed.markID)
        XCTAssertEqual(other.seed.seedRange, fixture.seed.seedRange)
        XCTAssertNotEqual(other.seed.head, fixture.seed.head)
        let changes = [Op.ParagraphChange(paragraphId: fixture.sourceID, prior: "key.", next: "map.")]
        let stream = try fixture.stream(fixture.peer, id: "01HQ8K2M9N4P5R6S8T0V2W3X43", changes: changes)
        func branch(_ seed: PassageForkEvidence.Seed) throws -> PassageForkEvidence.Branch {
            try .init(seed: seed, stream: stream, authorFingerprint: fixture.peer.fingerprint)
        }
        let writer = try branch(fixture.seed)
        let otherBase = try branch(other.seed)
        let edit = PassageBurstEvidence.Edit(kind: .replace, location: 0, removed: "key", inserted: "map")
        for mode in PassageForkEvidence.Mode.allCases {
            let record = try writer.encode([edit], mode: mode, identity: fixture.peer)
            XCTAssertEqual(writer.proof(record, mode: mode).outcome, .changed(0..<3))
            XCTAssertEqual(otherBase.proof(record, mode: mode).outcome, .unknown)
            XCTAssertEqual(writer.proof(record, mode: mode == .full ? .sparse : .full).outcome, .unknown)
            XCTAssertEqual(writer.proof(nil, mode: mode).outcome, .unknown)
            XCTAssertThrowsError(try writer.encode([edit], mode: mode, identity: fixture.root))
        }
    }

    func test_physicalSignerDeclaredAuthorBeforeImageAndRootSeedPrefixMustAgree() throws {
        let fixture = try PassageSignedForkFixture()
        let id = "01HQ8K2M9N4P5R6S8T0V2W3X43"
        let changes = [Op.ParagraphChange(paragraphId: fixture.sourceID, prior: "key.", next: "map.")]
        let independent = try fixture.stream(fixture.peer, id: id, changes: changes)
        XCTAssertThrowsError(try PassageForkEvidence.Branch(seed: fixture.seed, stream: independent,
                                                            authorFingerprint: fixture.root.fingerprint))
        let misattributed = try fixture.stream(fixture.peer, id: id, changes: changes, claimedDevice: fixture.root.deviceId)
        XCTAssertThrowsError(try PassageForkEvidence.Branch(seed: fixture.seed, stream: misattributed,
                                                            authorFingerprint: fixture.peer.fingerprint))
        let stale = [Op.ParagraphChange(paragraphId: fixture.sourceID, prior: "pin.", next: "map.")]
        XCTAssertThrowsError(try fixture.branch(fixture.peer, id: id, changes: stale))
        let rootContinuation = try fixture.stream(fixture.root, id: id, changes: changes)
        let different = try PassageSignedForkFixture(destination: "Other .", root: fixture.root, peer: fixture.peer)
        XCTAssertThrowsError(try PassageForkEvidence.Branch(seed: different.seed, stream: rootContinuation,
                                                            authorFingerprint: fixture.root.fingerprint))
    }
}
