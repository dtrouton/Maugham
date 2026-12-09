import Foundation
import XCTest
@testable import MaughamCore

final class PassageBurstEvidenceTests: XCTestCase {
    private typealias Evidence = PassageBurstEvidence
    private typealias Edit = Evidence.Edit

    /// Two different ordered samples can be attached to exactly the same
    /// immutable burst. The independent expected marks below use UTF-16.
    private struct Fixture {
        let author = DeviceIdentity.softwareForTesting()
        let original: String
        let seed: Data
        static let burstID = "01HQ8K2M9N4P5R6S8T0V2W3X4Y"

        init(_ original: String) throws {
            self.original = original
            let bootstrap = Op(opId: "01HQ8K2M9N4P5R6S8T0V2W3X4X", docId: "draft",
                               at: Date(timeIntervalSince1970: 10), device: author.deviceId, session: "seed",
                               kind: .bootstrap, changes: [.init(paragraphId: "ab12", prior: nil, next: original)],
                               sequence: ["ab12"])
            seed = try Self.signedLines(bootstrap, after: OpLogChain.genesis, author: author)
        }

        func history(_ final: String, burstID: String = Self.burstID) throws -> Evidence.History {
            let burst = Op(opId: burstID, docId: "draft", at: Date(timeIntervalSince1970: 11),
                           device: author.deviceId, session: "edit", kind: .typingBurst,
                           changes: [.init(paragraphId: "ab12", prior: original, next: final)])
            let baseSeal = try XCTUnwrap(seed.split(separator: 0x0A).last)
            let tail = try Self.signedLines(burst, after: OpLogChain.lineHash(Data(baseSeal)), author: author)
            return try Evidence.History(stream: seed + tail, docID: "draft", burstID: burstID,
                                        authorFingerprint: author.fingerprint)
        }

