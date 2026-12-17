import XCTest
@testable import Maugham
@testable import MaughamCore

/// M1 — sequence keyframing (ADR 0016 / growth spec §4). Burst ops carry
/// `sequence` only when the writer changed the ordering (or, in a log with no
/// order at all, on the first burst after load); otherwise nil (deriver carries
/// forward). The first-burst anchor and the keyframe floor were retired in
/// hardening batch 3 Task 1d: an order the writer did not change, written by a
/// Mac that had not read another's new paragraph, took it out of the text.
@MainActor
final class SequenceKeyframingTests: XCTestCase {

    private var projectURL: URL!

    override func setUp() async throws {
        projectURL = TestTemp.root
            .appendingPathComponent("keyframing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent("manuscript"),
            withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: projectURL)
    }

    /// Real .md + Bootstrap-minted 4-char anchors (tripwire 8): every test
    /// here crosses the .md ↔ op-log boundary via Document.load.
    private func makeDoc(
        paragraphs: [String] = ["First paragraph.", "Second paragraph.", "Third paragraph."]
    ) async throws -> Document {
        let url = projectURL.appendingPathComponent("manuscript/doc.md")
        try paragraphs.joined(separator: "\n\n")
            .write(to: url, atomically: true, encoding: .utf8)
        return try await Document.load(
            url: url, device: "test-mac", session: "s1", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
    }

    private func lastBurst(of doc: Document) -> Op? {
        doc.opLogSnapshot.last { $0.kind == .typingBurst }
    }

    // T1, and spec §4.1 rule 3 retired (Task 1d): the bootstrap's order is the
    // log's anchor, so the first burst after load carries none either.
    func test_textOnlyBurst_omitsSequence() async throws {
        let doc = try await makeDoc()
        let id = doc.sequence[0]

        doc.setParagraph(id: id, text: "First paragraph, edited.")
        try await doc.flushBurstNow()
        XCTAssertNil(lastBurst(of: doc)?.sequence,
                     "the first burst after load carries no order the writer did not change")

        // Second, text-only burst: ordering unchanged → nil.
        doc.setParagraph(id: id, text: "First paragraph, edited twice.")
        try await doc.flushBurstNow()
        XCTAssertNil(lastBurst(of: doc)?.sequence,
                     "text-only burst must omit the redundant sequence")
        await doc.close()
    }

    // T2 — every ordering mutator re-arms sequence capture.
    func test_orderingChange_capturesSequence() async throws {
        let doc = try await makeDoc()

        // A text-only burst first, so each case below isolates its mutator.
        doc.setParagraph(id: doc.sequence[0], text: "Edited 0.")
        try await doc.flushBurstNow()

        // insertParagraph
        _ = doc.insertParagraph(after: doc.sequence[0], text: "Inserted.")
        try await doc.flushBurstNow()
        XCTAssertEqual(lastBurst(of: doc)?.sequence, doc.sequence,
                       "insertParagraph must put sequence on the next burst")

        // deleteParagraph
        doc.deleteParagraph(id: doc.sequence[1])
        try await doc.flushBurstNow()
        XCTAssertEqual(lastBurst(of: doc)?.sequence, doc.sequence,
                       "deleteParagraph must put sequence on the next burst")

        // reorder — emits no op itself; needs a pending change to flush with.
        doc.reorder(sequence: doc.sequence.reversed())
        doc.setParagraph(id: doc.sequence[0], text: "Edited after reorder.")
        try await doc.flushBurstNow()
        XCTAssertEqual(lastBurst(of: doc)?.sequence, doc.sequence,
                       "reorder must put sequence on the next burst")

        // setFullText with a paragraph split (sequenceChanged path).
        let split = doc.displayText
            .replacingOccurrences(of: "Edited after reorder.",
                                  with: "Edited after reorder.\n\nBrand new split paragraph.")
        doc.setFullText(split)
        try await doc.flushBurstNow()
        XCTAssertEqual(lastBurst(of: doc)?.sequence, doc.sequence,
                       "setFullText with sequenceChanged must capture sequence")
        await doc.close()
    }

    // T6, re-argued (Task 1d): the keyframe floor is retired. Its burst
    // restated this Mac's order, which took out another Mac's paragraphs this
    // one had not read yet. Every reader still finds an order: the bootstrap
    // carries one and every ordering change carries one (§4.3).
    func test_noKeyframeFloor_plainTypingNeverCarriesTheOrder() async throws {
        let doc = try await makeDoc()
        let id = doc.sequence[0]
        for i in 0...60 {
            doc.setParagraph(id: id, text: "v\(i)")
            try await doc.flushBurstNow()
            XCTAssertNil(lastBurst(of: doc)?.sequence, "burst \(i)")
        }
        await doc.close()
    }

    /// Reconstruct the pre-M1 "full capture" twin of a keyframed log.
    private func fullCaptureTwin(of ops: [Op]) -> [Op] {
        var last: [String]? = nil
        return ops.sorted { $0.opId < $1.opId }.map { op in
            if let s = op.sequence { last = s; return op }
            guard op.kind == .typingBurst, let carried = last else { return op }
            return Op(opId: op.opId, docId: op.docId, at: op.at,
                      device: op.device, session: op.session, kind: op.kind,
                      changes: op.changes, sequence: carried,
                      provenance: op.provenance)
        }
    }

    // T3 — parity with full capture, including rewind state at EVERY cursor.
    func test_keyframedLog_derivesIdenticalToFullCapture() async throws {
        let doc = try await makeDoc()
        // Edit script mixing text-only bursts and ordering changes.
        doc.setParagraph(id: doc.sequence[0], text: "alpha edit")
        try await doc.flushBurstNow()
        doc.setParagraph(id: doc.sequence[1], text: "beta edit")
        try await doc.flushBurstNow()                       // nil-sequence burst
        _ = doc.insertParagraph(after: doc.sequence[1], text: "gamma inserted")
        try await doc.flushBurstNow()                       // keyframe
        doc.setParagraph(id: doc.sequence[2], text: "gamma edited")
        try await doc.flushBurstNow()                       // nil-sequence burst
        doc.deleteParagraph(id: doc.sequence[0])
        try await doc.flushBurstNow()                       // keyframe
        doc.setParagraph(id: doc.sequence[0], text: "delta edit")
        try await doc.flushBurstNow()                       // nil-sequence burst

        // Snapshot BEFORE close: close() husks the in-memory mirror
        // (opLogSnapshot goes empty on a closed doc by design).
        let keyframed = doc.opLogSnapshot.sorted { $0.opId < $1.opId }
        await doc.close()

        XCTAssertTrue(keyframed.contains { $0.kind == .typingBurst && $0.sequence == nil },
                      "script must actually produce keyframed (nil) bursts")
        let full = fullCaptureTwin(of: keyframed)

        // Full-log parity. The order witness (`orderVouch`, plan 2a Task 5b)
        // names the newest line carrying the order, and the twin stamps the
        // order on lines the keyframed log leaves nil, so it is compared on
        // its membership half only.
        func parity(_ a: Deriver.DerivedState, _ b: Deriver.DerivedState) -> Bool {
            var a = a, b = b
            guard a.orderVouch?.removed?.map(\.paragraphId) == b.orderVouch?.removed?.map(\.paragraphId)
            else { return false }
            a.orderVouch = nil; b.orderVouch = nil
            return a == b
        }
        XCTAssertTrue(parity(Deriver.derive(ops: keyframed), Deriver.derive(ops: full)))

        // Rewind parity at EVERY cursor (derive(ops:upTo:) folds the prefix).
        for op in keyframed {
            let cursor = RewindCursor.atOp(opId: op.opId, at: op.at)
            XCTAssertTrue(parity(
                Deriver.derive(ops: keyframed, upTo: cursor),
                Deriver.derive(ops: full, upTo: cursor)),
                "state-at-cursor must be exact at op \(op.opId)")
        }
    }

    // T4 — cross-device improvement, pinned so nobody "fixes" it back:
    // B reorders; A's LATER text-only burst is sequence-nil → B's order survives.
    // (Pre-M1, A's burst stamped a stale full sequence and reverted B.)
    func test_concurrentReorder_survivesTextOnlyBurstMerge() async throws {
        let store = OpLogStore(projectURL: projectURL)
        let docId = "doc-t4"
        func op(_ opId: String, device: String, kind: OpKind,
                changes: [Op.ParagraphChange] = [], sequence: [String]? = nil) -> Op {
            Op(opId: opId, docId: docId, at: Date(timeIntervalSince1970: 0),
               device: device, session: "s", kind: kind,
               changes: changes, sequence: sequence)
        }
        // opIds are deliberately lexicographically ordered ("01-boot" <
        // "02-reorder" < "03-text"): the deriver/merge sorts by opId string.
        // Shared history: bootstrap [p1, p2].
        try await store.append(op("01-boot", device: "deviceB", kind: .bootstrap,
            changes: [.init(paragraphId: "p1", prior: nil, next: "one"),
                      .init(paragraphId: "p2", prior: nil, next: "two")],
            sequence: ["p1", "p2"]))
        // B reorders → [p2, p1] (ordering change always carries sequence).
        try await store.append(op("02-reorder", device: "deviceB", kind: .typingBurst,
            changes: [], sequence: ["p2", "p1"]))
        // A types text-only with a LATER opId — keyframed → sequence nil.
        try await store.append(op("03-text", device: "deviceA", kind: .typingBurst,
            changes: [.init(paragraphId: "p1", prior: "one", next: "one edited")],
            sequence: nil))

        let derived = Deriver.derive(ops: try await store.load(docId: docId))
        XCTAssertEqual(derived.sequence, ["p2", "p1"],
                       "B's reorder must survive A's later text-only burst")
        XCTAssertEqual(derived.paragraphs["p1"], "one edited",
                       "A's text edit must still apply")
    }

    // T5 — spec §4.4: a fresh keyframed log always derives a non-empty
    // sequence, so nothing forces the doc to render empty on load.
    func test_freshLog_neverTriggersEmptySequenceRecovery() async throws {
        let doc = try await makeDoc()
        let id = doc.sequence[0]
        doc.setParagraph(id: id, text: "First, edited.")
        try await doc.flushBurstNow()
        doc.setParagraph(id: id, text: "First, edited again.")
        try await doc.flushBurstNow()                       // nil-sequence burst
        await doc.close()

        // The op-log alone (no .md help) must carry a non-empty sequence:
        // op #1 is the sequence-bearing bootstrap op.
        let ops = try await OpLogStore(projectURL: projectURL).load(docId: doc.docId)
        let derived = Deriver.derive(ops: ops)
        XCTAssertFalse(derived.sequence.isEmpty,
                       "keyframed fresh log must never derive an empty sequence")
        XCTAssertFalse(derived.paragraphs.isEmpty)

        // And reconcile() must treat that derived state as canonical: no orphan
        // paragraphs to drop, so sequence passes through unchanged.
        let reconciled = Document.reconcile(derived: derived)
        XCTAssertEqual(reconciled.sequence, derived.sequence,
                       "reconcile must not rewrite a keyframed log's ordering")

        // End-to-end: a fresh load shows the edited text.
        let reloaded = try await Document.load(
            url: doc.url, device: "test-mac", session: "s2", presenter: nil)
        XCTAssertTrue(reloaded.displayText.contains("First, edited again."))
        await reloaded.close()
    }

    // T7 — spec §4.2: on append failure `_orderingDirty` survives; the next
    // successful flush still carries sequence. Uses the existing injection
    // seam OpLogStore.appendFailureForTesting — do not add another.
    func test_appendFailure_preservesOrderingDirty() async throws {
        struct Boom: Error {}
        let doc = try await makeDoc()
        // A text-only burst first.
        doc.setParagraph(id: doc.sequence[0], text: "warmup")
        try await doc.flushBurstNow()

        // Ordering change, then an injected append failure.
        _ = doc.insertParagraph(after: doc.sequence[0], text: "inserted")
        doc.opStore.appendFailureForTesting = Boom()
        do {
            try await doc.flushBurstNow()
            XCTFail("flush should rethrow the injected append failure")
        } catch is Boom {
            // expected: the injected failure propagates
        }

        // Recovery: the next successful flush must still carry the sequence.
        doc.opStore.appendFailureForTesting = nil
        try await doc.flushBurstNow()
        XCTAssertEqual(lastBurst(of: doc)?.sequence, doc.sequence,
                       "ordering signal must survive an append failure")
        await doc.close()
    }
}
