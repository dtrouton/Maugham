import XCTest
@testable import MaughamCore

final class SuggestionSpliceTests: XCTestCase {

    private func span(_ quote: String, in text: String) -> SpanAnchor {
        let chars = Array(text)
        let lo = String(chars).range(of: quote).map {
            text.distance(from: text.startIndex, to: $0.lowerBound)
        } ?? 0
        return SpanAnchorResolver.capture(in: text, range: lo..<(lo + quote.count))
    }

    /// Sub-paragraph span suggestion: only the span is replaced.
    func test_apply_spliceReplacesOnlyTheSpan() {
        let para = "She was very angry."
        let s = span("very angry", in: para)
        XCTAssertEqual(
            SuggestionSplice.attempt(suggestion: "furious", span: s, to: para),
            .applied("She was furious."))
    }

    /// A one-word span change in a long paragraph leaves the rest intact (the
    /// case that motivated splicing at accept rather than storing the whole
    /// paragraph as the suggestion).
    func test_apply_longParagraph_onlySpanChanges() {
        let para = "The quick brown fox jumped over the lazy sleeping dog by the river."
        let s = span("lazy sleeping", in: para)
        XCTAssertEqual(
            SuggestionSplice.attempt(suggestion: "alert", span: s, to: para),
            .applied("The quick brown fox jumped over the alert dog by the river."))
    }

    /// **A splice writes only where the quoted words stand** (#169, RULING-5).
    /// "key" → "latch" on "Mara keeps the brass key."; the writer changes
    /// "key" to "map". The lenient resolver's near-match is "ke" in "keeps"
    /// (a window one letter short scores a full overlap), and the accept
    /// wrote "Mara latcheps the brass map."
    func test_attempt_neverSplicesIntoANearMatch() {
        let original = "Mara keeps the brass key."
        let edited = "Mara keeps the brass map."
        let s = span("key", in: original)
        XCTAssertNotNil(SpanAnchorResolver.resolve(anchor: s, in: edited),
                        "premise: the lenient resolver still places the note")
        XCTAssertNil(SpanAnchorResolver.resolveExact(anchor: s, in: edited))
        XCTAssertEqual(SuggestionSplice.attempt(suggestion: "latch", span: s, to: edited),
                       .anchorLost)
        XCTAssertEqual(
            SuggestionSplice.planAccept(
                annotationId: "01NOTE", paragraphId: "p1", suggestion: "latch", span: s,
                paragraph: edited, ops: [], amendments: .honourEverything),
            .anchorLost)
    }

    /// Control: the quoted words respaced or re-quoted are still the quoted
    /// words (the resolver's exact tier reads them normalized), and an edit
    /// elsewhere in the paragraph does not stop the accept.
    func test_attempt_stillSplicesTheQuotedWordsAfterAnEditElsewhere() {
        let original = "Mara keeps the brass key."
        let edited = "Mara still keeps the brass  key."
        let s = span("brass key", in: original)
        XCTAssertEqual(SuggestionSplice.attempt(suggestion: "iron latch", span: s, to: edited),
                       .applied("Mara still keeps the iron latch."))
    }

    /// Paragraph-level suggestion (no span): the bare text is the whole paragraph.
    func test_apply_noSpan_replacesWholeParagraph() {
        XCTAssertEqual(
            SuggestionSplice.attempt(suggestion: "Her jaw clenched.", span: nil,
                                   to: "She was angry."),
            .applied("Her jaw clenched."))
    }

    /// Lost anchor (quote not present): REFUSED (RULING-5, 2026-08-09). The
    /// old whole-paragraph fallback was the M5-AN-049 data-loss path.
    func test_attempt_unresolvableSpan_isRefused() {
        let s = SpanAnchor(quote: "not here", prefix: "", suffix: "", posHint: 0)
        XCTAssertEqual(
            SuggestionSplice.attempt(suggestion: "x", span: s, to: "abc def"),
            .anchorLost)
    }

    /// Provenance round-trip: a span-bearing provenance reconstructs its anchor;
    /// an empty/absent quote yields nil (paragraph-level).
    func test_spanAnchor_fromProvenance() {
        let prov = Op.Provenance(
            sessionId: "s",
            spanQuote: "very angry", spanPrefix: "She was ",
            spanSuffix: ".", spanPosHint: 8)
        let anchor = SuggestionSplice.spanAnchor(from: prov)
        XCTAssertEqual(anchor?.quote, "very angry")
        XCTAssertEqual(anchor?.prefix, "She was ")
        XCTAssertEqual(anchor?.posHint, 8)

        XCTAssertNil(SuggestionSplice.spanAnchor(from: nil))
        let noQuote = Op.Provenance(sessionId: "s")
        XCTAssertNil(SuggestionSplice.spanAnchor(from: noQuote))
    }