        private static func signedLines(_ op: Op, after head: String, author: DeviceIdentity) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
            let line = OpLogChain.chainedLine(elementJSON: try encoder.encode(op), prev: head)
            let seal = try OpLogChain.Seal.line(head: OpLogChain.lineHash(line), identity: author, at: op.at)
            return line + Data([0x0A]) + seal + Data([0x0A])
        }
    }

    /// Construct a reader-side control even if the normal writer would refuse
    /// the sample. With no signer, retain the original seal over the old bytes.
    private func alter(_ bytes: Data, signer: DeviceIdentity?,
                       change: (inout [String: Any]) throws -> Void) throws -> Data {
        let lines = bytes.split(separator: 0x0A)
        XCTAssertEqual(lines.count, 2)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0])) as? [String: Any])
        let predecessor = try XCTUnwrap(payload.removeValue(forKey: "prev") as? String)
        try change(&payload)
        let json = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
        let line = OpLogChain.chainedLine(elementJSON: json, prev: predecessor)
        let seal: Data
        if let signer {
            seal = try OpLogChain.Seal.line(head: OpLogChain.lineHash(line), identity: signer,
                                            at: Date(timeIntervalSince1970: 12))
        } else {
            seal = Data(lines[1])
        }
        return line + Data([0x0A]) + seal + Data([0x0A])
    }

    private func setEdits(_ edits: [Edit], in payload: inout [String: Any]) throws {
        payload["edits"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edits))
    }

    func test_unicodeMoveAndRepeatCopyHaveDifferentIdentityAtIdenticalFinalText() throws {
        let fixture = try Fixture("A🎬B")
        let history = try fixture.history("🎬🙂AB🎬")
        let cut = Edit(kind: .cut, location: 1, removed: "🎬", inserted: "", token: "one")
        let write = Edit(kind: .replace, location: 0, removed: "", inserted: "🙂")
        let mark = 1..<3
        // After the cut and new emoji, the previous end is now offset 4.
        for linked in [true, false] {
            let token = linked ? "one" : nil
            let paste = Edit(kind: .paste, location: 4, removed: "", inserted: "🎬", token: token)
            let secondPaste = Edit(kind: .paste, location: 0, removed: "", inserted: "🎬", token: token)
            let sample = try Evidence.encode([cut, write, paste, secondPaste], history: history, identity: fixture.author)
            let result = try Evidence.replay(sample, history: history, mark: mark)
            XCTAssertEqual(result.placement, linked ? .exact(6..<8) : .missing)
            XCTAssertEqual(result.rangeOnly, .missing)
        }
    }

    func test_orderAloneDistinguishesTheOriginalLetterInTheSameSignedBurst() throws {
        let fixture = try Fixture("aa.")
        let history = try fixture.history("aa.!")
        let insert = Edit(kind: .replace, location: 0, removed: "", inserted: "a")
        let delete = Edit(kind: .replace, location: 1, removed: "a", inserted: "")
        let punctuation = Edit(kind: .replace, location: 3, removed: "", inserted: "!")
        let mark = 1..<2

        // Both edit orders satisfy every deletion precondition and produce
        // the same burst, including its signature. Their surviving a's differ.
        let a = try Evidence.encode([insert, delete, punctuation], history: history, identity: fixture.author)
        let b = try Evidence.encode([delete, insert, punctuation], history: history, identity: fixture.author)
        let first = try Evidence.replay(a, history: history, mark: mark)
        let second = try Evidence.replay(b, history: history, mark: mark)
        XCTAssertEqual(first.placement, .exact(mark))
        XCTAssertEqual(second.placement, .missing)
        XCTAssertEqual(first.rangeOnly, first.placement)
        XCTAssertEqual(second.rangeOnly, second.placement)

        let reordered = try alter(a, signer: nil) { try setEdits([delete, insert, punctuation], in: &$0) }
        XCTAssertThrowsError(try Evidence.replay(reordered, history: history, mark: mark))
        let resealed = try alter(a, signer: fixture.author) { try setEdits([delete, insert, punctuation], in: &$0) }
        XCTAssertEqual(try Evidence.replay(resealed, history: history, mark: mark).placement, .missing)
    }

    func test_samplesRequireTheVerifiedProjectBaseTargetAndSigner() throws {
        let fixture = try Fixture("aa.")
        let history = try fixture.history("a.")
        let remove = Edit(kind: .replace, location: 0, removed: "a", inserted: "")
        let mark = 1..<2
        let sample = try Evidence.encode([remove], history: history, identity: fixture.author)
        XCTAssertEqual(try Evidence.replay(sample, history: history, mark: mark).placement, .exact(0..<1))

        let sibling = try fixture.history("a.", burstID: "01HQ8K2M9N4P5R6S8T0V2W3X4Z")
        XCTAssertEqual(history.baseHead, sibling.baseHead)
        XCTAssertThrowsError(try Evidence.replay(sample, history: sibling, mark: mark))
        let wrongBase = try alter(sample, signer: fixture.author) { $0["baseHead"] = OpLogChain.genesis }
        XCTAssertThrowsError(try Evidence.replay(wrongBase, history: history, mark: mark))
        let wrongDoc = try alter(sample, signer: fixture.author) { $0["docID"] = "other" }
        XCTAssertThrowsError(try Evidence.replay(wrongDoc, history: history, mark: mark))
        let foreign = DeviceIdentity.softwareForTesting()
        let wrongSigner = try alter(sample, signer: foreign) { _ in }
        XCTAssertThrowsError(try Evidence.replay(wrongSigner, history: history, mark: mark))
        XCTAssertThrowsError(try Evidence.replay(Data(), history: history, mark: mark))
    }

    func test_aSignedListStillHasToApplyInCoordinatesOfEachIntermediateDraft() throws {
        let fixture = try Fixture("A🎬B")
        let history = try fixture.history("A🎬!")
        let valid = Edit(kind: .replace, location: 3, removed: "B", inserted: "!")
        let sample = try Evidence.encode([valid], history: history, identity: fixture.author)
        let mark = 1..<3
        let altered: [[Edit]] = [
            [.init(kind: .replace, location: -1, removed: "B", inserted: "!")],
            [.init(kind: .replace, location: Int.max, removed: "B", inserted: "!")],
            [.init(kind: .replace, location: 2, removed: "", inserted: "x"),
             .init(kind: .replace, location: 2, removed: "x", inserted: ""), valid],
            [.init(kind: .replace, location: 3, removed: "C", inserted: "!")],
            [.init(kind: .replace, location: 3, removed: "B", inserted: "?")],
        ]
        for edits in altered {
            let bad = try alter(sample, signer: fixture.author) { try setEdits(edits, in: &$0) }
            XCTAssertThrowsError(try Evidence.replay(bad, history: history, mark: mark), "\(edits)")
        }
    }

    func test_signedPasteCannotClaimAnUnknownTransferOrDifferentCutPayload() throws {
        let fixture = try Fixture("a.")
        let history = try fixture.history(".b")
        let cut = Edit(kind: .cut, location: 0, removed: "a", inserted: "", token: "one")
        let fresh = Edit(kind: .paste, location: 1, removed: "", inserted: "b")
        let sample = try Evidence.encode([cut, fresh], history: history, identity: fixture.author)
        XCTAssertEqual(try Evidence.replay(sample, history: history, mark: 0..<1).placement, .missing)
        for token in ["one", "never-issued"] {
            let claim = Edit(kind: .paste, location: 1, removed: "", inserted: "b", token: token)
            let bad = try alter(sample, signer: fixture.author) { try setEdits([cut, claim], in: &$0) }
            XCTAssertThrowsError(try Evidence.replay(bad, history: history, mark: 0..<1))
        }
    }
}
