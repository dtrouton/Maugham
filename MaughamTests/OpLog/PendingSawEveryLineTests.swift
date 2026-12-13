import XCTest
@testable import MaughamCore
@testable import Maugham

/// **Did this pending file see every line now in the log?** (recorded, not
/// guessed, plan 1 Task 10 fix round 1, found by the generated door
/// histories, seed 11010.)
///
/// The crash-recovery file stamps the paragraph order with what the Document
/// had folded. The load used to call it current when its `basis` equalled the
/// newest opId by ULID. A peer's line minted EARLIER and delivered LATER is
/// newer to this Mac and older by ULID, so a stale order was folded over the
/// merged page, and its step-2 removal took the peer's new paragraph out.
///
/// The shape everywhere here: B adds "New." and saves first (its line is the
/// older ULID); C changes something and saves; C's autosave stamps the file;
/// B's line reaches C; C dies before its next autosave; C opens again.
@MainActor
final class PendingSawEveryLineTests: XCTestCase {
    private static let book = "One.\n\nTwo.\n\nThree."

    /// B's line, minted now, before whatever C does next.
    private func bAddsNew(_ b: SyncMac) async throws {
        let end = "One.".utf16.count
        b.edit([CommittedEdit(range: end..<end, replacement: "\n\nNew.", act: .typing)],
               to: "One.\n\nNew.\n\n" + b.doc.displayText.dropFirst("One.\n\n".count))
        try await b.flush()
    }

    /// B's lines reach C and C merges them, with no flush and no autosave on C.
    private func bReaches(_ c: SyncMac, from b: SyncMac) async throws {
        try b.send(to: c)
        try await c.merge()
    }

    private func pendingFile(_ mac: SyncMac) -> URL {
        mac.dir.appendingPathComponent(".maugham/pending/\(mac.doc.docId).\(DeviceSlug.make(from: mac.device).raw).pending.jsonl")
    }

    private func reopenGivesThePage(_ c: SyncMac, _ what: String,
                                    file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = c.page().map { "\($0.id) \($0.text)" }
        try await c.crash()
        XCTAssertEqual(c.page().map { "\($0.id) \($0.text)" }, before, "\(what): C's reopen gives the page it closed on",
                       file: file, line: line)
    }

    // MARK: - The main-shaped case: plain typing, an autosave with nothing unwritten

