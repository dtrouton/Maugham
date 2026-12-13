import XCTest
@testable import MaughamCore

/// Recorded, not guessed, plan 2a Task 2: notes follow joins and splits
/// (RULING-13, design part 4) by derivation, never by a written move. A note
/// on a joined paragraph stands on its survivor, stale for `.joined`; a note
/// whose span went to a split half stands there, stale for `.split`; a
/// whole-paragraph note stays on the first half. An Accept writes where the
/// note stands (`SuggestionSplice.acceptTarget`).
final class AttachmentHomesTests: XCTestCase {

    // MARK: - Builders (toy text)

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String?, String)] = [], seq: [String]? = nil,
        removed: [Op.Removal]? = nil, created: [String]? = nil, restored: [String]? = nil,
        splits: [Op.SplitRecord]? = nil, rule: Int? = Op.currentOrderRule
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, removed: removed, orderRule: rule,
           created: created, restored: restored, splits: splits)
    }

    /// A note on `pid` captured over `captured`, optionally on a span.
    private func note(_ n: Int, _ kind: OpKind = .claudeComment, on pid: String, captured: String,
                      next: String = "", span: SpanAnchor? = nil) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: "mac-a", session: "s", kind: kind,
           changes: [Op.ParagraphChange(paragraphId: pid, prior: captured, next: next)],
           provenance: Op.Provenance(annotationBody: "note \(n)", spanQuote: span?.quote,
                                     spanPrefix: span?.prefix, spanSuffix: span?.suffix,
                                     spanPosHint: span?.posHint))
    }

    private func mint() -> Op {
        line(1, .bootstrap,
             changes: [("pppp", nil, "It was late."), ("qqqq", nil, "Rain."), ("rrrr", nil, "Morning came.")],
             seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"])
    }

    private func joinRainIntoLate(_ n: Int) -> Op {
        line(n, changes: [("pppp", "It was late.", "It was late. Rain.")], seq: ["pppp", "rrrr"],
             removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "pppp")])
    }

    /// The notes of `ops`, derived as the phone and the project walk do, and
    /// checked equal in every input order.
    private func notes(_ ops: [Op], file: StaticString = #filePath, line: UInt = #line) -> [String: Annotation] {
        let want = AnnotationAggregation.allAnnotations(ops: ops)
        for order in JoinSplitFoldTests.orders(ops) {
            XCTAssertEqual(AnnotationAggregation.allAnnotations(ops: order), want, file: file, line: line)
        }
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        XCTAssertEqual(AnnotationAggregation.allAnnotations(ops: ops, paragraphs: state.paragraphs, homes: state.homes),
                       want, "both spellings agree", file: file, line: line)
        return Dictionary(uniqueKeysWithValues: want.map { ($0.id, $0) })
    }

    // MARK: - Joins

    func test_aJoinCarriesTheAbsorbedNotesToTheSurvivor_stale() throws {
        let byId = notes([mint(), note(2, on: "qqqq", captured: "Rain."), note(3, on: "pppp", captured: "It was late."),
                          note(4, on: "rrrr", captured: "Morning came."), joinRainIntoLate(5)])
        let onRain = try XCTUnwrap(byId[u(2)])
        XCTAssertEqual(onRain.paragraphId, "pppp", "the note follows its words to the survivor")
        XCTAssertTrue(onRain.isStale)
        XCTAssertEqual(onRain.staleReason, .joined)
        XCTAssertEqual(onRain.status, .open, "never archived by the join")

        let onLate = try XCTUnwrap(byId[u(3)])
        XCTAssertEqual(onLate.paragraphId, "pppp")
        XCTAssertEqual(onLate.staleReason, .textChanged, "the survivor's own words changed")
        let onMorning = try XCTUnwrap(byId[u(4)])
        XCTAssertEqual(onMorning.paragraphId, "rrrr")
        XCTAssertNil(onMorning.staleReason)
        XCTAssertFalse(onMorning.isStale)
    }

    func test_aRestoredMarkAfterTheJoinBringsTheAbsorbedParagraphBack_withItsNotes() throws {
        let undo = line(4, changes: [("pppp", "It was late. Rain.", "It was late."), ("qqqq", "Rain.", "Rain.")],
                        seq: ["pppp", "qqqq", "rrrr"], restored: ["qqqq"])
        let byId = notes([mint(), note(2, on: "qqqq", captured: "Rain."), joinRainIntoLate(3), undo])
        let onRain = try XCTUnwrap(byId[u(2)])
        XCTAssertEqual(onRain.paragraphId, "qqqq", "back on its own paragraph")
        XCTAssertNil(onRain.staleReason, "its words are as they were")
    }

    func test_aChainAndTwoJoinsSendTheNoteToTheirHome() throws {
        // "Rain." up into "It was late." (A, 3) and down into "Morning came."
        // (B, 4): the newer join holds the note.
        let down = line(4, device: "mac-b", changes: [("rrrr", "Morning came.", "Rain. Morning came.")],
                        seq: ["pppp", "rrrr"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "rrrr")])
        let byId = notes([mint(), note(2, on: "qqqq", captured: "Rain."), joinRainIntoLate(3), down])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "rrrr")
        XCTAssertEqual(byId[u(2)]?.staleReason, .joined)
    }

    func test_acceptTargetFollowsAJoin() throws {
        let ops = [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Rain fell."),
                   joinRainIntoLate(3)]
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        let target = try XCTUnwrap(SuggestionSplice.acceptTarget(paragraphId: "qqqq", in: state))
        XCTAssertEqual(target.id, "pppp")
        XCTAssertEqual(target.text, "It was late. Rain.")
        let spelled = try XCTUnwrap(SuggestionSplice.acceptTarget(
            paragraphId: "qqqq", sequence: state.sequence, paragraphs: state.paragraphs, homes: state.homes))
        XCTAssertEqual(spelled.id, "pppp")

        // A survivor deleted having seen its words takes the absorbed
        // paragraph with it: the accept is refused (RULING-5).
        let gone = line(4, seq: ["rrrr"], removed: [Op.Removal(paragraphId: "pppp", witness: u(3))])
        XCTAssertNil(SuggestionSplice.acceptTarget(paragraphId: "qqqq", in: Deriver.derive(ops: ops + [gone])))
        XCTAssertEqual(Deriver.derive(ops: ops + [gone]).homes.home(of: "qqqq"), "pppp", "home stays its survivor")
    }

    // MARK: - Splits

    private func start() -> Op {
        line(1, .bootstrap, changes: [("pppp", nil, "It was late. Rain fell.")], seq: ["pppp"], created: ["pppp"])
    }

    private func split(_ n: Int) -> Op {
        line(n, changes: [("pppp", "It was late. Rain fell.", "It was late."), ("ssss", nil, "Rain fell.")],
             seq: ["pppp", "ssss"], created: ["ssss"], splits: [Op.SplitRecord(from: "pppp", into: "ssss")])
    }

    private let rainSpan = SpanAnchor(quote: "Rain fell", prefix: "It was late. ", suffix: ".", posHint: 13)

    func test_aSpanNoteFollowsItsWordsToTheSplitHalf() throws {
        let byId = notes([start(), note(2, on: "pppp", captured: "It was late. Rain fell.", span: rainSpan), split(3)])
        let n = try XCTUnwrap(byId[u(2)])
        XCTAssertEqual(n.paragraphId, "ssss")
        XCTAssertEqual(n.staleReason, .split)
        XCTAssertEqual(n.resolvedSpanRange, 0..<9, "resolved in the half it moved to")
    }

    func test_aWholeParagraphNoteStaysOnTheFirstHalf() throws {
        let byId = notes([start(), note(2, on: "pppp", captured: "It was late. Rain fell."), split(3)])
        let n = try XCTUnwrap(byId[u(2)])
        XCTAssertEqual(n.paragraphId, "pppp")
        XCTAssertEqual(n.staleReason, .textChanged)

        // A span still in the first half stays, not stale.
        let lateSpan = SpanAnchor(quote: "It was late", prefix: "", suffix: ". Rain fell.", posHint: 0)
        let kept = notes([start(), note(2, on: "pppp", captured: "It was late. Rain fell.", span: lateSpan), split(3)])
        XCTAssertEqual(kept[u(2)]?.paragraphId, "pppp")
        XCTAssertEqual(kept[u(2)]?.staleReason, .textChanged, "the paragraph's words changed under it")
    }

    func test_aSpanResolvingInTwoHalvesStays() throws {
        let twice = line(1, .bootstrap, changes: [("pppp", nil, "It was late. Rain fell. Rain fell.")],
                         seq: ["pppp"], created: ["pppp"])
        let splitTwice = line(3, changes: [("pppp", "It was late. Rain fell. Rain fell.", "It was late."),
                                           ("ssss", nil, "Rain fell."), ("tttt", nil, "Rain fell.")],
                              seq: ["pppp", "ssss", "tttt"], created: ["ssss", "tttt"],
                              splits: [Op.SplitRecord(from: "pppp", into: "ssss"), Op.SplitRecord(from: "pppp", into: "tttt")])
        let byId = notes([twice, note(2, on: "pppp", captured: "It was late. Rain fell. Rain fell.", span: rainSpan),
                          splitTwice])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "pppp", "two halves hold it: it stays")
        XCTAssertEqual(byId[u(2)]?.staleReason, .textChanged)

        // A span in no half stays too.
        let snow = SpanAnchor(quote: "Snow", prefix: "", suffix: "", posHint: 0)
        let none = notes([start(), note(2, on: "pppp", captured: "It was late. Rain fell.", span: snow), split(3)])
        XCTAssertEqual(none[u(2)]?.paragraphId, "pppp")
        XCTAssertEqual(none[u(2)]?.staleReason, .textChanged)
    }

    // MARK: - Old notes

    func test_aNoteMadeStaleBeforeTheRecordsReadsTheWordsChangedReason() {
        let n = Annotation(id: "a", kind: .comment, paragraphId: "pppp", body: "", suggestedText: nil, priorText: nil,
                           createdAt: Date(), createdBySession: nil, status: .open, userResponse: nil,
                           resolvedAt: nil, isStale: true)
        XCTAssertEqual(n.staleReason, .textChanged)
        XCTAssertTrue(n.isStale)
        let fresh = Annotation(id: "a", kind: .comment, paragraphId: "pppp", body: "", suggestedText: nil, priorText: nil,
                               createdAt: Date(), createdBySession: nil, status: .open, userResponse: nil,
                               resolvedAt: nil, isStale: false)
        XCTAssertNil(fresh.staleReason)
    }
}
