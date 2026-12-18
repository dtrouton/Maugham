import XCTest
@testable import MaughamPhone
@testable import MaughamCore

/// Acceptance tests for the phone-side `AnnotationWriter` (Task F.2). The
/// load-bearing case is the accept round-trip: a `claudeAccept` of a suggested
/// change must carry the creation op's `changes` VERBATIM so the Mac
/// re-materializes the edit on replay (spec §3.9).
@MainActor
final class AnnotationWriterTests: XCTestCase {

    // Shared fixtures. The simulator's own identity may or may not hold a key,
    // so the seal half is asserted under a software signer — the same choice
    // `InboxCaptureWriterTests` makes, and for the same reason.
    private var identity: DeviceIdentity!
    private var deviceId: String { identity.deviceId }
    private let appVersion = "0.1.0"
    private let osVersion = "iOS 17.4"
    // The real on-disk format (ADR 0008): `doc-<8hex>` or `scene-<8hex>`.
    // The earlier `d_<ULID>` shape is fabricated and was behind the phone-v0.1.1
    // "No open annotations" footgun.
    private let docId = "doc-0f677d7e"

    override func setUpWithError() throws {
        identity = .softwareForTesting()
    }

    private func makeWriter(
        projectRoot: URL = TestTemp.root,
        identity: DeviceIdentity? = nil
    ) -> AnnotationWriter {
        AnnotationWriter(
            projectRoot: projectRoot,
            docId: docId,
            identity: identity ?? self.identity,
            appVersion: appVersion,
            osVersion: osVersion,
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
    }

    /// `k7m3`'s opening line, as an older Mac wrote it. The phone's accept is
    /// marked under the told rule (told-not-silent plan 3, Task 5), so a replay
    /// holding it is a step-2 log, where a paragraph shows only once a handed
    /// line created it (rule 2a): every real log holds this line.
    private func opening(_ text: String) -> Op {
        Op(opId: "01A0OPENING0000000000000000", docId: docId,
           at: Date(timeIntervalSince1970: 1_698_000_000), device: "mac", session: "s",
           kind: .bootstrap,
           changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: nil, next: text)],
           sequence: ["k7m3"])
    }

    /// A fresh project root that is cleaned up with the test. Each one is its
    /// own chain, so a remembered head never leaks between cases.
    private func makeProjectRoot(
        _ label: String, file: StaticString = #filePath, line: UInt = #line
    ) throws -> URL {
        let root = TestTemp.root
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    /// The stream's raw lines, seals and all.
    private func lines(in url: URL) throws -> [Data] {
        try Data(contentsOf: url)
            .split(separator: 0x0A, omittingEmptySubsequences: false)
            .filter { !$0.isEmpty }.map { Data($0) }
    }

    private func opLogURL(in projectRoot: URL, slug: DeviceSlug? = nil) -> URL {
        projectRoot
            .appendingPathComponent(".maugham/ops", isDirectory: true)
            .appendingPathComponent("\(docId).\((slug ?? identity.slug).raw).jsonl")
    }

    /// A `.comment` annotation (no paragraph mutation).
    private func commentAnnotation() -> Annotation {
        Annotation(
            id: "01CREATIONCOMMENT", kind: .comment, paragraphId: "k7m3",
            body: "nice line", suggestedText: nil, priorText: "The sun was setting.",
            createdAt: Date(timeIntervalSince1970: 1_699_000_000), createdBySession: "s",
            status: .open, userResponse: nil, resolvedAt: nil, isStale: false)
    }

    // Encode an op the same way the writer (and the Mac reader) does.
    private func encodeOp(_ op: Op) throws -> Data {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(op)
    }

    private func decodeOp(_ data: Data) throws -> Op {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        return try dec.decode(Op.self, from: data)
    }

    // MARK: - 1. Reject op shape

    func test_makeReject_opShape_andSnakeCaseKeys() throws {
        let writer = makeWriter()
        let ann = commentAnnotation()
        let reason = "doesn't fit the voice"

        let op = writer.makeReject(for: ann, reason: reason)
        let data = try encodeOp(op)
        let decoded = try decodeOp(data)

        XCTAssertEqual(decoded.kind, .claudeReject)
        XCTAssertEqual(decoded.kind.rawValue, "claude_reject")
        XCTAssertEqual(decoded.changes, [], "a reject carries no manuscript change")
        XCTAssertEqual(decoded.provenance?.sourceAnnotationId, ann.id)
        XCTAssertEqual(decoded.provenance?.userResponse, reason)
        XCTAssertEqual(decoded.provenance?.appVersion, appVersion)
        XCTAssertEqual(decoded.provenance?.osVersion, osVersion)
        XCTAssertEqual(decoded.device, deviceId,
            "the op carries the writer's own device id verbatim; the phone:<uuid> "
            + "prefix convention is gone — the id is a key fingerprint now")
        // session and provenance.sessionId are the SAME minted value.
        XCTAssertEqual(decoded.session, decoded.provenance?.sessionId)
        XCTAssertNil(decoded.sequence, "lifecycle ops don't set sequence")

        // The raw JSON must use the snake_case keys the Mac decodes on.
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"claude_reject\""))
        XCTAssertTrue(json.contains("\"source_annotation_id\""))
        XCTAssertTrue(json.contains("\"user_response\""))
        XCTAssertTrue(json.contains("\"app_version\""))
        XCTAssertTrue(json.contains("\"os_version\""))
    }

    func test_makeReject_nilReason_leavesUserResponseNil() throws {
        let writer = makeWriter()
        let op = writer.makeReject(for: commentAnnotation(), reason: nil)
        XCTAssertNil(op.provenance?.userResponse)
    }

    // MARK: - 2. Accept of a suggested change — THE load-bearing regression net

    func test_makeAccept_suggestedChange_copiesChangeVerbatim_andMaterializes() throws {
        let creationOpId = "01CREATIONSUGGESTION"
        // Build the creation (suggestion) op exactly as the Mac would.
        let creation = Op(
            opId: creationOpId, docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
            device: "mac", session: "s", kind: .claudeSuggestion,
            changes: [Op.ParagraphChange(
                paragraphId: "k7m3",
                prior: "The sun was setting.",
                next: "The sun bled into the horizon.")],
            provenance: Op.Provenance(sessionId: "s", annotationBody: "stronger image"))

        // Derive the annotation the way the iOS detail view will.
        let ann = AnnotationDeriver.derive(
            ops: [creation],
            paragraphs: ["k7m3": "The sun was setting."]).first!
        XCTAssertEqual(ann.kind, .suggestedChange)
        XCTAssertEqual(ann.id, creationOpId)

        let writer = makeWriter()
        let accept = try writer.makeAccept(for: ann)

        // (a) The accept copies the change verbatim.
        XCTAssertEqual(accept.kind, .claudeAccept)
        XCTAssertEqual(accept.changes, creation.changes,
                       "claude_accept MUST carry the suggestion's ParagraphChange verbatim")
        XCTAssertEqual(accept.changes.first?.paragraphId, "k7m3")
        XCTAssertEqual(accept.changes.first?.prior, "The sun was setting.")
        XCTAssertEqual(accept.changes.first?.next, "The sun bled into the horizon.")

        // (b) Materialization round-trip: replaying [creation, accept] applies it.
        let withAccept = Deriver.derive(ops: [opening("The sun was setting."), creation, accept])
        XCTAssertEqual(withAccept.paragraphs["k7m3"], "The sun bled into the horizon.",
                       "the manuscript materialized the accepted change on replay")

        // (c) Without the accept, the suggestion alone does NOT materialize — proves
        // it's the accept, not the suggestion, that mutates the manuscript.
        let withoutAccept = Deriver.derive(ops: [opening("The sun was setting."), creation])
        XCTAssertNotEqual(withoutAccept.paragraphs["k7m3"], "The sun bled into the horizon.",
                          "the suggestion op alone must not overwrite the live paragraph")

        // (d) The annotation now reads as accepted.
        let resolved = AnnotationDeriver.derive(
            ops: [creation, accept],
            paragraphs: ["k7m3": "The sun bled into the horizon."]).first!
        XCTAssertEqual(resolved.status, .accepted)
    }

    /// A suggestion the writer WITHDREW on another device must not be
    /// spliceable from a stale phone view (RULING-22 +
    /// tripwire 19: the same rule as the Mac's guard, decided by
    /// the same shared AnnotationDeriver.isWithdrawn).
    func test_accept_refusesAWithdrawnSuggestion_givenTheMergedOps() throws {
        let para = "She was very angry."
        let creation = Op(
            opId: "01AWITHDRAWNSUG", docId: docId,
            at: Date(timeIntervalSince1970: 1_699_000_000),
            device: "mac", session: "s", kind: .claudeSuggestion,
            changes: [Op.ParagraphChange(
                paragraphId: "k7m3", prior: para, next: "furious")],
            provenance: Op.Provenance(sessionId: "s", annotationBody: "b"))
        let withdraw = Op(
            opId: "01BWITHDRAWOP00", docId: docId,
            at: Date(timeIntervalSince1970: 1_699_000_100),
            device: "mac", session: "s", kind: .annotationWithdraw,
            changes: [], provenance: Op.Provenance(
                sessionId: "s", sourceAnnotationId: "01AWITHDRAWNSUG"))
        let ann = AnnotationDeriver.derive(
            ops: [creation], paragraphs: ["k7m3": para]).first!

        let writer = makeWriter()
        XCTAssertThrowsError(try writer.makeAccept(
            for: ann, currentParagraph: para,
            verifyingAgainst: .init(ops: [creation, withdraw], amendments: .honourEverything))) { error in
            guard case AnnotationWriter.WriteError
                .annotationWithdrawn(annotationId: ann.id) = error else {
                return XCTFail("expected annotationWithdrawn, got \(error)")
            }
        }
        // Without the withdraw in the verification set, the accept builds.
        XCTAssertNoThrow(try writer.makeAccept(
            for: ann, currentParagraph: para, verifyingAgainst: .init(ops: [creation], amendments: .honourEverything)))
    }

    /// A span whose quoted phrase is no longer in the current paragraph is
    /// REFUSED (RULING-5, 2026-08-09): `makeAccept` throws rather than build an
    /// accept that would replace the whole paragraph with the bare span-sized
    /// replacement. Same decision as the Mac, made by the shared
    /// `SuggestionSplice.attempt` (tripwire 19).
    func test_makeAccept_lostSpanAnchor_isRefused() throws {
        let para = "She was very angry."
        let span = SpanAnchorResolver.capture(in: para, range: 8..<18)
        let creation = Op(
            opId: "01LOSTANCHORSUG", docId: docId,
            at: Date(timeIntervalSince1970: 1_699_000_000),
            device: "mac", session: "s", kind: .claudeSuggestion,
            changes: [Op.ParagraphChange(
                paragraphId: "k7m3", prior: para, next: "furious")],
            provenance: Op.Provenance(
                sessionId: "s", annotationBody: "tighten",
                spanQuote: span.quote, spanPrefix: span.prefix,
                spanSuffix: span.suffix, spanPosHint: span.posHint))
        let ann = AnnotationDeriver.derive(
            ops: [creation], paragraphs: ["k7m3": para]).first!

        let writer = makeWriter()
        XCTAssertThrowsError(try writer.makeAccept(
            for: ann, currentParagraph: "She was livid about it all.")) { error in
            guard case AnnotationWriter.WriteError
                .suggestionAnchorLost(annotationId: ann.id) = error else {
                return XCTFail("expected suggestionAnchorLost, got \(error)")
            }
        }
    }

    /// Final review C2 (phone): a note left on a re-minted copy (`ck3c`),
    /// whose log has since folded the copy onto its original (`kr3r`), and
    /// the original has newer words. The accept splices into the original's
    /// live text under the original's id: the newer words stand.
    func test_makeAccept_onACopyAnchoredNote_keepsTheOriginalsNewerWords() throws {
        let at = Date(timeIntervalSince1970: 1_699_000_000)
        func line(_ opId: String, _ kind: OpKind, _ changes: [(String, String?, String)],
                  seq: [String]? = nil, created: [String]? = nil, step2: Bool = true,
                  provenance: Op.Provenance = Op.Provenance(sessionId: "s")) -> Op {
            Op(opId: opId, docId: docId, at: at, device: "mac", session: "s", kind: kind,
               changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
               sequence: seq, provenance: provenance,
               orderRule: step2 ? Op.currentOrderRule : nil, created: created)
        }
        let span = SpanAnchorResolver.capture(in: "Gamma.", range: 0..<5)
        let creationId = "01C2PHONE3SUGGESTION"
        let ops = [
            line("01C2PHONE1BOOTA", .bootstrap,
                 [("ka1a", nil, "Alpha."), ("kr3r", nil, "Gamma.")],
                 seq: ["ka1a", "kr3r"], step2: false),
            line("01C2PHONE2BOOTB", .bootstrap,
                 [("kc1c", nil, "Alpha."), ("ck3c", nil, "Gamma.")],
                 seq: ["kc1c", "ck3c"], created: ["kc1c", "ck3c"]),
            line(creationId, .claudeSuggestion, [("ck3c", "Gamma.", "Delta")], step2: false,
                 provenance: Op.Provenance(
                    sessionId: "s", annotationBody: "b",
                    spanQuote: span.quote, spanPrefix: span.prefix,
                    spanSuffix: span.suffix, spanPosHint: span.posHint)),
            line("01C2PHONE4ATYPES", .typingBurst, [("kr3r", "Gamma.", "Gamma, newer words.")]),
        ]
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        XCTAssertEqual(state.aliases["ck3c"], "kr3r", "premise: the copy folds onto the original")
        XCTAssertEqual(state.paragraphs["kr3r"], "Gamma, newer words.", "premise")
        let ann = try XCTUnwrap(AnnotationDeriver.derive(ops: ops, paragraphs: ["ck3c": "Gamma."])
            .first { $0.id == creationId })

        let accept = try makeWriter().makeAccept(
            for: ann, verifyingAgainst: .init(ops: ops, amendments: .honourEverything))

        XCTAssertEqual(accept.changes, [Op.ParagraphChange(
            paragraphId: "kr3r", prior: "Gamma, newer words.", next: "Delta, newer words.")])
    }

    /// The same note where the paragraph has left the text: refused, never
    /// spliced into the note's stale `prior`.
    func test_makeAccept_onAParagraphThatLeft_isRefused() throws {
        let at = Date(timeIntervalSince1970: 1_699_000_000)
        let creationId = "01C2PHONE3GONESUG"
        let ops = [
            Op(opId: "01C2PHONE1BOOT", docId: docId, at: at, device: "mac", session: "s",
               kind: .bootstrap,
               changes: [Op.ParagraphChange(paragraphId: "ka1a", prior: nil, next: "Alpha."),
                         Op.ParagraphChange(paragraphId: "kr3r", prior: nil, next: "Gamma.")],
               sequence: ["ka1a", "kr3r"], provenance: Op.Provenance(sessionId: "s")),
            Op(opId: creationId, docId: docId, at: at, device: "mac", session: "s",
               kind: .claudeSuggestion,
               changes: [Op.ParagraphChange(paragraphId: "kr3r", prior: "Gamma.", next: "Delta.")],
               provenance: Op.Provenance(sessionId: "s", annotationBody: "b")),
            Op(opId: "01C2PHONE4DELETE", docId: docId, at: at, device: "mac", session: "s",
               kind: .typingBurst, changes: [], sequence: ["ka1a"],
               provenance: Op.Provenance(sessionId: "s"),
               removed: [.init(paragraphId: "kr3r", witness: "01C2PHONE1BOOT")],
               orderRule: Op.currentOrderRule),
        ]
        XCTAssertEqual(Deriver.deriveWithSequenceFallback(ops: ops).sequence, ["ka1a"], "premise")
        let ann = try XCTUnwrap(AnnotationDeriver.derive(ops: ops, paragraphs: [:])
            .first { $0.id == creationId })
        XCTAssertThrowsError(try makeWriter().makeAccept(
            for: ann, verifyingAgainst: .init(ops: ops, amendments: .honourEverything))) { error in
            guard case AnnotationWriter.WriteError.suggestionAnchorLost = error else {
                return XCTFail("expected suggestionAnchorLost, got \(error)")
            }
        }
    }

    // MARK: - R-B: Accept over applied text (hardening 11-11 Task 5)

    /// The race, as the phone reads it: the Mac accepted (splice in the text),
    /// another device's newer archive won, a Reopen left the note open over
    /// its own splice. Lines in opId order, all older than any ULID the
    /// writer mints now, so its accept and revert sort after them.
    private func racedOps(
        original: String, bare: String, applied: String, span: SpanAnchor? = nil,
        peer: OpKind = .claudeArchive
    ) -> [Op] {
        let id = "01ARACE0CREATION"
        func line(_ opId: String, _ kind: OpKind, _ changes: [Op.ParagraphChange] = []) -> Op {
            Op(opId: opId, docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
               device: "mac", session: "s", kind: kind, changes: changes,
               provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: id))
        }
        let creation = Op(
            opId: id, docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
            device: "mac", session: "s", kind: .claudeSuggestion,
            changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: original, next: bare)],
            provenance: Op.Provenance(
                sessionId: "s", annotationBody: "b",
                spanQuote: span?.quote, spanPrefix: span?.prefix,
                spanSuffix: span?.suffix, spanPosHint: span?.posHint))
        return [
            creation,
            line("01ARACE1MACACCEPT", .claudeAccept,
                 [Op.ParagraphChange(paragraphId: "k7m3", prior: original, next: applied)]),
            line("01ARACE2PEERLINE", peer),
            line("01ARACE3REOPEN", .annotationReopen),
        ]
    }

    func test_makeAccept_overItsOwnSplice_isStatusOnly() throws {
        let ops = racedOps(original: "Alpha original.", bare: "Alpha SUGGESTED.",
                           applied: "Alpha SUGGESTED.")
        let ann = try XCTUnwrap(AnnotationDeriver.derive(
            ops: ops, paragraphs: ["k7m3": "Alpha SUGGESTED."]).first)
        XCTAssertEqual(ann.status, .open, "premise: open over its own splice")

        let accept = try makeWriter().makeAccept(
            for: ann, currentParagraph: "Alpha SUGGESTED.",
            verifyingAgainst: .init(ops: ops, amendments: .honourEverything))

        XCTAssertEqual(accept.kind, .claudeAccept)
        XCTAssertEqual(accept.changes, [], "no line records the applied text as its own before")
        XCTAssertEqual(Deriver.derive(ops: ops + [accept]).paragraphs["k7m3"], "Alpha SUGGESTED.")
        XCTAssertEqual(AnnotationDeriver.derive(
            ops: ops + [accept], paragraphs: ["k7m3": "Alpha SUGGESTED."]).first?.status, .accepted)
    }

    func test_makeAccept_aSpanContainingItsQuote_isNotSplicedTwice() throws {
        let original = "The night was dark and cold."
        let span = SpanAnchorResolver.capture(in: original, range: 14..<18)
        XCTAssertEqual(span.quote, "dark", "premise")
        let applied = "The night was very dark and cold."
        let ops = racedOps(original: original, bare: "very dark", applied: applied, span: span)
        let ann = try XCTUnwrap(AnnotationDeriver.derive(ops: ops, paragraphs: ["k7m3": applied]).first)

        let accept = try makeWriter().makeAccept(
            for: ann, currentParagraph: applied,
            verifyingAgainst: .init(ops: ops, amendments: .honourEverything))

        XCTAssertEqual(accept.changes, [])
        XCTAssertEqual(Deriver.derive(ops: ops + [accept]).paragraphs["k7m3"], applied)
    }

    /// Reopen & Revert reads the newest accept that CARRIES a change
    /// (`AnnotationWriter.acceptToRevert`, the detail view's own lookup, and
    /// `makeRevert`, the write it performs): after a status-only accept it
    /// still restores the pre-accept text.
    func test_reopenAndRevert_afterAStatusOnlyAccept_restoresTheOriginal() throws {
        let ops = racedOps(original: "Alpha original.", bare: "Alpha SUGGESTED.",
                           applied: "Alpha SUGGESTED.")
        let ann = try XCTUnwrap(AnnotationDeriver.derive(
            ops: ops, paragraphs: ["k7m3": "Alpha SUGGESTED."]).first)
        let writer = makeWriter()
        let statusOnly = try writer.makeAccept(
            for: ann, currentParagraph: "Alpha SUGGESTED.",
            verifyingAgainst: .init(ops: ops, amendments: .honourEverything))
        let all = ops + [statusOnly]
        let accepted = try XCTUnwrap(AnnotationDeriver.derive(
            ops: all, paragraphs: ["k7m3": "Alpha SUGGESTED."]).first)

        let acceptOp = try XCTUnwrap(AnnotationWriter.acceptToRevert(
            annotationId: accepted.id, in: all))
        XCTAssertEqual(acceptOp.opId, "01ARACE1MACACCEPT", "the accept that moved the text")
        let revert = try writer.makeRevert(
            for: accepted, in: all, currentParagraph: "Alpha SUGGESTED.")

        XCTAssertEqual(revert.changes.first?.next, "Alpha original.")
        XCTAssertEqual(Deriver.derive(ops: all + [revert]).paragraphs["k7m3"], "Alpha original.")
    }

    /// A peer's reject beat the Mac's accept, and no merge takes the words out
    /// (RULING-33 withdrawn 2026-12-01). The phone's way out: Reopen, Accept
    /// (status only), Reopen & Revert, and the pre-accept text is back.
    func test_afterAPeersReject_reopenAcceptRevert_restoresTheOriginal() throws {
        let raced = racedOps(original: "Alpha original.", bare: "Alpha SUGGESTED.",
                             applied: "Alpha SUGGESTED.", peer: .claudeReject)
        let rejected = Array(raced.prefix(3))
        func note(_ ops: [Op]) throws -> Annotation {
            try XCTUnwrap(AnnotationDeriver.derive(
                ops: ops, paragraphs: Deriver.derive(ops: ops).paragraphs).first)
        }
        XCTAssertEqual(try note(rejected).status, .rejected, "premise")
        XCTAssertEqual(Deriver.derive(ops: rejected).paragraphs["k7m3"], "Alpha SUGGESTED.")
        let writer = makeWriter()

        let reopened = rejected + [try writer.makeReopen(for: note(rejected))]
        XCTAssertEqual(try note(reopened).status, .open)
        let accept = try writer.makeAccept(
            for: note(reopened), verifyingAgainst: .init(ops: reopened, amendments: .honourEverything))
        XCTAssertEqual(accept.changes, [], "status only: no line records its own text")
        let accepted = reopened + [accept]
        XCTAssertEqual(try note(accepted).status, .accepted)
        let revert = try writer.makeRevert(
            for: note(accepted), in: accepted, currentParagraph: "Alpha SUGGESTED.")

        XCTAssertEqual(revert.changes.first?.prior, "Alpha SUGGESTED.")
        XCTAssertEqual(Deriver.derive(ops: accepted + [revert]).paragraphs["k7m3"], "Alpha original.")
        XCTAssertEqual(try note(accepted + [revert]).status, .open)
    }

    /// The writer edited elsewhere in the paragraph after the race: the
    /// replacement still stands where the span resolves, so it is not spliced
    /// a second time (Core's span-level reading).
    func test_makeAccept_aSpanWithAnEditElsewhere_isNotSplicedTwice() throws {
        let original = "The night was dark and cold."
        let span = SpanAnchorResolver.capture(in: original, range: 14..<18)
        let ops = racedOps(original: original, bare: "very dark",
                           applied: "The night was very dark and cold.", span: span)
        let edited = "The night was very dark and bitter cold."
        let ann = try XCTUnwrap(AnnotationDeriver.derive(ops: ops, paragraphs: ["k7m3": edited]).first)

        let accept = try makeWriter().makeAccept(
            for: ann, currentParagraph: edited,
            verifyingAgainst: .init(ops: ops, amendments: .honourEverything))

        XCTAssertEqual(accept.changes, [])
    }

    /// Final review F1, the two-device burst as the phone reads the merged
    /// log: the Mac accepted; the phone reverted (a text-carrying revert, so
    /// the note's history says its splice was taken out); the Mac, not having
    /// seen that, typed elsewhere in the paragraph, and its newer
    /// whole-paragraph burst brought the splice back. The text can answer
    /// (before the first accept the anchor read "dark"), so Accept is
    /// status-only and the suggestion is never spliced twice.
    func test_makeAccept_theTwoDeviceBurst_isStatusOnly_andNeverSplicedTwice() throws {
        let original = "The night was dark and cold."
        let applied = "The night was very dark and cold."
        let edited = "The night was very dark and bitter cold."
        let span = SpanAnchorResolver.capture(in: original, range: 14..<18)
        let raced = racedOps(original: original, bare: "very dark", applied: applied, span: span)
        let id = raced[0].opId
        let ops = Array(raced.prefix(2)) + [
            Op(opId: "01ARACE2PHONEREVERT", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
               device: "phone", session: "s", kind: .claudeAcceptRevert,
               changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: applied, next: original)],
               provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: id)),
            Op(opId: "01ARACE3MACBURST", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
               device: "mac", session: "s", kind: .typingBurst,
               changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: applied, next: edited)],
               provenance: Op.Provenance(sessionId: "s")),
        ]
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs["k7m3"], edited,
                       "premise: the merge brought the splice back")
        let ann = try XCTUnwrap(AnnotationDeriver.derive(ops: ops, paragraphs: ["k7m3": edited]).first)
        XCTAssertEqual(ann.status, .open, "premise: the revert reopened it")
        XCTAssertFalse(SuggestionSplice.spliceLive(annotationId: id, ops: ops, amendments: .honourEverything),
                       "premise: the note's history says the splice is out")

        let accept = try makeWriter().makeAccept(
            for: ann, currentParagraph: edited,
            verifyingAgainst: .init(ops: ops, amendments: .honourEverything))

        XCTAssertEqual(accept.kind, .claudeAccept)
        XCTAssertEqual(accept.changes, [], "status only")
        XCTAssertEqual(Deriver.derive(ops: ops + [accept]).paragraphs["k7m3"], edited)
        XCTAssertEqual(AnnotationDeriver.derive(
            ops: ops + [accept], paragraphs: ["k7m3": edited]).first?.status, .accepted)
    }

    /// #153 S4: the phone splices from the FRESH judged read's paragraph,
    /// never the view's stale snapshot. A Mac edit synced in after the view
    /// loaded; the caller's `currentParagraph` still holds the old text.
    func test_makeAccept_splicesFromTheJudgedReadsParagraph_notTheCallersStaleOne() throws {
        let stale = "The dark night."
        let fresh = "The dark night, and the cold."
        let span = SpanAnchorResolver.capture(in: stale, range: 4..<8)
        XCTAssertEqual(span.quote, "dark", "premise")
        let id = "01AS4CREATION"
        let ops = [
            Op(opId: "01AS40BOOT", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
               device: "mac", session: "s", kind: .bootstrap,
               changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: nil, next: stale)],
               sequence: ["k7m3"], provenance: Op.Provenance(sessionId: "s")),
            Op(opId: id, docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
               device: "mac", session: "s", kind: .claudeSuggestion,
               changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: stale, next: "black")],
               provenance: Op.Provenance(
                   sessionId: "s", annotationBody: "b",
                   spanQuote: span.quote, spanPrefix: span.prefix,
                   spanSuffix: span.suffix, spanPosHint: span.posHint)),
            Op(opId: "01AS4MACEDIT", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
               device: "mac", session: "s", kind: .typingBurst,
               changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: stale, next: fresh)],
               provenance: Op.Provenance(sessionId: "s")),
        ]
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs["k7m3"], fresh, "premise: the fresh read")
        let ann = try XCTUnwrap(AnnotationDeriver.derive(ops: ops, paragraphs: ["k7m3": stale])
            .first { $0.id == id })

        let accept = try makeWriter().makeAccept(
            for: ann, currentParagraph: stale,
            verifyingAgainst: .init(ops: ops, amendments: .honourEverything))

        XCTAssertEqual(accept.changes, [Op.ParagraphChange(
            paragraphId: "k7m3", prior: fresh, next: "The black night, and the cold.")],
            "prior is the judged read's paragraph, and the Mac's edit survives")
    }

    /// Applied once, and the writer has put the old words back: the shared
    /// Core refusal and its sentence, and Archive is there to press.
    func test_makeAccept_appliedOnceAndChangedSince_isRefusedInTheCoreSentence() throws {
        let original = "The night was dark and cold."
        let span = SpanAnchorResolver.capture(in: original, range: 14..<18)
        let ops = racedOps(original: original, bare: "very dark",
                           applied: "The night was very dark and cold.", span: span) + [
            Op(opId: "01ARACE4BURST", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
               device: "mac", session: "s", kind: .typingBurst,
               changes: [Op.ParagraphChange(paragraphId: "k7m3",
                                            prior: "The night was very dark and cold.", next: original)],
               provenance: Op.Provenance(sessionId: "s")),
        ]
        let ann = try XCTUnwrap(AnnotationDeriver.derive(ops: ops, paragraphs: ["k7m3": original]).first)
        XCTAssertThrowsError(try makeWriter().makeAccept(
            for: ann, verifyingAgainst: .init(ops: ops, amendments: .honourEverything))) { error in
            guard case AnnotationWriter.WriteError.suggestionChangedSinceApplied = error else {
                return XCTFail("expected suggestionChangedSinceApplied, got \(error)")
            }
            XCTAssertEqual(error.localizedDescription, SuggestionSplice.changedSinceAppliedSentence)
        }
    }

    /// C1 (recorded, not guessed, plan 2a Task 2, fix round 1): a
    /// whole-paragraph suggestion left on a paragraph since joined into
    /// another is refused by the Mac's Core rule, in its sentence; a span
    /// found once in the survivor is spliced there alone.
    func test_makeAccept_onAJoinedParagraph_refusesAWholeParagraphSuggestion() throws {
        let mint = Op(opId: "01AJ1MINT", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
                      device: "mac", session: "s", kind: .bootstrap,
                      changes: [Op.ParagraphChange(paragraphId: "pppp", prior: nil, next: "It was late."),
                                Op.ParagraphChange(paragraphId: "qqqq", prior: nil, next: "Rain.")],
                      sequence: ["pppp", "qqqq"], orderRule: Op.currentOrderRule, created: ["pppp", "qqqq"])
        func suggestion(_ bare: String, span: SpanAnchor?) -> Op {
            Op(opId: "01AJ2NOTE", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
               device: "mac", session: "s", kind: .claudeSuggestion,
               changes: [Op.ParagraphChange(paragraphId: "qqqq", prior: "Rain.", next: bare)],
               provenance: Op.Provenance(sessionId: "s", annotationBody: "b", spanQuote: span?.quote,
                                         spanPrefix: span?.prefix, spanSuffix: span?.suffix,
                                         spanPosHint: span?.posHint))
        }
        let join = Op(opId: "01AJ3JOIN", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
                      device: "mac", session: "s", kind: .typingBurst,
                      changes: [Op.ParagraphChange(paragraphId: "pppp", prior: "It was late.", next: "It was late. Rain.")],
                      sequence: ["pppp"], removed: [Op.Removal(paragraphId: "qqqq", witness: "01AJ1MINT", into: "pppp")],
                      orderRule: Op.currentOrderRule)

        let whole = [mint, suggestion("Rain fell.", span: nil), join]
        let onSurvivor = try XCTUnwrap(AnnotationAggregation.allAnnotations(ops: whole).first)
        XCTAssertEqual(onSurvivor.paragraphId, "pppp", "premise: the note shows on the survivor")
        XCTAssertThrowsError(try makeWriter().makeAccept(
            for: onSurvivor, verifyingAgainst: .init(ops: whole, amendments: .honourEverything))) { error in
            guard case AnnotationWriter.WriteError.suggestionParagraphReshaped(_, .joined) = error else {
                return XCTFail("expected suggestionParagraphReshaped(.joined), got \(error)")
            }
            XCTAssertEqual(error.localizedDescription, SuggestionSplice.reshapedSentence(.joined))
        }

        let rain = SpanAnchor(quote: "Rain", prefix: "", suffix: ".", posHint: 0)
        let spanned = [mint, suggestion("Snow", span: rain), join]
        let note = try XCTUnwrap(AnnotationAggregation.allAnnotations(ops: spanned).first)
        let accept = try makeWriter().makeAccept(
            for: note, verifyingAgainst: .init(ops: spanned, amendments: .honourEverything))
        XCTAssertEqual(accept.changes, [Op.ParagraphChange(
            paragraphId: "pppp", prior: "It was late. Rain.", next: "It was late. Snow.")])
    }

    /// The history gate (fix round 2): a brand-new note whose surroundings
    /// already read as the replacement splices as written on the phone too.
    func test_makeAccept_aNeverAcceptedNote_whoseSurroundingsReadAsTheReplacement_splices() throws {
        let para = "It was dark, very dark."
        let second = SpanAnchorResolver.capture(in: para, range: 18..<22)
        let creation = Op(
            opId: "01AFRESH0CREATION", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
            device: "mac", session: "s", kind: .claudeSuggestion,
            changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: para, next: "very dark")],
            provenance: Op.Provenance(
                sessionId: "s", annotationBody: "b",
                spanQuote: second.quote, spanPrefix: second.prefix,
                spanSuffix: second.suffix, spanPosHint: second.posHint))
        let ann = try XCTUnwrap(AnnotationDeriver.derive(ops: [creation], paragraphs: ["k7m3": para]).first)

        let accept = try makeWriter().makeAccept(
            for: ann, currentParagraph: para,
            verifyingAgainst: .init(ops: [creation], amendments: .honourEverything))

        XCTAssertEqual(accept.changes.first?.prior, para)
        XCTAssertEqual(accept.changes.first?.next, "It was dark, very very dark.")
    }

    /// Reopen & Revert of a suggestion no accept ever spliced (the writer
    /// typed it): a status-only `claudeAcceptRevert` — the note reopens and
    /// the writer's words stay, as on the Mac.
    func test_reopenAndRevert_ofAHandTypedAccept_reopensAndLeavesTheText() throws {
        let creation = Op(
            opId: "01ATYPED0CREATION", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
            device: "mac", session: "s", kind: .claudeSuggestion,
            changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: "Alpha original.",
                                         next: "Alpha SUGGESTED.")],
            provenance: Op.Provenance(sessionId: "s", annotationBody: "b"))
        let open = try XCTUnwrap(AnnotationDeriver.derive(
            ops: [creation], paragraphs: ["k7m3": "Alpha SUGGESTED."]).first)
        let writer = makeWriter()
        // The judged read holds the writer's hand-typed paragraph (#153 S4:
        // the accept reads its paragraph from the read, not the caller).
        let read = [handTyped("01ATYPED1BURST", "Alpha SUGGESTED."), creation]
        let accept = try writer.makeAccept(
            for: open, verifyingAgainst: .init(ops: read, amendments: .honourEverything))
        XCTAssertEqual(accept.changes, [], "premise: status-only")
        let ops = [creation, accept]
        let accepted = try XCTUnwrap(AnnotationDeriver.derive(
            ops: ops, paragraphs: ["k7m3": "Alpha SUGGESTED."]).first)
        XCTAssertEqual(accepted.status, .accepted, "premise")
        XCTAssertNil(AnnotationWriter.acceptToRevert(annotationId: accepted.id, in: ops))

        let revert = try writer.makeRevert(
            for: accepted, in: ops, currentParagraph: "Alpha SUGGESTED.")

        XCTAssertEqual(revert.kind, .claudeAcceptRevert)
        XCTAssertEqual(revert.changes, [])
        XCTAssertEqual(revert.provenance?.sourceAnnotationId, accepted.id)
        XCTAssertEqual(AnnotationDeriver.derive(
            ops: ops + [revert], paragraphs: ["k7m3": "Alpha SUGGESTED."]).first?.status, .open)
    }

    /// The hand-typed arm: the writer's paragraph already reads as the
    /// suggestion, with no accept in the log — nothing to write.
    func test_makeAccept_aParagraphAlreadyReadingAsTheSuggestion_isStatusOnly() throws {
        let creation = Op(
            opId: "01TYPEDCREATION", docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
            device: "mac", session: "s", kind: .claudeSuggestion,
            changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: "Alpha original.",
                                         next: "Alpha SUGGESTED.")],
            provenance: Op.Provenance(sessionId: "s", annotationBody: "b"))
        let ann = try XCTUnwrap(AnnotationDeriver.derive(
            ops: [creation], paragraphs: ["k7m3": "Alpha SUGGESTED."]).first)

        let accept = try makeWriter().makeAccept(
            for: ann, verifyingAgainst: .init(
                ops: [handTyped("01TYPED1BURST", "Alpha SUGGESTED."), creation],
                amendments: .honourEverything))

        XCTAssertEqual(accept.changes, [])
    }

    /// The writer's own line putting `text` in the paragraph, as a judged
    /// read carries it.
    private func handTyped(_ opId: String, _ text: String) -> Op {
        Op(opId: opId, docId: docId, at: Date(timeIntervalSince1970: 1_699_000_000),
           device: "mac", session: "s", kind: .typingBurst,
           changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: "Alpha original.", next: text)],
           provenance: Op.Provenance(sessionId: "s"))
    }

    /// Span-anchored (sub-paragraph) suggestion: the phone accept must SPLICE the
    /// bare replacement into the current paragraph (shared `SuggestionSplice`),
    /// not replace the whole paragraph with the bare word. Mirrors the Mac.
    func test_makeAccept_spanSuggestion_splicesOnlyTheSpan() throws {
        let para = "She was very angry."
        // Span over "very angry" (grapheme offsets 8..<18).
        let span = SpanAnchorResolver.capture(in: para, range: 8..<18)
        let creation = Op(
            opId: "01SPANSUGGESTION", docId: docId,
            at: Date(timeIntervalSince1970: 1_699_000_000),
            device: "mac", session: "s", kind: .claudeSuggestion,
            // The op stores the BARE suggested text.
            changes: [Op.ParagraphChange(
                paragraphId: "k7m3", prior: para, next: "furious")],
            provenance: Op.Provenance(
                sessionId: "s", annotationBody: "tighten",
                spanQuote: span.quote, spanPrefix: span.prefix,
                spanSuffix: span.suffix, spanPosHint: span.posHint))

        let ann = AnnotationDeriver.derive(
            ops: [creation], paragraphs: ["k7m3": para]).first!
        XCTAssertEqual(ann.suggestedText, "furious",
            "bare suggestion is stored for display")

        let writer = makeWriter()
        let accept = try writer.makeAccept(for: ann, currentParagraph: para)

        XCTAssertEqual(accept.changes.first?.next, "She was furious.",
            "phone accept must splice the span into the current paragraph")

        // Round-trip: replay materializes the spliced paragraph.
        XCTAssertEqual(
            Deriver.derive(ops: [opening(para), creation, accept]).paragraphs["k7m3"],
            "She was furious.")
    }

    // MARK: - 3. Accept of a non-suggestion is empty-changes

    func test_makeAccept_comment_producesEmptyChanges() throws {
        let writer = makeWriter()
        let accept = try writer.makeAccept(for: commentAnnotation())
        XCTAssertEqual(accept.kind, .claudeAccept)
        XCTAssertEqual(accept.changes, [],
                       "a comment accept must not fabricate a manuscript change")
    }

    /// Fail loud: a malformed suggestion (nil suggestedText) THROWS rather than
    /// emitting an empty-changes accept that would mark the annotation accepted
    /// while materializing nothing (silent manuscript data loss).
    func test_makeAccept_malformedSuggestion_throws() {
        let malformed = Annotation(
            id: "01MALFORMED", kind: .suggestedChange, paragraphId: "k7m3",
            body: "x", suggestedText: nil, priorText: "old",
            createdAt: Date(), createdBySession: nil,
            status: .open, userResponse: nil, resolvedAt: nil, isStale: false)
        // Disable the Debug assertion so we can exercise the thrown error without
        // aborting the test process; production keeps the loud assert.
        var writer = makeWriter()
        writer.assertOnMalformed = false
        XCTAssertThrowsError(try writer.makeAccept(for: malformed)) { error in
            guard case AnnotationWriter.WriteError.malformedSuggestion(let id) = error else {
                return XCTFail("expected .malformedSuggestion, got \(error)")
            }
            XCTAssertEqual(id, "01MALFORMED")
        }
    }

    // MARK: - 4. Provenance forensic fields + replay-invariance

    func test_provenanceFields_populated_andIgnoredByReplay() async throws {
        let writer = makeWriter()
        let op = writer.makeReject(for: commentAnnotation(), reason: "nope")
        XCTAssertEqual(op.provenance?.appVersion, appVersion)
        XCTAssertEqual(op.provenance?.osVersion, osVersion)

        // Round-trips through JSONLAppendStore<Op> encode/decode unchanged.
        let roundTripped = try decodeOp(try encodeOp(op))
        XCTAssertEqual(roundTripped, op)

        // Replay is identical whether or not the forensic fields are present —
        // they're ignored by the deriver (a reject contributes nothing either way).
        let withFields = Deriver.derive(ops: [op])
        let strippedProvenance = Op.Provenance(
            sourceAnnotationId: op.provenance?.sourceAnnotationId,
            userResponse: op.provenance?.userResponse)
        let stripped = Op(
            opId: op.opId, docId: op.docId, at: op.at, device: op.device,
            session: op.session, kind: op.kind, changes: op.changes,
            sequence: op.sequence, provenance: strippedProvenance)
        let withoutFields = Deriver.derive(ops: [stripped])
        XCTAssertEqual(withFields, withoutFields)
    }

    // MARK: - 5. The chained append lands at the per-device op-log path

    func test_reject_appendsToPerDeviceOpLogFile() async throws {
        let projectRoot = try makeProjectRoot("AnnotationWriterTests")

        let writer = makeWriter(projectRoot: projectRoot)
        let ann = commentAnnotation()
        let appended = try await writer.reject(ann, reason: "off-voice")

        // The file must exist at .maugham/ops/<docId>.<slug>.jsonl (docId already
        // carries its full form; OpLogStore does NOT add a prefix).
        let expectedURL = opLogURL(in: projectRoot)
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedURL.path),
                      "op-log file should exist at the per-device path")

        // Load it back through JSONLAppendStore<Op> and confirm the op matches.
        let store = JSONLAppendStore<Op>(fileURL: expectedURL)
        let loaded = try await store.load()
        XCTAssertEqual(loaded.count, 1, "one op — the seal is not an element")
        XCTAssertEqual(loaded.first, appended)
        XCTAssertEqual(loaded.first?.provenance?.sourceAnnotationId, ann.id)
        XCTAssertEqual(loaded.first?.provenance?.userResponse, "off-voice")
    }

    // MARK: - 6. The chain (task 8)

    /// Every op links to the head this phone verified, and a seal signs it on
    /// the spot — so the SECOND op's `prev` is the first op's SEAL, which is the
    /// head by then. The Mac's own reader sees two ops and no seals.
    func test_everyOpIsChainedAndSealedOnTheSpot() async throws {
        let projectRoot = try makeProjectRoot("AnnotationWriterChain")
        let writer = makeWriter(projectRoot: projectRoot)
        let ann = commentAnnotation()
        let first = try await writer.reject(ann, reason: "off-voice")
        let second = try await writer.archive(ann)

        let url = opLogURL(in: projectRoot)
        let lines = try lines(in: url)
        XCTAssertEqual(lines.count, 4, "an op and a seal for each of the two ops")

        XCTAssertEqual(OpLogChain.prev(ofLine: lines[0]) ?? nil, OpLogChain.genesis,
                       "the first line of a fresh file chains to the genesis sentinel")
        let firstSeal = try XCTUnwrap(OpLogChain.Seal.parse(lines[1]))
        XCTAssertTrue(firstSeal.verifies())
        XCTAssertEqual(firstSeal.key, identity.fingerprint)
        XCTAssertEqual(firstSeal.head, OpLogChain.lineHash(lines[0]))

        XCTAssertEqual(OpLogChain.prev(ofLine: lines[2]) ?? nil,
                       OpLogChain.lineHash(lines[1]),
                       "the second op chains onto the head — the seal that preceded it")
        let secondSeal = try XCTUnwrap(OpLogChain.Seal.parse(lines[3]))
        XCTAssertTrue(secondSeal.verifies())
        XCTAssertEqual(secondSeal.head, OpLogChain.lineHash(lines[2]))

        let loaded = try await JSONLAppendStore<Op>(fileURL: url).load()
        XCTAssertEqual(loaded.map(\.opId), [first, second].map(\.opId).sorted(),
                       "the Mac reader sees two ops and no seals")
    }

    /// A phone with no key is a state, not a failure: the ops are written,
    /// chained to each other, and nothing throws — there is simply no seal.
    func test_aPhoneWithNoKeyChainsItsOpsAndSealsNothing() async throws {
        let projectRoot = try makeProjectRoot("AnnotationWriterUnsigned")
        let unsigned = DeviceIdentity.unsignedForTesting(token: Data(repeating: 7, count: 32))
        let writer = makeWriter(projectRoot: projectRoot, identity: unsigned)
        let ann = commentAnnotation()
        _ = try await writer.reject(ann, reason: "no")
        _ = try await writer.archive(ann)

        let url = opLogURL(in: projectRoot, slug: unsigned.slug)
        let lines = try lines(in: url)
        XCTAssertEqual(lines.count, 2, "two ops, no seals")
        XCTAssertEqual(OpLogChain.prev(ofLine: lines[1]) ?? nil,
                       OpLogChain.lineHash(lines[0]))
        let loaded = try await JSONLAppendStore<Op>(fileURL: url).load()
        XCTAssertEqual(loaded.count, 2)
    }

    /// The op's `device` field and the stream's own filename come from ONE
    /// name — the identity's. Two spellings could file an op under a device
    /// whose key never signed it.
    func test_theOpsDeviceIsTheIdentityThatSignedIt() async throws {
        let projectRoot = try makeProjectRoot("AnnotationWriterName")
        let writer = makeWriter(projectRoot: projectRoot)
        let appended = try await writer.reject(commentAnnotation(), reason: "no")

        XCTAssertEqual(appended.device, identity.deviceId)
        let url = opLogURL(in: projectRoot)
        XCTAssertEqual(url.lastPathComponent,
                       "\(docId).\(identity.slug.raw).jsonl")
        let seal = try XCTUnwrap(OpLogChain.Seal.parse(try lines(in: url)[1]))
        XCTAssertEqual(seal.key, identity.fingerprint)
    }
}