    private func mainShaped(peerMintedFirst: Bool, crashBetween: Bool) async throws {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: "pending-saw-main")
        let (b, c) = (rig.macs[0], rig.macs[1])
        if peerMintedFirst {
            b.type("One.", "One.\n\nNew."); try await b.flush()
            c.type("\n\nThree.", ""); try await c.flush()
        } else {
            c.type("\n\nThree.", ""); try await c.flush()
            b.type("One.", "One.\n\nNew."); try await b.flush()
        }
        try await c.doc.performAutosave()
        if crashBetween { try await c.crash() }
        try await rig.settle()
        XCTAssertEqual(c.page().map(\.text), ["One.", "New.", "Two."], "premise: the settled page")
        try await reopenGivesThePage(c, "peer first \(peerMintedFirst), crash between \(crashBetween)")
        await rig.closeAll()
    }

    func test_aPeersEarlierMintedLine_survivesAStaleMirror_withACrashBetween() async throws {
        try await mainShaped(peerMintedFirst: true, crashBetween: true)
    }

    func test_aPeersEarlierMintedLine_survivesAStaleMirror_noCrashBetween() async throws {
        try await mainShaped(peerMintedFirst: true, crashBetween: false)
    }

    func test_control_aPeersLaterMintedLine_withACrashBetween() async throws {
        try await mainShaped(peerMintedFirst: false, crashBetween: true)
    }

    func test_control_aPeersLaterMintedLine_noCrashBetween() async throws {
        try await mainShaped(peerMintedFirst: false, crashBetween: false)
    }

    // MARK: - The three returns

    /// C deletes Three and saves; `returnThree` brings it back; C autosaves.
    private func afterAReturn(
        prefix: String, flushTheReturn: Bool,
        _ returnThree: (SyncMac, (id: String, text: String)) async throws -> Void
    ) async throws {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: prefix)
        let (b, c) = (rig.macs[0], rig.macs[1])
        try await bAddsNew(b)
        let three = try XCTUnwrap(c.page().first { $0.text == "Three." })
        let whole = c.doc.displayText.range(of: "\n\nThree.")!
        let at = c.doc.displayText.utf16.distance(from: c.doc.displayText.startIndex, to: whole.lowerBound)
        c.edit([CommittedEdit(range: at..<(at + "\n\nThree.".utf16.count), replacement: "", act: .typing)],
               to: "One.\n\nTwo.")
        try await c.flush()
        try await returnThree(c, three)
        if flushTheReturn { try await c.flush() }
        XCTAssertEqual(c.page().map(\.text), ["One.", "Two.", "Three."], "premise: Three is back as itself")
        XCTAssertEqual(c.page().last?.id, three.id, "premise: under its own id")
        try await c.doc.performAutosave()
        try await bReaches(c, from: b)
        XCTAssertEqual(c.page().map(\.text), ["One.", "New.", "Two.", "Three."], "premise: the merged page")
        try await reopenGivesThePage(c, prefix)
        // And the return is in the history: some line says Three came back.
        let ops = try await OpLogStore(projectURL: c.dir).load(docId: c.doc.docId)
        XCTAssertTrue(ops.contains { ($0.restored ?? []).contains(three.id) }, "\(prefix): the return was written")
        await rig.closeAll()
    }

    func test_recoveredHistoryRestore_thenAStaleMirror_keepsThePeersParagraph() async throws {
        try await afterAReturn(prefix: "pending-saw-recovered", flushTheReturn: false) { c, three in
            let orphan = RecoveredHistoryReport.Orphan(
                paragraphId: three.id, text: three.text,
                recordedPredecessors: RecoveredHistory.recordedPredecessors(
                    of: [three.id], in: c.doc.opLogSnapshot)[three.id])
            _ = try await RecoveredHistorySheet.append(orphan, to: c.doc, postureNow: { nil })
        }
    }

    func test_safetyNetRestore_thenAStaleMirror_keepsThePeersParagraph() async throws {
        try await afterAReturn(prefix: "pending-saw-safety-net", flushTheReturn: false) { c, three in
            let two = try XCTUnwrap(c.page().first { $0.text == "Two." })
            _ = try await c.doc.restoreLostWords(three.text, at: .after(two.id), asParagraph: three.id,
                                                 undoManager: nil)
        }
    }

    /// The editor's ⌘Z of the deletion: a return through the door, its words
    /// and its mark unwritten at the autosave.
    func test_editorUndoReturn_unwritten_thenAStaleMirror_keepsThePeersParagraphAndTheReturn() async throws {
        try await afterAReturn(prefix: "pending-saw-undo", flushTheReturn: false) { c, three in
            let at = c.doc.displayText.utf16.count
            c.edit([CommittedEdit(range: at..<at, replacement: "\n\nThree.", act: .undo)],
                   to: "One.\n\nTwo.\n\nThree.")
        }
    }

    func test_editorUndoReturn_written_thenAStaleMirror_keepsThePeersParagraph() async throws {
        try await afterAReturn(prefix: "pending-saw-undo-written", flushTheReturn: true) { c, three in
            let at = c.doc.displayText.utf16.count
            c.edit([CommittedEdit(range: at..<at, replacement: "\n\nThree.", act: .undo)],
                   to: "One.\n\nTwo.\n\nThree.")
        }
    }

    // MARK: - Stale with real unwritten typing (#167 T1's path)

    /// C's unwritten words in Two are recovered, and the file's old order is
    /// never a removal of the paragraph it does not name.
    func test_staleFileWithUnwrittenTyping_recoversTheWords_andKeepsThePeersParagraph() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: "pending-saw-typing")
        let (b, c) = (rig.macs[0], rig.macs[1])
        try await bAddsNew(b)
        let at = "One.\n\nTwo".utf16.count
        c.edit([CommittedEdit(range: at..<at, replacement: " more", act: .typing)], to: "One.\n\nTwo more.\n\nThree.")
        try await c.doc.performAutosave()
        try await bReaches(c, from: b)
        XCTAssertEqual(c.page().map(\.text), ["One.", "New.", "Two more.", "Three."], "premise: the merged page")
        try await reopenGivesThePage(c, "unwritten typing")
        await rig.closeAll()
    }

    // MARK: - A file from an older build

    /// A file written before the field (no `seen`) is not provably current:
    /// its unwritten words are recovered all the same.
    func test_anOldFormatFileWithUnwrittenTyping_losesNothing() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "pending-saw-old-format")
        let c = rig.macs[0]
        let at = "One.\n\nTwo".utf16.count
        c.edit([CommittedEdit(range: at..<at, replacement: " more", act: .typing)], to: "One.\n\nTwo more.\n\nThree.")
        try await c.doc.performAutosave()
        try stripTheSeenField(pendingFile(c))
        try await c.crash()
        XCTAssertEqual(c.page().map(\.text), ["One.", "Two more.", "Three."], "the unwritten words are recovered")
        await rig.closeAll()
    }

    /// The same file with only an unwritten deletion: its order is not folded
    /// (not provably current), so the deleted paragraph stands. Shows twice
    /// rather than drops (RULING-69).
    func test_anOldFormatOrderOnlyFile_isNotFolded() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "pending-saw-old-order")
        let c = rig.macs[0]
        c.type("\n\nThree.", "")
        try await c.doc.performAutosave()
        try stripTheSeenField(pendingFile(c))
        try await c.crash()
        XCTAssertEqual(c.page().map(\.text), ["One.", "Two.", "Three."], "an order from an older build's file is not applied")
        await rig.closeAll()
    }

    /// A current file with an unwritten deletion still folds (F1).
    func test_aCurrentOrderOnlyFile_stillFolds() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "pending-saw-current-order")
        let c = rig.macs[0]
        c.type("\n\nThree.", "")
        try await c.doc.performAutosave()
        try await c.crash()
        XCTAssertEqual(c.page().map(\.text), ["One.", "Two."], "the unwritten deletion is recovered")
        await rig.closeAll()
    }

    private func stripTheSeenField(_ url: URL) throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["seen"] = nil
        try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: url, options: .atomic)
    }

    // MARK: - A current file that folds nothing is cleared

    func test_aCurrentFileThatFoldsNothing_isCleared() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "pending-saw-cleared")
        let c = rig.macs[0]
        c.type("Two.", "Two more."); try await c.flush()
        try await c.doc.performAutosave()
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingFile(c).path), "premise: the autosave wrote a mirror")
        try await c.crash()
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingFile(c).path),
                       "a current file with nothing to fold is cleared at the load")
        await rig.closeAll()
    }

    // MARK: - A stale file holding only a return mark

    /// A file with no words and one return mark (a return made while a
    /// burst's append was suspended), stale against the log: the load writes
    /// the mark against the page as it stands, and applies no old order.
    func test_aStaleMarkOnlyFile_writesTheMark_andAppliesNoOldOrder() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: "pending-saw-mark-only")
        let (b, c) = (rig.macs[0], rig.macs[1])
        try await bAddsNew(b)
        c.type("Two.", "Two more."); try await c.flush()
        let two = try XCTUnwrap(c.page().first { $0.text == "Two more." }).id
        let staleOrder = c.page().map(\.id)
        let basis = try XCTUnwrap(c.doc.opLogSnapshot.map(\.opId).max())
        try await bReaches(c, from: b)
        let docId = c.doc.docId
        let url = pendingFile(c)
        c.doc = nil
        let file: [String: Any] = [
            "basis": basis, "changes": [] as [Any], "sequence": staleOrder, "returned": [two],
            "writtenAt": 1, "seen": ["count": 2, "xor": 1, "sum": 1],
        ]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: file, options: [.sortedKeys]).write(to: url, options: .atomic)
        try await c.open()
        XCTAssertEqual(c.page().map(\.text), ["One.", "New.", "Two more.", "Three."], "no old order is applied")
        let ops = try await OpLogStore(projectURL: c.dir).load(docId: docId)
        XCTAssertTrue(ops.contains { ($0.restored ?? []).contains(two) }, "the unwritten return is written")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "and the file is spent")
        await rig.closeAll()
    }

    // MARK: - The one question, and its census

    private func lines(_ ids: [String]) -> [Op] {
        ids.map { Op(opId: $0, docId: "d", at: Date(), device: "m", session: "s",
                     kind: .typingBurst, changes: [], sequence: nil) }
    }

    func test_theAnswerIsOrderFree_andSeesALineSetAsideWhileAnotherArrived() {
        let pb = PendingBuffer(projectURL: TestTemp.root, docId: "d", device: "m")
        pb.setSequence([], seen: PendingBuffer.SeenLines(opIds: ["01A", "01B", "01C"]))
        XCTAssertTrue(pb.sawEveryLine(of: lines(["01C", "01A", "01B"])), "the same set in any order")
        XCTAssertFalse(pb.sawEveryLine(of: lines(["01A", "01B", "01D"])),
                       "one line set aside and another arrived: the same count, not the same set")
        XCTAssertFalse(pb.sawEveryLine(of: lines(["01A", "01B"])), "a line withheld (a trust change)")
        XCTAssertFalse(pb.sawEveryLine(of: lines(["01A", "01B", "01C", "00Z"])), "a peer's earlier-minted line")
    }

    func test_aFileThatRecordedNothing_isNotCurrent() {
        let pb = PendingBuffer(projectURL: TestTemp.root, docId: "d", device: "m")
        pb.setSequence(["a001"], basis: "01C")
        XCTAssertFalse(pb.sawEveryLine(of: lines(["01C"])), "a file from before the field is not provably current")
        XCTAssertFalse(pb.sawEveryLine(of: []), "not even against an empty log")
    }

    /// A comparison of a pending basis with == or != (the old question), in
    /// a line that is not a comment.
    private static func asksTheOldQuestion(_ line: String) -> Bool {
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("//") { return false }
        return code.range(of: #"[A-Za-z]*[Bb]asis[A-Za-z]*\s*[!=]=|[!=]=\s*[A-Za-z.]*[Bb]asis[A-Za-z]*\b"#,
                          options: .regularExpression) != nil
    }

    /// **One answer to "did this pending file see every line?"**:
    /// `PendingBuffer.sawEveryLine(of:)`, asked by `Document+Load` alone, and
    /// no production line compares a basis with == or !=.
    func test_thePendingFilesOneQuestionIsAskedInOnePlace() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var askers: [String] = [], oldQuestion: [String] = []
        for dir in ["Maugham", "Packages/MaughamCore/Sources"] {
            let base = root.appendingPathComponent(dir)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                for (n, line) in text.components(separatedBy: "\n").enumerated() {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    if !code.hasPrefix("//"), code.contains("sawEveryLine("), !code.contains("func sawEveryLine(") {
                        askers.append("\(file.lastPathComponent):\(n + 1)")
                    }
                    if Self.asksTheOldQuestion(line) { oldQuestion.append("\(file.lastPathComponent):\(n + 1): \(code)") }
                }
            }
        }
        XCTAssertEqual(askers.map { $0.components(separatedBy: ":")[0] }, ["Document+Load.swift"],
                       "the one question has one asker: \(askers)")
        XCTAssertEqual(oldQuestion, [], "a basis compared for currency; ask PendingBuffer.sawEveryLine(of:)")
    }

    func test_theCensusFiresOnAPlantedOffender() {
        XCTAssertTrue(Self.asksTheOldQuestion("        let current = pending.basis == newestFoldedOpId"))
        XCTAssertTrue(Self.asksTheOldQuestion("        if newest != pendingBasis { return }"))
        XCTAssertFalse(Self.asksTheOldQuestion("        // basis == newest was the old question"))
        XCTAssertFalse(Self.asksTheOldQuestion("        for op in ops where op.opId > pendingBasis {"))
    }
}
