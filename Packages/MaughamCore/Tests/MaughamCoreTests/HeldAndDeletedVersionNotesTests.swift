import XCTest
@testable import MaughamCore

/// **Words another device wrote are shown, not only kept** (recorded, not
/// guessed, close-out pieces A and B; RULING-75 and the owner's ruling of
/// 2026-12-17). A join over another device's unseen edit holds those words
/// (`AbsorbedVersion`); a paragraph typed over another device's unseen
/// words and then deleted keeps its replaced version. Each is told as a
/// "changed on two devices" note (a replaced version) whose words can be
/// read and copied and that nothing swaps back in (`canUseTheOther` false),
/// and Keep This settles it. Every assertion derives every input order with
/// both derives.
final class HeldAndDeletedVersionNotesTests: XCTestCase {

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func op(_ n: Int, device: String = "mac-r", changes: [Op.ParagraphChange] = [],
                    seq: [String]? = nil, removed: [Op.Removal]? = nil, created: [String]? = nil,
                    arrangedFrom: [String]? = nil, kind: OpKind = .typingBurst,
                    provenance: Op.Provenance? = nil) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: device,
           session: "s", kind: kind, changes: changes, sequence: seq, provenance: provenance,
           removed: removed, orderRule: Op.currentOrderRule, created: created, arrangedFrom: arrangedFrom)
    }

    private func change(_ id: String, _ prior: String?, _ next: String) -> Op.ParagraphChange {
        Op.ParagraphChange(paragraphId: id, prior: prior, next: next)
    }

    private let abc = ["aaaa", "bbbb", "cccc"]

    private func a1() -> Op {
        op(1, device: "mac-a", changes: [change("aaaa", nil, "Alpha."), change("bbbb", nil, "Bravo."),
                                         change("cccc", nil, "Charlie.")],
           seq: abc, created: abc, kind: .bootstrap)
    }

    /// T's edit of Bravo, unseen by R.
    private func t(_ n: Int) -> Op {
        op(n, device: "phone-t", changes: [change("bbbb", "Bravo.", "Bravo, T.")])
    }

    /// R's Backspace at the start of Bravo: it joins Bravo into Alpha.
    private func join(_ n: Int) -> Op {
        op(n, changes: [change("aaaa", "Alpha.", "Alpha.Bravo.")], seq: ["aaaa", "cccc"],
           removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), into: "aaaa")], arrangedFrom: abc)
    }

    private func stet(_ n: Int, naming id: String) -> Op {
        op(n, kind: .annotationStet,
           provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: id, userResponse: MaughamNotes.keptResponse))
    }

    private let both: [([Op]) -> Deriver.DerivedState] = [Deriver.derive, Deriver.deriveWithSequenceFallback]

    private func everyOrder(_ ops: [Op]) -> [[Op]] {
        guard ops.count > 1 else { return [ops] }
        return ops.indices.flatMap { i -> [[Op]] in
            var rest = ops
            let first = rest.remove(at: i)
            return everyOrder(rest).map { [first] + $0 }
        }
    }

    private func notes(_ ops: [Op]) -> [(String, [MaughamNote], Deriver.DerivedState)] {
        everyOrder(ops).flatMap { order in
            both.map { derive in
                let s = derive(order)
                return ("order \(order.map { $0.opId.suffix(2) })",
                        MaughamNotes.derive(ops: order, state: s, docId: "d_test"), s)
            }
        }
    }

    private func page(_ s: Deriver.DerivedState) -> [String] {
        s.sequence.map { s.paragraphs[$0] ?? "<missing \($0)>" }
    }

    private func facts(_ note: MaughamNote) -> MaughamNote.Replaced? {
        if case .replacedVersion(let facts) = note.kind { return facts }
        return nil
    }

    // MARK: - A. Held words are shown

    /// The closing review's steps: T rewrites Bravo; R, not having seen it,
    /// joins Bravo into Alpha. The join wins, and T's words are one open
    /// note on the survivor, Alpha, whichever line sorts first.
    func test_aJoinOverUnseenWordsTellsThemOnTheSurvivor() throws {
        for tAt in [2, 5] {
            let heldId = MaughamNotes.heldId(docId: "d_test", absorbed: "bbbb", other: u(tAt), join: u(3))
            for (what, found, s) in notes([a1(), t(tAt), join(3)]) {
                XCTAssertEqual(page(s), ["Alpha.Bravo.", "Charlie."], "the join wins, T at \(tAt): \(what)")
                XCTAssertEqual(found.count, 1, "T at \(tAt): \(what): \(found)")
                let note = try XCTUnwrap(found.first)
                let held = try XCTUnwrap(facts(note), "a replaced version: \(what)")
                XCTAssertEqual(note.id, heldId, what)
                XCTAssertEqual(note.paragraphId, "aaaa", "on the survivor: \(what)")
                XCTAssertEqual(held.replacedText, "Bravo, T.", "T's words: \(what)")
                XCTAssertEqual(held.standingText, "Bravo.", "the words R joined: \(what)")
                XCTAssertEqual(held.replacedBy, u(3), "the join: \(what)")
                XCTAssertFalse(held.canUseTheOther, "nothing swaps them in: \(what)")
                XCTAssertFalse(held.paragraphDeleted, "the survivor stands: \(what)")
                XCTAssertEqual(note.status, .open, what)
                XCTAssertEqual(note.createdAt, Date(timeIntervalSince1970: 3), "the join's `at`: \(what)")
            }
        }
    }

    /// The held note's id is its own: it never meets an ordinary replaced
    /// version's over the same strings, and it does not move when a later
    /// join carries the survivor on (it names the absorbed paragraph).
    func test_theHeldIdIsItsOwn() {
        let held = MaughamNotes.heldId(docId: "d_test", absorbed: "bbbb", other: u(2), join: u(3))
        XCTAssertNotEqual(held, MaughamNotes.id(docId: "d_test", paragraphId: "bbbb", replaced: u(2), replacedBy: u(3)))
        XCTAssertTrue(MaughamNotes.isNoteId(held))
        XCTAssertNotNil(held.range(of: "^mn-[0-9a-f]{26}$", options: .regularExpression), held)
    }

    /// Keep This (a stet naming the held id) settles it, and a later line
    /// leaves it settled.
    func test_keepThisSettlesAHeldNote() throws {
        let heldId = MaughamNotes.heldId(docId: "d_test", absorbed: "bbbb", other: u(2), join: u(3))
        let later = op(7, changes: [change("cccc", "Charlie.", "Charlie, later.")])
        for (what, found, _) in notes([a1(), t(2), join(3), stet(6, naming: heldId), later]) {
            let note = try XCTUnwrap(found.first, what)
            XCTAssertEqual(found.count, 1, what)
            XCTAssertEqual(note.status, .settled, what)
            XCTAssertEqual(note.answeredAt, Date(timeIntervalSince1970: 6), what)
        }
    }

    /// Control: a join over words its writer saw holds nothing and tells
    /// nothing.
    func test_aJoinOverSeenWordsTellsNothing() {
        for (what, found, s) in notes([a1(), join(3)]) {
            XCTAssertEqual(s.absorbedVersions, [], what)
            XCTAssertEqual(found, [], what)
        }
    }

    // MARK: - B. The note survives its paragraph's deletion

    /// R types in Bravo over T's unseen words (a replaced version is
    /// recorded), then deletes Bravo. Bravo stays deleted, and T's words stay
    /// told: the note stands on Bravo's id, Keep This only, the same whether
    /// R's typing and deletion are two lines or one.
    func test_aReplacedVersionOutlivesItsParagraphsDeletion_oneLineOrTwo() throws {
        let typed = op(3, changes: [change("bbbb", "Bravo.", "Bravo, R.")])
        let deleted = op(4, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(3))],
                         arrangedFrom: abc)
        let typedAndDeleted = op(3, changes: [change("bbbb", "Bravo.", "Bravo, R.")], seq: ["aaaa", "cccc"],
                                 removed: [Op.Removal(paragraphId: "bbbb", witness: u(3))], arrangedFrom: abc)
        for (form, ops) in [("two lines", [a1(), t(2), typed, deleted]), ("one line", [a1(), t(2), typedAndDeleted])] {
            let id = MaughamNotes.id(docId: "d_test", paragraphId: "bbbb", replaced: u(2), replacedBy: u(3))
            for (what, found, s) in notes(ops) {
                XCTAssertEqual(page(s), ["Alpha.", "Charlie."], "\(form): Bravo stays deleted: \(what)")
                XCTAssertEqual(found.count, 1, "\(form): \(what): \(found)")
                let note = try XCTUnwrap(found.first)
                let kept = try XCTUnwrap(facts(note))
                XCTAssertEqual(note.id, id, "\(form): the ordinary id: \(what)")
                XCTAssertEqual(note.paragraphId, "bbbb", "\(form): \(what)")
                XCTAssertEqual(kept.replacedText, "Bravo, T.", "\(form): T's words: \(what)")
                XCTAssertFalse(kept.canUseTheOther, "\(form): \(what)")
                XCTAssertTrue(kept.paragraphDeleted, "\(form): \(what)")
                XCTAssertEqual(note.status, .open, "\(form): \(what)")
            }
            for (what, found, _) in notes(ops + [stet(9, naming: id)]) {
                XCTAssertEqual(found.map(\.status), [.settled], "\(form): Keep This settles it: \(what)")
            }
        }
    }

    /// Not for a paragraph a guess took out: the fallback's removal is no
    /// act of the writer's on that paragraph, so its record stays dropped
    /// as before.
    func test_aGuessedRemovalKeepsNoRecord() {
        let typed = op(3, changes: [change("bbbb", "Bravo.", "Bravo, R.")])
        let guessed = op(4, seq: ["aaaa", "cccc"],
                         removed: [Op.Removal(paragraphId: "bbbb", witness: u(3), guess: true)], arrangedFrom: abc)
        for (what, found, s) in notes([a1(), t(2), typed, guessed]) {
            XCTAssertEqual(page(s), ["Alpha.", "Charlie."], "premise: the guess covers: \(what)")
            XCTAssertEqual(found, [], what)
        }
    }
}
