import XCTest
@testable import MaughamCore

/// Where a Revert writes once its accept's words are several paragraphs or
/// none (`SuggestionSplice.reshapedByItsAccept`), over logs as every build
/// writes them. The real `Document`: `RevertSplitOrEmptiedTests`.
final class RevertSplitOrEmptiedTargetTests: XCTestCase {

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, _ changes: [(String, String?, String)] = [], seq: [String]? = nil,
        removed: [Op.Removal]? = nil, created: [String]? = nil, splits: [Op.SplitRecord]? = nil,
        arrangedFrom: [String]? = nil, rule: Int? = Op.currentOrderRule
    ) -> Op {
        let op = Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
                    device: "mac-a", session: "s", kind: kind,
                    changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
                    sequence: seq, removed: removed, orderRule: rule, created: created, splits: splits)
        return arrangedFrom.map { op.markedStepTwo(removed: removed ?? [], created: created ?? [], arrangedFrom: $0) } ?? op
    }

    private var opening: Op {
        line(1, .bootstrap, [("pppp", nil, "One."), ("qqqq", nil, "Two."), ("rrrr", nil, "Three.")],
             seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"])
    }

    private func target(_ next: String, _ later: [Op], opening: Op? = nil) -> SuggestionSplice.RevertTarget {
        let accept = line(3, .claudeAccept, [("qqqq", "Two.", next)])
        let ops = [opening ?? self.opening, accept] + later
        return SuggestionSplice.revertTarget(of: accept, in: Deriver.deriveWithSequenceFallback(ops: ops), ops: ops)
    }

    private func drifted(_ next: String, _ later: [Op]) -> Bool {
        var accept = line(3, .claudeAccept, [("qqqq", "Two.", next)])
        accept = Op(opId: accept.opId, docId: accept.docId, at: accept.at, device: accept.device, session: accept.session,
                    kind: accept.kind, changes: accept.changes,
                    provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: "NOTE"), orderRule: accept.orderRule)
        let ops = [opening, accept] + later
        return SuggestionSplice.acceptedTextDrifted(
            annotationId: "NOTE", ops: ops, in: Deriver.deriveWithSequenceFallback(ops: ops))
    }

    private let two = "Two B.\n\nTwo C."
    private func pieces(_ b: String, _ c: String, seq: [String] = ["pppp", "qqqq", "ssss", "rrrr"]) -> Op {
        line(4, .typingBurst, [("qqqq", two, b), ("ssss", nil, c)], seq: seq, created: ["ssss"])
    }

    func test_wholePiecesAreRewritten_changedOnesRefused() {
        XCTAssertEqual(target(two, []), .paragraph(id: "qqqq", text: two), "still one paragraph")
        XCTAssertEqual(target(two, [pieces("Two B.", "Two C.")]), .paragraphs(.init(
            paragraphId: "qqqq", returns: false, prior: "Two B.", takenOut: ["ssss"], order: ["pppp", "qqqq", "rrrr"])))
        XCTAssertEqual(target(two, [pieces("Two B.", "Two C more.")]), .reshaped(.changed))
        XCTAssertEqual(target(two, [pieces("Two B more.", "Two C.")]), .reshaped(.changed))
        XCTAssertEqual(target(two, [pieces("Two B.", "Two C.", seq: ["pppp", "qqqq", "rrrr", "ssss"])]),
                       .reshaped(.changed), "moved apart")
        XCTAssertEqual(target(two, [pieces("Two C.", "Two B.")]), .reshaped(.changed), "their order turned round")
        XCTAssertFalse(drifted(two, [pieces("Two B.", "Two C.")]), "no confirm: only the accept's words go")
        XCTAssertFalse(drifted(two, [pieces("Two B.", "Two C more.")]), "no confirm: refused")
    }

    /// A second copy of a piece beside them (two devices that each split it);
    /// the writer's own new pair of the same words, the accepted paragraph
    /// standing elsewhere; and one that still holds two paragraphs itself.
    func test_whatCannotBeToldIsRefused_andAWholeParagraphAsks() {
        func at4(_ changes: [(String, String?, String)], _ seq: [String]) -> Op {
            line(4, .typingBurst, changes, seq: seq, created: seq.filter { !["pppp", "qqqq", "rrrr"].contains($0) })
        }
        XCTAssertEqual(target(two, [at4([("qqqq", two, "Two B."), ("ssss", nil, "Two C."), ("tttt", nil, "Two C.")],
                                        ["pppp", "qqqq", "ssss", "tttt", "rrrr"])]), .reshaped(.changed))
        XCTAssertEqual(target(two, [at4([("qqqq", two, "Mine."), ("ssss", nil, "Two B."), ("tttt", nil, "Two C.")],
                                        ["pppp", "qqqq", "rrrr", "ssss", "tttt"])]), .reshaped(.changed),
                       "the accepted paragraph is not among them")
        XCTAssertEqual(target(two, [at4([("qqqq", two, "Two B.\n\nMine."), ("ssss", nil, "New.")],
                                        ["pppp", "qqqq", "ssss", "rrrr"])]),
                       .paragraph(id: "qqqq", text: "Two B.\n\nMine."), "the drift confirm asks")
    }

    /// A line with split records (Return pressed inside a piece, or a later
    /// build's reader) over pieces that still read whole.
    func test_aSplitRecordOverWholePiecesRefusesNothing() {
        let split = line(4, .typingBurst, [("qqqq", two, "Two B."), ("ssss", nil, "Two C.")],
                         seq: ["pppp", "qqqq", "ssss", "rrrr"], created: ["ssss"],
                         splits: [Op.SplitRecord(from: "qqqq", into: "ssss")])
        guard case .paragraphs(let r) = target(two, [split]) else { return XCTFail("\(target(two, [split]))") }
        XCTAssertEqual(r.takenOut, ["ssss"])
    }

    /// "Two C." stood in the log before the accept: the writer's own.
    func test_aParagraphOlderThanTheAcceptIsNoPiece() {
        let own = line(1, .bootstrap, [("pppp", nil, "One."), ("qqqq", nil, "Two."), ("rrrr", nil, "Two C.")],
                       seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"])
        let cut = line(4, .typingBurst, [("qqqq", two, "Two B.")])
        XCTAssertEqual(target(two, [cut], opening: own), .paragraph(id: "qqqq", text: "Two B."),
                       "the drift confirm asks, and the writer's paragraph stays")
    }

    func test_anEmptiedParagraphComesBackInItsPlace_orIsGone() {
        func gone(_ seq: [String], from: [String]? = nil) -> Op {
            line(4, seq: seq, removed: [Op.Removal(paragraphId: "qqqq", witness: u(3))], arrangedFrom: from)
        }
        func order(_ later: [Op]) -> [String]? {
            guard case .paragraphs(let r) = target("", later) else { return nil }
            XCTAssertTrue(r.returns)
            XCTAssertEqual(r.prior, "")
            return r.order
        }
        XCTAssertEqual(order([gone(["pppp", "rrrr"])]), ["pppp", "qqqq", "rrrr"])
        XCTAssertEqual(order([gone(["pppp", "rrrr"], from: ["rrrr", "qqqq", "pppp"])]), ["pppp", "rrrr", "qqqq"],
                       "the newest order that named it: the one its line was arranged from")
        let all = line(4, seq: ["rrrr"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(3)),
                                                   Op.Removal(paragraphId: "pppp", witness: u(1))])
        XCTAssertEqual(order([all]), ["qqqq", "rrrr"], "nothing before it stands: before the one after it")
        let new = line(4, .typingBurst, [("ssss", nil, "New.")], seq: ["ssss"],
                       removed: ["pppp", "qqqq", "rrrr"].map { Op.Removal(paragraphId: $0, witness: u($0 == "qqqq" ? 3 : 1)) },
                       created: ["ssss"])
        XCTAssertEqual(target("", [new]), .gone, "its place cannot be known")
        let typed = line(4, .typingBurst, [("qqqq", "", "Mine.")])
        let cut = line(5, seq: ["pppp", "rrrr"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(4))])
        XCTAssertEqual(target("", [typed, cut]), .gone, "the writer's own words were deleted there since")
        XCTAssertEqual(target("", []), .paragraph(id: "qqqq", text: ""), "still on the page, empty")
        let joined = line(4, seq: ["pppp", "rrrr"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(3), into: "pppp")])
        XCTAssertEqual(target("", [joined]), .reshaped(.joined), "the writer joined it themselves")
    }

    /// After a split half that follows the predecessor, not between them.
    func test_anEmptiedParagraphReturnsAfterItsPredecessorsHalves() {
        let cut = line(4, .typingBurst, [("pppp", "One.", "On"), ("ssss", nil, "e.")], seq: ["pppp", "ssss", "rrrr"],
                       removed: [Op.Removal(paragraphId: "qqqq", witness: u(3))], created: ["ssss"],
                       splits: [Op.SplitRecord(from: "pppp", into: "ssss")])
        guard case .paragraphs(let r) = target("", [cut]) else { return XCTFail("\(target("", [cut]))") }
        XCTAssertEqual(r.order, ["pppp", "ssss", "qqqq", "rrrr"])
    }

    /// An anchor or an edge's blank line is not the writer's change.
    func test_driftReadsTheWordsTheWriterSees() {
        XCTAssertFalse(drifted("Two!\n", [line(4, .typingBurst, [("qqqq", "Two!\n", "Two!")])]))
        XCTAssertTrue(drifted("Two!", [line(4, .typingBurst, [("qqqq", "Two!", "Two! More.")])]))
    }
}