    // MARK: - planAccept / newestAppliedAccept (R-B, hardening 11-11 Task 5)

    private func line(_ opId: String, _ kind: OpKind, prior: String? = nil, next: String? = nil) -> Op {
        Op(opId: opId, docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 0),
           device: "mac", session: "s", kind: kind,
           changes: next.map { [Op.ParagraphChange(paragraphId: "k7m3", prior: prior, next: $0)] } ?? [],
           provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: "01NOTE"))
    }

    func test_planAccept_splicesWhenNothingIsApplied() {
        XCTAssertEqual(
            SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3", suggestion: "B.", span: nil,
                                        paragraph: "A.", ops: [],
                                        amendments: .honourEverything),
            .splice(next: "B."))
    }

    /// The race: accepted, archived on another device, reopened. The splice is
    /// in the text, so a second accept is status-only — even for a span whose
    /// quote the splice replaced (it would otherwise refuse as anchor lost).
    func test_planAccept_isStatusOnlyWhileTheNotesSpliceIsInPlace() {
        let para = "The night was very dark and cold."
        let s = span("very dark", in: para)
        let applied = "The night was pitch black and cold."
        let ops = [
            line("01A", .claudeAccept, prior: para, next: applied),
            line("01B", .claudeArchive),
            line("01C", .annotationReopen),
        ]
        XCTAssertEqual(SuggestionSplice.attempt(suggestion: "pitch black", span: s, to: applied),
                       .anchorLost, "premise: the quote is gone")
        XCTAssertEqual(
            SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3", suggestion: "pitch black",
                                        span: s, paragraph: applied, ops: ops,
                                        amendments: .honourEverything),
            .statusOnly)
    }

    /// Not in place: the newest text-carrying line is a revert or an old
    /// RULING-33 repair line, or the writer has typed over the accept's text.
    func test_planAccept_splicesOrRefusesOnceTheSpliceIsNoLongerInPlace() {
        let reverted = [line("01A", .claudeAccept, prior: "A.", next: "B."),
                        line("01B", .claudeAcceptRevert, prior: "B.", next: "A.")]
        XCTAssertEqual(SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3", suggestion: "B.",
                                                   span: nil, paragraph: "A.", ops: reverted,
                                        amendments: .honourEverything),
                       .splice(next: "B."))
        let repaired = [line("01A", .claudeAccept, prior: "A.", next: "B."),
                        line("01B", .claudeReject, prior: "B.", next: "A.")]
        XCTAssertEqual(SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3", suggestion: "B.",
                                                   span: nil, paragraph: "A.", ops: repaired,
                                        amendments: .honourEverything),
                       .splice(next: "B."))
        let para = "The night was very dark and cold."
        let s = span("very dark", in: para)
        let accepted = [line("01A", .claudeAccept, prior: para,
                             next: "The night was pitch black and cold.")]
        XCTAssertEqual(SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3", suggestion: "pitch black",
                                                   span: s, paragraph: "Rain fell.", ops: accepted,
                                        amendments: .honourEverything),
                       .changedSinceApplied, "the writer rewrote a live splice away: refused, never re-resolved")
        let takenOut = accepted + [line("01B", .claudeAcceptRevert,
                                        prior: "The night was pitch black and cold.", next: para)]
        XCTAssertEqual(SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3", suggestion: "pitch black",
                                                   span: s, paragraph: "Rain fell.", ops: takenOut,
                                        amendments: .honourEverything),
                       .anchorLost, "reverted, then rewritten: RULING-5's refusal stands")
    }

    func test_planAccept_isStatusOnlyWhenTheParagraphAlreadyReadsAsTheSuggestion() {
        XCTAssertEqual(
            SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3", suggestion: "B.", span: nil,
                                        paragraph: "B.", ops: [],
                                        amendments: .honourEverything),
            .statusOnly)
    }

    /// A status-only accept moved no text: Revert reads the newest accept that did.
    func test_newestAppliedAccept_skipsStatusOnlyAccepts_andOtherNotes() {
        let ops = [
            line("01A", .claudeAccept, prior: "A.", next: "B."),
            line("01B", .claudeArchive),
            line("01C", .claudeAccept),
            Op(opId: "01D", docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 0),
               device: "mac", session: "s", kind: .claudeAccept,
               changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: "x", next: "y")],
               provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: "01OTHER")),
        ]
        XCTAssertEqual(SuggestionSplice.newestAppliedAccept(annotationId: "01NOTE", in: ops)?.opId, "01A")
        XCTAssertNil(SuggestionSplice.newestAppliedAccept(annotationId: "01NOTE", in: [line("01C", .claudeAccept)]))

        // Every note's at once (the Mac's row list) is each note's own answer.
        let later = line("01E", .claudeAccept, prior: "B.", next: "C.")
        let all = SuggestionSplice.newestAppliedAccepts(in: [later] + ops)
        XCTAssertEqual(all.mapValues(\.opId), ["01NOTE": "01E", "01OTHER": "01D"])
        for id in ["01NOTE", "01OTHER"] {
            XCTAssertEqual(all[id], SuggestionSplice.newestAppliedAccept(annotationId: id, in: [later] + ops))
        }
    }

    // MARK: - Fix round 1: never spliced twice; Revert of a hand-typed accept

    /// A restore op (not a lifecycle op) put the splice back after a Revert:
    /// the newest lifecycle line is the Revert, but the newest accept that
    /// carried text has the live paragraph as its `next`.
    func test_planAccept_readsTheNewestAppliedAcceptToo() {
        let para = "The night was very dark and cold."
        let s = span("very dark", in: para)
        let applied = "The night was pitch black and cold."
        let ops = [
            line("01A", .claudeAccept, prior: para, next: applied),
            line("01B", .claudeAcceptRevert, prior: applied, next: para),
            line("01C", .claudeAccept),
            line("01D", .claudeArchive),
            line("01E", .annotationReopen),
        ]
        XCTAssertEqual(
            SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3",
                                        suggestion: "pitch black", span: s,
                                        paragraph: applied, ops: ops,
                                        amendments: .honourEverything),
            .statusOnly)
    }

    /// The accept's change names ANOTHER paragraph: not this note's splice.
    func test_isAppliedInPlace_checksTheParagraphId() {
        let ops = [line("01A", .claudeAccept, prior: "A.", next: "B.")]
        XCTAssertTrue(SuggestionSplice.isAppliedInPlace(
            annotationId: "01NOTE", paragraphId: "k7m3", paragraph: "B.", ops: ops))
        XCTAssertFalse(SuggestionSplice.isAppliedInPlace(
            annotationId: "01NOTE", paragraphId: "q2w8", paragraph: "B.", ops: ops))
    }

    /// The span-level reading: the writer edited elsewhere in the paragraph,
    /// so it is no longer the accept's text, but "very dark" still stands
    /// where "dark" resolves — never "very very dark".
    func test_planAccept_isStatusOnlyWhereTheReplacementAlreadyStandsAtTheSpan() {
        let original = "The night was dark and cold."
        let s = span("dark", in: original)
        let edited = "The night was very dark and bitter cold."
        let ops = [line("01A", .claudeAccept, prior: original,
                        next: "The night was very dark and cold.")]
        XCTAssertEqual(SuggestionSplice.attempt(suggestion: "very dark", span: s, to: edited),
                       .applied("The night was very very dark and bitter cold."),
                       "premise: a plain splice would apply it twice")
        XCTAssertTrue(SuggestionSplice.spanAlreadyApplied(suggestion: "very dark", span: s,
                                                          paragraph: edited))
        XCTAssertEqual(
            SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3",
                                        suggestion: "very dark", span: s,
                                        paragraph: edited, ops: ops,
                                        amendments: .honourEverything),
            .statusOnly)
    }

    /// The negative: the replacement standing ELSEWHERE in the paragraph is
    /// not the suggestion applied.
    func test_spanAlreadyApplied_doesNotFireForTheReplacementElsewhere() {
        let para = "It was dark, very dark."
        let first = SpanAnchorResolver.capture(in: para, range: 7..<11)
        XCTAssertEqual(first.quote, "dark", "premise")
        XCTAssertFalse(SuggestionSplice.spanAlreadyApplied(suggestion: "very dark", span: first,
                                                           paragraph: para))
        XCTAssertEqual(
            SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3",
                                        suggestion: "very dark", span: first,
                                        paragraph: para, ops: [],
                                        amendments: .honourEverything),
            .splice(next: "It was very dark, very dark."))
        // A replacement that does not contain its quote is never found here.
        XCTAssertFalse(SuggestionSplice.spanAlreadyApplied(
            suggestion: "pitch black", span: span("very dark", in: "was very dark and"),
            paragraph: "was very dark and"))
    }

    func test_revertPlan_restoresTheNewestAppliedAccept_orReopensOnly() {
        let ops = [line("01A", .claudeAccept, prior: "A.", next: "B."), line("01C", .claudeAccept)]
        XCTAssertEqual(SuggestionSplice.revertPlan(annotationId: "01NOTE", in: ops),
                       .restore(accept: ops[0]))
        XCTAssertEqual(SuggestionSplice.revertPlan(annotationId: "01NOTE", in: [line("01C", .claudeAccept)]),
                       .reopenOnly)
    }

    func test_newestAccept_isByOpIdWhateverTheOrderOfTheLog() {
        let ops = [line("01C", .claudeAccept), line("01A", .claudeAccept, prior: "A.", next: "B.")]
        XCTAssertEqual(SuggestionSplice.newestAccept(annotationId: "01NOTE", in: ops)?.opId, "01C")
    }

    // MARK: - Fix round 2: the span reading is gated on the note's own history

    /// A brand-new note whose surroundings already read as the replacement:
    /// "dark" → "very dark" on the SECOND "dark" of "It was dark, very dark."
    /// asks for "…dark, very very dark." and gets it.
    func test_planAccept_aNeverAcceptedNote_splicesAsWritten_whateverItsSurroundings() {
        let para = "It was dark, very dark."
        let second = SpanAnchorResolver.capture(in: para, range: 18..<22)
        XCTAssertEqual(second.quote, "dark", "premise")
        XCTAssertTrue(SuggestionSplice.spanAlreadyApplied(suggestion: "very dark", span: second,
                                                          paragraph: para),
                      "premise: the span reading alone would fire")
        XCTAssertEqual(
            SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3",
                                        suggestion: "very dark", span: second,
                                        paragraph: para, ops: [],
                                        amendments: .honourEverything),
            .splice(next: "It was dark, very very dark."))
    }

    private func live(_ ops: [Op], _ amendments: AnnotationAmendments = .honourEverything) -> Bool {
        SuggestionSplice.spliceLive(annotationId: "01NOTE", ops: ops, amendments: amendments)
    }

    private func stamped(_ opId: String, _ kind: OpKind, source: SynthesisSource? = nil,
                         checkpoint: String? = nil) -> Op {
        Op(opId: opId, docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 0),
           device: "mac", session: "s", kind: kind, changes: [],
           provenance: Op.Provenance(sessionId: "s", sourceCheckpoint: checkpoint,
                                     synthesisSource: source, sourceAnnotationId: "01NOTE"))
    }

    func test_spliceLive_followsTheNotesOwnHistory() {
        XCTAssertFalse(live([]), "never accepted")
        let accept = line("01A", .claudeAccept, prior: "A.", next: "B.")
        XCTAssertTrue(live([accept]))
        let revert = line("01B", .claudeAcceptRevert, prior: "B.", next: "A.")
        XCTAssertFalse(live([accept, revert]), "taken out by Revert")
        let repair = line("01B", .claudeReject, prior: "B.", next: "A.")
        XCTAssertFalse(live([accept, repair]), "taken out by an old RULING-33 repair line")
        XCTAssertTrue(live([accept, revert, line("01C", .claudeAccept)]),
                      "a travel's status-only re-accept after the Revert")
        XCTAssertTrue(live([accept, line("01B", .claudeAcceptRevert)]),
                      "the writer's own status-only Revert (hand-typed) takes no text out")
        XCTAssertFalse(live([line("01B", .claudeArchive)]), "no accept at all")
        XCTAssertTrue(live([accept, line("01B", .claudeArchive), line("01C", .annotationReopen)]),
                      "a peer's archive and the pane's Reopen: the race")
        XCTAssertTrue(live([accept, line("01B", .annotationStet), line("01C", .claudeReject)]),
                      "a peer's stet or status-only reject")
    }

    /// Fix round 3: Maugham's own travel takes the text out with a restore op
    /// and writes STATUS-ONLY lines, told by their stamps.
    func test_spliceLive_aTravelsStatusOnlyLinesCloseIt() {
        let accept = line("01A", .claudeAccept, prior: "A.", next: "B.")
        XCTAssertFalse(live([accept, stamped("01B", .claudeAcceptRevert, source: .rewind)]),
                       "a rewind's step-8 revert")
        XCTAssertFalse(live([accept, stamped("01B", .claudeArchive, source: .rewind),
                             stamped("01C", .annotationReopen, source: .rewind)]),
                       "step 8's archive, then the return journey's reopen")
        XCTAssertFalse(live([accept, stamped("01B", .claudeAcceptRevert, source: .undoRewind)]),
                       "an undo-rewind's line")
        XCTAssertFalse(live([accept, stamped("01B", .claudeAcceptRevert, checkpoint: "ckpt")]),
                       "a checkpoint revert's line")
        XCTAssertTrue(live([accept, stamped("01B", .claudeAcceptRevert, source: .rewind),
                            stamped("01C", .claudeAccept, source: .rewind)]),
                      "a later travel that returns it (RULING-26) opens it again")
        XCTAssertTrue(SuggestionSplice.isTravelStatusLine(stamped("01B", .annotationReopen, source: .rewind)))
        XCTAssertFalse(SuggestionSplice.isTravelStatusLine(line("01B", .annotationReopen)),
                       "the writer's own Reopen carries no stamp")
        XCTAssertFalse(SuggestionSplice.isTravelStatusLine(
            line("01B", .claudeAcceptRevert, prior: "B.", next: "A.")), "text-carrying")
    }

    /// Fix round 4: a travel-written ARCHIVE is neutral. It means the
    /// paragraph is gone; what the gate says when the paragraph comes back is
    /// decided by the line that brings the note back.
    func test_spliceLive_aTravelsArchiveIsNeutral() {
        let accept = line("01A", .claudeAccept, prior: "A.", next: "B.")
        for (name, archive) in [
            ("rewind", stamped("01B", .claudeArchive, source: .rewind)),
            ("undo-rewind", stamped("01B", .claudeArchive, source: .undoRewind)),
            ("checkpoint", stamped("01B", .claudeArchive, checkpoint: "ckpt")),
        ] {
            XCTAssertTrue(live([accept, archive]), "\(name): the archive alone leaves it live")
            XCTAssertFalse(live([accept, archive, stamped("01C", .annotationReopen, source: .rewind)]),
                           "\(name): the return journey's travel reopen closes it")
            XCTAssertFalse(live([accept, archive, stamped("01C", .claudeAcceptRevert, source: .rewind)]),
                           "\(name): a travel's status-only revert closes it")
            XCTAssertTrue(live([accept, archive, line("01C", .annotationReopen)]),
                          "\(name): an unstamped reopen (the rewind's ⌘Z, the pane) leaves it live")
            XCTAssertTrue(live([accept, archive, stamped("01C", .claudeAccept, source: .undoRewind)]),
                          "\(name): the rewind's ⌘Z returning it accepted")
            XCTAssertFalse(live([archive]), "\(name): never accepted, never live")
            XCTAssertFalse(live([accept, line("01A5", .claudeAcceptRevert, prior: "B.", next: "A."), archive,
                                 line("01C", .annotationReopen)]),
                           "\(name): a note not live before the archive is not live after it")
        }
    }

    /// The gate reads honoured lifecycle lines only: a reopen the deriver
    /// does not honour never happened as far as the fold goes.
    func test_spliceLive_readsHonouredLinesOnly() {
        let accept = line("01A", .claudeAccept, prior: "A.", next: "B.")
        let travelReopen = stamped("01C", .annotationReopen, source: .rewind)
        let ops = [accept, travelReopen]
        XCTAssertFalse(live(ops), "honoured, the travel reopen closes it")
        let refuseReopens = AnnotationAmendments(honours: { _, _ in true }, disposing: { _ in false })
        XCTAssertFalse(AnnotationDeriver.isHonouredLifecycleOp(travelReopen, amendments: refuseReopens),
                       "premise: the deriver sets that reopen aside")
        XCTAssertTrue(live(ops, refuseReopens), "unhonoured, it is not read")
    }

    /// Accepted then Reverted: the splice is out, so the span reading is off
    /// and Accept splices again.
    func test_planAccept_afterARevert_splicesAgain() {
        let para = "It was dark, very dark."
        let second = SpanAnchorResolver.capture(in: para, range: 18..<22)
        let ops = [line("01A", .claudeAccept, prior: para, next: "It was dark, very very dark."),
                   line("01B", .claudeAcceptRevert, prior: "It was dark, very very dark.", next: para)]
        XCTAssertEqual(
            SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3",
                                        suggestion: "very dark", span: second,
                                        paragraph: para, ops: ops,
                                        amendments: .honourEverything),
            .splice(next: "It was dark, very very dark."))
    }

    // MARK: - Final review F1: where the text can answer, it does

    private let ordinary = "The night was dark and cold."
    private let ordinaryApplied = "The night was very dark and cold."
    /// The splice is in the paragraph, and the writer has edited elsewhere,
    /// so it is not the accept's own text (`isAppliedInPlace` is false).
    private let ordinaryEdited = "The night was very dark and bitter cold."

    private func plan(_ paragraph: String, _ ops: [Op], span s: SpanAnchor,
                      _ amendments: AnnotationAmendments = .honourEverything) -> SuggestionSplice.AcceptPlan {
        SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3",
                                    suggestion: "very dark", span: s, paragraph: paragraph,
                                    ops: ops, amendments: amendments)
    }

    /// A line that is not a lifecycle line at all: a restore, or a writer's
    /// whole-paragraph edit. The fold never reads one.
    private func textOp(_ opId: String, _ kind: OpKind, prior: String, next: String) -> Op {
        Op(opId: opId, docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 0),
           device: "mac", session: "s", kind: kind,
           changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: prior, next: next)],
           provenance: Op.Provenance(sessionId: "s"))
    }

    func test_textCanAnswer_ordinaryShape_coincidenceShape_andNoTextCarryingAccept() {
        func can(_ ops: [Op], _ s: SpanAnchor, paragraphId: String = "k7m3",
                 _ amendments: AnnotationAmendments = .honourEverything) -> Bool {
            SuggestionSplice.textCanAnswer(annotationId: "01NOTE", paragraphId: paragraphId,
                                           suggestion: "very dark", span: s, in: ops,
                                           amendments: amendments)
        }
        let s = span("dark", in: ordinary)
        let accept = line("01A", .claudeAccept, prior: ordinary, next: ordinaryApplied)
        XCTAssertTrue(can([accept], s), "ordinary: the anchor read 'dark' before the first accept")
        XCTAssertFalse(can([accept], s, paragraphId: "q2w8"), "the accept is for another paragraph")
        XCTAssertFalse(can([], s), "never accepted")
        XCTAssertFalse(can([line("01A", .claudeAccept)], s), "only a status-only accept: no before-text")

        let coincidence = "It was dark, very dark."
        let second = SpanAnchorResolver.capture(in: coincidence, range: 18..<22)
        XCTAssertFalse(can([line("01A", .claudeAccept, prior: coincidence,
                                 next: "It was dark, very very dark.")], second),
                       "coincidence: the anchor already read as the replacement")

        // The OLDEST text-carrying accept is the one asked: a later accept
        // made over an already-applied paragraph does not change the answer.
        let later = line("01C", .claudeAccept, prior: ordinaryApplied,
                         next: "The night was very very dark and cold.")
        XCTAssertTrue(can([later, accept], s), "oldest by opId, whatever the order of the log")
        XCTAssertFalse(can([later], s), "premise: the later accept alone is the coincidence shape")
    }

    /// The reviewer's single-device route: Accept, pane Revert (closes the
    /// fold), archive, a rewind to after the accept (a restore op puts "very
    /// dark" back and writes no lifecycle line), an edit elsewhere in the
    /// paragraph, pane Reopen, Accept.
    func test_planAccept_ordinaryShape_theSevenStepRoute_isStatusOnly() {
        let s = span("dark", in: ordinary)
        let ops = [
            line("01A", .claudeAccept, prior: ordinary, next: ordinaryApplied),
            line("01B", .claudeAcceptRevert, prior: ordinaryApplied, next: ordinary),
            line("01C", .claudeArchive),
            textOp("01D", .checkpointRestore, prior: ordinary, next: ordinaryApplied),
            textOp("01E", .typingBurst, prior: ordinaryApplied, next: ordinaryEdited),
            line("01F", .annotationReopen),
        ]
        XCTAssertFalse(SuggestionSplice.isAppliedInPlace(annotationId: "01NOTE", paragraphId: "k7m3",
                                                         paragraph: ordinaryEdited, ops: ops),
                       "premise: the paragraph is no longer the accept's text")
        XCTAssertFalse(SuggestionSplice.spliceLive(annotationId: "01NOTE", ops: ops,
                                                   amendments: .honourEverything),
                       "premise: the fold says the splice was taken out")
        XCTAssertEqual(SuggestionSplice.attempt(suggestion: "very dark", span: s, to: ordinaryEdited),
                       .applied("The night was very very dark and bitter cold."),
                       "premise: a plain splice would apply it twice")
        XCTAssertEqual(plan(ordinaryEdited, ops, span: s), .statusOnly)
    }

    /// Two devices: the Mac accepts; the phone reverts; before that reaches
    /// the Mac it types elsewhere in the paragraph, and its whole-paragraph
    /// `next` brings the splice back on merge.
    func test_planAccept_ordinaryShape_theTwoDeviceBurst_isStatusOnly() {
        let s = span("dark", in: ordinary)
        let ops = [
            line("01A", .claudeAccept, prior: ordinary, next: ordinaryApplied),
            line("01B", .claudeAcceptRevert, prior: ordinaryApplied, next: ordinary),
            textOp("01C", .typingBurst, prior: ordinaryApplied, next: ordinaryEdited),
        ]
        XCTAssertFalse(SuggestionSplice.spliceLive(annotationId: "01NOTE", ops: ops,
                                                   amendments: .honourEverything), "premise")
        XCTAssertEqual(plan(ordinaryEdited, ops, span: s), .statusOnly)
    }

    /// L3 for an ordinary-shape suggestion: the race, a rewind removing the
    /// paragraph (a travel archive), the return journey (a travel reopen
    /// closes the fold, a restore op returns the text), an edit elsewhere.
    func test_planAccept_ordinaryShape_theL3Route_isStatusOnly() {
        let s = span("dark", in: ordinary)
        let ops = [
            line("01A", .claudeAccept, prior: ordinary, next: ordinaryApplied),
            line("01B", .claudeArchive),
            line("01C", .annotationReopen),
            stamped("01D", .claudeArchive, source: .rewind),
            stamped("01E", .annotationReopen, source: .rewind),
            textOp("01F", .checkpointRestore, prior: "", next: ordinaryApplied),
            textOp("01G", .typingBurst, prior: ordinaryApplied, next: ordinaryEdited),
        ]
        XCTAssertFalse(SuggestionSplice.spliceLive(annotationId: "01NOTE", ops: ops,
                                                   amendments: .honourEverything),
                       "premise: the return journey's reopen closed the fold")
        XCTAssertEqual(plan(ordinaryEdited, ops, span: s), .statusOnly)
    }

    /// The text was taken out: the span reading is false on the original
    /// text, so Accept → Revert → Accept splices again.
    func test_planAccept_ordinaryShape_afterARevert_splicesAgain() {
        let s = span("dark", in: ordinary)
        let ops = [
            line("01A", .claudeAccept, prior: ordinary, next: ordinaryApplied),
            line("01B", .claudeAcceptRevert, prior: ordinaryApplied, next: ordinary),
        ]
        XCTAssertEqual(plan(ordinary, ops, span: s), .splice(next: ordinaryApplied))
        XCTAssertEqual(plan("The night was dark and bitter cold.", ops, span: s),
                       .splice(next: ordinaryEdited), "and after an edit elsewhere")
    }

    /// L2 stays: with no accept in the log there is no before-text to ask,
    /// and nothing in the note's history says a splice is live, so a
    /// replacement the writer typed by hand is spliced as written.
    func test_planAccept_aNeverAcceptedNote_overAHandTypedReplacement_splicesAsWritten() {
        let s = span("dark", in: ordinary)
        XCTAssertEqual(plan(ordinaryEdited, [], span: s),
                       .splice(next: "The night was very very dark and bitter cold."))
        XCTAssertEqual(plan(ordinaryEdited, [line("01B", .claudeArchive), line("01C", .annotationReopen)],
                            span: s),
                       .splice(next: "The night was very very dark and bitter cold."))
    }

    // MARK: - #153 S1: a live splice is never re-resolved (D4)

    /// "dark" → "black" on the FIRST "dark": the replacement does not contain
    /// its quote, so `spanAlreadyApplied` can never fire for it.
    private let twoDarks = "The dark night; the dark sea."
    private let twoDarksApplied = "The black night; the dark sea."

    private func blackPlan(_ paragraph: String, _ ops: [Op]) -> SuggestionSplice.AcceptPlan {
        SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3",
                                    suggestion: "black", span: span("dark", in: twoDarks),
                                    paragraph: paragraph, ops: ops,
                                    amendments: .honourEverything)
    }

    /// Accept (text-carrying) → a peer's archive → the pane's Reopen → an
    /// edit elsewhere in the paragraph, `paragraph` being the edit's result.
    private func raced(to paragraph: String) -> [Op] {
        [line("01A", .claudeAccept, prior: twoDarks, next: twoDarksApplied),
         line("01B", .claudeArchive),
         line("01C", .annotationReopen),
         textOp("01D", .typingBurst, prior: twoDarksApplied, next: paragraph)]
    }

    /// The issue's repro: the anchor's first "dark" is gone (the splice
    /// replaced it), so re-resolving lands on the SECOND "dark".
    func test_planAccept_aLiveSplice_isNeverReResolvedOntoAnotherOccurrence() {
        let edited = "The black night; the dark ocean."
        let ops = raced(to: edited)
        let s = span("dark", in: twoDarks)
        XCTAssertFalse(SuggestionSplice.isAppliedInPlace(annotationId: "01NOTE", paragraphId: "k7m3",
                                                         paragraph: edited, ops: ops),
                       "premise: the edit elsewhere means the accept's text is not in place")
        XCTAssertFalse(SuggestionSplice.spanAlreadyApplied(suggestion: "black", span: s, paragraph: edited),
                       "premise: the replacement does not contain its quote")
        XCTAssertTrue(SuggestionSplice.spliceLive(annotationId: "01NOTE", ops: ops,
                                                  amendments: .honourEverything),
                      "premise: the note's history says its splice is live")
        XCTAssertEqual(SuggestionSplice.attempt(suggestion: "black", span: s, to: edited),
                       .applied("The black night; the black ocean."),
                       "premise: a re-resolve would splice the second \"dark\"")
        XCTAssertEqual(blackPlan(edited, ops), .statusOnly)
    }

    /// The same history where no "dark" is left but a fuzzy (bigram)
    /// near-match stands elsewhere: never spliced into it.
    func test_planAccept_aLiveSplice_isNeverReResolvedOntoAFuzzyNearMatch() {
        let edited = "The black night; the stark sea."
        let ops = raced(to: edited)
        XCTAssertFalse(edited.contains("dark"), "premise: no exact match left")
        XCTAssertNotNil(
            SpanAnchorResolver.resolve(anchor: span("dark", in: twoDarks), in: edited),
            "premise: the lenient resolver finds a fuzzy near-match")
        XCTAssertEqual(blackPlan(edited, ops), .statusOnly)
    }

    /// Route (a), the ordinary shape: accept → a rewind that removes the
    /// paragraph (a travel archive, neutral in the fold) → the pane's
    /// Reopen (unstamped, the fold stays live) → a return journey to before
    /// the accept. The text is the original and holds no "very dark", so
    /// Accept is refused rather than marked accepted over nothing.
    func test_planAccept_aLiveSpliceWhoseReplacementIsNowhere_isRefused_neverFaked() {
        let s = span("dark", in: ordinary)
        let ops = [
            line("01A", .claudeAccept, prior: ordinary, next: ordinaryApplied),
            stamped("01B", .claudeArchive, source: .rewind),
            line("01C", .annotationReopen),
            textOp("01D", .checkpointRestore, prior: "", next: ordinary),
        ]
        XCTAssertTrue(SuggestionSplice.spliceLive(annotationId: "01NOTE", ops: ops,
                                                  amendments: .honourEverything),
                      "premise: the fold stays live")
        XCTAssertFalse(ordinary.contains("very dark"), "premise: the replacement is nowhere")
        XCTAssertEqual(plan(ordinary, ops, span: s), .changedSinceApplied)
        XCTAssertEqual(plan("Rain fell all evening.", [], span: s), .anchorLost,
                       "control: never applied, and its quote is gone")
    }

    /// A DELETION's replacement is empty, or only whitespace (" very " → " "),
    /// so "does the paragraph contain it" says nothing: the question is
    /// whether the quoted words are still there.
    func test_planAccept_aLiveDeletion_isStatusOnlyOnceItsWordsAreGone_andRefusedWhileTheyStand() {
        func plan(_ quote: String, _ bare: String, in original: String, _ now: String,
                  applied: String) -> SuggestionSplice.AcceptPlan {
            // The route (a) history, the fold left live.
            let ops = [line("01A", .claudeAccept, prior: original, next: applied),
                       stamped("01B", .claudeArchive, source: .rewind),
                       line("01C", .annotationReopen)]
            return SuggestionSplice.planAccept(
                annotationId: "01NOTE", paragraphId: "k7m3", suggestion: bare,
                span: span(quote, in: original), paragraph: now, ops: ops,
                amendments: .honourEverything)
        }
        let original = "The very dark night; the sea."
        let applied = "The dark night; the sea."
        let gone = "The dark night; the ocean."
        let back = "The very dark night; the ocean."
        for (quote, bare) in [("very ", ""), (" very ", " ")] {
            XCTAssertEqual(plan(quote, bare, in: original, gone, applied: applied),
                           .statusOnly, "words gone: \(bare.debugDescription)")
            XCTAssertEqual(plan(quote, bare, in: original, back, applied: applied),
                           .changedSinceApplied, "words back (route a): \(bare.debugDescription)")
        }
        XCTAssertEqual(plan("very ", "", in: original, "The very  dark night; the sea.", applied: applied),
                       .changedSinceApplied, "respaced, the words still stand")
        XCTAssertEqual(plan("don’t ", "", in: "I don’t know.", "I don't know.", applied: "I know."),
                       .changedSinceApplied, "re-quoted, the words still stand")
        XCTAssertEqual(plan("very ", "", in: original, "The dark night; every sea.", applied: applied),
                       .changedSinceApplied, "L5: the quote inside another word refuses, conservatively")
    }

    /// Controls: the gate is the note's own history, nothing else.
    func test_planAccept_aSpanNotLive_stillSplices() {
        XCTAssertEqual(blackPlan(twoDarks, []), .splice(next: twoDarksApplied), "a first accept")
        let reverted = [line("01A", .claudeAccept, prior: twoDarks, next: twoDarksApplied),
                        line("01B", .claudeAcceptRevert, prior: twoDarksApplied, next: twoDarks)]
        XCTAssertEqual(blackPlan(twoDarks, reverted), .splice(next: twoDarksApplied),
                       "after a text-carrying Revert")
        XCTAssertEqual(blackPlan("The dark night; the dark ocean.", reverted),
                       .splice(next: "The black night; the dark ocean."),
                       "after a Revert and an edit elsewhere")
        let para = "It was dark, very dark."
        let second = SpanAnchorResolver.capture(in: para, range: 18..<22)
        XCTAssertEqual(SuggestionSplice.planAccept(annotationId: "01NOTE", paragraphId: "k7m3",
                                                   suggestion: "very dark", span: second,
                                                   paragraph: para, ops: [],
                                                   amendments: .honourEverything),
                       .splice(next: "It was dark, very very dark."),
                       "the coincidence shape, never accepted")
    }

    func test_theChangedSinceAppliedSentence() {
        XCTAssertEqual(SuggestionSplice.changedSinceAppliedSentence,
            "This suggestion was applied once and the paragraph has changed since, so it wasn’t applied again. Make the change by hand, then archive the note.")
    }
}
