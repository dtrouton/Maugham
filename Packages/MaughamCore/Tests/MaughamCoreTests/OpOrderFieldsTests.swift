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

    /// The Mac's one marking door (Task 4): every field kept, the marker
    /// set, the marks attached; a line that moves no words is left alone.
    func test_markedStepTwoKeepsEveryFieldAndMarksOnlyLinesThatMoveWords() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let burst = Op(opId: "01J0000000000000000000ABCE", docId: "d_test", at: at,
                       device: "dev", session: "s1", kind: .typingBurst,
                       changes: [.init(paragraphId: "abcd", prior: nil, next: "A.")],
                       sequence: ["abcd"], provenance: Op.Provenance(synthesisSource: .anchorSplice))
        let removal = Op.Removal(paragraphId: "efgh", witness: "01J0000000000000000000WXYZ")
        let marked = burst.markedStepTwo(removed: [removal], created: ["abcd"])
        XCTAssertEqual(marked.orderRule, Op.currentOrderRule)
        XCTAssertEqual(marked.removed, [removal])
        XCTAssertEqual(marked.created, ["abcd"])
        XCTAssertNil(marked.restored, "an empty list is no field")
        XCTAssertEqual(marked.withSequence(nil).sequence, nil)
        XCTAssertEqual(marked.withSequence(["abcd", "efgh"]).created, ["abcd"])
        XCTAssertEqual(
            Op(opId: marked.opId, docId: marked.docId, at: at, device: "dev", session: "s1",
               kind: .typingBurst, changes: marked.changes, sequence: marked.sequence,
               provenance: marked.provenance),
            burst, "nothing else moved")

        let note = Op(opId: "01J0000000000000000000ABCF", docId: "d_test", at: at,
                      device: "dev", session: "s1", kind: .claudeComment,
                      changes: [.init(paragraphId: "abcd", prior: "A.", next: "")])
        XCTAssertEqual(note.markedStepTwo(created: ["abcd"]), note, "a note's line is not marked")
    }

    /// A bootstrap marks every id it gives text: this device has no log, so
    /// each is a first for it (Task 4).
    @MainActor
    func test_aBootstrapIsAStep2LineThatMarksEveryIdCreated() async throws {
        let dir = TestTemp.root
            .appendingPathComponent("OpOrderFieldsBootstrap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let md = dir.appendingPathComponent("manuscript/c1.md")
        try "One.\n\nTwo.".write(to: md, atomically: true, encoding: .utf8)
        let store = OpLogStore(projectURL: dir)
        let result = try await Bootstrap.run(
            projectURL: dir, docId: "d_test", mdURL: md, device: "dev", session: "s1",
            opStore: store)
        let ops = try await store.load(docId: "d_test")
        let op = try XCTUnwrap(ops.first { $0.kind == .bootstrap })
        XCTAssertEqual(op.orderRule, Op.currentOrderRule)
        XCTAssertEqual(op.created, result.paragraphIds)
        XCTAssertEqual(Deriver.deriveWithSequenceFallback(ops: [op]).sequence, result.paragraphIds,
                       "the bootstrap's paragraphs are members")
    }
}
