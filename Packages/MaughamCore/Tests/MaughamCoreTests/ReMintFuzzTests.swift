import XCTest
@testable import MaughamCore

/// **The re-mint alignment against ground truth** (final review F2(d)). A
/// seeded port of task-3-rereview-3's fuzz: 3,000 screenplay histories, each
/// 4–25 scenes (a slugline, half of them drawn from three shared texts; a
/// unique action in every scene, half of them, or none; a `CUT TO:` or
/// `* * *` ending). 0–3 scenes are cut before the copy; then B re-mints the
/// text as it stood; then A makes 1–5 cuts, moves or additions (half the
/// re-mints sort after them: B opened the copy late). A third of the
/// histories also hold one paragraph whose words were unflushed when B
/// copied the `.md` (A typed on before its next burst, so its first logged
/// text differs). Every copy paragraph's true
/// root is known, and each is scored:
/// - **live-to-live**: aliased onto a different live paragraph (B's later
///   edit under the copy would land on its twin);
/// - **shown twice**: a live paragraph's copy left unaliased;
/// - **deleted back**: a removed paragraph's copy left unaliased;
/// - **lost**: a live paragraph missing from the derived text, or not
///   showing its own latest words. Must be zero.
final class ReMintFuzzTests: XCTestCase {

    struct Tally: CustomStringConvertible {
        var copies = 0, correct = 0, liveToLive = 0, liveToRemoved = 0
        var removedToLive = 0, removedToRemoved = 0, shownTwice = 0, deletedBack = 0
        var lost = 0, unflushed = 0, unflushedTwice = 0
        /// Aliased onto a paragraph that never showed the copy's words.
        var wordless = 0
        /// Words unique on both sides (one copy paragraph, one original
        /// that ever had them), yet not aliased onto that original.
        var uniqueMissed = 0
        /// Aliased onto a root removed before the re-mint, though the copy's
        /// words are not unique on both sides: only a unique-words match may
        /// alias onto a root that is not standing (ruling R-I).
        var repeatedOntoRemoved = 0
        var description: String {
            "copies \(copies), correct \(correct), live-to-live \(liveToLive), "
                + "live-to-removed \(liveToRemoved), removed-to-live \(removedToLive), "
                + "removed-to-removed \(removedToRemoved), shown twice \(shownTwice), "
                + "deleted back \(deletedBack), lost \(lost); unflushed \(unflushed), "
                + "of them shown twice \(unflushedTwice); aliased without its words \(wordless), "
                + "unique words missed \(uniqueMissed), repeated onto removed \(repeatedOntoRemoved)"
        }
    }

    /// The rule the two tests below were measured under: re-mints aligned
    /// by words and position (`ReMintPlan.align`), which a log keeps for
    /// every re-mint written before `Op.wordsOnlyReMintRule`.
    static let positionRule = Op.wordsOnlyReMintRule - 1

    /// The review's targets, over the shape whose truth text and position
    /// can recover: every scene holds unique words (its action), so no two
    /// scenes are twins. Measured at this commit: live-to-live 42, shown
    /// twice 5, deleted back 1, lost 0 (before F2: 381, 116, 11, 0).
    func test_theAlignmentMeetsItsTargetsOverThreeThousandHistories() {
        let tally = run(.always)
        XCTAssertEqual(tally.lost, 0, "\(tally)")
        XCTAssertLessThanOrEqual(tally.liveToLive, 100, "\(tally)")
        XCTAssertLessThanOrEqual(tally.shownTwice, 40, "\(tally)")
        XCTAssertLessThanOrEqual(tally.deletedBack, 1, "\(tally)")
        XCTAssertLessThanOrEqual(tally.unflushedTwice, 120, "\(tally)")
    }

    /// Shapes with twins: half the scenes, or every scene, carry no unique
    /// words, so a moved scene and its identical neighbour cannot be told
    /// apart by text or position (whichever pairing is chosen, the texts
    /// agree). Nothing may be lost; the rest are regression ceilings at the
    /// values measured at this commit (before F2: half 533 / 478 / 216,
    /// never 734 / 829 / 429 live-to-live / shown twice / deleted back).
    func test_twinScenesLoseNothingAndStayUnderTheirCeilings() {
        let half = run(.half)
        XCTAssertEqual(half.lost, 0, "\(half)")
        XCTAssertLessThanOrEqual(half.liveToLive, 407, "\(half)")
        XCTAssertLessThanOrEqual(half.shownTwice, 289, "\(half)")
        XCTAssertLessThanOrEqual(half.deletedBack, 8, "\(half)")
        let never = run(.never)
        XCTAssertEqual(never.lost, 0, "\(never)")
        XCTAssertLessThanOrEqual(never.liveToLive, 901, "\(never)")
        XCTAssertLessThanOrEqual(never.shownTwice, 541, "\(never)")
        XCTAssertLessThanOrEqual(never.deletedBack, 18, "\(never)")
    }

