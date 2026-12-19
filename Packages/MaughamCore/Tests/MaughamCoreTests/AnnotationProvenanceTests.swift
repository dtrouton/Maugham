import XCTest
@testable import MaughamCore

final class AnnotationProvenanceTests: XCTestCase {
    func test_spanAnchor_roundTripsThroughJSON() throws {
        let anchor = SpanAnchor(quote: "habit alone", prefix: "as though the ", suffix: " could summon", posHint: 31)
        let data = try JSONEncoder().encode(anchor)
        let decoded = try JSONDecoder().decode(SpanAnchor.self, from: data)
        XCTAssertEqual(decoded, anchor)
    }

    func test_annotationAuthor_roundTripsThroughJSON() throws {
        let author = AnnotationAuthor(sourceKind: .human, displayName: "Marian", collaboratorId: "c-123")
        let data = try JSONEncoder().encode(author)
        let decoded = try JSONDecoder().decode(AnnotationAuthor.self, from: data)
        XCTAssertEqual(decoded, author)
    }
}

extension AnnotationProvenanceTests {
    func test_provenance_carriesAuthorAndSpan_andLegacyDecodesNil() throws {
        let prov = Op.Provenance(
            annotationBody: "undersells her",
            authorSourceKind: "human", authorDisplayName: "Marian", authorCollaboratorId: "c-1",
            spanQuote: "for the exercise", spanPrefix: "was ", spanSuffix: ", half", spanPosHint: 7)
        let data = try JSONEncoder().encode(prov)
        let decoded = try JSONDecoder().decode(Op.Provenance.self, from: data)
        XCTAssertEqual(decoded.authorSourceKind, "human")
        XCTAssertEqual(decoded.spanQuote, "for the exercise")
        XCTAssertEqual(decoded.spanPosHint, 7)
        let legacy = #"{"annotation_body":"hi"}"#.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(Op.Provenance.self, from: legacy)
        XCTAssertNil(legacyDecoded.authorSourceKind)
        XCTAssertNil(legacyDecoded.spanQuote)
    }
}

extension AnnotationProvenanceTests {
    private func annotationOp(opId: String, pid: String, span: SpanAnchor?, author: AnnotationAuthor,
                              kind: OpKind = .claudeComment) -> Op {
        Op(opId: opId, docId: "doc-1", at: Date(timeIntervalSince1970: 1), device: "d", session: "s",
           kind: kind,
           changes: [Op.ParagraphChange(paragraphId: pid, prior: nil, next: "note")],
           provenance: Op.Provenance(
               annotationBody: "note",
               authorSourceKind: author.sourceKind.rawValue,
               authorDisplayName: author.displayName,
               authorCollaboratorId: author.collaboratorId,
               spanQuote: span?.quote, spanPrefix: span?.prefix,
               spanSuffix: span?.suffix, spanPosHint: span?.posHint))
    }

    func test_deriver_surfacesAuthorAndResolvesSpan() {
        let para = "She told herself it was for the exercise, half true."
        let span = SpanAnchor(quote: "for the exercise", prefix: "was ", suffix: ", half", posHint: 24)
        let op = annotationOp(opId: "01AAAA", pid: "ab12", span: span,
                              author: .init(sourceKind: .human, displayName: "Marian", collaboratorId: "c-1"))
        let a = AnnotationDeriver.derive(ops: [op], paragraphs: ["ab12": para]).first!
        XCTAssertEqual(a.author?.sourceKind, .human)
        XCTAssertEqual(a.author?.displayName, "Marian")
        XCTAssertEqual(a.span?.quote, "for the exercise")
        XCTAssertNotNil(a.resolvedSpanRange)
        XCTAssertFalse(a.isStale)
    }

