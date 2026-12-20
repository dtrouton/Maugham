import XCTest
@testable import MaughamCore

/// **The one travel rule** (#153 S2, D5): `TravelNoteRule` over one named
/// list of lifecycle histories, each giving its verdict. The twins run the
/// histories that apply to them:
/// - the figure's, `FigureRestoreNotePlanTests
///   .test_theNamedHistoriesGiveTheirVerdictsOnAFigure`, runs every history
///   but `carryCutTravelReopen` (a figure stream never holds a `.rewind`
///   reopen);
/// - the manuscript's, `RewindReturningAcceptTests` (the guarded cases
///   `carryRevertCutGuarded` and `guardedCutRevert`, and the controls
///   `carryCutRevertCarry`, `carryRevertCut`, `carryCutRevertStet`) and
///   `PartialRestoreStrandedAcceptTests`, through the real document.
///
/// Also `SuggestionSplice.stands`, the manuscript's anchor reading.
final class TravelNoteRuleTests: XCTestCase {

    /// One step of a note's history.
    enum Step: Equatable {
        /// An accept that carries the change (a splice, a cell write).
        case carry
        /// A guarded, status-only accept (the suggestion already stood).
        case guarded
        /// The writer's Revert (takes the change out).
        case revert
        /// A rewind's return-journey reopen, stamped `.rewind`.
        case travelReopen
        case stet
        /// Where the return lands: the cut.
        case cut
    }

    /// The expected verdict, naming the step (by index into `steps`) whose
    /// op it carries.
    enum Expected: Equatable {
        case stranded(by: Int)
        case strandedByAnchor
        case returning(by: Int)
        case returningByAnchor(accept: Int)
        case none
    }

    struct History {
        let name: String
        let steps: [Step]
        let expected: Expected
    }

    /// **The named histories.** Twins refer to them by `name`.
    static let histories: [History] = [
        History(name: "carryAfterCut", steps: [.cut, .carry], expected: .stranded(by: 1)),
        History(name: "guardedAfterCut", steps: [.cut, .guarded], expected: .strandedByAnchor),
        // Case (a): accept → Revert → checkpoint → typed and accepted.
        History(name: "carryRevertCutGuarded", steps: [.carry, .revert, .cut, .guarded],
                expected: .strandedByAnchor),
        // A status-only re-accept stands in for the carrying one (M4-RW-031).
        History(name: "cutCarryGuarded", steps: [.cut, .carry, .guarded], expected: .stranded(by: 1)),
        History(name: "carryCutRevert", steps: [.carry, .cut, .revert], expected: .returning(by: 0)),
        // Case (b): typed and accepted → checkpoint → Revert.
        History(name: "guardedCutRevert", steps: [.guarded, .cut, .revert],
                expected: .returningByAnchor(accept: 0)),
        // #171 F2: the accept the cut held is a later status-only one (A1,
        // Revert, hand-type, G, checkpoint, Revert): the return judges by G's
        // anchor and carries G's reply, not A1's.
        History(name: "carryRevertGuardedCutRevert",
                steps: [.carry, .revert, .guarded, .cut, .revert],
                expected: .returningByAnchor(accept: 2)),
        History(name: "carryCutTravelReopen", steps: [.carry, .cut, .travelReopen],
                expected: .returning(by: 0)),
        // M4-RW-042: accepted at the cut, accepted now.
        History(name: "carryCutRevertCarry", steps: [.carry, .cut, .revert, .carry], expected: .none),
        History(name: "guardedCutRevertCarry", steps: [.guarded, .cut, .revert, .carry], expected: .none),
        History(name: "carryCut", steps: [.carry, .cut], expected: .none),
        // M4-RW-040's control: Reverted before the cut, open at it.
        History(name: "carryRevertCut", steps: [.carry, .revert, .cut], expected: .none),
        // The writer's Stet after the cut stands.
        History(name: "carryCutStet", steps: [.carry, .cut, .stet], expected: .none),
        History(name: "carryCutRevertStet", steps: [.carry, .cut, .revert, .stet], expected: .none),
    ]

    /// The ops a history writes for note `note`, with sortable ids, and the
    /// cut (the last op at or before `.cut`). `carry` says how a carrying
    /// accept carries: a paragraph change here; the figure twin builds its own.
    static func ops(for history: History, note: String = "n1") -> (ops: [Op], cut: String, byStep: [Int: Op]) {
        var ops: [Op] = []
        var byStep: [Int: Op] = [:]
        var cut = "01H000000"
        for (i, step) in history.steps.enumerated() {
            let id = String(format: "01H%06d", i + 1)
            func op(_ kind: OpKind, changes: [Op.ParagraphChange] = [], source: SynthesisSource? = nil) -> Op {
                Op(opId: id, docId: "d", at: Date(timeIntervalSince1970: TimeInterval(i)),
                   device: "m", session: "s", kind: kind, changes: changes, sequence: nil,
                   provenance: .init(synthesisSource: source, sourceAnnotationId: note))
            }
            let made: Op
            switch step {
            case .cut:
                cut = ops.last?.opId ?? cut
                continue
            case .carry:
                made = op(.claudeAccept, changes: [.init(paragraphId: "a1b2", prior: "x", next: "y")])
            case .guarded: made = op(.claudeAccept)
            case .revert: made = op(.claudeAcceptRevert)
            case .travelReopen: made = op(.annotationReopen, source: .rewind)
            case .stet: made = op(.annotationStet)
            }
            ops.append(made)
            byStep[i] = made
        }
        return (ops, cut, byStep)
    }

