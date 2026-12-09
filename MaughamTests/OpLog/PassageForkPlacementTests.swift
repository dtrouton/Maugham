import Foundation
import XCTest
@testable import MaughamCore

final class PassageForkPlacementTests: XCTestCase {
    private typealias Edit = PassageBurstEvidence.Edit
    private typealias Mode = PassageCrossBurstEvidence.Mode
    private typealias Decision = PassageForkPlacement.Decision

    private let moveID = "01HQ8K2M9N4P5R6S8T0V2W3X44"
    private let peerID = "01HQ8K2M9N4P5R6S8T0V2W3X43"

    /// Start with "key.", "x", "Jon .". Move the marked occurrence to Jon
    /// and paste the same board back into the first paragraph as a copy.
    private func moved(_ fixture: PassageSignedForkFixture, mode: Mode) throws -> PassageForkEvidence.Proof {
        let branch = try fixture.branch(fixture.root, id: moveID, changes: [
            .init(paragraphId: fixture.sourceID, prior: "key.", next: "key."),
            .init(paragraphId: fixture.destinationID, prior: "Jon .", next: "Jon key.")
        ])
        let record = try branch.encode([
            Edit(kind: .cut, location: 0, removed: "key", inserted: "", token: "transfer"),
            Edit(kind: .paste, location: 10, removed: "", inserted: "key", token: "transfer"),
            Edit(kind: .paste, location: 0, removed: "", inserted: "key", token: "transfer")
        ], mode: mode, identity: fixture.root)
        let proof = branch.proof(record, mode: mode)
        XCTAssertEqual(proof.outcome, .exact(13..<16))
        return proof
    }

    func test_rebaseThroughAnUnrelatedParagraphAndRequireTheEntireRevision() throws {
        let fixture = try PassageSignedForkFixture(middle: "x")
        let peer = try fixture.branch(fixture.peer, id: peerID, changes: [
            .init(paragraphId: fixture.middleID, prior: "x", next: "🌗 quiet")
        ])
        let text = "key.\n\n🌗 quiet\n\nJon key."
        for mode in Mode.allCases {
            let move = try moved(fixture, mode: mode)
            let record = try peer.encode([Edit(kind: .replace, location: 6, removed: "x", inserted: "🌗 quiet")],
                                         mode: mode, identity: fixture.peer)
            let proof = peer.proof(record, mode: mode)
            let ops = fixture.seed.ops + [peer.burst, move.branch.burst]
            XCTAssertEqual(PassageForkPlacement.resolve([move, proof], appliedOps: ops, draft: text), .exact(20..<23))
            XCTAssertEqual(PassageForkPlacement.resolve([proof, move], appliedOps: ops.reversed(), draft: text), .exact(20..<23))
            XCTAssertEqual(PassageForkPlacement.resolve([move, peer.proof(nil, mode: mode)], appliedOps: ops, draft: text), .unknown)
            XCTAssertEqual(PassageForkPlacement.resolve([move, proof], appliedOps: ops + [peer.burst], draft: text), .unknown)
            // The latest burst is still present. The older peer burst is absent.
            let onlyMove = fixture.seed.ops + [move.branch.burst]
            XCTAssertEqual(PassageForkPlacement.resolve([move, proof], appliedOps: onlyMove,
                                                        draft: "key.\n\nx\n\nJon key."), .unknown)
            XCTAssertEqual(PassageForkPlacement.resolve([move, proof], appliedOps: ops,
                                                        draft: "key.\n\nx\n\nJon key."), .unknown)
        }
    }

    func test_aByteIdenticalRewriteInEitherInvolvedParagraphPreventsAutomaticAccept() throws {
        let fixture = try PassageSignedForkFixture(middle: "x")
        let source = try fixture.branch(fixture.peer, id: peerID, changes: [
            .init(paragraphId: fixture.sourceID, prior: "key.", next: "key.")
        ])
        let destination = try fixture.branch(fixture.peer, id: peerID, changes: [
            .init(paragraphId: fixture.destinationID, prior: "Jon .", next: "Jon .")
        ])
        let text = "key.\n\nx\n\nJon key."
        for mode in Mode.allCases {
            let move = try moved(fixture, mode: mode)
            let retyped = try source.encode([Edit(kind: .replace, location: 0, removed: "key", inserted: ""),
                                             Edit(kind: .replace, location: 0, removed: "", inserted: "key")],
                                            mode: mode, identity: fixture.peer)
            let lost = source.proof(retyped, mode: mode)
            XCTAssertEqual(lost.outcome, .missing)
            let rewroteJon = try destination.encode([Edit(kind: .replace, location: 9, removed: "Jon", inserted: "Tom"),
                                                     Edit(kind: .replace, location: 9, removed: "Tom", inserted: "Jon")],
                                                    mode: mode, identity: fixture.peer)
            let competing = destination.proof(rewroteJon, mode: mode)
            XCTAssertEqual(competing.outcome, .exact(0..<3))
            for peer in [lost, competing] {
                let ops = fixture.seed.ops + [move.branch.burst, peer.branch.burst]
                XCTAssertEqual(PassageForkPlacement.resolve([move, peer], appliedOps: ops, draft: text), .conflict)
                XCTAssertEqual(PassageForkPlacement.resolve([peer, move], appliedOps: ops, draft: text), .conflict)
                // Peer writes here have zero net text. Omitting that earlier
                // burst preserves the visible manuscript and newest op ID.
                XCTAssertEqual(PassageForkPlacement.resolve([move, peer],
                               appliedOps: fixture.seed.ops + [move.branch.burst], draft: text), .unknown)
            }
        }
    }

    func test_revisionChecksPayloadBytesEvenWhenSwiftStringsCompareEqual() {
        func op(_ value: String) -> Op {
            Op(opId: peerID, docId: "draft", at: Date(timeIntervalSince1970: 7),
               device: "test", session: "typing", kind: .typingBurst,
               changes: [.init(paragraphId: "ab12", prior: "", next: value)])
        }
        let precomposed = op("é"), combining = op("e\u{0301}")
        XCTAssertEqual(precomposed, combining)
        XCTAssertFalse(PassageForkPlacement.sameRevision([precomposed], [combining]))
    }
}
