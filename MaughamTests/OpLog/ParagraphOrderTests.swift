import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A Mac's typing never drops another Mac's paragraphs** (hardening batch 3,
/// Task 1d; design `docs/superpowers/specs/2026-12-02-paragraph-order-step1-design.md`).
///
/// A line that carries `sequence` replaces the whole paragraph order, newest
/// opId wins, and the paragraphs it leaves out leave the text. So a line may
/// carry the order only when this Mac's writer changed it, and an open
/// document takes in a merge's order before it writes its own.
///
/// Two Macs here are two project folders, each with its own `Document` on its
/// own device stream. Sync is a copy of one Mac's own op-log files into the
/// other's folder, then the presenter's call (`handleExternalLogChange`).
@MainActor
final class ParagraphOrderTests: XCTestCase {

    private var macs: [Mac] = []

    override func tearDown() async throws {
        // The safety net (plan 5 Task 7) stays silent through every merge
        // and adoption here: no words leave a page unexplained. (The two
        // upgrade histories once excused here recorded an older build's
        // untold change; Task 7 fix round 1 explains it.)
        for mac in macs {
            XCTAssertEqual(mac.losses.map { [$0.paragraphId, $0.text] }, [],
                           "the safety net recorded a loss on \(mac.device)")
        }
        for mac in macs { await mac.doc?.close() }
        macs = []
        for rig in rigs { await rig.closeAll() }
        rigs = []
    }

    /// The shared rig (`Support/SyncRig.swift`); these tests keep their short names.
    typealias Mac = SyncMac

    /// Rigs this suite made; `tearDown` closes them with `macs`.
    private var rigs: [SyncRig] = []

    /// Two Macs on one book: A made it and closed it, iCloud copied the folder
    /// to B, and both have the chapter open again.
    private func twoMacs(_ md: String) async throws -> (Mac, Mac) {
        let rig = try await SyncRig.book(md, prefix: "ParagraphOrder")
        rigs.append(rig)
        return (rig.macs[0], rig.macs[1])
    }

    /// Both Macs' screens and both folders say `expected`.
    private func assertEverywhere(
        _ expected: String, _ a: Mac, _ b: Mac,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertEqual(a.doc.displayText, expected, "A's screen", file: file, line: line)
        XCTAssertEqual(b.doc.displayText, expected, "B's screen", file: file, line: line)
        let la = try await a.logged(), lb = try await b.logged()
        XCTAssertEqual(la, expected, "A's folder", file: file, line: line)
        XCTAssertEqual(lb, expected, "B's folder", file: file, line: line)
    }

    /// A's lines to B, B's to A, each merged.
    private func exchange(_ a: Mac, _ b: Mac) async throws {
        try await SyncRig().exchange(a, b)
    }

    // MARK: - The first burst after an open

    /// A opened the chapter before B's new paragraph arrived and typed one
    /// word; the burst is still pending when the paragraph syncs in.
    func test_aPeersNewParagraphSurvivesTheFirstWordsTypedAfterAnOpen() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        a.type("Alpha.", "Alpha typed.")
        try await exchange(a, b)
        try await assertEverywhere("Alpha typed.\n\nBeta.\n\nPeer new.\n\nGamma.", a, b)
    }

    /// The same, with A's first burst already written, after B's line.
    func test_aPeersNewParagraphSurvivesAFirstBurstWrittenAfterIt() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        a.type("Alpha.", "Alpha typed.")
        try await a.flush()
        try await exchange(a, b)
        try await assertEverywhere("Alpha typed.\n\nBeta.\n\nPeer new.\n\nGamma.", a, b)
    }

    /// B wrote eight paragraphs; A typed one word.
    func test_eightNewParagraphsSurviveOneWord() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        let eight = (1...8).map { "New \($0)." }
        b.type("Beta.", (["Beta."] + eight).joined(separator: "\n\n"))
        try await b.flush()
        a.type("Alpha.", "Alpha typed.")
        try await a.flush()
        try await exchange(a, b)
        try await assertEverywhere(
            (["Alpha typed.", "Beta."] + eight).joined(separator: "\n\n"), a, b)
    }

    /// Fix wave M4: a merge that leaves nothing unwritten owes no adoption,
    /// and the lines it brought are judged already: none is kept for a later
    /// adoption (an own line's alias) to be judged against.
    func test_aMergeWithNothingUnwrittenKeepsNoLinesForALaterAdoption() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        macs = [a, b]
        a.type("Beta.", "Beta, A.")
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        XCTAssertFalse(b.doc._adoptionOwed, "premise: nothing owed")
        XCTAssertEqual(b.doc.arrivedSinceAdoption.map(\.opId), [], "no stale arrived lines")
        XCTAssertEqual(b.doc.departedSinceAdoption.lines.map(\.opId), [], "no stale departed lines")
    }

    /// Fix wave M6: each unmatched copy's words, read from its own re-mint
    /// in one pass over the log (the last line of that id, the copy's last
    /// change in it); a copy whose re-mint is missing has none.
    func test_copyWordsReadsEachCopyFromItsOwnReMint() {
        func line(_ id: String, _ changes: [(String, String)]) -> Op {
            Op(opId: id, docId: "d_test", at: Date(timeIntervalSince1970: 0), device: "mac-b", session: "s",
               kind: .bootstrap, changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: nil, next: $0.1) })
        }
        let ops = [line("01A", [("aaaa", "Alpha.")]),
                   line("01B", [("bbbb", "Beta."), ("cccc", "Gamma."), ("bbbb", "Beta, again.")]),
                   line("01C", [("dddd", "Delta.")])]
        let words = Document.copyWords(
            [UnmatchedCopy(paragraphId: "bbbb", reMintOpId: "01B"), UnmatchedCopy(paragraphId: "cccc", reMintOpId: "01B"),
             UnmatchedCopy(paragraphId: "dddd", reMintOpId: "01C"), UnmatchedCopy(paragraphId: "eeee", reMintOpId: "01Z")],
            in: ops)
        XCTAssertEqual(words, ["bbbb": "Beta, again.", "cccc": "Gamma.", "dddd": "Delta."])
    }

    func test_aPeersDeletionStaysDeleted() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        b.type("\n\nBeta.", "")
        try await b.flush()
        a.type("Alpha.", "Alpha typed.")
        try await a.flush()
        try await exchange(a, b)
        try await assertEverywhere("Alpha typed.\n\nGamma.", a, b)
    }

    func test_aPeersReorderStands() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        let s = b.doc.sequence
        b.doc.reorder(sequence: [s[2], s[0], s[1]])
        try await b.flush()
        a.type("Alpha.", "Alpha typed.")
        try await a.flush()
        try await exchange(a, b)
        try await assertEverywhere("Gamma.\n\nAlpha typed.\n\nBeta.", a, b)
    }

    func test_theTailOfAPeersSplitSurvives() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta. Tail.\n\nGamma.")
        b.type("Beta. Tail.", "Beta.\n\nTail.")
        try await b.flush()
        a.type("Alpha.", "Alpha typed.")
        try await a.flush()
        try await exchange(a, b)
        try await assertEverywhere("Alpha typed.\n\nBeta.\n\nTail.\n\nGamma.", a, b)
    }

    /// One writer, two Macs: they wrote a paragraph on B and closed it, then
    /// opened the chapter on A and typed before B's line arrived.
    func test_oneWriterMovingBetweenMacs() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        b.type("Beta.", "Beta.\n\nWritten on B.")
        await b.doc.close()
        await a.doc.close()
        try await a.open()
        a.type("Alpha.", "Alpha typed on A.")
        try await a.flush()
        try b.send(to: a)
        try await a.merge()
        try a.send(to: b)
        try await b.open()
        try await assertEverywhere("Alpha typed on A.\n\nBeta.\n\nWritten on B.", a, b)
    }

    // MARK: - The keyframe floor

    /// Fifty-one bursts of plain typing while B's paragraph had not arrived.
    func test_manyBurstsOfTypingOfflineKeepAPeersParagraph() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        a.type("Alpha.", "Alpha 0.")
        try await a.flush()
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        for i in 1...51 {
            a.type("Alpha \(i - 1).", "Alpha \(i).")
            try await a.flush()
        }
        XCTAssertTrue(
            a.doc.opLogSnapshot.filter { $0.device == "mac-a" && $0.kind == .typingBurst }
                .allSatisfy { $0.sequence == nil },
            "plain typing carries no order")
        try await exchange(a, b)
        try await assertEverywhere("Alpha 51.\n\nBeta.\n\nPeer new.", a, b)
    }

    // MARK: - A flush during the merge

    /// Land `body` inside the merge's load: the trust table is stale, so the
    /// load resolves it off the main actor, and a main-actor task queued before
    /// the merge runs in that hop (`MergeTypingTests`' shape). `body` checks it
    /// ran before the merge's state was assigned.
    private func merge(
        _ mac: Mac, whileLoading body: @escaping @MainActor () async throws -> Void
    ) async throws {
        mac.doc.opStore.invalidateTrust()
        var merging = true, ranInside = false
        let task = Task { @MainActor in
            ranInside = merging
            try await body()
        }
        try await mac.merge()
        merging = false
        try await task.value
        XCTAssertTrue(ranInside, "premise: ran while the merge was suspended")
    }

    /// The burst timer (or ⌘S, or a compiler check: all `flushBurstNow`) fires
    /// in the merge with the first words typed after an open.
    func test_theFirstBurstFlushedDuringTheMergeKeepsThePeersParagraph() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        try b.send(to: a)
        try await merge(a) {
            XCTAssertFalse(a.doc.displayText.contains("Peer new."), "premise: before the merge")
            a.type("Alpha.", "Alpha typed.")
            try await a.flush()
        }
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await assertEverywhere("Alpha typed.\n\nBeta.\n\nPeer new.\n\nGamma.", a, b)
    }

    /// A Return in the merge, flushed in it: the order it carries is the merged one.
    func test_aReturnFlushedDuringTheMergeKeepsThePeersParagraph() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        a.type("Alpha.", "Alpha 0.")
        try await a.flush()
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        try b.send(to: a)
        try await merge(a) {
            XCTAssertFalse(a.doc.displayText.contains("Peer new."), "premise: before the merge")
            a.type("Alpha 0.", "Alpha 0.\n\nMine new.")
            try await a.flush()
        }
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await assertEverywhere(
            "Alpha 0.\n\nMine new.\n\nBeta.\n\nPeer new.\n\nGamma.", a, b)
    }

    /// A second presenter callback while the first merge is suspended.
    func test_aSecondMergeDuringTheFirstKeepsThePeersParagraph() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        a.type("Alpha.", "Alpha 0.")
        try await a.flush()
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        try b.send(to: a)
        try await merge(a) {
            XCTAssertFalse(a.doc.displayText.contains("Peer new."), "premise: before the merge")
            a.type("Alpha 0.", "Alpha 0.\n\nMine new.")
            try await a.merge()
        }
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await assertEverywhere(
            "Alpha 0.\n\nMine new.\n\nBeta.\n\nPeer new.\n\nGamma.", a, b)
    }

    /// Control (the review's m1): the second callback brings a line the first
    /// merge had not read when it suspended. The first does not take the
    /// second's paragraph back out as a deletion. Green with merges serialised
    /// and without (the load reads the files after the trust hop), so this pins
    /// the outcome, not the serialisation.
    func test_control_aSecondMergeBringingMoreDuringTheFirstKeepsBoth() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        b.type("Alpha.", "Alpha.\n\nFirst new.")
        try await b.flush()
        try b.send(to: a)
        try await merge(a) {
            b.type("Beta.", "Beta.\n\nSecond new.")
            try await b.flush()
            try b.send(to: a)
            try await a.merge()
        }
        XCTAssertEqual(
            a.doc.displayText, "Alpha.\n\nFirst new.\n\nBeta.\n\nSecond new.\n\nGamma.",
            "A's screen")
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await assertEverywhere(
            "Alpha.\n\nFirst new.\n\nBeta.\n\nSecond new.\n\nGamma.", a, b)
    }

    // MARK: - What the writer does still reaches every Mac (controls)

    private func assertReachesB(
        _ act: (Mac) -> Void, _ expected: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let (a, b) = try await twoMacs("Alpha. More.\n\nBeta.\n\nGamma.")
        act(a)
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await assertEverywhere(expected, a, b, file: file, line: line)
        // And after B, who took it in, types.
        b.type("Gamma.", "Gamma typed.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        try await assertEverywhere(
            expected.replacingOccurrences(of: "Gamma.", with: "Gamma typed."), a, b,
            file: file, line: line)
    }

    func test_control_aReturnReachesTheOtherMac() async throws {
        try await assertReachesB(
            { $0.type("Beta.", "Beta.\n\nNew.") }, "Alpha. More.\n\nBeta.\n\nNew.\n\nGamma.")
    }

    func test_control_aDeletionReachesTheOtherMac() async throws {
        try await assertReachesB({ $0.type("\n\nBeta.", "") }, "Alpha. More.\n\nGamma.")
    }

    func test_control_aMoveReachesTheOtherMac() async throws {
        try await assertReachesB({ mac in
            let s = mac.doc.sequence
            mac.doc.reorder(sequence: [s[2], s[0], s[1]])
        }, "Gamma.\n\nAlpha. More.\n\nBeta.")
    }

    func test_control_aSplitReachesTheOtherMac() async throws {
        try await assertReachesB(
            { $0.type("Alpha. More.", "Alpha.\n\nMore.") }, "Alpha.\n\nMore.\n\nBeta.\n\nGamma.")
    }

    func test_control_aPasteReachesTheOtherMac() async throws {
        try await assertReachesB(
            { $0.type("Beta.", "Beta.\n\nOne.\n\nTwo.\n\nThree.") },
            "Alpha. More.\n\nBeta.\n\nOne.\n\nTwo.\n\nThree.\n\nGamma.")
    }

    /// A log written before every burst carried an order has none, so the
    /// first burst after an open still writes one (the anchor stays).
    func test_control_aLogWithNoOrderIsAnchoredByTheFirstBurst() async throws {
        let (dir, url) = try makeTestProject(prefix: "ParagraphOrderLegacy", initialMd: "")
        let docId = "doc-test"
        let store = OpLogStore(projectURL: dir)
        for (id, text) in [("aaaa", "One."), ("bbbb", "Two.")] {
            try await store.append(Op(
                opId: ULID.generate(), docId: docId, at: Date(),
                device: "old-mac", session: "s", kind: .typingBurst,
                changes: [.init(paragraphId: id, prior: nil, next: text)],
                sequence: nil, provenance: nil))
        }
        try "One.\n\nTwo.".write(to: url, atomically: true, encoding: .utf8)
        let mac = Mac(device: "mac-a", dir: dir)
        try await mac.open()
        macs = [mac]
        XCTAssertEqual(mac.doc.docId, docId, "premise: the log's document")
        XCTAssertEqual(mac.doc.displayText, "One.\n\nTwo.", "premise: first-appearance order")
        mac.type("Two.", "Two typed.")
        try await mac.flush()
        let burst = try XCTUnwrap(mac.doc.opLogSnapshot.last { $0.kind == .typingBurst })
        XCTAssertEqual(burst.sequence, ["aaaa", "bbbb"], "the first burst anchors the order")
        mac.type("Two typed.", "Two typed again.")
        try await mac.flush()
        XCTAssertNil(mac.doc.opLogSnapshot.last { $0.kind == .typingBurst }?.sequence)
    }

    // MARK: - A partial-sync re-mint (Task 1d fix round, C1)

    /// A wrote the book and closed it; iCloud gave B the `.md` before
    /// `.maugham/ops/`, so B's open re-minted every id. A's real log arrives
    /// later. A's own Mac is not open: only its folder syncs.
    private func reMint(device: String = "mac-b", from a: Mac) throws -> Mac {
        try SyncRig().reMintedCopy(of: a, device: device)
    }

    private func bookWrittenOnA() async throws -> Mac {
        let (dirA, _) = try makeTestProject(prefix: "ParagraphOrderReMint", initialMd: "Alpha.\n\nBeta.")
        let a = Mac(device: "mac-a", dir: dirA)
        try await a.open()
        a.type("Beta.", "Beta. A typed.")
        try await a.flush()
        await a.doc.close()
        return a
    }

    /// B typed for an hour and its bursts are written; then A's log arrives.
    func test_reMint_typingWrittenBeforeTheRealLogArrivesStays() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        b.type("Alpha.", "Alpha typed on B for an hour.")
        try await b.flush()
        try a.send(to: b)
        try await b.merge()
        let expected = "Alpha typed on B for an hour.\n\nBeta. A typed."
        XCTAssertEqual(b.doc.displayText, expected, "B's screen")
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "B's folder")
    }

    /// The same, B's typing still pending when A's log arrives.
    func test_reMint_typingPendingWhenTheRealLogArrivesStays() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        b.type("Alpha.", "Alpha typed on B.")
        try a.send(to: b)
        try await b.merge()
        try await b.flush()
        let expected = "Alpha typed on B.\n\nBeta. A typed."
        XCTAssertEqual(b.doc.displayText, expected, "B's screen")
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "B's folder")
    }

    /// Plan 5 Task 5 (design Part 4): B's typing is still unsaved in a copy
    /// paragraph that is NOT the chapter's first when A's log arrives. Its
    /// copy is the original by its words, so the paragraph takes the
    /// original's place with B's words, and the unsaved entry is the
    /// original's: never the top of the chapter.
    func test_reMint_unsavedTypingInALaterParagraphTakesTheOriginalsPlace() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        let copyBeta = b.doc.sequence[1]
        b.type("Beta. A typed.", "Beta. A typed. B typed.")
        try a.send(to: b)
        try await b.merge()
        let original = try XCTUnwrap(b.doc.aliases[copyBeta], "premise: the copy aliases to A's Beta")
        let expected = "Alpha.\n\nBeta. A typed. B typed."
        XCTAssertEqual(b.doc.displayText, expected, "B's screen right after the merge: in place")
        XCTAssertEqual(b.doc.sequence.last, original, "the paragraph stands under the original's id")
        XCTAssertEqual(b.doc.sequence.count, 2, "once")
        // The merge writes the unsaved typing at once, under the original's
        // id, its prior what B saw.
        let line = try XCTUnwrap(b.doc.opLogSnapshot.last { $0.device == b.device && !$0.changes.isEmpty })
        XCTAssertEqual(line.changes.map(\.paragraphId), [original], "the unsaved typing is the original's now")
        XCTAssertEqual(line.changes.first?.prior, "Beta. A typed.", "its prior is what B saw")
        try await b.flush()
        XCTAssertEqual(b.doc.displayText, expected, "B's screen after its burst")
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "B's folder")
        XCTAssertEqual(b.doc.maughamNotes(), [], "typed on top of the version B saw: no note")
    }

    /// The same, where A typed on in Beta after the folder was copied, so
    /// B's unsaved typing replaces a version B never saw. The paragraph
    /// takes the original's place, and that version is told by "A later
    /// edit replaced this version." (Part 2's rule, judged on what B saw).
    func test_reMint_unsavedTypingOverAnUnseenOriginalVersionIsTold() async throws {
        let (dirA, _) = try makeTestProject(prefix: "ParagraphOrderReMintUnseen", initialMd: "Alpha.\n\nBeta.")
        let a = Mac(device: "mac-a", dir: dirA)
        try await a.open()
        a.type("Beta.", "Beta. A typed.")
        try await a.flush()
        try await a.doc.performAutosave()
        let b = try reMint(from: a)
        a.type("Beta. A typed.", "Beta. A typed on.")
        try await a.flush()
        await a.doc.close()
        try await b.open()
        macs = [b]
        let copyBeta = b.doc.sequence[1]
        b.type("Beta. A typed.", "Beta. A typed. B typed.")
        try a.send(to: b)
        try await b.merge()
        let original = try XCTUnwrap(b.doc.aliases[copyBeta], "premise: the copy aliases to A's Beta")
        XCTAssertEqual(b.doc.sequence.last, original, "in the original's place")
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Beta. A typed. B typed."], "B's words, in place")
        try await b.flush()
        let replaced = b.doc.maughamNotes().compactMap { note -> String? in
            guard case .replacedVersion(let facts) = note.kind else { return nil }
            return facts.replacedText
        }
        XCTAssertEqual(replaced, ["Beta. A typed on."], "A's unseen version is told")
    }

    /// Fix wave C1: B deletes a copy paragraph and leaves the deletion
    /// unsaved; A had typed on in the original after the folder was copied,
    /// so B never saw A's newest words. When A's history arrives the copy is
    /// read as the original, and its deletion is B's deletion of the
    /// original. But B saw only the copy's words: the removal does not cover
    /// A's newer version, so the original stands with A's words, on both
    /// devices, and nothing is lost. `typedFirst`: B typed in the copy before
    /// deleting it.
    private func anUnsavedDeletionOfACopyKeepsTheOriginalsUnseenWords(typedFirst: Bool) async throws {
        let (dirA, _) = try makeTestProject(prefix: "ParagraphOrderReMintDeleteUnseen", initialMd: "Alpha.\n\nBeta.")
        let a = Mac(device: "mac-a", dir: dirA)
        try await a.open()
        a.type("Beta.", "Beta. A typed.")
        try await a.flush()
        try await a.doc.performAutosave()
        let b = try reMint(from: a)
        a.type("Beta. A typed.", "Beta. A typed on.")
        try await a.flush()
        await a.doc.close()
        try await b.open()
        macs = [a, b]
        let copyBeta = b.doc.sequence[1]
        if typedFirst { b.type("Beta. A typed.", "Beta. A typed. B typed.") }
        b.doc.setFullText("Alpha.")
        try a.send(to: b)
        try await b.merge()
        XCTAssertNotNil(b.doc.aliases[copyBeta], "premise: the copy aliases to A's Beta")
        try await b.flush()
        try await a.open()
        try b.send(to: a); try await a.merge(); try await a.flush()
        try a.send(to: b); try await b.merge(); try await b.flush()
        let expected = "Alpha.\n\nBeta. A typed on."
        for m in [a, b] {
            XCTAssertEqual(m.doc.displayText, expected, "\(m.device)'s screen")
            let logged = try await m.logged()
            XCTAssertEqual(logged, expected, "\(m.device)'s folder")
        }
    }

    func test_reMint_anUnsavedDeletionOfACopyKeepsTheOriginalsUnseenWords() async throws {
        try await anUnsavedDeletionOfACopyKeepsTheOriginalsUnseenWords(typedFirst: false)
    }

    func test_reMint_anUnsavedDeletionOfATypedCopyKeepsTheOriginalsUnseenWords() async throws {
        try await anUnsavedDeletionOfACopyKeepsTheOriginalsUnseenWords(typedFirst: true)
    }

    /// Control for C1: A never changed the original after the copy, so B
    /// saw its words, and B's unsaved deletion of the copy sticks: the
    /// paragraph leaves on both devices.
    func test_reMint_anUnsavedDeletionOfACopyOfWordsBSawSticks() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [a, b]
        let copyBeta = b.doc.sequence[1]
        b.doc.setFullText("Alpha.")
        try a.send(to: b)
        try await b.merge()
        XCTAssertNotNil(b.doc.aliases[copyBeta], "premise: the copy aliases to A's Beta")
        try await b.flush()
        try await a.open()
        try b.send(to: a); try await a.merge(); try await a.flush()
        try a.send(to: b); try await b.merge(); try await b.flush()
        for m in [a, b] {
            XCTAssertEqual(m.doc.displayText, "Alpha.", "\(m.device)'s screen")
            let logged = try await m.logged()
            XCTAssertEqual(logged, "Alpha.", "\(m.device)'s folder")
        }
    }

    /// Control: the copy B types in matches no original (A's `.md` was ahead
    /// of its log and A typed on). The copy keeps its own id and the place
    /// the copy's order gives it; B's unsaved words stay in it.
    func test_reMint_unsavedTypingInAnUnmatchedCopyStaysWhereTheCopyHadIt() async throws {
        let (dirA, _) = try makeTestProject(
            prefix: "ParagraphOrderReMintUnmatched", initialMd: "Alpha.\n\nBeta.\n\nGamma.")
        let a = Mac(device: "mac-a", dir: dirA)
        try await a.open()
        a.type("Beta.", "Beta. A one.")
        try await a.doc.performAutosave()
        let b = try reMint(from: a)
        a.type("Beta. A one.", "Beta. A two.")
        try await a.flush()
        await a.doc.close()
        try await b.open()
        macs = [b]
        let copyBeta = b.doc.sequence[1]
        b.type("Beta. A one.", "Beta. A one. B typed.")
        try a.send(to: b)
        try await b.merge()
        XCTAssertNil(b.doc.aliases[copyBeta], "premise: the copy matches nothing")
        let page = b.page()
        XCTAssertEqual(page.map(\.text).filter { $0 != "Beta. A two." },
                       ["Alpha.", "Beta. A one. B typed.", "Gamma."], "the copy's place: \(page)")
        XCTAssertEqual(page.first { $0.text == "Beta. A one. B typed." }?.id, copyBeta, "under its own id")
        try await b.flush()
        let lb = try await b.logged()
        XCTAssertEqual(lb, b.page().map(\.text).joined(separator: "\n\n"), "B's folder agrees")
    }

    /// Fix round 1, I1: B is typing in its re-minted copy when A's real log
    /// arrives, and a key lands while the merge's own burst is being written.
    /// The screen still comes to show the paragraph once (the adoption the
    /// merge owed runs at the next settled burst), and nothing leaves the log.
    func test_reMint_aKeystrokeDuringTheMergesBurstStillShowsTheParagraphOnce() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        b.type("Alpha.", "Alpha typed on B.")
        try a.send(to: b)
        var landed = false
        b.doc.burstAppendDidLandForTesting = { @MainActor in
            landed = true
            b.type("Alpha typed on B.", "Alpha typed on B, more.")
        }
        try await b.merge()
        XCTAssertTrue(landed, "premise: a key landed inside the merge's burst")
        try await b.flush()
        let expected = "Alpha typed on B, more.\n\nBeta. A typed."
        XCTAssertEqual(b.doc.displayText, expected, "B's screen: one copy")
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "B's folder: nothing left the log")
    }

    /// **The window, as it still opens** (plan 5 Task 5). A copy stands
    /// beside its original only while an adoption is owed and the copy's id
    /// and its original's are both on the screen. When the history of a
    /// re-mint arrives, the merge now reads the copy as its original, so it
    /// shows once at once. What still opens the window is a late alias: a
    /// copy that matched nothing stands beside its original ("may appear
    /// twice"), A then gives the original the copy's words, so the copy now
    /// aliases onto it, and B is typing in the copy as that arrives, a key
    /// landing while the merge's own burst is written. B's screen shows the
    /// original (A's words) and the copy (B's) together.
    private func theWindow() async throws -> (a: Mac, b: Mac, copy: String, original: String) {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "ParagraphOrderWindow")
        let (a, b) = (rig.macs[0], rig.macs[1])
        macs = [a, b]
        await b.doc.close()
        a.type("Beta.", "Beta, typed on A.")
        try await a.doc.performAutosave()
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        try await b.open()
        a.type("Beta, typed on A.", "Beta, typed on A, and on.")
        try await a.flush()
        try await rig.settle()
        let copyId = try XCTUnwrap(b.page().first { $0.text == "Beta, typed on A." }?.id, "premise: the copy stands")
        let originalId = try XCTUnwrap(b.page().first { $0.text == "Beta, typed on A, and on." }?.id)
        XCTAssertNil(b.doc.aliases[copyId], "premise: the copy matches nothing yet")
        a.type("Beta, typed on A, and on.", "Beta, typed on A.")
        try await a.flush()
        b.type("Beta, typed on A.", "Beta, typed on A. B too.")
        try a.send(to: b)
        b.doc.burstAppendDidLandForTesting = { @MainActor in
            b.type("Beta, typed on A. B too.", "Beta, typed on A. B too, more.")
        }
        try await b.merge()
        b.doc.burstAppendDidLandForTesting = nil
        XCTAssertEqual(b.doc.aliases[copyId], originalId, "premise: the copy now aliases onto the original")
        XCTAssertTrue(b.doc._adoptionOwed, "premise: the adoption is owed")
        XCTAssertEqual(Set(b.page().map(\.text)), ["Alpha.", "Beta, typed on A.", "Beta, typed on A. B too, more."],
                       "premise: the window, copy beside original")
        XCTAssertTrue(b.page().contains { $0.id == copyId }, "premise: the copy's own id: \(b.page())")
        return (a, b, "Beta, typed on A. B too, more.", "Beta, typed on A.")
    }

    /// Fix round 2: inside that window the screen shows B's copy beside the
    /// original. B deletes the copy, the one with the newest words. The
    /// copy's id means the original in the log, and the original is still in
    /// the text, so nothing is removed: the original stays, and after the
    /// next burst the paragraph shows once.
    func test_reMint_deletingTheCopyInTheWindowKeepsTheOriginal() async throws {
        let (_, b, copy, original) = try await theWindow()
        let copyId = try XCTUnwrap(b.page().first { $0.text == copy }?.id)
        let originalId = try XCTUnwrap(b.page().first { $0.text == original }?.id)
        let linesBefore = b.doc.opLogSnapshot.count
        b.doc.setFullText(b.page().map(\.text).filter { $0 != copy }.joined(separator: "\n\n"))
        try await b.flush()
        let removals = b.doc.opLogSnapshot.dropFirst(linesBefore).flatMap { $0.removed ?? [] }
        XCTAssertFalse(removals.contains { $0.paragraphId == originalId }, "the original is not removed: \(removals)")
        XCTAssertTrue(removals.allSatisfy { $0.paragraphId == copyId && $0.isExact },
                      "a duplicate taken out removes only itself, exactly: \(removals)")
        // The page the writer left: the original, as they saw it; the
        // deleted copy's words, written or not, do not come back onto it.
        let expected = "Alpha.\n\n\(original)"
        XCTAssertEqual(b.doc.displayText, expected, "B's screen")
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "B's folder")
        XCTAssertEqual(b.doc.maughamNotes(), [], "nothing replaced unseen")
        await b.doc.close()
        try await b.open()
        XCTAssertEqual(b.doc.displayText, expected, "and on reload")
    }

    /// Task 5 fix round 2 (I-1): after the Critical's lines (the copy taken
    /// out exactly, the original typed in), B deletes the original too. The
    /// deletion sticks on both devices: the exact removal's line is the
    /// original's newest change, witnessed by B, so the door names it.
    func test_reMint_aLaterDeletionOfTheOriginalAfterTheCopysSticks() async throws {
        let (a, b, copy, original) = try await theWindow()
        let typedOriginal = "Beta, typed on A. R too."
        b.doc.setFullText(b.page().map { $0.text == original ? typedOriginal : $0.text }.joined(separator: "\n\n"))
        b.doc.setFullText(b.page().map(\.text).filter { $0 != copy }.joined(separator: "\n\n"))
        try await b.flush()
        XCTAssertEqual(b.doc.displayText, "Alpha.\n\n\(typedOriginal)", "premise: the Critical's page")
        let originalId = try XCTUnwrap(b.page().first { $0.text == typedOriginal }?.id)
        XCTAssertNotNil(b.doc.latestChange[originalId], "the copy's exact removal leaves the original its witness")
        b.doc.setFullText("Alpha.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await b.flush()
        for m in [a, b] {
            XCTAssertEqual(m.doc.displayText, "Alpha.", "\(m.device)'s screen")
            let logged = try await m.logged()
            XCTAssertEqual(logged, "Alpha.", "\(m.device)'s folder")
        }
    }

    /// The same, with a key landing while the copy's line is written, so the
    /// window stays open and no adoption re-reads the log: the next line is
    /// built from what B's own line left (`noteWritten`), and the original's
    /// newest change is still that line.
    func test_reMint_aLaterDeletionOfTheOriginalSticksWithTheWindowStillOpen() async throws {
        let (a, b, copy, original) = try await theWindow()
        let typedOriginal = "Beta, typed on A. R too."
        b.doc.setFullText(b.page().map { $0.text == original ? typedOriginal : $0.text }.joined(separator: "\n\n"))
        b.doc.setFullText(b.page().map(\.text).filter { $0 != copy }.joined(separator: "\n\n"))
        let originalId = try XCTUnwrap(b.page().first { $0.text == typedOriginal }?.id)
        b.doc.burstAppendDidLandForTesting = { @MainActor in b.type("Alpha.", "Alpha, kept open.") }
        try await b.flush()
        b.doc.burstAppendDidLandForTesting = nil
        XCTAssertTrue(b.doc._adoptionOwed, "premise: the window is still open")
        XCTAssertEqual(b.doc.displayText, "Alpha, kept open.\n\n\(typedOriginal)", "premise")
        XCTAssertNotNil(b.doc.latestChange[originalId], "the copy's exact removal leaves the original its witness")
        b.doc.setFullText("Alpha, kept open.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await b.flush()
        for m in [a, b] {
            XCTAssertEqual(m.doc.displayText, "Alpha, kept open.", "\(m.device)'s screen")
            let logged = try await m.logged()
            XCTAssertEqual(logged, "Alpha, kept open.", "\(m.device)'s folder")
        }
    }

    /// Task 5 fix round 2 (I-2): A types in the original before B's line
    /// reaches it; B, in the window, takes the copy out, and its line is
    /// later in clock order. B's line re-writes the original as B saw it,
    /// but the fold lands that only where it would not undo newer typing:
    /// its words are an older version the standing one descends from
    /// (`ParagraphMembership.noteReplaced`'s typed-on-top lineage), so A's
    /// typing stands on both devices and nothing is told. `seenB`: A merged
    /// B's window words before typing on them, or typed on its own.
    private func newerTypingOnTheOriginalSurvivesTheCopysRemoval(seenB: Bool) async throws {
        let (a, b, copy, original) = try await theWindow()
        if seenB {
            try b.send(to: a); try await a.merge(); try await a.flush()
        }
        let aBefore = try XCTUnwrap(a.page().first { $0.text.hasPrefix(original) && $0.text != "Alpha." }?.text)
        XCTAssertEqual(a.page().count, 2, "premise: A shows the paragraph once: \(a.page())")
        let aTyped = aBefore + " A on."
        a.type(aBefore, aTyped)
        try await a.flush()
        let originalId = try XCTUnwrap(b.page().first { $0.text == original }?.id)
        let linesBefore = b.doc.opLogSnapshot.count
        b.doc.setFullText(b.page().map(\.text).filter { $0 != copy }.joined(separator: "\n\n"))
        try await b.flush()
        let bLine = try XCTUnwrap(b.doc.opLogSnapshot.dropFirst(linesBefore).last)
        XCTAssertEqual(bLine.changes.first { $0.paragraphId == originalId }?.next, original,
                       "premise: B's line re-writes the original as B saw it")
        let aLine = try XCTUnwrap(a.doc.opLogSnapshot.last { $0.device == a.device && !$0.changes.isEmpty })
        XCTAssertGreaterThan(bLine.opId, aLine.opId, "premise: B's line is later in clock order")
        for _ in 0..<3 {
            try b.send(to: a); try await a.merge(); try await a.flush()
            try a.send(to: b); try await b.merge(); try await b.flush()
        }
        let expected = "Alpha.\n\n\(aTyped)"
        for m in [a, b] {
            XCTAssertEqual(m.doc.displayText, expected, "\(m.device)'s screen")
            let logged = try await m.logged()
            XCTAssertEqual(logged, expected, "\(m.device)'s folder")
            XCTAssertEqual(m.doc.maughamNotes().map(\.kind.name), [], "nothing told on \(m.device)")
        }
    }

    func test_reMint_takingTheCopyOutNeverRevertsTheOtherDevicesNewerTyping() async throws {
        try await newerTypingOnTheOriginalSurvivesTheCopysRemoval(seenB: false)
    }

    func test_reMint_takingTheCopyOutNeverRevertsTypingOnTheCopysWords() async throws {
        try await newerTypingOnTheOriginalSurvivesTheCopysRemoval(seenB: true)
    }

    /// Task 5 fix round 2 (Minor), end to end: in the window the original is
    /// deleted by id (`deleteParagraph`, what Remove This One presses), the
    /// copy kept. The paragraph stands once with the copy's words on both
    /// devices; the original's emptying is not written onto it.
    func test_reMint_deletingTheOriginalByIdInTheWindowLeavesTheCopysWords() async throws {
        let (a, b, copy, original) = try await theWindow()
        let originalId = try XCTUnwrap(b.page().first { $0.text == original }?.id)
        b.doc.deleteParagraph(id: originalId)
        try await b.flush()
        try b.send(to: a); try await a.merge(); try await a.flush()
        try a.send(to: b); try await b.merge(); try await b.flush()
        let expected = "Alpha.\n\n\(copy)"
        for m in [a, b] {
            XCTAssertEqual(m.doc.displayText, expected, "\(m.device)'s screen")
            let logged = try await m.logged()
            XCTAssertEqual(logged, expected, "\(m.device)'s folder")
        }
    }

    /// Task 5 fix round 1 (I1): in the window a note on the copy is read on
    /// the original it aliases onto. The writer takes the original out and
    /// keeps the copy: the paragraph's words are still on the screen, so
    /// nothing is removed and the note is not archived; it stands on the
    /// paragraph that stays, on both devices.
    func test_reMint_takingTheOriginalOutInTheWindowKeepsTheNoteOnTheCopy() async throws {
        let (a, b, copy, original) = try await theWindow()
        let copyId = try XCTUnwrap(b.page().first { $0.text == copy }?.id)
        let originalId = try XCTUnwrap(b.page().first { $0.text == original }?.id)
        let noteId = try await b.doc.addAnnotation(kind: .comment, paragraphId: copyId, body: "Tighten this.")
        let linesBefore = b.doc.opLogSnapshot.count
        b.doc.setFullText(b.page().map(\.text).filter { $0 != original }.joined(separator: "\n\n"))
        try await b.flush()
        let removals = b.doc.opLogSnapshot.dropFirst(linesBefore).flatMap { $0.removed ?? [] }
        XCTAssertFalse(removals.contains { $0.paragraphId == originalId }, "the original's words stand: \(removals)")
        let expected = "Alpha.\n\n\(copy)"
        XCTAssertEqual(b.doc.displayText, expected, "B's screen")
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        for m in [a, b] {
            let logged = try await m.logged()
            XCTAssertEqual(logged, expected, "\(m.device)'s folder")
            let n = try XCTUnwrap(m.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == noteId },
                                  "the note on \(m.device)")
            XCTAssertEqual(n.status, .open, "not archived on \(m.device)")
        }
        XCTAssertEqual(a.doc.displayText, expected, "A's screen")
    }

    /// Task 5 fix round 1 (Critical): in the window B types in the original
    /// and then deletes the copy, its typing in the copy still unsaved, and a
    /// merge lands before the burst. The copy's unsaved entry must not be
    /// read onto the original: the original keeps B's typing and the copy
    /// stays deleted, on the screen, in the folder and on A.
    func test_reMint_aMergeInTheWindowKeepsTheTypingInTheOriginalAndTheDeletion() async throws {
        let (a, b, copy, original) = try await theWindow()
        let typedOriginal = "Beta, typed on A. R too."
        b.doc.setFullText(b.page().map { $0.text == original ? typedOriginal : $0.text }.joined(separator: "\n\n"))
        b.doc.setFullText(b.page().map(\.text).filter { $0 != copy }.joined(separator: "\n\n"))
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", typedOriginal], "premise: B's screen")
        a.type("Alpha.", "Alpha, A.")
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        let expected = "Alpha, A.\n\n\(typedOriginal)"
        XCTAssertEqual(b.doc.displayText, expected, "B's screen right after the merge")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await b.flush()
        for m in [a, b] {
            XCTAssertEqual(m.doc.displayText, expected, "\(m.device)'s screen")
            let logged = try await m.logged()
            XCTAssertEqual(logged, expected, "\(m.device)'s folder")
        }
    }

    /// Fix wave I1: a "may appear twice" copy stands beside its original,
    /// unmatched, and B deletes it by hand (not Remove This One). Later the
    /// rest of A's history gives the original the copy's words, so the copy
    /// aliases onto it. B's removal named the copy while it was nobody's
    /// alias, so it means that id alone: the original stands once, on both
    /// devices. `aSawTheRemoval`: A merged B's deletion before its typing;
    /// `crashed`: B died before its burst, and the open's crash recovery
    /// wrote the deletion from the pending file (FW-g).
    private func aHandDeletedUnmatchedCopyLeavesTheOriginal(
        aSawTheRemoval: Bool, crashed: Bool = false
    ) async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "ParagraphOrderUnmatchedDelete")
        rigs.append(rig)
        let (a, b) = (rig.macs[0], rig.macs[1])
        macs = [a, b]
        await b.doc.close()
        a.type("Beta.", "Beta, typed on A.")
        try await a.doc.performAutosave()
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        try await b.open()
        a.type("Beta, typed on A.", "Beta, typed on A, and on.")
        try await a.flush()
        try await rig.settle()
        let copyId = try XCTUnwrap(b.page().first { $0.text == "Beta, typed on A." }?.id, "premise: the copy stands")
        XCTAssertNil(b.doc.aliases[copyId], "premise: the copy matches nothing yet")
        let originalId = try XCTUnwrap(b.page().first { $0.text == "Beta, typed on A, and on." }?.id)
        let linesBefore = b.doc.opLogSnapshot.count
        b.doc.setFullText(b.page().map(\.text).filter { $0 != "Beta, typed on A." }.joined(separator: "\n\n"))
        if crashed {
            try await b.doc.performAutosave()
            try await b.crash()
        } else {
            try await b.flush()
        }
        let removals = b.doc.opLogSnapshot.dropFirst(linesBefore).flatMap { $0.removed ?? [] }
        XCTAssertEqual(removals.map(\.paragraphId), [copyId], "premise: the copy's removal")
        XCTAssertTrue(removals.allSatisfy(\.isExact), "an unmatched copy's removal is that id alone: \(removals)")
        if aSawTheRemoval { try b.send(to: a); try await a.merge(); try await a.flush() }
        a.type("Beta, typed on A, and on.", "Beta, typed on A.")
        try await a.flush()
        try await rig.settle()
        XCTAssertEqual(b.doc.aliases[copyId], originalId, "premise: the copy aliases onto the original now")
        let expected = "Alpha.\n\nBeta, typed on A."
        for m in [a, b] {
            XCTAssertEqual(m.doc.displayText, expected, "\(m.device)'s screen")
            let logged = try await m.logged()
            XCTAssertEqual(logged, expected, "\(m.device)'s folder")
        }
    }

    func test_reMint_aHandDeletedUnmatchedCopyLeavesTheOriginalWhenTheAliasArrivesLater() async throws {
        try await aHandDeletedUnmatchedCopyLeavesTheOriginal(aSawTheRemoval: false)
    }

    func test_reMint_aHandDeletedUnmatchedCopyLeavesTheOriginalWhenTheAliasFollowsTheRemoval() async throws {
        try await aHandDeletedUnmatchedCopyLeavesTheOriginal(aSawTheRemoval: true)
    }

    func test_reMint_anUnmatchedCopyDeletedBeforeACrashLeavesTheOriginal() async throws {
        try await aHandDeletedUnmatchedCopyLeavesTheOriginal(aSawTheRemoval: false, crashed: true)
    }

    /// Fix round 2: the copy and the original both taken out — a lone copy
    /// deleted. Its id resolves to the original, which the line removes: the
    /// paragraph leaves, and stays gone on reload.
    func test_reMint_deletingALoneCopyRemovesTheOriginal() async throws {
        let (_, b, _, _) = try await theWindow()
        b.doc.setFullText("Alpha.")
        XCTAssertEqual(b.doc.displayText, "Alpha.", "premise: both copies taken out")
        try await b.flush()
        XCTAssertFalse(b.doc._adoptionOwed, "premise: nothing owed after the settled burst")
        let lb = try await b.logged()
        XCTAssertEqual(lb, "Alpha.", "the paragraph leaves the log")
        XCTAssertEqual(b.doc.displayText, "Alpha.")
        await b.doc.close()
        try await b.open()
        XCTAssertEqual(b.doc.displayText, "Alpha.", "and stays gone on reload")
    }

    /// Fix round 2 (re-review N1): an adoption owed from an earlier merge
    /// and a new merge's own: one derive, not two.
    func test_reMint_anOwedAdoptionDerivesOncePerMerge() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        b.type("Alpha.", "Alpha typed on B.")
        try a.send(to: b)
        b.doc.burstAppendDidLandForTesting = { @MainActor in
            b.type("Alpha typed on B.", "Alpha typed on B, more.")
        }
        try await b.merge()
        XCTAssertTrue(b.doc._adoptionOwed, "premise: owed")
        try await a.open()
        a.type("Beta. A typed.", "Beta. A typed again.")
        try await a.flush()
        try a.send(to: b)
        let before = b.doc.adoptionDerivesForTesting
        try await b.merge()
        XCTAssertEqual(b.doc.adoptionDerivesForTesting - before, 1, "one derive for the merge")
        XCTAssertFalse(b.doc._adoptionOwed)
        macs = [a, b]
    }

    /// Final review F3 (I1): a merge with typing pending, in a step-2 log,
    /// runs at most one full derive of the log on the main actor (the
    /// burst's adoption); the merge's own derive runs off it, and its base
    /// is the order this Document already holds.
    func test_aMergeWithTypingPendingDerivesOnTheMainActorAtMostOnce() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        a.type("Alpha.", "Alpha typed.")
        try await a.flush()
        XCTAssertTrue(a.doc.opLogSnapshot.contains { $0.orderRule != nil }, "premise: a step-2 log")
        a.type("Gamma.", "Gamma typed.")
        try b.send(to: a)
        let before = a.doc.mainActorDerivesForTesting
        try await a.merge()
        XCTAssertLessThanOrEqual(a.doc.mainActorDerivesForTesting - before, 1)
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await assertEverywhere("Alpha typed.\n\nBeta.\n\nPeer new.\n\nGamma typed.", a, b)
    }

    /// Final review item 39: a merge with nothing unwritten puts the merged
    /// derive on the screen itself, so an adoption owed from before is done,
    /// and no later burst derives for it again.
    func test_aMergeWithNothingPendingSettlesAnOwedAdoption() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        b.type("Beta.", "Beta typed.")
        try await b.flush()
        a.doc._adoptionOwed = true
        try b.send(to: a)
        let before = a.doc.adoptionDerivesForTesting
        try await a.merge()
        XCTAssertFalse(a.doc._adoptionOwed)
        XCTAssertEqual(a.doc.adoptionDerivesForTesting, before, "no derive for it")
        XCTAssertEqual(a.doc.displayText, "Alpha.\n\nBeta typed.")
    }

    /// The rule itself: a removal is worked out through the aliases.
    func test_removalsResolveThroughTheAliases() async throws {
        let (dirA, _) = try makeTestProject(prefix: "ParagraphOrderAlias", initialMd: "Alpha.\n\nBeta.")
        let m = Mac(device: "mac-a", dir: dirA)
        try await m.open()
        macs = [m]
        let doc = m.doc!
        doc.aliases = ["cccc": "rrrr"]
        doc.orderTakenIn = ["cccc", "rrrr", "xxxx"]
        doc.latestChange = ["rrrr": "W-O", "cccc": "W-C", "xxxx": "W-X"]
        XCTAssertEqual(doc.removals(leavingOut: ["rrrr", "xxxx"], changes: [], opId: "SELF"), [],
                       "the copy out, its original kept: nothing removed")
        XCTAssertEqual(doc.removals(leavingOut: ["cccc", "xxxx"], changes: [], opId: "SELF"), [],
                       "the original out, its copy kept: nothing removed")
        XCTAssertEqual(doc.removals(leavingOut: ["xxxx"], changes: [], opId: "SELF"),
                       [.init(paragraphId: "rrrr", witness: "W-O")], "both out: the original, once")
        XCTAssertEqual(
            doc.removals(leavingOut: ["xxxx"],
                         changes: [.init(paragraphId: "cccc", prior: nil, next: "typed")], opId: "SELF"),
            [.init(paragraphId: "rrrr", witness: "SELF")], "the copy's words in this line witness it")
    }

    /// Task 5 fix round 2 (Minor): what a line carries when the writer takes
    /// out one of two paragraphs the log reads as one. `rrrr` is the root,
    /// `cccc` a copy aliased onto it; the log holds "Words, newer." for it.
    func test_lineChanges_aRootTakenOutWhileItsCopyStandsWritesNothingOntoIt() {
        let aliases = ["cccc": "rrrr"]
        let logged: (String) -> String? = { $0 == "rrrr" ? "Words, newer." : nil }
        // Remove This One on the root: deleteParagraph records it emptied.
        let pressed = Document.lineChanges(
            [.init(paragraphId: "rrrr", prior: "Words, newer.", next: "")],
            leavingOut: ["aaaa", "cccc"], taken: ["aaaa", "cccc", "rrrr"], aliases: aliases,
            screen: ["aaaa": "Alpha.", "cccc": "Words, newer."], logged: logged)
        XCTAssertEqual(pressed, [], "the paragraph stands once, with its words: nothing emptied")
        // The copy kept shows older words than the log: they are re-written
        // under the copy's id, which the log reads as the root.
        let older = Document.lineChanges(
            [.init(paragraphId: "rrrr", prior: "Words, newer.", next: "")],
            leavingOut: ["aaaa", "cccc"], taken: ["aaaa", "cccc", "rrrr"], aliases: aliases,
            screen: ["aaaa": "Alpha.", "cccc": "Words."], logged: logged)
        XCTAssertEqual(older, [.init(paragraphId: "cccc", prior: "Words, newer.", next: "Words.")])
        // The round 1 case, unchanged: the copy out, the root kept.
        let copyOut = Document.lineChanges(
            [.init(paragraphId: "cccc", prior: "Words, newer.", next: "Words, newer, typed.")],
            leavingOut: ["aaaa", "rrrr"], taken: ["aaaa", "cccc", "rrrr"], aliases: aliases,
            screen: ["aaaa": "Alpha.", "rrrr": "Words."], logged: logged)
        XCTAssertEqual(copyOut, [
            .init(paragraphId: "cccc", prior: "Words, newer.", next: "Words, newer, typed."),
            .init(paragraphId: "rrrr", prior: "Words, newer.", next: "Words."),
        ])
        // The kept paragraph typed in this line: its own change says it.
        let typedKept = Document.lineChanges(
            [.init(paragraphId: "cccc", prior: "Words.", next: "Words, typed.")],
            leavingOut: ["aaaa", "cccc"], taken: ["aaaa", "cccc", "rrrr"], aliases: aliases,
            screen: ["aaaa": "Alpha.", "cccc": "Words, typed."], logged: logged)
        XCTAssertEqual(typedKept, [.init(paragraphId: "cccc", prior: "Words.", next: "Words, typed.")])
    }

    /// Two re-mints: C's arrives at B too, beside A's real log.
    func test_reMint_twoReMintsAndTheRealLogArriveAndBsTypingStays() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        let c = try reMint(device: "mac-c", from: a)
        try await c.open()
        macs = [b, c]
        b.type("Alpha.", "Alpha typed on B.")
        try await b.flush()
        try c.send(to: b)
        try a.send(to: b)
        try await b.merge()
        let expected = "Alpha typed on B.\n\nBeta. A typed."
        XCTAssertEqual(b.doc.displayText, expected, "B's screen")
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "B's folder")
    }

    /// A made the book and closed it before typing, so its `.md` still names
    /// its ids; B's open seeds from it and its bootstrap REUSES A's ids. B
    /// types; A types on and presses Return. Both Macs' words stay: the merged
    /// order still names B's ids, so B's copy has not lost anything and the
    /// ordinary rebase applies (fix round 2, I-A).
    func test_reMint_thatReusedTheIdsMergesLikeAnyPeer() async throws {
        let (dirA, _) = try makeTestProject(prefix: "ParagraphOrderReuse", initialMd: "Alpha.\n\nBeta.")
        let a = Mac(device: "mac-a", dir: dirA)
        try await a.open()
        await a.doc.close()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        b.type("Alpha.", "Alpha typed on B.")
        try await b.flush()
        try await a.open()
        macs = [a, b]
        XCTAssertEqual(a.doc.sequence, b.doc.sequence, "premise: B's bootstrap reused A's ids")
        a.type("Beta.", "Beta typed on A later.")
        try await a.flush()
        a.type("Beta typed on A later.", "Beta typed on A later.\n\nA new para.")
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        try await assertEverywhere(
            "Alpha typed on B.\n\nBeta typed on A later.\n\nA new para.", a, b)
    }

    /// Three Macs: C wrote the book; A re-minted from C's `.md` and typed; B
    /// got A's folder and typed in A's copy; then C's log reaches everyone.
    /// A's and B's typing both stay on every Mac.
    func test_reMint_threeMacsKeepBothCopiesTyping() async throws {
        let (dirC, _) = try makeTestProject(prefix: "ParagraphOrderThree", initialMd: "Alpha.\n\nBeta.")
        let c = Mac(device: "mac-c", dir: dirC)
        try await c.open()
        c.type("Beta.", "Beta. C typed.")
        try await c.flush()
        await c.doc.close()
        let a = try reMint(device: "mac-a", from: c)
        try await a.open()
        a.type("Alpha.", "Alpha typed on A.")
        try await a.flush()
        await a.doc.close()
        let bdir = TestTemp.root.appendingPathComponent("ParagraphOrderThreeB-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: a.dir, to: bdir)
        let b = Mac(device: "mac-b", dir: bdir)
        try await b.open()
        try await a.open()
        try await c.open()
        macs = [a, b, c]
        b.type("Beta. C typed.", "Beta typed on B.")
        try await b.flush()
        try c.send(to: b); try await b.merge(); try await b.flush()
        try c.send(to: a); try await a.merge(); try await a.flush()
        try b.send(to: a); try await a.merge(); try await a.flush()
        try a.send(to: b); try await b.merge(); try await b.flush()
        try a.send(to: c); try b.send(to: c); try await c.merge(); try await c.flush()
        try c.send(to: a); try c.send(to: b); try await a.merge(); try await b.merge()
        for (name, m) in [("A", a), ("B", b), ("C", c)] {
            XCTAssertEqual(
                m.doc.displayText, "Alpha typed on A.\n\nBeta typed on B.", "\(name)'s screen")
        }
    }

    /// A re-mint whose only line after its bootstrap is the load's own task
    /// anchor splice was not typed in: it goes quiet like any other, and A's
    /// later words reach B (fix round 2, M-b).
    func test_reMint_anAnchorSpliceAloneIsNotTyping() async throws {
        let (dirA, _) = try makeTestProject(
            prefix: "ParagraphOrderSplice", initialMd: "Alpha.\n\n- [ ] water the plants")
        let a = Mac(device: "mac-a", dir: dirA)
        try await a.open()
        a.type("Alpha.", "Alpha A.")
        try await a.flush()
        await a.doc.close()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        _ = b.doc.tasks(filter: TaskFilter(
            scope: .document(docId: b.doc.docId), statuses: Set(TaskStatus.allCases)))
        try await b.flush()
        XCTAssertTrue(
            b.doc.opLogSnapshot.contains { $0.provenance?.synthesisSource == .anchorSplice },
            "premise: the splice was written")
        try await a.open()
        macs = [a, b]
        a.type("Alpha A.", "Alpha A again.")
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        XCTAssertTrue(b.doc.displayText.contains("Alpha A again."), b.doc.displayText)
    }

    /// **An all-old log still needs the step-1 re-mint check** (step 2 Task
    /// 5). B re-minted and typed on an old build, so every line in its folder
    /// lacks `order_rule`; it opens on this build, and A's real log, from an
    /// old build too, arrives. The merged log holds no step-2 line, so the
    /// deriver's alias fold does not run and first-bootstrap-wins takes B's
    /// copy out of the order. `aReMintWentQuiet` is what keeps B's written
    /// words on the screen and in the log: disable it and they leave.
    func test_reMint_anAllOldLogStillKeepsTheWritersCopy() async throws {
        let (dir, url) = try makeTestProject(prefix: "ParagraphOrderOldReMint", initialMd: "Alpha.\n\nBeta.")
        let docId = try resolveDocId(for: url)
        func old(_ id: String, _ device: String, _ kind: OpKind,
                 _ changes: [(String, String)], _ seq: [String]?) -> Op {
            Op(opId: id, docId: docId, at: Date(), device: device, session: "old", kind: kind,
               changes: changes.map { .init(paragraphId: $0.0, prior: nil, next: $0.1) },
               sequence: seq, provenance: nil)
        }
        let (a1, a2, b1, b2) = (ULID.generate(), ULID.generate(), ULID.generate(), ULID.generate())
        let store = OpLogStore(projectURL: dir)
        try await store.append(old(b1, "mac-b", .bootstrap,
                                   [("cccc", "Alpha."), ("dddd", "Beta.")], ["cccc", "dddd"]))
        try await store.append(old(b2, "mac-b", .typingBurst, [("cccc", "Alpha typed on B, old build.")], nil))
        let b = Mac(device: "mac-b", dir: dir)
        try await b.open()
        macs = [b]
        XCTAssertFalse(b.doc.opLogSnapshot.contains { $0.orderRule != nil }, "premise: an old log")
        XCTAssertTrue(b.doc.displayText.contains("Alpha typed on B, old build."), "premise")
        try await store.append(old(a1, "mac-a", .bootstrap,
                                   [("aaaa", "Alpha."), ("bbbb", "Beta.")], ["aaaa", "bbbb"]))
        try await store.append(old(a2, "mac-a", .typingBurst, [("bbbb", "Beta. A typed.")], nil))
        try await b.merge()
        XCTAssertTrue(b.doc.displayText.contains("Alpha typed on B, old build."),
                      "B's screen keeps its words: \(b.doc.displayText)")
        let lb = try await b.logged()
        XCTAssertTrue(lb.contains("Alpha typed on B, old build."), "B's folder keeps them: \(lb)")
    }

    /// Final review m1: B re-minted on an old build, then upgraded, and has
    /// typing pending when A's old log arrives. The copy stands; the merge's
    /// burst writes the first step-2 line, which folds the copy onto A's
    /// ids, so the screen adopts them. A's next line then merges like any
    /// other: the screen never blanks.
    func test_reMint_anUpgradedOldReMintAdoptsTheOriginalsAfterTheFirstStepTwoLine() async throws {
        let (dir, url) = try makeTestProject(prefix: "ParagraphOrderUpgradedReMint", initialMd: "Alpha.\n\nBeta.")
        let docId = try resolveDocId(for: url)
        func old(_ id: String, _ device: String, _ kind: OpKind,
                 _ changes: [(String, String)], _ seq: [String]?) -> Op {
            Op(opId: id, docId: docId, at: Date(), device: device, session: "old", kind: kind,
               changes: changes.map { .init(paragraphId: $0.0, prior: nil, next: $0.1) },
               sequence: seq, provenance: nil)
        }
        let (a1, a2, b1) = (ULID.generate(), ULID.generate(), ULID.generate())
        let store = OpLogStore(projectURL: dir)
        try await store.append(old(b1, "mac-b", .bootstrap,
                                   [("cccc", "Alpha."), ("dddd", "Beta. A typed.")], ["cccc", "dddd"]))
        let b = Mac(device: "mac-b", dir: dir)
        try await b.open()
        macs = [b]
        b.type("Alpha.", "Alpha typed on B.")
        try await store.append(old(a1, "mac-a", .bootstrap,
                                   [("aaaa", "Alpha."), ("bbbb", "Beta.")], ["aaaa", "bbbb"]))
        try await store.append(old(a2, "mac-a", .typingBurst, [("bbbb", "Beta. A typed.")], nil))
        try await b.merge()
        XCTAssertEqual(b.doc.displayText, "Alpha typed on B.\n\nBeta. A typed.")
        XCTAssertTrue(b.doc.opLogSnapshot.contains { $0.orderRule != nil }, "premise: a step-2 line now")
        XCTAssertFalse(b.doc._adoptionOwed, "the adoption ran")
        XCTAssertEqual(b.doc.sequence, ["aaaa", "bbbb"], "the screen holds the originals")
        try await store.append(old(ULID.generate(), "mac-a", .typingBurst,
                                   [("bbbb", "Beta. A typed again.")], nil))
        try await b.merge()
        let expected = "Alpha typed on B.\n\nBeta. A typed again."
        XCTAssertEqual(b.doc.displayText, expected, "the screen")
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "the folder")
    }

    /// Control: a re-mint nobody typed in goes quiet when the real log
    /// arrives (ADR 0019 F3), and typing afterwards reaches A.
    func test_control_reMintMergedBeforeAnyTypingIsInert() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        // A writes on after the copy B re-minted from, so the two read apart.
        try await a.open()
        macs = [a, b]
        a.type("Alpha.", "Alpha A again.")
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        XCTAssertEqual(b.doc.displayText, "Alpha A again.\n\nBeta. A typed.", "A's log, not B's copy")
        b.type("Alpha A again.", "Alpha typed on B.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        try await assertEverywhere("Alpha typed on B.\n\nBeta. A typed.", a, b)
    }

    /// The order the load asks about is the one the deriver would use: a later
    /// bootstrap's (a re-mint's) is skipped, and so is an old junk empty one.
    func test_aLogHoldsAnOrderOnlyWhereTheDeriverFindsOne() {
        func op(_ id: String, _ kind: OpKind, _ seq: [String]?) -> Op {
            Op(opId: id, docId: "d", at: Date(timeIntervalSince1970: 0), device: "m",
               session: "s", kind: kind,
               changes: [.init(paragraphId: "aaaa", prior: nil, next: "One.")],
               sequence: seq, provenance: nil)
        }
        XCTAssertFalse(Document.logHoldsAnOrder([
            op("01", .bootstrap, []), op("02", .bootstrap, ["aaaa"])]),
            "the junk first bootstrap wins, so the re-mint's order is skipped")
        XCTAssertTrue(Document.logHoldsAnOrder([op("01", .bootstrap, ["aaaa"])]))
        XCTAssertTrue(Document.logHoldsAnOrder([
            op("01", .bootstrap, nil), op("02", .typingBurst, ["aaaa"])]))
    }

    // MARK: - Crash recovery (fix round, I1 and I2)

    /// A crashed with plain typing pending and a current basis; B's new
    /// paragraph was written before A's recovery and delivered after it.
    func test_recoveredPlainTypingKeepsAPeersParagraph() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        let docId = a.doc.docId
        let ids = a.doc.sequence
        await a.doc.close()
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        let onDisk = try await OpLogStore(projectURL: a.dir).load(docId: docId)
        let newest = try XCTUnwrap(onDisk.map(\.opId).max())
        let pending = PendingBuffer(projectURL: a.dir, docId: docId, device: "mac-a")
        pending.recordChange(paragraphId: ids[0], prior: "Alpha.", next: "Alpha typed.")
        pending.setSequence(ids, basis: newest)
        try await pending.flushToDisk()
        try await a.open()
        XCTAssertNil(
            a.doc.opLogSnapshot.last { $0.kind == .typingBurst }?.sequence,
            "the recovered typing changed no order, so it carries none")
        try await exchange(a, b)
        try await assertEverywhere("Alpha typed.\n\nBeta.\n\nPeer new.", a, b)
    }

    /// Typing made before a merge waits for the merge's closing burst; a crash
    /// inside the merge recovers it from a pending file whose basis is now
    /// stale. A paragraph made with Return keeps its place.
    func test_aCrashDuringTheMergeKeepsANewParagraphTypedBeforeIt() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        a.type("Alpha.", "Alpha.\n\nMine new.")
        a.doc.pending.setSequence(a.doc.sequence, basis: a.doc.currentFoldBasis)
        try await a.doc.pending.flushToDisk()
        b.type("Beta.", "Beta typed.")
        try await b.flush()
        try b.send(to: a)
        var crashed: String?
        try await merge(a) {
            // The crash: the folder as it is now, opened by the next launch.
            let dir = TestTemp.root.appendingPathComponent("ParagraphOrderCrash-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: a.dir, to: dir)
            let next = Mac(device: "mac-a", dir: dir)
            try await next.open()
            crashed = next.doc.displayText
            await next.doc.close()
        }
        XCTAssertEqual(crashed, "Alpha.\n\nMine new.\n\nBeta typed.", "after a crash inside the merge")
    }

    /// Task 5 fix round 1, I1: a new paragraph typed in twice before a crash
    /// is buffered with a non-nil `prior` (`recordChange` lets a mint's nil
    /// fall through to the second keystroke's). With a stale basis and a
    /// second, untouched new paragraph beside it, the recovery must still
    /// place it: what the writer made is what no logged line gave text, not
    /// what has no `prior` (spec rule 2a). Otherwise the burst wrote it as
    /// removed, witnessed by itself, and its words left the text.
    func test_aCrashKeepsANewParagraphTypedInTwiceWithAStaleBasis() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        a.type("Alpha.", "Alpha.\n\nMine new.")
        a.type("Mine new.", "Mine new, typed again.")
        let typedTwice = try XCTUnwrap(a.doc.sequence.first { a.doc.paragraphs[$0] == "Mine new, typed again." })
        XCTAssertNotNil(a.doc.pending.snapshot().first { $0.paragraphId == typedTwice }?.prior,
                        "premise: the buffered mint carries a prior")
        let beta = try XCTUnwrap(a.doc.sequence.first { a.doc.paragraphs[$0] == "Beta." })
        _ = a.doc.insertParagraph(after: beta, text: "Untouched new.")
        a.doc.pending.setSequence(a.doc.sequence, basis: a.doc.currentFoldBasis)
        try await a.doc.pending.flushToDisk()
        // The crash: the folder as it is now; B's line reaches it before the relaunch.
        let dir = TestTemp.root.appendingPathComponent("ParagraphOrderCrash-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: a.dir, to: dir)
        let next = Mac(device: "mac-a", dir: dir)
        b.type("Beta.", "Beta typed.")
        try await b.flush()
        try b.send(to: next)
        try await next.open()
        macs.append(next)
        let expected = "Alpha.\n\nMine new, typed again.\n\nBeta typed.\n\nUntouched new."
        XCTAssertEqual(next.doc.displayText, expected, "the screen after the recovery")
        let logged = try await next.logged()
        XCTAssertEqual(logged, expected, "and the log")
    }

    // MARK: - A merge that never finishes (fix round, I3)

    /// Completes when `body` does or when `bound` passes, whichever is first;
    /// answers whether `body` did. `body` is left running otherwise.
    private func finishes(
        within bound: Duration, _ body: @escaping @MainActor () async throws -> Void
    ) async -> Bool {
        final class Once { var done = false }
        let once = Once()
        return await withCheckedContinuation { (answer: CheckedContinuation<Bool, Never>) in
            Task { @MainActor in
                try? await body()
                if !once.done { once.done = true; answer.resume(returning: true) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: bound)
                if !once.done { once.done = true; answer.resume(returning: false) }
            }
        }
    }

    /// The registry resolve in a merge's load never returns. The burst timer,
    /// ⌘S and a close still write the writer's typing, with no order (the
    /// writer changed none).
    func test_aMergeThatNeverFinishesDoesNotHoldTheBurstOrTheClose() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        try b.send(to: a)
        a.type("Alpha.", "Alpha typed.")
        let doc = a.doc!
        var release: CheckedContinuation<Void, Never>?
        var stuck: CheckedContinuation<Void, Never>?
        doc.opStore.invalidateTrust()
        doc.opStore.trustResolutionWillRunForTesting = {
            await withCheckedContinuation { (hold: CheckedContinuation<Void, Never>) in
                release = hold
                stuck?.resume()
            }
        }
        await withCheckedContinuation { (reached: CheckedContinuation<Void, Never>) in
            stuck = reached
            Task { @MainActor in try? await doc.handleExternalLogChange() }
        }
        let flushed = await finishes(within: .seconds(10)) { try await doc.flushBurstNow() }
        XCTAssertTrue(flushed, "a burst does not wait for ever")
        XCTAssertTrue(
            doc.opLogSnapshot.contains { op in
                op.sequence == nil && op.changes.contains { $0.next == "Alpha typed." }
            },
            "the typing is in the log, with no order")
        a.type("Alpha typed.", "Alpha typed twice.")
        let closed = await finishes(within: .seconds(10)) { await doc.close() }
        XCTAssertTrue(closed, "nor does a close")
        release?.resume()
        let la = try await a.logged()
        XCTAssertTrue(la.contains("Alpha typed twice."), la)
        a.doc = nil
    }

    // MARK: - Step 2: a paragraph leaves only when someone deletes it (#162)

    /// Both Macs changed the order while apart, and both lines are written
    /// before either Mac reads the other's: neither new paragraph leaves the
    /// text, each after the paragraph it was written after (rule 4).
    func test_bothMacsAddAParagraphWhileApart() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        a.type("Alpha.", "Alpha.\n\nFrom A.")
        try await a.flush()
        b.type("Beta.", "Beta.\n\nFrom B.")
        try await b.flush()
        try await exchange(a, b)
        try await assertEverywhere("Alpha.\n\nFrom A.\n\nBeta.\n\nFrom B.", a, b)
    }

    /// I-1, a partly reused re-mint. B's copy of the `.md` names Alpha's id but
    /// not Beta's (an outside edit before iCloud copied it), so B's bootstrap
    /// reuses one id and mints the other. B types in the minted paragraph;
    /// when A's log arrives the words stay, once.
    func test_typingInAPartlyReusedReMintsNewParagraph() async throws {
        let (dirA, _) = try makeTestProject(prefix: "ParagraphOrderPartial", initialMd: "Alpha.\n\nBeta.")
        let a = Mac(device: "mac-a", dir: dirA)
        try await a.open()
        let ids = a.doc.sequence
        await a.doc.close()
        let b = try reMint(from: a)
        let md = try String(contentsOf: b.url, encoding: .utf8)
        try md.replacingOccurrences(of: "<!-- ¶\(ids[1]) -->\n", with: "")
            .replacingOccurrences(of: "<!-- ¶\(ids[1]) -->", with: "")
            .write(to: b.url, atomically: true, encoding: .utf8)
        try await b.open()
        macs = [b]
        XCTAssertEqual(b.doc.sequence.first, ids[0], "premise: Alpha's id reused")
        XCTAssertNotEqual(b.doc.sequence.last, ids[1], "premise: Beta's id minted afresh")
        b.type("Beta.", "Beta typed on B for an hour.")
        try await b.flush()
        try a.send(to: b)
        try await b.merge()
        try await b.flush()
        let expected = "Alpha.\n\nBeta typed on B for an hour."
        XCTAssertEqual(b.doc.displayText, expected, "B's screen")
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "B's folder")
    }

    /// T-1, an all-new-ids re-mint and both Macs write: B types in its copy,
    /// A presses Return in the original. Both writers' words stay, once.
    func test_aReMintAndTheOriginalBothWritten() async throws {
        let a = try await bookWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        try await a.open()
        macs = [a, b]
        b.type("Alpha.", "Alpha typed on B.")
        try await b.flush()
        a.type("Beta. A typed.", "Beta. A typed.\n\nA new para.")
        try await a.flush()
        try a.send(to: b); try await b.merge(); try await b.flush()
        try b.send(to: a); try await a.merge(); try await a.flush()
        try a.send(to: b); try await b.merge()
        try await assertEverywhere("Alpha typed on B.\n\nBeta. A typed.\n\nA new para.", a, b)
    }

    /// T-2 (RULING-68, "keep"): B's typing in a paragraph A deleted, unseen,
    /// is written before the sync. The paragraph comes back with B's words,
    /// where it was, on both Macs.
    func test_writtenTypingInAParagraphThePeerDeletedComesBack() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        b.type("Beta.", "Beta typed on B.")
        try await b.flush()
        a.type("\n\nBeta.", "")
        try await a.flush()
        try await exchange(a, b)
        try await assertEverywhere("Alpha.\n\nBeta typed on B.", a, b)
    }

    /// Control for T-2: a deletion nobody typed against leaves on both Macs.
    func test_control_aDeletionNobodyTypedAgainstLeavesOnBoth() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        a.type("\n\nBeta.", "")
        try await a.flush()
        b.type("Alpha.", "Alpha typed on B.")
        try await b.flush()
        try await exchange(a, b)
        try await assertEverywhere("Alpha typed on B.", a, b)
    }

    /// Review Focus 1: delete, then undo on the same Mac before any sync. The
    /// undo writes the paragraph's text as a new change, so it is back on
    /// both Macs.
    func test_deleteThenUndoBeforeSyncComesBackOnBoth() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.\n\nGamma.")
        let before = a.doc.displayText
        a.type("\n\nBeta.", "")
        try await a.flush()
        XCTAssertFalse(
            try XCTUnwrap(a.doc.opLogSnapshot.last).removed?.isEmpty ?? true,
            "premise: the deletion is written as a removal")
        a.doc.setFullText(before)   // the editor's ⌘Z hands the text back
        try await a.flush()
        try await exchange(a, b)
        try await assertEverywhere("Alpha.\n\nBeta.\n\nGamma.", a, b)
    }

    /// Review Focus 2: A joins Alpha and Beta while B, unaware, types in Beta.
    /// Beta comes back with B's words (RULING-68); the joined text keeps the
    /// second half too: duplication, never loss.
    func test_aJoinWhileThePeerTypesInTheJoinedAwayParagraphKeepsTheWords() async throws {
        let alpha = "Alpha one two three four five six seven eight."
        let (a, b) = try await twoMacs("\(alpha)\n\nBeta nine.\n\nGamma.")
        let ids = a.doc.sequence
        a.type("\(alpha)\n\nBeta nine.", "\(alpha) Beta nine.")
        try await a.flush()
        XCTAssertEqual(a.doc.sequence, [ids[0], ids[2]], "premise: Beta is the paragraph joined away")
        b.type("Beta nine.", "Beta nine, typed on B.")
        try await b.flush()
        try await exchange(a, b)
        try await assertEverywhere(
            "\(alpha) Beta nine.\n\nBeta nine, typed on B.\n\nGamma.", a, b)
    }

    /// Review Focus 3: A rewinds across the period in which B added a
    /// paragraph. The rewind removes it, witnessing what A saw; B's typing in
    /// it, written later and unseen by A, brings it back on both Macs.
    func test_aRewindRemovesAPeersParagraphButLaterUnseenTypingBringsItBack() async throws {
        let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
        let target = try XCTUnwrap(a.doc.opLogSnapshot.last { $0.kind == .bootstrap }).opId
        b.type("Beta.", "Beta.\n\nPeer new.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.doc.displayText, "Alpha.\n\nBeta.\n\nPeer new.", "premise: A has B's paragraph")
        _ = try await a.doc.restoreToOp(opId: target)
        XCTAssertEqual(a.doc.displayText, "Alpha.\n\nBeta.", "the rewind takes it out on A")
        let la = try await a.logged()
        XCTAssertEqual(la, "Alpha.\n\nBeta.", "and in A's folder")
        b.type("Peer new.", "Peer new, typed on B.")
        try await b.flush()
        try await exchange(a, b)
        try await assertEverywhere("Alpha.\n\nBeta.\n\nPeer new, typed on B.", a, b)
    }

    // MARK: - A fresh id never reuses one the log has given text (fix round 1, M1)

    /// The id generator offers the id of a paragraph the writer deleted
    /// earlier (with the same words): the editor must mint another, or the
    /// new paragraph is unmarked and the old removal covers it on reload.
    func test_aReturnNeverMintsTheIdOfADeletedParagraph() async throws {
        let (dirA, _) = try makeTestProject(prefix: "ParagraphOrderMint", initialMd: "Alpha.\n\nBeta.\n\nGamma.")
        let m = Mac(device: "mac-a", dir: dirA)
        try await m.open()
        macs = [m]
        let beta = m.doc.sequence[1]
        m.type("\n\nBeta.", "")
        try await m.flush()
        ParagraphID.queuedForTesting = [beta]
        defer { ParagraphID.queuedForTesting = [] }
        m.type("Gamma.", "Gamma.\n\nBeta.")
        XCTAssertTrue(ParagraphID.queuedForTesting.isEmpty, "premise: the generator offered Beta's old id")
        XCTAssertFalse(m.doc.sequence.contains(beta), "a fresh id, not the deleted paragraph's")
        try await m.flush()
        let logged = try await m.logged()
        XCTAssertEqual(logged, "Alpha.\n\nGamma.\n\nBeta.")
    }

    /// The same through the model's own verb.
    func test_insertParagraphNeverMintsTheIdOfADeletedParagraph() async throws {
        let (dirA, _) = try makeTestProject(prefix: "ParagraphOrderMintInsert", initialMd: "Alpha.\n\nBeta.\n\nGamma.")
        let m = Mac(device: "mac-a", dir: dirA)
        try await m.open()
        macs = [m]
        let beta = m.doc.sequence[1]
        m.type("\n\nBeta.", "")
        try await m.flush()
        ParagraphID.queuedForTesting = [beta]
        defer { ParagraphID.queuedForTesting = [] }
        let id = m.doc.insertParagraph(after: m.doc.sequence.last, text: "Beta.")
        XCTAssertTrue(ParagraphID.queuedForTesting.isEmpty, "premise: the generator offered Beta's old id")
        XCTAssertNotEqual(id, beta, "a fresh id, not the deleted paragraph's")
        try await m.flush()
        let logged = try await m.logged()
        XCTAssertEqual(logged, "Alpha.\n\nGamma.\n\nBeta.")
    }

    // MARK: - One removal door (final review F1: C1, C2, R2-1)

    /// A wrote "Alpha. / Beta. A typed. / Gamma." and closed it.
    private func threeParagraphsWrittenOnA() async throws -> Mac {
        let (dirA, _) = try makeTestProject(
            prefix: "ParagraphOrderReMint3", initialMd: "Alpha.\n\nBeta.\n\nGamma.")
        let a = Mac(device: "mac-a", dir: dirA)
        try await a.open()
        a.type("Beta.", "Beta. A typed.")
        try await a.flush()
        await a.doc.close()
        return a
    }

    /// The folder as it is now, opened by the next launch (a crash).
    private func crashed(_ m: Mac) throws -> Mac {
        let dir = TestTemp.root.appendingPathComponent("ParagraphOrderCrash-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: m.dir, to: dir)
        return Mac(device: m.device, dir: dir)
    }

    /// C1: B types in its re-minted copy and crashes with the words pending
    /// against a current basis; A's log arrives before the relaunch. The
    /// recovery's pending order names the copy ids, which mean the
    /// originals: no original is taken out.
    func test_aCrashOnAReMintedCopyKeepsTheChapter() async throws {
        let a = try await threeParagraphsWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        b.type("Alpha.", "Alpha typed on B.")
        b.doc.pending.setSequence(b.doc.sequence, basis: b.doc.currentFoldBasis)
        try await b.doc.pending.flushToDisk()
        let next = try crashed(b)
        try a.send(to: next)
        try await next.open()
        macs.append(next)
        let expected = "Alpha typed on B.\n\nBeta. A typed.\n\nGamma."
        XCTAssertEqual(next.doc.displayText, expected, "the screen after the recovery")
        let logged = try await next.logged()
        XCTAssertEqual(logged, expected, "and the log")
        let recovery = try XCTUnwrap(next.doc.opLogSnapshot.last { $0.kind == .typingBurst })
        XCTAssertEqual(recovery.removed ?? [], [], "the recovery takes nothing out")
    }

    /// The same with a stale basis: B wrote a burst after the pending
    /// file's basis was stamped, so the recovery rebases.
    func test_aCrashOnAReMintedCopyWithAStaleBasisKeepsTheChapter() async throws {
        let a = try await threeParagraphsWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        b.type("Gamma.", "Gamma.\n\nB new.")
        let basis = b.doc.currentFoldBasis
        try await b.flush()
        b.type("B new.", "B new, more.")
        b.doc.pending.setSequence(b.doc.sequence, basis: basis)
        try await b.doc.pending.flushToDisk()
        let next = try crashed(b)
        try a.send(to: next)
        try await next.open()
        macs.append(next)
        let expected = "Alpha.\n\nBeta. A typed.\n\nGamma.\n\nB new, more."
        XCTAssertEqual(next.doc.displayText, expected, "the screen after the recovery")
        let logged = try await next.logged()
        XCTAssertEqual(logged, expected, "and the log")
    }

    /// C2: a suggestion left on B's re-minted copy, then A's log arrives
    /// and the screen adopts the originals. Accepting it writes into the
    /// original, and takes nothing out of the text.
    func test_acceptOnACopyAnchoredNoteKeepsTheOriginal() async throws {
        let a = try await threeParagraphsWrittenOnA()
        let b = try reMint(from: a)
        try await b.open()
        macs = [b]
        let copy = b.doc.sequence[2]
        let note = try await b.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: copy, body: "b",
            suggestedText: "Gamma SUGGESTED.")
        try a.send(to: b)
        try await b.merge()
        XCTAssertFalse(b.doc.sequence.contains(copy), "premise: the screen holds the originals")
        try await b.doc.acceptAnnotation(id: note)
        try await b.flush()
        let accept = try XCTUnwrap(b.doc.opLogSnapshot.last { $0.kind == .claudeAccept })
        XCTAssertEqual(accept.removed ?? [], [], "an accept never removes")
        let expected = "Alpha.\n\nBeta. A typed.\n\nGamma SUGGESTED."
        XCTAssertEqual(b.doc.displayText, expected, "B's screen")
        let logged = try await b.logged()
        XCTAssertEqual(logged, expected, "B's folder")
    }

    /// An accept whose paragraph has left the text is refused (RULING-5):
    /// it never splices into the note's stale `prior` and writes nothing.
    func test_acceptOnAParagraphThatLeftIsRefused() async throws {
        let (dirA, _) = try makeTestProject(
            prefix: "ParagraphOrderAcceptGone", initialMd: "Alpha.\n\nBeta.\n\nGamma.")
        let m = Mac(device: "mac-a", dir: dirA)
        try await m.open()
        macs = [m]
        let gamma = m.doc.sequence[2]
        let note = try await m.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: gamma, body: "b", suggestedText: "Gamma SUGGESTED.")
        m.type("\n\nGamma.", "")
        try await m.flush()
        let before = m.doc.opLogSnapshot.count
        do {
            try await m.doc.acceptAnnotation(id: note)
            XCTFail("expected the accept to be refused")
        } catch AnnotationAcceptError.suggestionAnchorLost {
        }
        XCTAssertEqual(m.doc.opLogSnapshot.count, before, "nothing written")
        XCTAssertEqual(m.doc.displayText, "Alpha.\n\nBeta.")
    }

    /// R2-1: in the window before the owed adoption, B writes more words in
    /// its copy, then deletes both the copy and the original. The removal's
    /// witness is the copy's newest line (kept under the original's id), so
    /// the deletion holds.
    func test_reMint_deletingBothCopyAndOriginalInTheWindowSticks() async throws {
        let (_, b, copy, _) = try await theWindow()
        // The copy's newest words are written; a key elsewhere keeps the window open.
        b.doc.burstAppendDidLandForTesting = { @MainActor in
            b.type("Alpha.", "Alpha, B too.")
        }
        b.type(copy, copy + " And more.")
        try await b.flush()
        b.doc.burstAppendDidLandForTesting = nil
        XCTAssertTrue(b.doc._adoptionOwed, "premise: still in the window")
        XCTAssertEqual(b.page().count, 3, "premise: copy beside original: \(b.page())")
        b.doc.setFullText("Alpha, B too.")
        try await b.flush()
        let expected = "Alpha, B too."
        XCTAssertEqual(b.doc.displayText, expected)
        let lb = try await b.logged()
        XCTAssertEqual(lb, expected, "the deletion holds in the log")
    }

    // MARK: - Every line this build writes is a step-2 line

    /// The census (spec "Old lines", rule 2a): a script of typing, Return,
    /// delete, join, paste, undo, rewind, checkpoint revert, accept, revert
    /// and reject. Every manuscript-applying line in the log carries
    /// `order_rule` at `Op.currentOrderRule`; every id a line first gives text is in that line's
    /// `created` or `restored`; a line that takes a paragraph out names it.
    func test_everyLineThisBuildWritesIsMarked() async throws {
        let (dir, url) = try makeTestProject(prefix: "ParagraphOrderCensus", initialMd: "Alpha.\n\nBeta.\n\nGamma.")
        let identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: dir.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: dir.appendingPathComponent("registry-cache.json"),
            identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: dir.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
        defer {
            Document.localIdentitiesForTesting = nil
            Document.deviceStateForTesting = nil
            Document.registryCacheForTesting = nil
            Document.admissionMemoryForTesting = nil
        }
        let store = try await DocumentStore.open(url: dir)
        let projectStore = try await ProjectStore.load(from: dir)
        projectStore.documentStore = store
        store.projectStore = projectStore
        let doc = try await Document.load(url: url, actor: .author, session: "census", presenter: nil)
        store.register(document: doc, for: "manuscript/c1.md")
        defer { Task { await doc.close() } }
        func type(_ old: String, _ new: String) {
            XCTAssertTrue(doc.displayText.contains(old), "premise: \(doc.displayText)")
            doc.setFullText(doc.displayText.replacingOccurrences(of: old, with: new))
        }

        type("Alpha.", "Alpha typed.")                                  // typing
        try await doc.flushBurstNow()
        let checkpointAt = try XCTUnwrap(doc.opLogSnapshot.last).opId
        type("Beta.", "Beta.\n\nReturned.")                            // Return
        try await doc.flushBurstNow()
        type("\n\nReturned.", "")                                     // delete
        try await doc.flushBurstNow()
        let beforeUndo = doc.displayText
        type("Alpha typed.\n\nBeta.", "Alpha typed. Beta.")             // join
        try await doc.flushBurstNow()
        doc.setFullText(beforeUndo)                                    // undo
        try await doc.flushBurstNow()
        type("Gamma.", "Gamma.\n\nPasted one.\n\nPasted two.")         // paste
        try await doc.flushBurstNow()
        doc.deleteParagraph(id: doc.sequence.last!)                    // Delete
        try await doc.flushBurstNow()
        let note = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: doc.sequence[1], body: "b",
            suggestedText: "Beta, improved.")
        try await doc.acceptAnnotation(id: note, userResponse: "yes")    // accept
        try await doc.revertAcceptedAnnotation(id: note)                // revert
        let other = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: doc.sequence[0], body: "b",
            suggestedText: "Alpha, no.")
        try await doc.rejectAnnotation(id: other)                       // reject
        _ = try await doc.restoreToOp(opId: checkpointAt)               // rewind
        type("Gamma.", "Gamma.\n\nAfter the rewind.")
        try await doc.flushBurstNow()
        let checkpoint = Checkpoint(
            checkpointId: "ckpt-census", label: "Then", labelSource: .user,
            at: Date(), device: "m", activeDoc: "doc-test",
            docPointers: ["doc-test": checkpointAt], manuscriptWordCount: 3)
        let picker = PartialRestorePicker(
            checkpoint: checkpoint, projectURL: dir, activeDocId: "doc-test",
            allDocIds: ["doc-test"], figures: [],
            device: DeviceIdentity.author.deviceId, session: "s",
            docPaths: ["doc-test": "manuscript/c1.md"],
            documentStore: store, onComplete: {}, onCancel: {})
        type("Alpha typed.", "Alpha typed again.")
        try await doc.flushBurstNow()
        let sentence = await picker.restore(.document("doc-test"))      // checkpoint revert
        XCTAssertNil(sentence, "premise: the revert landed")

        let ops = try await OpLogStore(projectURL: dir).load(docId: doc.docId)
            .sorted { $0.opId < $1.opId }
        let manuscript = ops.filter { Deriver.appliesToManuscript($0.kind) }
        for kind in [OpKind.bootstrap, .typingBurst, .claudeAccept, .claudeAcceptRevert,
                     .claudeReject, .checkpointRestore] {
            XCTAssertTrue(manuscript.contains { $0.kind == kind }, "premise: the script wrote a \(kind)")
        }
        XCTAssertTrue(manuscript.contains { !($0.removed ?? []).isEmpty }, "premise: a removal")
        XCTAssertTrue(manuscript.contains { !($0.restored ?? []).isEmpty }, "premise: a restore")
        var given: Set<String> = []
        for op in manuscript {
            XCTAssertEqual(op.orderRule, Op.currentOrderRule, "\(op.kind) \(op.opId) is marked")
            let marks = Set(op.created ?? []).union(op.restored ?? [])
            for change in op.changes where !given.contains(change.paragraphId) {
                XCTAssertTrue(marks.contains(change.paragraphId),
                              "\(op.kind) \(op.opId) first gives \(change.paragraphId) text unmarked")
            }
            for id in op.restored ?? [] {
                XCTAssertTrue(op.changes.contains { $0.paragraphId == id },
                              "\(op.kind) \(op.opId) restores \(id) with its text")
            }
            given.formUnion(op.changes.map(\.paragraphId))
        }
        // The census is worth nothing if the marks are wrong: the log derives
        // what the screen shows.
        try await store.reReadAfterExternalChange(doc)
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        XCTAssertEqual(state.sequence.compactMap { state.paragraphs[$0] }.joined(separator: "\n\n"),
                       doc.displayText)
    }

    /// The census's rule, over a Mac's folder: every manuscript line is a
    /// step-2 line, every id a line first gives text is marked `created` or
    /// `restored` there, and the log derives what the screen shows.
    private func assertCensus(
        _ m: Mac, _ leg: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let ops = try await OpLogStore(projectURL: m.dir).load(docId: m.doc.docId)
            .sorted { $0.opId < $1.opId }
        var given: Set<String> = []
        for op in ops where Deriver.appliesToManuscript(op.kind) {
            XCTAssertEqual(op.orderRule, Op.currentOrderRule, "\(leg): \(op.kind) \(op.opId) is marked",
                           file: file, line: line)
            let marks = Set(op.created ?? []).union(op.restored ?? [])
            for change in op.changes where !given.contains(change.paragraphId) {
                XCTAssertTrue(marks.contains(change.paragraphId),
                              "\(leg): \(op.kind) \(op.opId) first gives \(change.paragraphId) text unmarked",
                              file: file, line: line)
            }
            given.formUnion(op.changes.map(\.paragraphId))
        }
        let logged = try await m.logged()
        XCTAssertEqual(logged, m.doc.displayText, "\(leg): the log derives the screen", file: file, line: line)
    }

    /// Final review F4 (item 29): the census's missing legs — a crash
    /// recovery with a current and a stale basis, a recovery on a re-minted
    /// copy, a merge's own burst, a task-archive undo, a rewind's ⌘Z, and an
    /// accept on a copy-anchored note.
    func test_everyLineThisBuildWritesIsMarked_inTheLoadMergeUndoAndReMintLegs() async throws {
        // A crash with typing and a Return pending, the basis current.
        do {
            let (a, _) = try await twoMacs("Alpha.\n\nBeta.")
            a.type("Alpha.", "Alpha typed.\n\nNew after a crash.")
            a.doc.pending.setSequence(a.doc.sequence, basis: a.doc.currentFoldBasis)
            try await a.doc.pending.flushToDisk()
            let next = try crashed(a)
            try await next.open()
            macs.append(next)
            XCTAssertTrue(next.doc.opLogSnapshot.contains {
                $0.provenance?.synthesisSource == .pendingRecovery }, "premise: a recovery")
            try await assertCensus(next, "recovery, current basis")
        }
        // The same with a stale basis.
        do {
            let (a, _) = try await twoMacs("Alpha.\n\nBeta.")
            a.type("Beta.", "Beta.\n\nMine new.")
            let basis = a.doc.currentFoldBasis
            try await a.flush()
            a.type("Mine new.", "Mine new, typed on.\n\nAnother.")
            a.doc.pending.setSequence(a.doc.sequence, basis: basis)
            try await a.doc.pending.flushToDisk()
            let next = try crashed(a)
            try await next.open()
            macs.append(next)
            XCTAssertTrue(next.doc.opLogSnapshot.contains {
                $0.provenance?.synthesisSource == .pendingRecovery }, "premise: a recovery")
            try await assertCensus(next, "recovery, stale basis")
        }
        // A recovery on a re-minted copy (C1's shape).
        do {
            let a = try await threeParagraphsWrittenOnA()
            let b = try reMint(from: a)
            try await b.open()
            macs.append(b)
            b.type("Alpha.", "Alpha typed on B.")
            b.doc.pending.setSequence(b.doc.sequence, basis: b.doc.currentFoldBasis)
            try await b.doc.pending.flushToDisk()
            let next = try crashed(b)
            try a.send(to: next)
            try await next.open()
            macs.append(next)
            try await assertCensus(next, "recovery on a re-minted copy")
        }
        // A merge's own burst, typing pending.
        do {
            let (a, b) = try await twoMacs("Alpha.\n\nBeta.")
            b.type("Beta.", "Beta.\n\nPeer new.")
            try await b.flush()
            a.type("Alpha.", "Alpha typed.\n\nMine new.")
            try b.send(to: a)
            try await a.merge()
            XCTAssertTrue(a.doc.pending.isEmpty(), "premise: the merge wrote its burst")
            try await assertCensus(a, "merge burst")
        }
        // A task-archive undo (the inline anchor spliced back by `applyRestore`).
        do {
            let (a, _) = try await twoMacs("Alpha.\n\nBeta.")
            a.type("Beta.", "- [ ] tidy Beta")
            try await a.flush()
            _ = a.doc.tasks(filter: TaskFilter(scope: .document(docId: a.doc.docId),
                                               statuses: Set(TaskStatus.allCases)))
            let task = try XCTUnwrap(a.doc.tasks(filter: TaskFilter(
                scope: .document(docId: a.doc.docId), statuses: [.open])).first)
            let um = UndoManager()
            a.doc.archiveTask(id: task.id, undoManager: um)
            await a.doc.awaitPendingUndoWork()
            try await a.flush()
            um.undo(); await a.doc.awaitPendingUndoWork()
            try await a.flush()
            XCTAssertTrue(a.doc.opLogSnapshot.contains { $0.kind == .checkpointRestore },
                          "premise: the undo wrote a restore")
            try await assertCensus(a, "task-archive undo")
        }
        // A rewind's ⌘Z.
        do {
            let (a, _) = try await twoMacs("Alpha.\n\nBeta.")
            let target = try XCTUnwrap(a.doc.opLogSnapshot.last).opId
            a.type("Beta.", "Beta.\n\nAfter the target.")
            try await a.flush()
            let um = UndoManager()
            _ = try await a.doc.restoreToOpUndoable(opId: target, undoManager: um)
            XCTAssertEqual(a.doc.displayText, "Alpha.\n\nBeta.", "premise: rewound")
            um.undo(); await a.doc.awaitPendingUndoWork()
            try await a.flush()
            XCTAssertEqual(a.doc.displayText, "Alpha.\n\nBeta.\n\nAfter the target.", "premise: undone")
            try await assertCensus(a, "rewind undo")
        }
        // An accept on a copy-anchored note (C2's shape).
        do {
            let a = try await threeParagraphsWrittenOnA()
            let b = try reMint(from: a)
            try await b.open()
            macs.append(b)
            let note = try await b.doc.addAnnotation(
                kind: .suggestedChange, paragraphId: b.doc.sequence[2], body: "b",
                suggestedText: "Gamma SUGGESTED.")
            try a.send(to: b)
            try await b.merge()
            try await b.doc.acceptAnnotation(id: note)
            try await b.flush()
            try await assertCensus(b, "accept on a copy-anchored note")
        }
    }

    // MARK: - Random edits on both Macs, to quiescence

    /// Each round one Mac edits and writes its burst; the other edits, takes
    /// that in before its own burst, writes, and the first takes that in. No
    /// paragraph that neither Mac deleted is lost, none comes back, and the
    /// two settle without writing to each other again.
    func test_randomEditsOnBothMacsSettleWithNothingLost() async throws {
        for seed in UInt64(1)...40 {
            try await randomRun(seed: seed)
        }
    }

    private func randomRun(seed: UInt64) async throws {
        var rng = SplitMix64(seed: seed)
        func pick(_ n: Int) -> Int { Int(rng.next() % UInt64(n)) }
        // Every paragraph's words are its own, so the editor's alignment of a
        // replaced text never has two near-identical paragraphs to choose from.
        let words = ["amber", "falcon", "river", "copper", "meadow", "lantern", "violet",
                     "harbor", "thistle", "granite", "willow", "ember", "saffron", "quarry",
                     "orchard", "beacon", "cobalt", "juniper", "marble", "tundra"]
        func body() -> String { (0..<5).map { _ in words[pick(words.count)] }.joined(separator: " ") }
        let (a, b) = try await twoMacs(
            (0..<3).map { "P\($0) \(body())." }.joined(separator: "\n\n"))
        var next = 3
        var typedWords = 0
        var alive: Set<String> = ["P0", "P1", "P2"]
        func paras(_ m: Mac) -> [String] { m.doc.displayText.components(separatedBy: "\n\n") }
        func token(_ p: String) -> String { String(p.prefix { $0 != " " }) }
        func tokens(_ m: Mac) -> [String] { paras(m).map(token) }

        /// One random act on `m`. Returns the token it deleted, or typed in.
        func act(_ m: Mac) -> (deleted: String?, typed: String?) {
            var ps = paras(m)
            let i = pick(ps.count)
            switch pick(4) {
            case 0:
                // Each keystroke's words are its own: two Macs typing the
                // same words leave a text the deleter saw (spec rule 2).
                typedWords += 1
                ps[i] += " w\(typedWords)"
                m.doc.setFullText(ps.joined(separator: "\n\n"))
                return (nil, token(ps[i]))
            case 1:
                // Through the model's own verb: a whole paragraph pasted in
                // one replacement leaves the editor's alignment to guess which
                // id moved, which a Return typed at a caret never does.
                let t = "P\(next)"
                next += 1
                alive.insert(t)
                _ = m.doc.insertParagraph(after: m.doc.sequence[i], text: "\(t) \(body()).")
                return (nil, nil)
            case 2 where ps.count > 2:
                let t = token(ps.remove(at: i))
                m.doc.setFullText(ps.joined(separator: "\n\n"))
                return (t, nil)
            default:
                var s = m.doc.sequence
                let j = pick(s.count)
                s.swapAt(i, j)
                m.doc.reorder(sequence: s)
                return (nil, nil)
            }
        }

        for round in 0..<5 {
            let (x, y) = pick(2) == 0 ? (a, b) : (b, a)
            var deletedByX: Set<String> = [], typedByX: Set<String> = []
            for _ in 0...pick(3) {
                let r = act(x)
                if let d = r.deleted { deletedByX.insert(d); alive.remove(d) }
                if let t = r.typed { typedByX.insert(t) }
            }
            try await x.flush()
            try x.send(to: y)
            var typedByY: Set<String> = []
            for _ in 0...pick(3) {
                let r = act(y)
                // RULING-68: deleting a paragraph whose words the peer changed,
                // unseen, keeps it — unless the deleter's own newer words in it
                // are what the text holds (last write wins, and the deleter saw
                // those).
                if let d = r.deleted,
                   !typedByX.contains(d) || deletedByX.contains(d) || typedByY.contains(d) {
                    alive.remove(d)
                }
                if let t = r.typed { typedByY.insert(t) }
                // RULING-20: typing in a paragraph the peer deleted keeps it.
                if let t = r.typed, deletedByX.contains(t) { alive.insert(t) }
            }
            try await y.merge()
            try await y.flush()
            try y.send(to: x)
            try await x.merge()
            try await x.flush()

            let ctx = "seed \(seed) round \(round)"
            XCTAssertEqual(a.doc.displayText, b.doc.displayText, ctx)
            XCTAssertEqual(Set(tokens(a)), alive, "\(ctx): nothing lost, nothing back")
            XCTAssertEqual(tokens(a).count, alive.count, "\(ctx): each once")
            let la = try await a.logged(), lb = try await b.logged()
            XCTAssertEqual(la, a.doc.displayText, "\(ctx): A's folder")
            XCTAssertEqual(lb, a.doc.displayText, "\(ctx): B's folder")

            // Quiescence: another exchange writes nothing.
            let written = a.doc.opLogMirrorCount + b.doc.opLogMirrorCount
            try x.send(to: y)
            try await y.merge()
            try await y.flush()
            try y.send(to: x)
            try await x.merge()
            try await x.flush()
            XCTAssertEqual(
                a.doc.opLogMirrorCount + b.doc.opLogMirrorCount, written, "\(ctx): no ping-pong")
            if a.doc.displayText != b.doc.displayText || Set(tokens(a)) != alive { break }
        }
        await a.doc.close()
        await b.doc.close()
        macs = []
    }
}