    func test_everyNamedHistoryGivesItsVerdict() throws {
        for history in Self.histories {
            let (ops, cut, byStep) = Self.ops(for: history)
            let lines = TravelNoteRule.lines(
                in: ops, cut: cut, amendments: .honourEverything,
                carries: { !$0.changes.isEmpty }, considering: { _ in true })
            let line = try XCTUnwrap(lines["n1"], history.name)
            let verdict = TravelNoteRule.verdict(line, cut: cut)
            let expected: TravelNoteRule.Verdict?
            switch history.expected {
            case .stranded(let i): expected = .stranded(by: try XCTUnwrap(byStep[i]))
            case .strandedByAnchor: expected = .strandedByAnchor
            case .returning(let i): expected = .returning(by: try XCTUnwrap(byStep[i]))
            case .returningByAnchor(let i): expected = .returningByAnchor(accept: try XCTUnwrap(byStep[i]))
            case .none: expected = nil
            }
            XCTAssertEqual(verdict, expected, history.name)
        }
    }

    /// **The lines fold**: latest honoured line and newest carrying accept,
    /// now and at the cut; notes `considering` drops are absent.
    func test_linesFoldTheLatestAndTheCarryingAccept_nowAndAtTheCut() throws {
        let history = try XCTUnwrap(Self.histories.first { $0.name == "carryCutRevertCarry" })
        let (ops, cut, byStep) = Self.ops(for: history)
        let lines = TravelNoteRule.lines(
            in: ops, cut: cut, amendments: .honourEverything,
            carries: { !$0.changes.isEmpty }, considering: { _ in true })
        XCTAssertEqual(lines["n1"], TravelNoteRule.Lines(
            latest: byStep[3]!, latestAtCut: byStep[0]!, carrying: byStep[3]!, carryingAtCut: byStep[0]!))

        let none = TravelNoteRule.lines(
            in: ops, cut: cut, amendments: .honourEverything,
            carries: { !$0.changes.isEmpty }, considering: { _ in false })
        XCTAssertTrue(none.isEmpty, "a note the caller does not consider has no lines")
    }

    /// **The accept the cut held** — any accept, carrying or guarded; none
    /// where the latest line at the cut is not an accept. Step 9's question.
    func test_acceptHeldAtCut_isAnyAcceptTheCutHeld() throws {
        func held(_ name: String) throws -> (Op?, [Int: Op]) {
            let history = try XCTUnwrap(Self.histories.first { $0.name == name })
            let (ops, cut, byStep) = Self.ops(for: history)
            let lines = TravelNoteRule.lines(
                in: ops, cut: cut, amendments: .honourEverything,
                carries: { !$0.changes.isEmpty }, considering: { _ in true })
            return (TravelNoteRule.acceptHeldAtCut(try XCTUnwrap(lines["n1"])), byStep)
        }
        let (guarded, g) = try held("guardedCutRevert")
        XCTAssertEqual(guarded, g[0], "a guarded accept at the cut is held")
        let (carried, c) = try held("carryCutRevert")
        XCTAssertEqual(carried, c[0])
        XCTAssertNil(try held("carryRevertCut").0, "a Revert at the cut holds none")
        XCTAssertNil(try held("guardedAfterCut").0, "nothing at the cut holds none")
    }

    // MARK: - SuggestionSplice.stands

    private func span(_ quote: String, _ prefix: String, _ suffix: String) -> SpanAnchor {
        SpanAnchor(quote: quote, prefix: prefix, suffix: suffix, posHint: 0)
    }

    /// A replacement that contains its quote ("dark" → "very dark") stands
    /// where the anchor resolves inside it.
    func test_stands_aContainingReplacement() {
        let anchor = span("dark", "The night was ", " and cold.")
        XCTAssertTrue(SuggestionSplice.stands(
            suggestion: "very dark", span: anchor, in: "The night was very dark and cold."))
        XCTAssertFalse(SuggestionSplice.stands(
            suggestion: "very dark", span: anchor, in: "The night was dark and cold."))
    }

    /// A replacement that does not contain its quote ("dark" → "black")
    /// stands where the anchor's context holds it.
    func test_stands_aNonContainingReplacementByItsContext() {
        let anchor = span("dark", "The night was ", " and cold.")
        XCTAssertTrue(SuggestionSplice.stands(
            suggestion: "black", span: anchor, in: "The night was black and cold."))
        XCTAssertFalse(SuggestionSplice.stands(
            suggestion: "black", span: anchor, in: "The night was dark and cold."))
        XCTAssertFalse(SuggestionSplice.stands(
            suggestion: "black", span: anchor, in: "The night was grey and cold. A black cat."),
            "the replacement elsewhere, out of its context, does not stand")
        XCTAssertFalse(SuggestionSplice.stands(
            suggestion: "black", span: span("dark", "", ""), in: "The night was black."),
            "with no context there is nothing to place it by")
    }

    /// A paragraph-level suggestion (no span, or an empty quote) stands only
    /// where the paragraph IS the bare text.
    func test_stands_aBareParagraphLevelSuggestion() {
        XCTAssertTrue(SuggestionSplice.stands(suggestion: "First, improved.", span: nil, in: "First, improved."))
        XCTAssertFalse(SuggestionSplice.stands(suggestion: "First, improved.", span: nil, in: "First."))
        XCTAssertFalse(SuggestionSplice.stands(
            suggestion: "First, improved.", span: nil, in: "First, improved. And more."))
        XCTAssertTrue(SuggestionSplice.stands(
            suggestion: "First, improved.", span: span("", "a", "b"), in: "First, improved."))
    }

    /// Absent: neither the replacement at the anchor nor its context.
    func test_stands_theAbsentCase() {
        let anchor = span("dark", "The night was ", " and cold.")
        XCTAssertFalse(SuggestionSplice.stands(suggestion: "very dark", span: anchor, in: "Something else."))
        XCTAssertFalse(SuggestionSplice.stands(suggestion: "black", span: anchor, in: ""))
    }
}