    /// **Words only** (RULING-72, re-mints under `Op.wordsOnlyReMintRule`),
    /// over every shape, twins included (`.twins`: a third of the scenes
    /// repeat an earlier scene word for word). Two invariants, no ceilings:
    /// nothing is lost, and no copy paragraph is aliased onto a paragraph
    /// that never showed its words (so the unflushed paragraph never
    /// aliases). A copy whose words are unique on both sides always finds
    /// its own root, and only such a match aliases onto a root removed
    /// before the re-mint (ruling R-I). Measured over 1,500 histories each,
    /// repeated lines counted per stretch between anchors (R-H) against
    /// standing originals only (R-I), unmatched copies (shown twice or
    /// deleted back, the unflushed one included) are 3.5% (always), 4.9%
    /// (half), 8.0% (never) and 7.6% (twins) of copies; per stretch over
    /// every original they were 4.8%, 7.9%, 13.8% and 13.2%, and over the
    /// whole chapter 30%, 37%, 46% and 39%. The
    /// rest of what stays unmatched is RULING-72's accepted cost, which the
    /// "may appear twice" note answers.
    func test_wordsOnlyLosesNothingAndNeverAliasesWithoutTheWords() {
        for actions in [Actions.always, .half, .never, .twins] {
            let tally = run(actions, rule: Op.wordsOnlyReMintRule, histories: 1500)
            XCTAssertEqual(tally.lost, 0, "\(actions): \(tally)")
            XCTAssertEqual(tally.wordless, 0, "\(actions): \(tally)")
            XCTAssertEqual(tally.unflushedTwice, tally.unflushed, "\(actions): \(tally)")
            XCTAssertEqual(tally.uniqueMissed, 0, "\(actions): \(tally)")
            XCTAssertEqual(tally.repeatedOntoRemoved, 0, "\(actions): \(tally)")
        }
    }

    enum Actions { case always, half, never, twins }

    private func run(_ actions: Actions, rule: Int = ReMintFuzzTests.positionRule,
                     histories: Int = 3000) -> Tally {
        var tally = Tally()
        for seed in 0..<histories {
            score(history(seed: UInt64(seed), actions: actions, rule: rule), into: &tally)
        }
        return tally
    }

    // MARK: - One history

    struct History {
        var ops: [Op] = []
        /// Copy id → the id it is a copy of.
        var truth: [String: String] = [:]
        /// A's paragraphs in the text at the end, and their words.
        var live: [String] = []
        var text: [String: String] = [:]
        var unflushedCopy: String?
        /// Every text each id ever had, the copy's own included.
        var ever: [String: Set<String>] = [:]
        /// Copy id → its words in the copy.
        var copyWords: [String: String] = [:]
        /// A's paragraphs removed by lines before the re-mint.
        var removedAtReMint: Set<String> = []
    }

    private static let alphabet = Array("0123456789abcdefghjkmnpqrstvwxyz")
    private func pid(_ n: Int) -> String {
        var v = n, out: [Character] = []
        for _ in 0..<4 { out.append(Self.alphabet[v & 31]); v >>= 5 }
        return String(out)
    }
    private func u(_ n: Int) -> String { "01JF" + String(format: "%022d", n) }

