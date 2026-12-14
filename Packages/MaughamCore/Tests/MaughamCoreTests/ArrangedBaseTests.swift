import XCTest
@testable import MaughamCore

/// A rule-5 line's `arranged_from` is written as its difference from the
/// line's `sequence` (plan 2a Task 6 fix round 1, E): it names the base
/// exactly, or carries the whole base, and the fold reads the same either
/// way.
final class ArrangedBaseTests: XCTestCase {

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

    private func line(_ seq: [String]?, from base: [String]) -> Op {
        Op(opId: "01OP", docId: "d_test", at: Date(timeIntervalSince1970: 100), device: "mac-a", session: "s",
           kind: .typingBurst, changes: [], sequence: seq, orderRule: Op.currentOrderRule, arrangedFrom: base)
    }

    /// `op` with its record replaced by the whole base, through the bytes
    /// (a line as a build writing full bases would have written it).
    static func withFullBase(_ op: Op) throws -> Op {
        guard let base = op.arrangedFrom else { return op }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: enc.encode(op)) as? [String: Any])
        object["arranged_from"] = ["full": base]
        let full = try dec.decode(Op.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(full.arrangedRecord?.isFull == true)
        return full
    }

    // MARK: - The record

    func test_aMoveInALongChapterCarriesAFewIds() throws {
        let book = (0..<3000).map { String(format: "p%04d", $0) }
        var moved = book
        let id = moved.remove(at: 2000)
        moved.insert(id, at: 10)
        let op = line(moved, from: book)
        XCTAssertEqual(op.arrangedRecord, ArrangedBase(put: [.init(id: "p2000", after: "p1999")]))
        let bytes = try encoder().encode(op)
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains(#""arranged_from":{"put":[["p2000","p1999"]]}"#))
        XCTAssertEqual(try decoder().decode(Op.self, from: bytes).arrangedFrom, book)
        // An addition and a deletion: the added id dropped, the deleted id put.
        var edited = book
        edited.remove(at: 5)
        edited.insert("new1", at: 7)
        let added = line(edited, from: book)
        XCTAssertEqual(added.arrangedRecord, ArrangedBase(drop: ["new1"], put: [.init(id: "p0005", after: "p0004")]))
        XCTAssertEqual(added.arrangedFrom, book)
        // The base at the front.
        XCTAssertEqual(line(["b", "a"], from: ["a", "b"]).arrangedRecord?.put?.count, 1)
        XCTAssertEqual(line(["b", "a"], from: ["a", "b"]).arrangedFrom, ["a", "b"])
        XCTAssertEqual(line(["a", "b"], from: ["a", "b"]).arrangedRecord, ArrangedBase(), "no difference: an empty record")
        XCTAssertEqual(try encoder().encode(ArrangedBase()), Data("{}".utf8))
    }

    func test_anIdTwiceIsWrittenAsTheWholeBase() {
        XCTAssertEqual(line(["a", "b"], from: ["a", "b", "a"]).arrangedRecord, ArrangedBase(full: ["a", "b", "a"]))
        XCTAssertEqual(line(["a", "b", "a"], from: ["a", "b"]).arrangedRecord, ArrangedBase(full: ["a", "b"]))
        XCTAssertEqual(line(["a", "b", "a"], from: ["a", "b"]).arrangedFrom, ["a", "b"])
    }

    /// A record no build writes expands to each id once and ends.
    func test_aCycleOfAftersEnds() {
        let record = ArrangedBase(put: [.init(id: "x", after: "y"), .init(id: "y", after: "x")])
        XCTAssertEqual(record.expanded(against: ["a"]), ["a"])
        let looped = ArrangedBase(put: [.init(id: "x", after: "a"), .init(id: "a", after: "x")])
        XCTAssertLessThanOrEqual(looped.expanded(against: ["a", "b"]).count, 3)
    }

    /// Property: a random base and line, encoded into a line's bytes and
    /// decoded, name the base exactly; a base with no repeated id never needs
    /// the whole base.
    func test_everyBaseRoundTripsThroughTheLinesBytes() throws {
        var rng = MembershipRNG(seed: 0x00ba_5e0e)
        let pool = (0..<60).map { String(format: "q%03d", $0) }
        var full = 0, planted = 0
        for trial in 0..<5_000 {
            var base = Array(pool.shuffled(using: &rng).prefix(Int.random(in: 0...30, using: &rng)))
            var seq = base
            for _ in 0..<Int.random(in: 0...6, using: &rng) {
                switch Int.random(in: 0..<5, using: &rng) {
                case 0:
                    if let id = pool.filter({ !seq.contains($0) }).randomElement(using: &rng) {
                        seq.insert(id, at: Int.random(in: 0...seq.count, using: &rng))
                    }
                case 1: if !seq.isEmpty { seq.remove(at: Int.random(in: 0..<seq.count, using: &rng)) }
                case 2:
                    guard seq.count > 1 else { continue }
                    let id = seq.remove(at: Int.random(in: 0..<seq.count, using: &rng))
                    seq.insert(id, at: Int.random(in: 0...seq.count, using: &rng))
                case 3: seq.shuffle(using: &rng)
                default: seq = Array(seq.reversed())
                }
            }
            let dupes = trial % 50 == 0 && !base.isEmpty
            if dupes { base.append(base[0]); planted += 1 }
            let sequence: [String]? = trial % 97 == 0 ? nil : seq
            let op = line(sequence, from: base)
            let back = try decoder().decode(Op.self, from: encoder().encode(op))
            XCTAssertEqual(back, op, "trial \(trial)")
            XCTAssertEqual(back.arrangedFrom, base, "trial \(trial): base \(base) line \(String(describing: sequence))")
            if back.arrangedRecord?.isFull == true { full += 1 }
            XCTAssertEqual(back.arrangedRecord?.isFull, dupes, "trial \(trial): whole base only where an id repeats")
        }
        XCTAssertEqual(full, planted, "the whole base, once per planted repeat")
        XCTAssertGreaterThan(planted, 50, "premise")
    }

    /// A copy that changes the line's order keeps the base it names.
    func test_aCopyWithANewSequenceKeepsTheBase() {
        let op = line(["b", "a", "c"], from: ["a", "b", "c"])
        let copied = op.withSequence(["c", "a"])
        XCTAssertEqual(copied.arrangedFrom, ["a", "b", "c"])
        XCTAssertEqual(op.withReplacedOpId("01NEW").arrangedRecord, op.arrangedRecord)
    }

    // MARK: - The fold reads the same

    /// Random multi-device logs of additions, deletions, moves and returns,
    /// each line arranged from the order its device last saw: both derives
    /// give one state whether the lines carry differences or whole bases.
    func test_theFoldReadsDifferencesAsWholeBases() throws {
        var rng = MembershipRNG(seed: 0x0f01_d0e5)
        func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }
        var lines = 0
        for history in 0..<300 {
            let start = (0..<8).map { String(format: "h%03d", $0) }
            var ops = [Op(opId: u(1), docId: "d", at: Date(timeIntervalSince1970: 1), device: "d0", session: "s",
                          kind: .bootstrap, changes: start.map { .init(paragraphId: $0, prior: nil, next: "w \($0)") },
                          sequence: start, orderRule: Op.currentOrderRule, created: start)]
            var seen = Array(repeating: start, count: 3)
            var removedEver: Set<String> = []
            var minted = start.count
            for n in 2...Int.random(in: 4...14, using: &rng) {
                let d = Int.random(in: 0..<3, using: &rng)
                if Bool.random(using: &rng) { seen[d] = Deriver.derive(ops: ops).sequence }
                var seq = seen[d]
                var changes: [Op.ParagraphChange] = [], created: [String] = [], restored: [String] = []
                var removed: [Op.Removal] = []
                for _ in 0..<Int.random(in: 1...3, using: &rng) {
                    switch Int.random(in: 0..<4, using: &rng) {
                    case 0:
                        let id = String(format: "h%03d", minted); minted += 1
                        seq.insert(id, at: Int.random(in: 0...seq.count, using: &rng))
                        changes.append(.init(paragraphId: id, prior: nil, next: "w \(id)")); created.append(id)
                    case 1:
                        guard seq.count > 1, let i = seq.indices.randomElement(using: &rng),
                              !created.contains(seq[i]), !restored.contains(seq[i]) else { continue }
                        removed.append(Op.Removal(paragraphId: seq[i], witness: u(1)))
                        removedEver.insert(seq.remove(at: i))
                    case 2:
                        guard seq.count > 1 else { continue }
                        let id = seq.remove(at: Int.random(in: 0..<seq.count, using: &rng))
                        seq.insert(id, at: Int.random(in: 0...seq.count, using: &rng))
                    default:
                        guard let id = removedEver.subtracting(seq).subtracting(removed.map(\.paragraphId))
                            .sorted().randomElement(using: &rng) else { continue }
                        seq.insert(id, at: Int.random(in: 0...seq.count, using: &rng))
                        changes.append(.init(paragraphId: id, prior: nil, next: "w \(id)")); restored.append(id)
                    }
                }
                ops.append(Op(opId: u(n), docId: "d", at: Date(timeIntervalSince1970: TimeInterval(n)),
                              device: "d\(d)", session: "s", kind: .typingBurst, changes: changes, sequence: seq,
                              removed: removed.isEmpty ? nil : removed, orderRule: Op.currentOrderRule,
                              created: created.isEmpty ? nil : created, restored: restored.isEmpty ? nil : restored,
                              arrangedFrom: seen[d]))
                seen[d] = seq
                lines += 1
            }
            let whole = try ops.map(Self.withFullBase)
            XCTAssertEqual(Deriver.derive(ops: ops), Deriver.derive(ops: whole), "history \(history)")
            XCTAssertEqual(Deriver.deriveWithSequenceFallback(ops: ops),
                           Deriver.deriveWithSequenceFallback(ops: whole), "history \(history)")
            XCTAssertFalse(ops.contains { $0.arrangedRecord?.isFull == true }, "history \(history): no id repeats")
        }
        XCTAssertGreaterThan(lines, 2_000, "premise: the generator wrote lines")
    }
}
