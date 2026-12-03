import XCTest
@testable import MaughamCore

final class OpOrderFieldsTests: XCTestCase {
    private func encode<T: Encodable>(_ v: T) throws -> String {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        enc.outputFormatting = [.sortedKeys]
        return String(data: try enc.encode(v), encoding: .utf8)!
    }

    private func plainOp() -> Op {
        Op(opId: "01J0000000000000000000ABCD", docId: "d_test", at: Date(timeIntervalSince1970: 1_700_000_000),
           device: "dev", session: "s1", kind: .typingBurst,
           changes: [Op.ParagraphChange(paragraphId: "abcd", prior: nil, next: "Hello")],
           sequence: ["abcd"])
    }

    func test_aLineWithoutTheNewFieldsEncodesByteForByteAsBefore() throws {
        XCTAssertEqual(try encode(plainOp()), #"{"at":"2023-11-14T22:13:20.000Z","changes":[{"next":"Hello","paragraph_id":"abcd"}],"device":"dev","doc_id":"d_test","kind":"typing_burst","op_id":"01J0000000000000000000ABCD","sequence":["abcd"],"session":"s1"}"#)
        XCTAssertFalse(try encode(plainOp()).contains("removed"))
        XCTAssertFalse(try encode(plainOp()).contains("order_rule"))
        XCTAssertFalse(try encode(plainOp()).contains("created"))
        XCTAssertFalse(try encode(plainOp()).contains("restored"))
    }

    func test_aStep2LineRoundTrips() throws {
        let witness = "01J0000000000000000000WXYZ"
        let op = Op(opId: "01J0000000000000000000ABCE", docId: "d_test",
                    at: Date(timeIntervalSince1970: 1_700_000_000), device: "dev", session: "s1",
                    kind: .typingBurst, changes: [], sequence: ["abcd"],
                    removed: [Op.Removal(paragraphId: "abcd", witness: witness)],
                    orderRule: Op.currentOrderRule, created: ["efgh"], restored: ["ijkm"])
        XCTAssertEqual(Op.currentOrderRule, 2)
        let line = try encode(op)
        XCTAssertTrue(line.contains(#""removed":[{"paragraph_id":"abcd","witness":"\#(witness)"}]"#))
        XCTAssertTrue(line.contains(#""order_rule":2"#))
        XCTAssertTrue(line.contains(#""created":["efgh"]"#))
        XCTAssertTrue(line.contains(#""restored":["ijkm"]"#))
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        XCTAssertEqual(try dec.decode(Op.self, from: Data(line.utf8)), op)
        XCTAssertEqual(try dec.decode(Op.self, from: Data(line.utf8)).removed?.first?.witness, witness)
        XCTAssertEqual(try dec.decode(Op.self, from: Data(line.utf8)).created, ["efgh"])
        XCTAssertEqual(try dec.decode(Op.self, from: Data(line.utf8)).restored, ["ijkm"])
        // A copy under a new opId keeps every step-2 field.
        let copy = op.withReplacedOpId("01J0000000000000000000ABCF")
        XCTAssertEqual(copy.removed, op.removed)
        XCTAssertEqual(copy.orderRule, op.orderRule)
        XCTAssertEqual(copy.created, ["efgh"])
        XCTAssertEqual(copy.restored, ["ijkm"])
    }

    func test_anOldReaderIgnoresTheNewFields() throws {
        struct OldOp: Codable {
            let opId: String, docId: String, at: Date, device: String, session: String
            let kind: OpKind
            let changes: [Op.ParagraphChange]
            let sequence: [String]?
            enum CodingKeys: String, CodingKey {
                case opId = "op_id", docId = "doc_id", at, device, session, kind, changes, sequence
            }
        }
        let op = Op(opId: "01J0000000000000000000ABCE", docId: "d_test",
                    at: Date(timeIntervalSince1970: 1_700_000_000), device: "dev", session: "s1",
                    kind: .typingBurst, changes: [], sequence: ["abcd"],
                    removed: [Op.Removal(paragraphId: "abcd", witness: "01J0000000000000000000WXYZ")],
                    orderRule: 2, created: ["efgh"], restored: ["ijkm"])
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        let old = try dec.decode(OldOp.self, from: Data(try encode(op).utf8))
        XCTAssertEqual(old.opId, op.opId)
        XCTAssertEqual(old.sequence, ["abcd"])
    }
}