    private func history(seed: UInt64, actions: Actions, rule: Int) -> History {
        var rng = MembershipRNG(seed: 0x0162_f2d0 &+ seed &* 0x9E37)
        func pick(_ n: Int) -> Int { Int.random(in: 0..<n, using: &rng) }
        let shared = ["INT. KITCHEN - DAY", "EXT. STREET - NIGHT", "INT. CAR - MOVING"]
        var h = History()
        var n = 0, nextId = 0, nextScene = 0
        var latest: [String: Int] = [:]
        func line(_ kind: OpKind = .typingBurst, device: String = "mac-a",
                  changes: [(String, String)] = [], seq: [String]? = nil,
                  removed: [String] = [], created: [String] = []) {
            n += 1
            h.ops.append(Op(
                opId: u(n), docId: "d_fuzz", at: Date(timeIntervalSince1970: TimeInterval(n)),
                device: device, session: "s", kind: kind,
                changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: nil, next: $0.1) },
                sequence: seq,
                removed: removed.isEmpty ? nil
                    : removed.map { Op.Removal(paragraphId: $0, witness: u(latest[$0]!)) },
                orderRule: rule,
                created: created.isEmpty ? nil : created))
            if device == "mac-a" { for (id, _) in changes { latest[id] = n } }
            for (id, text) in changes { h.ever[id, default: []].insert(text) }
        }
        var made: [[String]] = []
        func scene() -> [String] {
            let k = nextScene; nextScene += 1
            var texts = [pick(2) == 0 ? shared[pick(3)] : "INT. ROOM \(k) - DAY"]
            switch actions {
            case .always, .twins: texts.append("Scene \(k) happens here.")
            case .half: if pick(2) == 0 { texts.append("Scene \(k) happens here.") }
            case .never: break
            }
            texts.append(pick(2) == 0 ? "CUT TO:" : "* * *")
            // A twin: an earlier scene again, word for word.
            if actions == .twins, !made.isEmpty, pick(3) == 0 { texts = made[pick(made.count)] }
            made.append(texts)
            return texts.map { text in
                let id = pid(nextId); nextId += 1
                h.text[id] = text
                return id
            }
        }
        var scenes = (0..<Int.random(in: 4...25, using: &rng)).map { _ in scene() }
        func order() -> [String] { scenes.flatMap { $0 } }
        line(.bootstrap, changes: order().map { ($0, h.text[$0]!) }, seq: order(), created: order())

        var removedSoFar: Set<String> = []
        func cut() {
            guard scenes.count > 2 else { return }
            let gone = scenes.remove(at: pick(scenes.count))
            line(seq: order(), removed: gone)
            removedSoFar.formUnion(gone)
        }
        for _ in 0..<pick(4) { cut() }

        // A unflushed paragraph: the `.md` B copies is ahead of A's log.
        var copyText = h.text
        var unflushedRoot: String?
        if pick(3) == 0 {
            let all = order()
            let root = pick(2) == 0 ? all.last! : all[pick(all.count)]
            unflushedRoot = root
            copyText[root] = h.text[root]! + " Typed on"
        }

        // B's re-mint of the text as it stood. B opens the copy at once,
        // or only after A's next lines (iCloud gave B the `.md` early), so
        // half the re-mints sort after A's later edits.
        let copy = order().map { id -> (String, String) in
            let c = pid(20_000 + nextId); nextId += 1
            h.truth[c] = id
            h.copyWords[c] = copyText[id]!
            if id == unflushedRoot { h.unflushedCopy = c }
            return (c, copyText[id]!)
        }
        func reMint() {
            h.removedAtReMint = removedSoFar
            line(.bootstrap, device: "mac-b", changes: copy, seq: copy.map(\.0), created: copy.map(\.0))
        }
        let opensLate = pick(2) == 0
        if !opensLate { reMint() }

        if let root = unflushedRoot {
            // A typed on before its burst: the first logged text differs.
            h.text[root] = h.text[root]! + " Typed on, and on."
            line(changes: [(root, h.text[root]!)])
        }
        for _ in 0..<Int.random(in: 1...5, using: &rng) {
            switch pick(3) {
            case 0: cut()
            case 1:
                guard scenes.count > 1 else { continue }
                let s = scenes.remove(at: pick(scenes.count))
                scenes.insert(s, at: pick(scenes.count + 1))
                line(seq: order())
            default:
                let s = scene()
                scenes.insert(s, at: pick(scenes.count + 1))
                line(changes: s.map { ($0, h.text[$0]!) }, seq: order(), created: s)
            }
        }
        if opensLate { reMint() }
        h.live = order()
        return h
    }

    private func score(_ h: History, into tally: inout Tally) {
        let state = Deriver.deriveWithSequenceFallback(ops: h.ops)
        let live = Set(h.live)
        for (c, t) in h.truth {
            tally.copies += 1
            let a = state.aliases[c]
            let tLive = live.contains(t)
            if c == h.unflushedCopy {
                // Scored on its own: the review's targets are for the scenes.
                tally.unflushed += 1
                if a == nil { tally.unflushedTwice += 1; continue }
            }
            switch a {
            case t?: tally.correct += 1
            case nil: if tLive { tally.shownTwice += 1 } else { tally.deletedBack += 1 }
            case let a?:
                if h.ever[a]?.contains(h.copyWords[c]!) != true { tally.wordless += 1 }
                switch (tLive, live.contains(a)) {
                case (true, true): tally.liveToLive += 1
                case (true, false): tally.liveToRemoved += 1
                case (false, true): tally.removedToLive += 1
                case (false, false): tally.removedToRemoved += 1
                }
            }
        }
        var copyCount: [String: Int] = [:]
        for w in h.copyWords.values { copyCount[w, default: 0] += 1 }
        var holders: [String: [String]] = [:]
        for (id, texts) in h.ever where h.truth[id] == nil {
            for w in texts where copyCount[w] == 1 { holders[w, default: []].append(id) }
        }
        for (c, w) in h.copyWords where copyCount[w] == 1 {
            if let only = holders[w], only.count == 1, state.aliases[c] != only[0] { tally.uniqueMissed += 1 }
        }
        var everHeld: [String: Int] = [:]
        for (id, texts) in h.ever where h.truth[id] == nil { for w in texts { everHeld[w, default: 0] += 1 } }
        for (c, w) in h.copyWords {
            guard let a = state.aliases[c], h.removedAtReMint.contains(a) else { continue }
            if copyCount[w] != 1 || everHeld[w] != 1 { tally.repeatedOntoRemoved += 1 }
        }
        let shown = Set(state.sequence)
        for t in h.live where !shown.contains(t) || state.paragraphs[t] != h.text[t] {
            tally.lost += 1
        }
    }
}
