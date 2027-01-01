import XCTest
@testable import MaughamCore

/// Where a Revert writes once its accept's words are several paragraphs or
/// none (`RevertPage.target(of:)`), over logs as every build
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
    /// standing elsewhere; one that holds two paragraphs of its own beside a
    /// changed piece, and the same with nothing beside it.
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
                       .reshaped(.changed), "a revert would leave the other piece")
        XCTAssertEqual(target(two, [line(4, .typingBurst, [("qqqq", two, "Two B.\n\nMine.")])]),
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

    /// Words the writer put back by hand, in the place and not elsewhere.
    func test_anEmptiedParagraphPutBackByHandIsNotDoubled() {
        func retyped(_ seq: [String]) -> Op {
            line(4, .typingBurst, [("ssss", nil, "Two."), ("tttt", nil, "New.")], seq: seq,
                 removed: [Op.Removal(paragraphId: "qqqq", witness: u(3))], created: ["ssss", "tttt"])
        }
        for seq in [["pppp", "ssss", "tttt", "rrrr"], ["pppp", "tttt", "ssss", "rrrr"]] {
            XCTAssertEqual(target("", [retyped(seq)]), .paragraph(id: "ssss", text: "Two."), "\(seq)")
        }
        XCTAssertTrue(drifted("", [retyped(["pppp", "ssss", "tttt", "rrrr"])]), "asked first, as for any suggestion")
        guard case .paragraphs = target("", [retyped(["pppp", "tttt", "rrrr", "ssss"])]) else { return XCTFail("elsewhere") }
    }

    /// Three alike emptied by three suggestions and two typed back: each of
    /// the two serves the note whose Revert found it, until that note is
    /// accepted again.
    func test_aParagraphPutBackServesOneNote() {
        let ids = ["qqqq", "rrrr", "ssss"]
        func decide(_ n: Int, _ kind: OpKind, _ note: Int, words: Bool) -> Op {
            Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: "mac-a",
               session: "s", kind: kind, changes: words ? [.init(paragraphId: ids[note], prior: "Yes.", next: "")] : [],
               provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: "N\(note)"), orderRule: Op.currentOrderRule)
        }
        let log = [line(1, .bootstrap, [("pppp", nil, "One.")] + ids.map { ($0, nil, "Yes.") },
                        seq: ["pppp"] + ids, created: ["pppp"] + ids)]
            + (0..<3).map { decide(2 + $0, .claudeAccept, $0, words: true) }
            + [line(5, .typingBurst, [("tttt", nil, "Yes."), ("vvvv", nil, "Yes.")], seq: ["pppp", "tttt", "vvvv"],
                    removed: ids.enumerated().map { Op.Removal(paragraphId: $1, witness: u(2 + $0)) },
                    created: ["tttt", "vvvv"])]
        func served(_ note: Int, _ more: [Op]) -> String? {
            let ops = log + more
            guard case .paragraph(let id, _) = SuggestionSplice.revertTarget(
                of: ops[1 + note], in: Deriver.deriveWithSequenceFallback(ops: ops), ops: ops) else { return nil }
            return id
        }
        let first = decide(6, .claudeAcceptRevert, 0, words: false), second = decide(7, .claudeAcceptRevert, 1, words: false)
        XCTAssertEqual(served(1, []), "tttt")
        XCTAssertEqual(served(1, [first]), "vvvv", "the first is another note's")
        XCTAssertNil(served(2, [first, second]), "both are: it brings its own back")
        XCTAssertEqual(served(2, [first, second, decide(8, .claudeAccept, 0, words: false)]), "vvvv", "accepted again")
    }

    /// Pieces made after the note's first accept and before its newest (an
    /// undo's re-accept, then a rewind) are still the suggestion's.
    func test_piecesAreMeasuredFromTheNotesFirstAccept() {
        func accept(_ n: Int, _ note: String) -> Op {
            Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: "mac-a",
               session: "s", kind: .claudeAccept, changes: [.init(paragraphId: "qqqq", prior: "Two.", next: two)],
               provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: note), orderRule: Op.currentOrderRule)
        }
        for (note, whole) in [("NOTE", true), ("OTHER", false)] {
            let ops = [opening, accept(3, note), pieces("Two B.", "Two C."), accept(5, "NOTE"),
                       line(6, .typingBurst, [("qqqq", two, "Two B.")])]
            let target = SuggestionSplice.revertTarget(
                of: ops[3], in: Deriver.deriveWithSequenceFallback(ops: ops), ops: ops)
            if case .paragraphs = target { XCTAssertTrue(whole, note) } else { XCTAssertFalse(whole, "\(target)") }
        }
    }

    /// **Many accepts share one reading** (review I2): forty cost the log and
    /// the page once and a few paragraphs each, never the page each.
    func test_aListOfAcceptsReadsTheLogAndThePageOnce() {
        func work(_ accepts: Int, changed: Bool) -> Int {
            let ids = (0..<600).map { "p\($0)" }
            var ops = [line(1, .bootstrap, ids.map { ($0, nil, "Words \($0).") }, seq: ids, created: ids)]
            var page = ids
            for k in 0..<accepts {
                let next = "B \(k).\n\nC \(k)."
                ops.append(Op(opId: u(10 + k), docId: "d_test", at: Date(), device: "mac-a", session: "s", kind: .claudeAccept,
                              changes: [.init(paragraphId: ids[k * 10], prior: "Words.", next: next)],
                              provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: "N\(k)"),
                              orderRule: Op.currentOrderRule))
                page.insert("c\(k)", at: page.firstIndex(of: ids[k * 10])! + 1)
            }
            ops.append(line(900, .typingBurst, (0..<accepts).flatMap { k in
                [(ids[k * 10], nil, "B \(k)."), ("c\(k)", nil, changed ? "D \(k)." : "C \(k).")]
            }, seq: page, created: (0..<accepts).map { "c\($0)" }))
            let state = Deriver.deriveWithSequenceFallback(ops: ops)
            let log = RevertLog(ops: ops)
            let read = RevertPage(log: log, sequence: state.sequence, paragraphs: state.paragraphs, homes: state.homes)
            for accept in log.accepts.values {
                switch read.target(of: accept) {
                case .paragraphs where !changed, .reshaped(.changed) where changed: break
                case let other: XCTFail("\(other)"); return 0
                }
            }
            return log.work + read.work
        }
        for changed in [false, true] {
            let one = work(1, changed: changed), forty = work(40, changed: changed)
            XCTAssertLessThan(forty, one + 40 * 20, "changed \(changed): one \(one), forty \(forty)")
        }
    }

    /// The same for emptied ones, whose old places are found in one reading of
    /// the log's orders, back to the oldest: a log with no removal recorded.
    func test_emptiedParagraphsPlacesAreReadOnce() {
        func work(_ accepts: Int) -> Int {
            let ids = (0..<200).map { "p\($0)" }
            var ops = [line(1, .bootstrap, ids.map { ($0, nil, "Words \($0).") }, seq: ids, created: ids)]
            var page = ids
            for k in 0..<accepts {
                ops.append(Op(opId: u(10 + k), docId: "d_test", at: Date(), device: "mac-a", session: "s", kind: .claudeAccept,
                              changes: [.init(paragraphId: ids[k * 4 + 1], prior: "Words.", next: "")],
                              provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: "N\(k)")))
                page.removeAll { $0 == ids[k * 4 + 1] }
            }
            // Fifty later orders, each moving the last paragraph.
            for n in 0..<50 {
                page.insert(page.removeLast(), at: 0)
                ops.append(Op(opId: u(100 + n), docId: "d_test", at: Date(), device: "mac-a", session: "s",
                              kind: .typingBurst, changes: [], sequence: page))
            }
            let log = RevertLog(ops: ops)
            let state = Deriver.deriveWithSequenceFallback(ops: ops)
            XCTAssertEqual(state.sequence, page)
            let read = RevertPage(log: log, sequence: page, paragraphs: state.paragraphs, homes: state.homes)
            for (note, accept) in log.accepts {
                guard case .paragraphs(let whole) = read.target(of: accept),
                      let at = whole.order.firstIndex(of: accept.changes[0].paragraphId), at > 0,
                      whole.order[at - 1] == ids[Int(note.dropFirst())! * 4] else { XCTFail(note); return 0 }
            }
            return log.work + read.work
        }
        let one = work(1), forty = work(40)
        XCTAssertLessThan(forty, one + 40 * 20, "one \(one), forty \(forty)")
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

    /// One line gives a paragraph's words under several of its ids (a copy
    /// standing beside its original): the line's last change is the newest,
    /// as `Deriver.newestText` reads it, on every device and at every launch
    /// (#177 U5: a tie went to the set's order, seeded per process).
    func test_theNewestTextOfALineThatNamesAParagraphTwiceIsItsLastChange() {
        for n in 0..<8 {
            let names = (0..<8).map { "n\(n)x\($0)" }
            let ops = [line(1, .typingBurst, names.map { ($0, nil, "first \($0)") }),
                       line(2, .typingBurst, names.reversed().map { ($0, nil, "second \($0)") })]
            let newest = RevertLog(ops: ops).newestText(of: Set(names))
            XCTAssertEqual(newest, "second \(names[0])")
            XCTAssertEqual(newest, Deriver.newestText(of: Set(names), in: ops), "the two readers agree")
        }
    }

    /// A paragraph to take out with no change to witness: one typed reason,
    /// whether the accepted paragraph stands or comes back (#177 U3: the
    /// phone said the paragraph was split, or gone, where the Mac said the
    /// paragraphs the accept made were changed).
    func test_aRewriteWithNothingToWitnessIsRefusedAsChanged() {
        for returns in [false, true] {
            let rewrite = SuggestionSplice.RevertRewrite(
                paragraphId: "qqqq", returns: returns, prior: "Two B.", takenOut: ["ssss"], order: ["pppp", "qqqq", "rrrr"])
            let revert = line(5, .claudeAcceptRevert, [("qqqq", "Two B.", "Two.")])
            XCTAssertThrowsError(try rewrite.line(
                revert, base: ["pppp", "qqqq", "ssss", "rrrr"], homes: .none, unmatchedCopies: [], witness: { _ in nil })) {
                XCTAssertEqual($0 as? SuggestionSplice.Reshaped, .changed)
            }
            XCTAssertEqual(try rewrite.line(
                revert, base: ["pppp", "qqqq", "ssss", "rrrr"], homes: .none, unmatchedCopies: [], witness: { _ in u(4) })
                .removed?.map(\.witness), [u(4)])
        }
    }
}