    func test_deriver_lostSpan_marksStale() {
        let para = "completely rewritten paragraph."
        let span = SpanAnchor(quote: "for the exercise", prefix: "was ", suffix: ", half", posHint: 24)
        let op = annotationOp(opId: "01BBBB", pid: "ab12", span: span,
                              author: .init(sourceKind: .claude, displayName: "Claude"))
        let a = AnnotationDeriver.derive(ops: [op], paragraphs: ["ab12": para]).first!
        XCTAssertNil(a.resolvedSpanRange)
        XCTAssertTrue(a.isStale)
    }

    func test_deriver_resolvesSpanInDisplayCoordinates_whenParagraphHasInlineAnchor() {
        // Raw paragraph carries an inline task anchor BEFORE the quote, so raw vs
        // display offsets differ by the anchor length. The resolved range must be
        // in DISPLAY coordinates (anchors stripped) — otherwise indexing the
        // shorter display string with raw coordinates mismatches or traps.
        let raw = "She told <!--t-abcdef-->herself it was for the exercise, half true."
        let display = MarkdownDisplayFilter.stripTaskAnchorsInline(raw)
        XCTAssertFalse(display.contains("<!--t-"), "precondition: anchor is stripped from display text")
        let span = SpanAnchor(quote: "for the exercise", prefix: "was ", suffix: ", half", posHint: 0)
        let op = annotationOp(opId: "01CCCC", pid: "ab12", span: span,
                              author: .init(sourceKind: .claude, displayName: "Claude"))
        let a = AnnotationDeriver.derive(ops: [op], paragraphs: ["ab12": raw]).first!
        let r = try! XCTUnwrap(a.resolvedSpanRange)
        XCTAssertEqual(String(Array(display)[r]), "for the exercise")
        XCTAssertFalse(a.isStale)
    }

    /// **#170 N5: a suggestion is drawn, and marked, where its Accept would
    /// write** (#169, RULING-5). Accept splices only where the quoted words
    /// stand (`resolveExact`); the lenient resolver places "key" on "ke" in
    /// "keeps". A suggestion read through it was drawn inline on the wrong
    /// word and not marked stale, so Accept was offered and then refused. A
    /// comment, which writes nothing, is still shown near where it was.
    func test_deriver_aSuggestionsSpanIsResolvedAsItsAcceptResolvesIt() {
        let edited = "Mara keeps the brass map."
        let span = SpanAnchor(quote: "key", prefix: "the brass ", suffix: ".", posHint: 21)
        XCTAssertNotNil(SpanAnchorResolver.resolve(anchor: span, in: edited),
                        "premise: the lenient resolver still places it")
        XCTAssertEqual(SuggestionSplice.attempt(suggestion: "latch", span: span, to: edited), .anchorLost,
                       "premise: Accept refuses")
        let suggestion = annotationOp(opId: "01DDDD", pid: "ab12", span: span,
                                      author: .init(sourceKind: .claude, displayName: "Claude"),
                                      kind: .claudeSuggestion)
        let s = AnnotationDeriver.derive(ops: [suggestion], paragraphs: ["ab12": edited]).first!
        XCTAssertNil(s.resolvedSpanRange, "not drawn on a near-match")
        XCTAssertEqual(s.staleReason, .textChanged, "marked stale, as Accept would refuse")

        let comment = annotationOp(opId: "01EEEE", pid: "ab12", span: span,
                                   author: .init(sourceKind: .claude, displayName: "Claude"))
        let c = AnnotationDeriver.derive(ops: [comment], paragraphs: ["ab12": edited]).first!
        XCTAssertNotNil(c.resolvedSpanRange, "a comment is still shown near where it was")
        XCTAssertFalse(c.isStale)

        // The control: the quoted words standing, the suggestion is drawn on them.
        let standing = AnnotationDeriver.derive(
            ops: [suggestion], paragraphs: ["ab12": "Mara keeps the brass key."]).first!
        XCTAssertEqual(standing.resolvedSpanRange, 21..<24)
        XCTAssertFalse(standing.isStale)
    }
}
