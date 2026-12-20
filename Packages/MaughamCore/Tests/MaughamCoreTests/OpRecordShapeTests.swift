import XCTest
@testable import MaughamCore

/// Schema 13, order rule 5 (recorded-not-guessed plan 2a, Task 1): the shapes
/// a rule-5 line may carry — a removal's `into`/`guess`, and a line's `splits`,
/// `guessed`, `arranged_from`, `vouched`, `vouched_order` (Task 5b) — and
/// nothing else about the format.
/// Each field is absent from the bytes when nil, so every older line's bytes
/// (and what its chain and seal cover) are as they were.
final class OpRecordShapeTests: XCTestCase {

    private func encoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        enc.outputFormatting = [.sortedKeys]
        return enc
    }

    private func decoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        return dec
    }

    private func base(
        kind: OpKind = .typingBurst, removed: [Op.Removal]? = nil, orderRule: Int? = nil,
        created: [String]? = nil, restored: [String]? = nil,
        splits: [Op.SplitRecord]? = nil, guessed: [String]? = nil,
        arrangedFrom: [String]? = nil, vouched: [Op.Vouch]? = nil, vouchedOrder: Op.VouchedOrder? = nil
    ) -> Op {
        Op(opId: "01OP", docId: "d_test", at: Date(timeIntervalSince1970: 100),
           device: "mac-a", session: "s", kind: kind,
           changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: nil, next: "hi")],
           sequence: ["aaaa"], removed: removed, orderRule: orderRule,
           created: created, restored: restored, splits: splits, guessed: guessed,
           arrangedFrom: arrangedFrom, vouched: vouched, vouchedOrder: vouchedOrder)
    }

    private let anOrderVouch = Op.VouchedOrder(
        witness: "01O", device: "mac-r",
        removed: [Op.VouchedRemoval(paragraph: "hhhh", line: "01R", witness: "01W", into: "aaaa", guess: true)])

    private func fullyPopulated() -> Op {
        base(removed: [Op.Removal(paragraphId: "bbbb", witness: "01W", exact: true,
                                  into: "aaaa", guess: true)],
             orderRule: Op.recordedOrderRule, created: ["cccc"], restored: ["dddd"],
             splits: [Op.SplitRecord(from: "aaaa", into: "eeee")],
             guessed: ["ffff"], arrangedFrom: ["aaaa", "bbbb"],
             vouched: [Op.Vouch(paragraphId: "gggg", witness: "01V", prior: .init(text: "Was.", revert: true), restores: true)],
             vouchedOrder: anOrderVouch)
    }

    // MARK: - The numbers

    func test_theRecordsRuleIsFiveAndIsTheCurrentRule() {
        XCTAssertEqual(Op.recordedOrderRule, 5)
        XCTAssertEqual(Op.currentOrderRule, 5)
        XCTAssertEqual(Op.toldOrderRule, 3, "the told rule does not move")
        XCTAssertEqual(Op.wordsOnlyReMintRule, 4, "nor does words-only matching")
    }

    // MARK: - Round trip

    func test_everyNewFieldRoundTrips() throws {
        let op = fullyPopulated()
        let back = try decoder().decode(Op.self, from: encoder().encode(op))
        XCTAssertEqual(back, op)
        XCTAssertEqual(back.splits, [Op.SplitRecord(from: "aaaa", into: "eeee")])
        XCTAssertEqual(back.guessed, ["ffff"])
        XCTAssertEqual(back.arrangedFrom, ["aaaa", "bbbb"])
        XCTAssertEqual(back.vouched, [Op.Vouch(paragraphId: "gggg", witness: "01V", prior: .init(text: "Was.", revert: true), restores: true)])
        XCTAssertEqual(back.removed?.first?.into, "aaaa")
        XCTAssertEqual(back.removed?.first?.isGuess, true)
        XCTAssertEqual(back.vouchedOrder, anOrderVouch)
    }

    func test_theWireNamesAreTheBriefs() throws {
        let json = try XCTUnwrap(String(data: encoder().encode(fullyPopulated()), encoding: .utf8))
        for key in ["\"splits\"", "\"guessed\"", "\"arranged_from\"", "\"vouched\"",
                    "\"into\"", "\"guess\"", "\"from\"", "\"paragraph_id\"", "\"witness\"",
                    "\"prior\":{", "\"text\"", "\"revert\"", "\"restores\"", "\"vouched_order\":{",
                    "\"line\"", "\"device\":\"mac-r\""] {
            XCTAssertTrue(json.contains(key), "missing \(key) in \(json)")
        }
    }

    /// `arranged_from` is the base's difference from the line's `sequence`
    /// (fix round 1, E; schema 13 is unreleased, so the field was replaced,
    /// not added): here `sequence` is ["aaaa"], so the base puts "bbbb"
    /// after "aaaa".
    func test_arrangedFromIsWrittenAsADifference() throws {
        let json = try XCTUnwrap(String(data: encoder().encode(fullyPopulated()), encoding: .utf8))
        XCTAssertTrue(json.contains(#""arranged_from":{"put":[["bbbb","aaaa"]]}"#), json)
        let full = #"{"arranged_from":{"full":["bbbb","aaaa","bbbb"]},"at":"1970-01-01T00:01:40.000Z","changes":[],"device":"mac-a","doc_id":"d_test","kind":"typing_burst","op_id":"01OP","order_rule":5,"sequence":["aaaa"],"session":"s"}"#
        let op = try decoder().decode(Op.self, from: Data(full.utf8))
        XCTAssertEqual(op.arrangedFrom, ["bbbb", "aaaa", "bbbb"], "a whole base reads as written")
        XCTAssertEqual(String(decoding: try encoder().encode(op), as: UTF8.self), full, "and writes back byte for byte")
    }

    /// A vouch's `prior` is absent when nil, and its `revert` and `restores` when false.
    func test_aVouchsPriorRevertAndRestoresAreWrittenOnlyWhenPresent() throws {
        let bare = try XCTUnwrap(String(data: encoder().encode(Op.Vouch(paragraphId: "G", witness: "V")), encoding: .utf8))
        XCTAssertEqual(bare, #"{"paragraph_id":"G","witness":"V"}"#)
        let told = try XCTUnwrap(String(data: encoder().encode(
            Op.Vouch(paragraphId: "G", witness: "V", prior: .init(text: "One."))), encoding: .utf8))
        XCTAssertEqual(told, #"{"paragraph_id":"G","prior":{"text":"One."},"witness":"V"}"#)
        let back = try XCTUnwrap(String(data: encoder().encode(
            Op.Vouch(paragraphId: "G", witness: "V", restores: true)), encoding: .utf8))
        XCTAssertEqual(back, #"{"paragraph_id":"G","restores":true,"witness":"V"}"#, "restores written only when true")
    }

    /// A vouched order's `removed` is absent when empty, and a removal's
    /// `into` when nil and `guess` when false (Task 5b).
    func test_aVouchedOrderIsWrittenAsTheBriefSays() throws {
        let bare = try XCTUnwrap(String(data: encoder().encode(Op.VouchedOrder(witness: "O", device: "d")),
                                        encoding: .utf8))
        XCTAssertEqual(bare, #"{"device":"d","witness":"O"}"#)
        let one = try XCTUnwrap(String(data: encoder().encode(
            Op.VouchedOrder(witness: "O", device: "d", removed: [Op.VouchedRemoval(paragraph: "B", line: "L", witness: "W")])),
            encoding: .utf8))
        XCTAssertEqual(one, #"{"device":"d","removed":[{"line":"L","paragraph_id":"B","witness":"W"}],"witness":"O"}"#)
    }

    // MARK: - An existing line's bytes

    /// A schema-12 line, as the encoder wrote it before this change.
    private let schemaTwelveBytes =
        #"{"at":"1970-01-01T00:01:40.000Z","changes":[{"next":"hi","paragraph_id":"aaaa"}],"device":"mac-a","doc_id":"d_test","kind":"typing_burst","op_id":"01OP","order_rule":4,"removed":[{"paragraph_id":"bbbb","witness":"01W"},{"exact":true,"paragraph_id":"cccc","witness":"01W"}],"sequence":["aaaa"],"session":"s"}"#

    func test_aLineWithNoneOfTheNewFieldsEncodesByteIdenticalToToday() throws {
        let op = base(
            removed: [Op.Removal(paragraphId: "bbbb", witness: "01W"),
                      Op.Removal(paragraphId: "cccc", witness: "01W", exact: true)],
            orderRule: 4)
        let bytes = try encoder().encode(op)
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), schemaTwelveBytes)
        let json = String(decoding: bytes, as: UTF8.self)
        for key in ["splits", "guessed", "arranged_from", "vouched", "vouched_order", "\"into\"", "\"guess\""] {
            XCTAssertFalse(json.contains(key), "\(key) must be absent when nil")
        }
    }

    func test_aSchemaTwelveLineDecodesWithEveryNewFieldNil() throws {
        let op = try decoder().decode(Op.self, from: Data(schemaTwelveBytes.utf8))
        XCTAssertNil(op.splits); XCTAssertNil(op.guessed)
        XCTAssertNil(op.arrangedFrom); XCTAssertNil(op.vouched); XCTAssertNil(op.vouchedOrder)
        XCTAssertNil(op.removed?.first?.into)
        XCTAssertFalse(op.removed?.first?.isGuess ?? true)
        XCTAssertEqual(op.orderRule, 4)
    }

    func test_aGuessIsWrittenOnlyWhenTrue() throws {
        let plain = Op.Removal(paragraphId: "B", witness: "W", guess: false)
        XCTAssertNil(plain.guess)
        XCTAssertFalse(plain.isGuess)
        let guessed = Op.Removal(paragraphId: "B", witness: "W", guess: true)
        XCTAssertEqual(guessed.guess, true)
        XCTAssertTrue(guessed.isGuess)
    }

    // MARK: - The one copy

    /// The census: every stored property of a fully-populated line is non-nil,
    /// and survives `withSequence` (which goes through the one `copy`) — so a
    /// field added later and missed by `copy` fails here.
    func test_copyCarriesEveryStoredProperty() {
        let op = Op(opId: "01OP", docId: "d_test", at: Date(timeIntervalSince1970: 100),
                    device: "mac-a", session: "s", kind: .typingBurst,
                    changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: nil, next: "hi")],
                    sequence: ["aaaa"], provenance: Op.Provenance(sessionId: "x"),
                    figure: nil,
                    removed: [Op.Removal(paragraphId: "B", witness: "W", into: "A", guess: true)],
                    orderRule: 5, created: ["C"], restored: ["D"],
                    splits: [Op.SplitRecord(from: "A", into: "E")], guessed: ["F"],
                    arrangedFrom: ["A"], vouched: [Op.Vouch(paragraphId: "G", witness: "V")],
                    vouchedOrder: Op.VouchedOrder(witness: "O", device: "R"))
        // `figure` is the one field a typing line cannot carry meaningfully;
        // it is exempted by name so a new field cannot hide behind it.
        for child in Mirror(reflecting: op).children where child.label != "figure" {
            let inner = Mirror(reflecting: child.value)
            XCTAssertFalse(inner.displayStyle == .optional && inner.children.isEmpty,
                           "premise: \(child.label ?? "?") is populated")
        }
        let copied = op.withSequence(["A", "B"])
        let before = Mirror(reflecting: op).children.filter { $0.label != "sequence" }
        let after = Mirror(reflecting: copied).children.filter { $0.label != "sequence" }
        XCTAssertEqual(before.count, after.count)
        for (b, a) in zip(before, after) where b.label != "arrangedRecord" {
            XCTAssertEqual(String(describing: b.value), String(describing: a.value),
                           "copy dropped or changed \(b.label ?? "?")")
        }
        // The record is relative to the line's order (fix round 1, E): with a
        // new order it is re-written, and names the same base.
        XCTAssertEqual(copied.arrangedFrom, op.arrangedFrom, "copy changed the base")
        XCTAssertEqual(copied.sequence, ["A", "B"])
    }

    func test_withReplacedOpIdKeepsTheNewFields() {
        let copied = fullyPopulated().withReplacedOpId("01NEW")
        XCTAssertEqual(copied.opId, "01NEW")
        XCTAssertEqual(copied.splits, fullyPopulated().splits)
        XCTAssertEqual(copied.vouched, fullyPopulated().vouched)
        XCTAssertEqual(copied.vouchedOrder, fullyPopulated().vouchedOrder)
        XCTAssertEqual(copied.arrangedFrom, fullyPopulated().arrangedFrom)
        XCTAssertEqual(copied.guessed, fullyPopulated().guessed)
        XCTAssertEqual(copied.removed, fullyPopulated().removed)
    }

    // MARK: - markedStepTwo

    func test_markedStepTwoStampsRuleFiveAndAttachesNewFieldsOnlyWhenNonEmpty() {
        let plain = base().markedStepTwo()
        XCTAssertEqual(plain.orderRule, 5)
        XCTAssertNil(plain.splits); XCTAssertNil(plain.guessed)
        XCTAssertNil(plain.arrangedFrom); XCTAssertNil(plain.vouched); XCTAssertNil(plain.vouchedOrder)

        let marked = base().markedStepTwo(
            splits: [Op.SplitRecord(from: "A", into: "E")], guessed: ["F"],
            arrangedFrom: ["A", "B"], vouched: [Op.Vouch(paragraphId: "G", witness: "V")],
            vouchedOrder: Op.VouchedOrder(witness: "O", device: "R"))
        XCTAssertEqual(marked.orderRule, 5)
        XCTAssertEqual(marked.splits, [Op.SplitRecord(from: "A", into: "E")])
        XCTAssertEqual(marked.guessed, ["F"])
        XCTAssertEqual(marked.arrangedFrom, ["A", "B"])
        XCTAssertEqual(marked.vouched, [Op.Vouch(paragraphId: "G", witness: "V")])
        XCTAssertEqual(marked.vouchedOrder, Op.VouchedOrder(witness: "O", device: "R"))
    }

    /// **A second mark replaces the order a line was arranged from** (#173
    /// V6): it is one order, the line's base, so a merge would repeat every
    /// id (`["A", "B", "A", "B"]` is no order). A line is legitimately
    /// marked twice (the restore: `Restore.buildRestoreOp`, then
    /// `applyRestore`), so this is not a precondition; a second mark that
    /// names no base keeps the first's.
    func test_markingTwiceWithAnArrangedFromRepeatsNoId() {
        let once = base().markedStepTwo(arrangedFrom: ["A", "B"])
        let twice = once.markedStepTwo(arrangedFrom: ["A", "B"])
        XCTAssertEqual(twice.arrangedFrom, ["A", "B"], "the same base twice is the base once")
        XCTAssertEqual(once.markedStepTwo(arrangedFrom: ["B", "A"]).arrangedFrom, ["B", "A"],
                       "a second base replaces the first")
        XCTAssertEqual(once.markedStepTwo(restored: ["C"]).arrangedFrom, ["A", "B"],
                       "a second mark naming no base keeps the first's")
        XCTAssertNil(base().markedStepTwo().markedStepTwo().arrangedFrom, "control: no base, none written")
    }

    func test_markedStepTwoOnAnAnnotationLineReturnsItUnchanged() {
        let comment = base(kind: .claudeComment)
        let out = comment.markedStepTwo(
            splits: [Op.SplitRecord(from: "A", into: "E")], guessed: ["F"],
            arrangedFrom: ["A"], vouched: [Op.Vouch(paragraphId: "G", witness: "V")])
        XCTAssertEqual(out, comment)
        XCTAssertNil(out.orderRule)
    }

    // MARK: - Why the gate exists

    /// The v12 `Op` decoder, stood in for by a copy of its `CodingKeys` and
    /// nothing else: it reads a rule-5 line without complaint and silently
    /// drops every record. That silence is why schema 13 refuses it up front.
    private struct SchemaTwelveOp: Decodable {
        let opId: String
        let orderRule: Int?
        let removed: [Removal]?
        struct Removal: Decodable {
            let paragraphId: String; let witness: String; let exact: Bool?
            enum CodingKeys: String, CodingKey { case paragraphId = "paragraph_id", witness, exact }
        }
        enum CodingKeys: String, CodingKey {
            case opId = "op_id", orderRule = "order_rule", removed
        }
    }

    func test_aSchemaTwelveDecoderReadsARuleFiveLineAndDropsTheRecords() throws {
        let bytes = try encoder().encode(fullyPopulated())
        let old = try JSONDecoder().decode(SchemaTwelveOp.self, from: bytes)
        XCTAssertEqual(old.orderRule, 5, "an old build sees a step-2 line…")
        XCTAssertEqual(old.removed?.first?.paragraphId, "bbbb", "…folds the join as a plain removal…")
        // …and has nowhere to put into/guess/splits/guessed/arranged_from/vouched/vouched_order.
        let mirror = Mirror(reflecting: old).children.compactMap(\.label)
        XCTAssertEqual(Set(mirror), ["opId", "orderRule", "removed"])
    }
}
