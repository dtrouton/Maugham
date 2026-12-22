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
        splits: [Op.SplitRecord]? = nil, guessed: [String]? = nil, rule: Int? = Op.currentOrderRule
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, removed: removed, orderRule: rule,
           created: created, restored: restored, splits: splits, guessed: guessed)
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

    /// What an Accept of the suggestion created at line `n` plans, as both
    /// apps ask it: the paragraph the note means (`acceptTarget`, from the
    /// id it was left on), then `planAccept` over that paragraph's words.
    private func accept(_ ops: [Op], suggestionAt n: Int,
                        file: StaticString = #filePath, line: UInt = #line) -> (target: String?, plan: SuggestionSplice.AcceptPlan?) {
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        guard let creation = ops.first(where: { $0.opId == u(n) }), let change = creation.changes.first else {
            XCTFail("no suggestion at \(n)", file: file, line: line)
            return (nil, nil)
        }
        let span = SuggestionSplice.spanAnchor(from: creation.provenance)
        guard let target = SuggestionSplice.acceptTarget(paragraphId: change.paragraphId, span: span, in: state) else {
            return (nil, nil)
        }
        let plan = SuggestionSplice.planAccept(
            annotationId: creation.opId, anchoredOn: change.paragraphId, paragraphId: target.id,
            suggestion: change.next, span: span, paragraph: target.text, ops: ops,
            amendments: .honourEverything, homes: state.homes)
        return (target.id, plan)
    }

    func test_acceptTargetFollowsAJoin() throws {
        let ops = [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Rain fell."),
                   joinRainIntoLate(3)]
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        let target = try XCTUnwrap(SuggestionSplice.acceptTarget(paragraphId: "qqqq", span: nil, in: state))
        XCTAssertEqual(target.id, "pppp")
        XCTAssertEqual(target.text, "It was late. Rain.")
        let spelled = try XCTUnwrap(SuggestionSplice.acceptTarget(
            paragraphId: "qqqq", span: nil, sequence: state.sequence, paragraphs: state.paragraphs, homes: state.homes))
        XCTAssertEqual(spelled.id, "pppp")

        // A survivor deleted having seen its words takes the absorbed
        // paragraph with it: the accept is refused (RULING-5).
        let gone = line(4, seq: ["rrrr"], removed: [Op.Removal(paragraphId: "pppp", witness: u(3))])
        XCTAssertNil(SuggestionSplice.acceptTarget(paragraphId: "qqqq", span: nil, in: Deriver.derive(ops: ops + [gone])))
        XCTAssertEqual(Deriver.derive(ops: ops + [gone]).homes.home(of: "qqqq"), "pppp", "home stays its survivor")
    }

    // MARK: - What an Accept writes after a join, a split or a guess (C1)

    func test_aWholeParagraphSuggestionOnAJoinedParagraphIsRefused() {
        // "Rain fell." was suggested for "Rain."; the laptop joined "Rain."
        // into "It was late.". Replacing the whole survivor would take "It
        // was late." off the page: refused, nothing written.
        let ops = [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Rain fell."),
                   joinRainIntoLate(3)]
        let got = accept(ops, suggestionAt: 2)
        XCTAssertEqual(got.target, "pppp")
        XCTAssertEqual(got.plan, .reshaped(.joined), "the survivor's own words are never replaced")
        XCTAssertEqual(SuggestionSplice.reshapedSentence(.joined),
                       "This paragraph was joined into another since the suggestion was made, so it wasn’t applied. Make the change by hand, then archive the note.")
    }

    func test_aSpanSuggestionOnAJoinedParagraphSplicesOnlyItsOneOccurrence() {
        // A span on "Rain" resolves once in "It was late. Rain.": spliced
        // there, "It was late." untouched.
        let rain = SpanAnchor(quote: "Rain", prefix: "", suffix: ".", posHint: 0)
        let ops = [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Snow", span: rain),
                   joinRainIntoLate(3)]
        XCTAssertEqual(accept(ops, suggestionAt: 2).plan, .splice(next: "It was late. Snow."))

        // The span's words twice in the survivor: refused, never a guess
        // at which (the review's example).
        let both = line(1, .bootstrap, changes: [("pppp", nil, "The rain came."), ("qqqq", nil, "The rain came again.")],
                        seq: ["pppp", "qqqq"], created: ["pppp", "qqqq"])
        let came = SpanAnchor(quote: "The rain came", prefix: "", suffix: " again.", posHint: 0)
        let joined = line(3, changes: [("pppp", "The rain came.", "The rain came. The rain came again.")],
                          seq: ["pppp"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "pppp")])
        let twice = [both, note(2, .claudeSuggestion, on: "qqqq", captured: "The rain came again.",
                                next: "The storm broke", span: came), joined]
        XCTAssertEqual(accept(twice, suggestionAt: 2).plan, .reshaped(.joined))

        // A span whose words are gone is refused as ever.
        let gone = SpanAnchor(quote: "Hail", prefix: "", suffix: "", posHint: 0)
        let lost = [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Snow", span: gone),
                    joinRainIntoLate(3)]
        XCTAssertEqual(accept(lost, suggestionAt: 2).plan, .anchorLost)
    }

    func test_aSpanFoundOnceInTheSurvivorsOwnWordsIsRefused() {
        // Task 2's re-review, N1: Claude suggested "drizzled" for "fell" in
        // Q "Rain fell." (prefix "Rain "); the laptop rewrote Q to "Rain
        // poured." and joined it into P "Snow fell.". "fell" is found once,
        // in P's own words: its stored context does not match there, so
        // nothing is written (it once wrote "Snow drizzled. Rain poured.").
        let books = line(1, .bootstrap, changes: [("pppp", nil, "Snow fell."), ("qqqq", nil, "Rain fell.")],
                         seq: ["pppp", "qqqq"], created: ["pppp", "qqqq"])
        let fell = SpanAnchor(quote: "fell", prefix: "Rain ", suffix: ".", posHint: 5)
        let rewrite = line(3, changes: [("qqqq", "Rain fell.", "Rain poured.")])
        let join = line(4, changes: [("pppp", "Snow fell.", "Snow fell. Rain poured.")], seq: ["pppp"],
                        removed: [Op.Removal(paragraphId: "qqqq", witness: u(3), into: "pppp")])
        let ops = [books, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain fell.", next: "drizzled", span: fell),
                   rewrite, join]
        let got = accept(ops, suggestionAt: 2)
        XCTAssertEqual(got.target, "pppp")
        XCTAssertEqual(got.plan, .reshaped(.joined), "nothing written")
        XCTAssertEqual(Deriver.deriveWithSequenceFallback(ops: ops).paragraphs["pppp"], "Snow fell. Rain poured.")

        // Unrewritten, the span is found once in Q's words, its context
        // around it: spliced there alone.
        let joinedAsIs = line(4, changes: [("pppp", "Snow fell.", "Snow fell. Rain fell.")], seq: ["pppp"],
                              removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "pppp")])
        let poured = SpanAnchor(quote: "Rain fell", prefix: "", suffix: ".", posHint: 0)
        XCTAssertEqual(accept([books, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain fell.", next: "Rain poured",
                                           span: poured), joinedAsIs], suggestionAt: 2).plan,
                       .splice(next: "Snow fell. Rain poured."))
        // A span that was its whole paragraph (no context either side) tells
        // nothing about where it is now: refused.
        let whole = SpanAnchor(quote: "Rain fell.", prefix: "", suffix: "", posHint: 0)
        XCTAssertEqual(accept([books, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain fell.", next: "Rain poured.",
                                           span: whole), joinedAsIs], suggestionAt: 2).plan,
                       .reshaped(.joined))
    }

    func test_aSpanFoundOnceThroughAGuessedHomeSplicesOnlyWhereItsContextHolds() {
        // The desktop's fallback guessed "Rain fell." away into its minted
        // "Rain fell, hard. Snow fell." (Task 3). A span on "fell" after
        // "Rain " splices in the minted words where its context holds; one
        // whose context is not there is refused.
        let mint = line(1, .bootstrap, changes: [("qqqq", nil, "Rain fell.")], seq: ["qqqq"], created: ["qqqq"])
        let guess = line(3, changes: [("mmmm", nil, "Snow fell. Rain fell, hard.")], seq: ["mmmm"],
                         removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "mmmm", guess: true)],
                         created: ["mmmm"], guessed: ["mmmm"])
        let holds = SpanAnchor(quote: "Rain", prefix: "", suffix: " fell", posHint: 0)
        let a = [mint, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain fell.", next: "Sleet", span: holds), guess]
        XCTAssertEqual(accept(a, suggestionAt: 2).plan, .splice(next: "Snow fell. Sleet fell, hard."))
        let fell = SpanAnchor(quote: "fell", prefix: "Snow ", suffix: ".", posHint: 5)
        let notHere = line(3, changes: [("mmmm", nil, "Hail fell. Rain fell, hard.")], seq: ["mmmm"],
                           removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "mmmm", guess: true)],
                           created: ["mmmm"], guessed: ["mmmm"])
        let b = [mint, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain fell.", next: "came", span: fell), notHere]
        XCTAssertEqual(accept(b, suggestionAt: 2).plan, .reshaped(.guessed), "\"fell\" twice: refused as before")
        let once = SpanAnchor(quote: "Hail", prefix: "Snow ", suffix: " fell", posHint: 5)
        let c = [mint, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain fell.", next: "Sleet", span: once), notHere]
        XCTAssertEqual(accept(c, suggestionAt: 2).plan, .reshaped(.guessed), "found once, its prefix not before it")
    }

    func test_aSpanFoundOnceInASplitHalfSplicesWhereItsContextRunsToTheCut() {
        // The context that ran past the cut is checked up to the half's
        // edge; context that disagrees inside the half refuses.
        let wrong = SpanAnchor(quote: "fell", prefix: "Snow ", suffix: ".", posHint: 18)
        let ops = [start(), note(2, .claudeSuggestion, on: "pppp", captured: "It was late. Rain fell.",
                                 next: "poured", span: wrong), split(3)]
        XCTAssertEqual(accept(ops, suggestionAt: 2).plan, .reshaped(.split))
        let right = SpanAnchor(quote: "fell", prefix: "It was late. Rain ", suffix: ".", posHint: 18)
        let ok = [start(), note(2, .claudeSuggestion, on: "pppp", captured: "It was late. Rain fell.",
                                next: "poured", span: right), split(3)]
        XCTAssertEqual(accept(ok, suggestionAt: 2).target, "ssss")
        XCTAssertEqual(accept(ok, suggestionAt: 2).plan, .splice(next: "Rain poured."))
    }

    func test_theOriginalParagraphsStartIsNoCut() {
        // Task 3 re-review, N1-a: "Night. The dog barked. Night." split after
        // "barked."; Claude's note is on the LAST "Night" (prefix "barked. ").
        // The note stays on P, where "Night" is found once, at P's start. P's
        // start was never cut, so the stored prefix must be there: refused
        // (it spliced P's first "Night").
        let night = line(1, .bootstrap, changes: [("pppp", nil, "Night. The dog barked. Night.")], seq: ["pppp"],
                         created: ["pppp"])
        let cut = line(3, changes: [("pppp", "Night. The dog barked. Night.", "Night. The dog barked."),
                                    ("ssss", nil, "Night.")],
                       seq: ["pppp", "ssss"], created: ["ssss"], splits: [Op.SplitRecord(from: "pppp", into: "ssss")])
        let last = SpanAnchor(quote: "Night", prefix: "Night. The dog barked. ", suffix: ".", posHint: 23)
        let ops = [night, note(2, .claudeSuggestion, on: "pppp", captured: "Night. The dog barked. Night.",
                               next: "Dawn", span: last), cut]
        let got = accept(ops, suggestionAt: 2)
        XCTAssertEqual(got.target, "pppp", "premise: the note stays on P")
        XCTAssertEqual(got.plan, .reshaped(.split), "nothing written")
        // Nor is the last piece's end: "Night" with the suffix ". The dog
        // barked. Night." found once in "Night." ends that piece; it is a cut
        // only where a later half follows.
        let first = SpanAnchor(quote: "Night", prefix: "", suffix: ". The dog barked. Night.", posHint: 0)
        XCTAssertEqual(SuggestionSplice.contextHolds(first, in: "Night.", cutBefore: true, cutAfter: false), false,
                       "the end of the last piece is not a cut")
        XCTAssertEqual(SuggestionSplice.contextHolds(first, in: "Night.", cutBefore: false, cutAfter: true), true,
                       "a later half follows: the suffix ran past the cut")
    }

    func test_aWholeParagraphSuggestionMadeBeforeASplitIsRefused() {
        // "It was late. Rain fell hard." was suggested for the whole of "It
        // was late. Rain fell."; the laptop split it. Writing it over the
        // first half would show "Rain fell" twice: refused.
        let before = [start(), note(2, .claudeSuggestion, on: "pppp", captured: "It was late. Rain fell.",
                                    next: "It was late. Rain fell hard."), split(3)]
        let got = accept(before, suggestionAt: 2)
        XCTAssertEqual(got.target, "pppp")
        XCTAssertEqual(got.plan, .reshaped(.split))
        XCTAssertEqual(SuggestionSplice.reshapedSentence(.split),
                       "This paragraph was split since the suggestion was made, so it wasn’t applied. Make the change by hand, then archive the note.")

        // One made on the first half after the split is the paragraph's own.
        let after = [start(), split(3), note(4, .claudeSuggestion, on: "pppp", captured: "It was late.",
                                             next: "It was very late.")]
        XCTAssertEqual(accept(after, suggestionAt: 4).plan, .splice(next: "It was very late."))
    }

    /// Plan 2a Task 6, carry (c): Return then Backspace across two saves (a
    /// split written, then its half joined back into the paragraph it was
    /// cut from) leaves the paragraph whole: an earlier whole-paragraph
    /// suggestion on it is accepted as on any paragraph. A half joined into
    /// ANOTHER paragraph still refuses (its words went elsewhere).
    func test_aHalfJoinedBackLeavesTheParagraphWholeForAnAccept() {
        let suggestion = note(2, .claudeSuggestion, on: "pppp", captured: "It was late. Rain fell.",
                              next: "It was late. Rain fell hard.")
        let back = line(4, changes: [("pppp", "It was late.", "It was late. Rain fell.")], seq: ["pppp"],
                        removed: [Op.Removal(paragraphId: "ssss", witness: u(3), into: "pppp")])
        let ops = [start(), suggestion, split(3), back]
        XCTAssertEqual(Deriver.deriveWithSequenceFallback(ops: ops).sequence, ["pppp"], "premise: one paragraph")
        XCTAssertEqual(accept(ops, suggestionAt: 2).plan, .splice(next: "It was late. Rain fell hard."))
        XCTAssertEqual(accept([start(), suggestion, split(3)], suggestionAt: 2).plan, .reshaped(.split),
                       "premise: refused while the half stands")

        // The half joined into a third paragraph: still cut.
        let three = line(1, .bootstrap, changes: [("pppp", nil, "It was late. Rain fell."), ("tttt", nil, "Then.")],
                         seq: ["pppp", "tttt"], created: ["pppp", "tttt"])
        let cut = line(3, changes: [("pppp", "It was late. Rain fell.", "It was late."), ("ssss", nil, "Rain fell.")],
                       seq: ["pppp", "ssss", "tttt"], created: ["ssss"], splits: [Op.SplitRecord(from: "pppp", into: "ssss")])
        let onward = line(4, changes: [("tttt", "Then.", "Rain fell. Then.")], seq: ["pppp", "tttt"],
                          removed: [Op.Removal(paragraphId: "ssss", witness: u(3), into: "tttt")])
        XCTAssertEqual(accept([three, suggestion, cut, onward], suggestionAt: 2).plan, .reshaped(.split))
    }

    /// Plan 2a Task 6: a writer's own joins and splits, before its log is
    /// taken in again, over the fold's homes (`ParagraphHomes.adding`).
    func test_aWritersOwnJoinsAndSplitsAddToTheFoldsHomes() {
        let fold = Deriver.deriveWithSequenceFallback(ops: [mint()]).homes
        XCTAssertEqual(fold.adding(joins: [:], splits: [], order: []), fold, "nothing added: the same homes")
        let live = fold.adding(joins: ["qqqq": "pppp"], splits: [(from: "rrrr", into: "ssss", line: nil)],
                               order: ["pppp", "rrrr", "ssss"])
        XCTAssertEqual(live.home(of: "qqqq"), "pppp")
        XCTAssertEqual(live.cause(of: "qqqq"), .joined)
        XCTAssertEqual(live.splitHalves(of: "rrrr"), ["ssss"])
        XCTAssertTrue(live.wasSplit("rrrr", after: u(99)), "an unwritten split is newer than every note")
        XCTAssertFalse(live.wasSplit("pppp", after: u(99)))
        // A join that would close a loop, and one into itself, are left out.
        let loop = live.adding(joins: ["pppp": "qqqq", "rrrr": "rrrr"], splits: [], order: ["pppp", "rrrr"])
        XCTAssertEqual(loop.home(of: "pppp"), "pppp")
        XCTAssertEqual(loop.home(of: "qqqq"), "pppp")
        XCTAssertEqual(loop.home(of: "rrrr"), "rrrr")
    }

    func test_aSpanSuggestionFollowsItsWordsToTheSplitHalf() {
        // The span went to the half: the accept writes there, on both apps
        // (the Mac asks from the id the note was left on, the phone from the
        // half it shows on).
        let ops = [start(), note(2, .claudeSuggestion, on: "pppp", captured: "It was late. Rain fell.",
                                 next: "Rain poured", span: rainSpan), split(3)]
        let got = accept(ops, suggestionAt: 2)
        XCTAssertEqual(got.target, "ssss")
        XCTAssertEqual(got.plan, .splice(next: "Rain poured."))
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        XCTAssertEqual(SuggestionSplice.acceptTarget(paragraphId: "ssss", span: rainSpan, in: state)?.id, "ssss")

        // A span still in the first half splices there.
        let late = SpanAnchor(quote: "It was late", prefix: "", suffix: ". Rain fell.", posHint: 0)
        let kept = [start(), note(2, .claudeSuggestion, on: "pppp", captured: "It was late. Rain fell.",
                                  next: "It was very late", span: late), split(3)]
        XCTAssertEqual(accept(kept, suggestionAt: 2).target, "pppp")
        XCTAssertEqual(accept(kept, suggestionAt: 2).plan, .splice(next: "It was very late."))
    }

    func test_aWholeParagraphSuggestionOnAGuessedRemovalIsRefused() {
        // Task 3's guessed home: the matcher removed "Rain." (a guess) and
        // named "Rain fell hard." its likely successor. Writing a suggestion
        // for "Rain." over that paragraph would be Maugham guessing where an
        // AI change belongs (RULING-5): refused, as for a join.
        let fallback = line(3, changes: [("ssss", nil, "Rain fell hard.")], seq: ["pppp", "ssss", "rrrr"],
                            removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "ssss", guess: true)],
                            created: ["ssss"], guessed: ["ssss"])
        let ops = [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Rain fell."), fallback]
        let got = accept(ops, suggestionAt: 2)
        XCTAssertEqual(got.target, "ssss", "premise: the note's home is the guessed successor")
        XCTAssertEqual(got.plan, .reshaped(.guessed))
        XCTAssertEqual(SuggestionSplice.reshapedSentence(.guessed),
                       "Maugham guessed where this paragraph went, so the suggestion wasn’t applied. Make the change by hand, then archive the note.")
        // A span resolving once in the successor, but whose stored context
        // ("." after "Rain") is not there: refused (Task 2 re-review N1; this
        // spliced "Snow fell hard." before). One whose context holds splices:
        // `test_aSpanFoundOnceThroughAGuessedHomeSplicesOnlyWhereItsContextHolds`.
        let rain = SpanAnchor(quote: "Rain", prefix: "", suffix: ".", posHint: 0)
        let spanned = [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Snow", span: rain), fallback]
        XCTAssertEqual(accept(spanned, suggestionAt: 2).plan, .reshaped(.guessed))
    }

    func test_anAcceptThroughAGuessedHomeNeverReplacesItsWords_intoAnExistingOrAMintedParagraph() {
        // Task 3's review, C1-G: the refusal keys on any home that is not
        // the note's own paragraph (`cause != nil`), a guess's as a join's.
        // (1) `into` an existing paragraph: X "Rain." pasted onto the end of
        // G "Rain came."; the matcher pairs G by likeness and guesses X away.
        let mint = line(1, .bootstrap, changes: [("gggg", nil, "Rain came."), ("qqqq", nil, "Rain.")],
                        seq: ["gggg", "qqqq"], created: ["gggg", "qqqq"])
        let pasted = line(3, changes: [("gggg", "Rain came.", "Rain came. Rain.")], seq: ["gggg"],
                          removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "gggg", guess: true)],
                          guessed: ["gggg"])
        let whole = [mint, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Rain fell."), pasted]
        let state = Deriver.deriveWithSequenceFallback(ops: whole)
        XCTAssertEqual(state.homes.home(of: "qqqq"), "gggg", "premise: the guessed home")
        XCTAssertEqual(state.homes.cause(of: "qqqq"), .guessed)
        let refused = accept(whole, suggestionAt: 2)
        XCTAssertEqual(refused.target, "gggg")
        XCTAssertEqual(refused.plan, .reshaped(.guessed), "nothing written")
        XCTAssertEqual(state.paragraphs["gggg"], "Rain came. Rain.", "G keeps its own words")
        // A span found twice in G: refused; once: spliced there alone.
        let rain = SpanAnchor(quote: "Rain", prefix: "", suffix: ".", posHint: 0)
        let twice = [mint, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Snow", span: rain), pasted]
        XCTAssertEqual(accept(twice, suggestionAt: 2).plan, .reshaped(.guessed))
        let dot = SpanAnchor(quote: "came", prefix: "Rain ", suffix: ".", posHint: 5)
        let once = [mint, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "fell", span: dot), pasted]
        XCTAssertEqual(accept(once, suggestionAt: 2).plan, .splice(next: "Rain fell. Rain."))

        // (2) `into` a paragraph the guessing line minted (M): the desktop's
        // rewrite of X is not overwritten either.
        let rewrite = line(3, changes: [("mmmm", nil, "Rain fell hard.")], seq: ["gggg", "mmmm"],
                           removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "mmmm", guess: true)],
                           created: ["mmmm"], guessed: ["mmmm"])
        let minted = [mint, note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Rain fell."), rewrite]
        let mintedState = Deriver.deriveWithSequenceFallback(ops: minted)
        XCTAssertEqual(mintedState.homes.home(of: "qqqq"), "mmmm", "premise: the guessed home")
        XCTAssertEqual(accept(minted, suggestionAt: 2).plan, .reshaped(.guessed), "nothing written")
        XCTAssertEqual(mintedState.paragraphs["mmmm"], "Rain fell hard.", "M keeps the desktop's words")
    }

    func test_anAcceptOverARemintAliasIsUnchanged() {
        // A re-mint alias is the same paragraph: no refusal.
        let reMint = line(3, .bootstrap, device: "mac-b",
                          changes: [("pppw", nil, "It was late."), ("qqqw", nil, "Rain."), ("rrrw", nil, "Morning came.")],
                          seq: ["pppw", "qqqw", "rrrw"], created: ["pppw", "qqqw", "rrrw"])
        let ops = [mint(), note(2, .claudeSuggestion, on: "qqqw", captured: "Rain.", next: "Rain fell."), reMint]
        let got = accept(ops, suggestionAt: 2)
        XCTAssertEqual(got.target, "qqqq")
        XCTAssertEqual(got.plan, .splice(next: "Rain fell."))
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

    func test_aSpanNoteFindsItsHalfAfterTheFirstHalfIsJoined() throws {
        // "Rain fell. The dog barked." with a note on "The dog barked"; the laptop
        // splits it, then joins the first half "Rain fell." into "It was
        // late.". The note's words are in the half, not in the survivor.
        let mint = line(1, .bootstrap, changes: [("oooo", nil, "It was late."), ("pppp", nil, "Rain fell. The dog barked.")],
                        seq: ["oooo", "pppp"], created: ["oooo", "pppp"])
        let snow = SpanAnchor(quote: "The dog barked", prefix: "Rain fell. ", suffix: ".", posHint: 11)
        let split = line(3, changes: [("pppp", "Rain fell. The dog barked.", "Rain fell."), ("ssss", nil, "The dog barked.")],
                         seq: ["oooo", "pppp", "ssss"], created: ["ssss"],
                         splits: [Op.SplitRecord(from: "pppp", into: "ssss")])
        let joinUp = line(4, changes: [("oooo", "It was late.", "It was late. Rain fell.")], seq: ["oooo", "ssss"],
                          removed: [Op.Removal(paragraphId: "pppp", witness: u(3), into: "oooo")])
        let byId = notes([mint, note(2, on: "pppp", captured: "Rain fell. The dog barked.", span: snow), split, joinUp])
        let n = try XCTUnwrap(byId[u(2)])
        XCTAssertEqual(n.paragraphId, "ssss", "on the half that holds its words")
        XCTAssertEqual(n.staleReason, .split)
        XCTAssertEqual(n.resolvedSpanRange, 0..<14)
    }

    func test_aSpanNoteFollowsItsHalfIntoTheParagraphItWasJoinedInto() throws {
        // The half "Rain fell." is joined into "Morning came.": the note
        // follows its words there, stale for the join.
        let mint = line(1, .bootstrap, changes: [("pppp", nil, "It was late. Rain fell."), ("tttt", nil, "Morning came.")],
                        seq: ["pppp", "tttt"], created: ["pppp", "tttt"])
        let split = line(3, changes: [("pppp", "It was late. Rain fell.", "It was late."), ("ssss", nil, "Rain fell.")],
                         seq: ["pppp", "ssss", "tttt"], created: ["ssss"],
                         splits: [Op.SplitRecord(from: "pppp", into: "ssss")])
        let joinDown = line(4, changes: [("tttt", "Morning came.", "Rain fell. Morning came.")], seq: ["pppp", "tttt"],
                            removed: [Op.Removal(paragraphId: "ssss", witness: u(3), into: "tttt")])
        let byId = notes([mint, note(2, on: "pppp", captured: "It was late. Rain fell.", span: rainSpan), split, joinDown])
        let n = try XCTUnwrap(byId[u(2)])
        XCTAssertEqual(n.paragraphId, "tttt")
        XCTAssertEqual(n.staleReason, .joined)
        XCTAssertEqual(n.resolvedSpanRange, 0..<9)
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

    // MARK: - Where a Revert writes (#173 R3)

    /// The accept of the suggestion at line 2 ("Rain." → "Rain fell." on
    /// "Rain."), as both apps write it, at line `n`.
    private func acceptRain(_ n: Int) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: "mac-a", session: "s", kind: .claudeAccept,
           changes: [Op.ParagraphChange(paragraphId: "qqqq", prior: "Rain.", next: "Rain fell.")],
           provenance: Op.Provenance(sourceAnnotationId: u(2)))
    }

    private func accepted() -> [Op] {
        [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Rain fell."), acceptRain(3)]
    }

    private func revertTarget(_ ops: [Op]) -> SuggestionSplice.RevertTarget {
        SuggestionSplice.revertTarget(of: acceptRain(3), in: Deriver.deriveWithSequenceFallback(ops: ops), ops: ops)
    }

    private func drifted(_ ops: [Op]) -> Bool {
        SuggestionSplice.acceptedTextDrifted(
            annotationId: u(2), ops: ops, in: Deriver.deriveWithSequenceFallback(ops: ops))
    }

    /// **One answer to where a Revert writes, for both apps**: the accepted
    /// paragraph where it stands; refused, with its reason, where it was
    /// joined into another, split, or guessed away since the accept; `.gone`
    /// (M5-AN-030: told) where it was deleted.
    func test_aRevertsTargetIsItsParagraph_refusedWhereReshapedSinceTheAccept_goneWhereDeleted() {
        XCTAssertEqual(revertTarget(accepted()), .paragraph(id: "qqqq", text: "Rain fell."), "plain")

        let joined = line(4, changes: [("pppp", "It was late.", "It was late. Rain fell.")], seq: ["pppp", "rrrr"],
                          removed: [Op.Removal(paragraphId: "qqqq", witness: u(3), into: "pppp")])
        XCTAssertEqual(Deriver.derive(ops: accepted() + [joined]).homes.home(of: "qqqq"), "pppp", "premise: joined")
        XCTAssertEqual(revertTarget(accepted() + [joined]), .reshaped(.joined),
                       "the survivor holds \"It was late.\" too: setting it to \"Rain.\" would take it out")

        let split = line(4, changes: [("qqqq", "Rain fell.", "Rain"), ("ssss", nil, "fell.")],
                         seq: ["pppp", "qqqq", "ssss", "rrrr"], created: ["ssss"],
                         splits: [Op.SplitRecord(from: "qqqq", into: "ssss")])
        XCTAssertEqual(revertTarget(accepted() + [split]), .reshaped(.split),
                       "\"Rain.\" over the first half would leave \"fell.\" standing beside it")

        let guessed = line(4, changes: [("ssss", nil, "Rain fell hard.")], seq: ["pppp", "ssss", "rrrr"],
                           removed: [Op.Removal(paragraphId: "qqqq", witness: u(3), into: "ssss", guess: true)],
                           created: ["ssss"], guessed: ["ssss"])
        XCTAssertEqual(revertTarget(accepted() + [guessed]), .reshaped(.guessed))

        let deleted = line(4, seq: ["pppp", "rrrr"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(3))])
        XCTAssertEqual(revertTarget(accepted() + [deleted]), .gone, "deleted: nothing to write into")

        // A split BEFORE the accept is the paragraph the accept wrote into:
        // reverted as any other.
        let early = [mint(), note(2, .claudeSuggestion, on: "qqqq", captured: "Rain.", next: "Rain fell."),
                     line(3, changes: [("qqqq", "Rain.", "Rain."), ("ssss", nil, "Later.")],
                          seq: ["pppp", "qqqq", "ssss", "rrrr"], created: ["ssss"],
                          splits: [Op.SplitRecord(from: "qqqq", into: "ssss")])]
        let acceptAfter = Op(opId: u(5), docId: "d_test", at: Date(timeIntervalSince1970: 5), device: "mac-a",
                             session: "s", kind: .claudeAccept,
                             changes: [Op.ParagraphChange(paragraphId: "qqqq", prior: "Rain.", next: "Rain fell.")],
                             provenance: Op.Provenance(sourceAnnotationId: u(2)))
        XCTAssertEqual(SuggestionSplice.revertTarget(
            of: acceptAfter, in: Deriver.deriveWithSequenceFallback(ops: early + [acceptAfter]), ops: early + [acceptAfter]),
                       .paragraph(id: "qqqq", text: "Rain fell."), "a split older than the accept is no reshaping")

        XCTAssertEqual(SuggestionSplice.revertRefusedSentence(.joined),
                       "This change can't be reverted because its paragraph has been joined with another since.")
    }

    /// **A paragraph that absorbed another since the accept is refused**
    /// (review I1): "Morning came." joined up into the accepted paragraph
    /// (Backspace at its start) is the survivor's now; setting the survivor
    /// back to "Rain." would take those words off the page, and the revert's
    /// ⌘Z (a re-accept) would not bring them back. A join older than the
    /// accept is part of what the accept wrote over; a join undone since
    /// (the absorbed paragraph `restored`) holds no longer.
    func test_aRevertIsRefusedWhereItsParagraphAbsorbedAnotherSinceTheAccept() {
        let joinMorning = line(4, changes: [("qqqq", "Rain fell.", "Rain fell. Morning came.")], seq: ["pppp", "qqqq"],
                               removed: [Op.Removal(paragraphId: "rrrr", witness: u(1), into: "qqqq")])
        let absorbed = accepted() + [joinMorning]
        XCTAssertEqual(Deriver.derive(ops: absorbed).homes.home(of: "rrrr"), "qqqq", "premise: rrrr joined into qqqq")
        XCTAssertNil(Deriver.derive(ops: absorbed).homes.cause(of: "qqqq"), "premise: qqqq is the survivor")
        XCTAssertEqual(revertTarget(absorbed), .reshaped(.joined),
                       "\"Rain.\" over \"Rain fell. Morning came.\" would take \"Morning came.\" off the page")
        XCTAssertFalse(drifted(absorbed), "refused at the press: nothing to confirm")

        let returned = line(5, changes: [("qqqq", "Rain fell. Morning came.", "Rain fell."),
                                         ("rrrr", "Morning came.", "Morning came.")],
                            seq: ["pppp", "qqqq", "rrrr"], restored: ["rrrr"])
        XCTAssertEqual(Deriver.derive(ops: absorbed + [returned]).homes.home(of: "rrrr"), "rrrr",
                       "premise: the join was undone")
        XCTAssertEqual(revertTarget(absorbed + [returned]), .paragraph(id: "qqqq", text: "Rain fell."),
                       "absorbed, then given back: the paragraph is its own again")

        let earlier = [mint(),
                       line(2, changes: [("qqqq", "Rain.", "Rain. Morning came.")], seq: ["pppp", "qqqq"],
                            removed: [Op.Removal(paragraphId: "rrrr", witness: u(1), into: "qqqq")]),
                       note(3, .claudeSuggestion, on: "qqqq", captured: "Rain. Morning came.",
                            next: "Rain fell. Morning came.")]
        let acceptAfter = Op(opId: u(4), docId: "d_test", at: Date(timeIntervalSince1970: 4), device: "mac-a",
                             session: "s", kind: .claudeAccept,
                             changes: [Op.ParagraphChange(paragraphId: "qqqq", prior: "Rain. Morning came.",
                                                          next: "Rain fell. Morning came.")],
                             provenance: Op.Provenance(sourceAnnotationId: u(3)))
        XCTAssertEqual(SuggestionSplice.revertTarget(
            of: acceptAfter, in: Deriver.deriveWithSequenceFallback(ops: earlier + [acceptAfter]), ops: earlier + [acceptAfter]),
                       .paragraph(id: "qqqq", text: "Rain fell. Morning came."),
                       "absorbed before the accept: the accept's prior holds those words")
    }

    /// **A split whose half has left the page refuses no revert** (review
    /// I2): the half restored away (a return to a moment before the split)
    /// or deleted leaves no words of the paragraph standing beside it, so
    /// the revert writes as it did before the split; a half still standing
    /// is refused, as before; Return then Backspace (the half joined back)
    /// is the paragraph whole, not a paragraph that absorbed another.
    func test_aSplitWhoseHalfHasLeftThePageRefusesNoRevert() {
        let split = line(4, changes: [("qqqq", "Rain fell.", "Rain"), ("ssss", nil, "fell.")],
                         seq: ["pppp", "qqqq", "ssss", "rrrr"], created: ["ssss"],
                         splits: [Op.SplitRecord(from: "qqqq", into: "ssss")])
        XCTAssertEqual(revertTarget(accepted() + [split]), .reshaped(.split), "control: the half stands")

        let restoredWhole = line(5, changes: [("qqqq", "Rain", "Rain fell.")], seq: ["pppp", "qqqq", "rrrr"],
                                 removed: [Op.Removal(paragraphId: "ssss", witness: u(4))])
        XCTAssertTrue(Deriver.derive(ops: accepted() + [split, restoredWhole]).homes.wasSplit("qqqq", after: u(3)),
                      "premise: the split is still on record")
        XCTAssertEqual(revertTarget(accepted() + [split, restoredWhole]), .paragraph(id: "qqqq", text: "Rain fell."),
                       "restored to before the split: whole again")

        let halfDeleted = line(5, seq: ["pppp", "qqqq", "rrrr"], removed: [Op.Removal(paragraphId: "ssss", witness: u(4))])
        XCTAssertEqual(revertTarget(accepted() + [split, halfDeleted]), .paragraph(id: "qqqq", text: "Rain"),
                       "the half deleted: reverted as before the branch, under the drift confirm")
        XCTAssertTrue(drifted(accepted() + [split, halfDeleted]))

        let joinedBack = line(5, changes: [("qqqq", "Rain", "Rain fell.")], seq: ["pppp", "qqqq", "rrrr"],
                              removed: [Op.Removal(paragraphId: "ssss", witness: u(4), into: "qqqq")])
        XCTAssertEqual(revertTarget(accepted() + [split, joinedBack]), .paragraph(id: "qqqq", text: "Rain fell."),
                       "Return then Backspace: whole, and no paragraph absorbed")
    }

    /// The drift confirm asks the same target: drifted only where the
    /// target's words are not the accept's `next`; never over a refused or
    /// gone target, whose press refuses on its own.
    func test_theDriftConfirmAsksTheRevertsTarget() {
        XCTAssertFalse(drifted(accepted()), "as accepted")
        let typed = line(4, changes: [("qqqq", "Rain fell.", "Rain fell hard.")])
        XCTAssertTrue(drifted(accepted() + [typed]), "typed over since")
        let joined = line(4, changes: [("pppp", "It was late.", "It was late. Rain fell.")], seq: ["pppp", "rrrr"],
                          removed: [Op.Removal(paragraphId: "qqqq", witness: u(3), into: "pppp")])
        XCTAssertFalse(drifted(accepted() + [joined]), "joined: refused at the press, nothing to confirm")
        let deleted = line(4, seq: ["pppp", "rrrr"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(3))])
        XCTAssertFalse(drifted(accepted() + [deleted]))
    }
}
