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
        try stripTheFieldsAnOlderBuildLacks(pendingFile(c))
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
        try stripTheFieldsAnOlderBuildLacks(pendingFile(c))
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

    /// **A format test** (fix round 2, M7): the file is written by hand, in
    /// the shape an older build of this branch wrote (no `taken`), to pin how
    /// the load reads one: no words and one return mark, stale against the
    /// log; the load writes the mark against the page as it stands and
    /// applies no old order. The shapes production makes are
    /// `PendingReturnRecoveryTests` (I1, I2).
    func test_format_aStaleMarkOnlyFile_writesTheMark_andAppliesNoOldOrder() async throws {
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
        pb.setSequence([], stampedFrom: PendingBuffer.Stamp(basis: nil, seen: PendingBuffer.SeenLines(opIds: ["01A", "01B", "01C"]), orderTakenIn: nil, witnesses: nil))
        XCTAssertTrue(pb.sawEveryLine(of: lines(["01C", "01A", "01B"])), "the same set in any order")
        XCTAssertFalse(pb.sawEveryLine(of: lines(["01A", "01B", "01D"])),
                       "one line set aside and another arrived: the same count, not the same set")
        XCTAssertFalse(pb.sawEveryLine(of: lines(["01A", "01B"])), "a line withheld (a trust change)")
        XCTAssertFalse(pb.sawEveryLine(of: lines(["01A", "01B", "01C", "00Z"])), "a peer's earlier-minted line")
    }

    func test_aFileThatRecordedNothing_isNotCurrent() {
        let pb = PendingBuffer(projectURL: TestTemp.root, docId: "d", device: "m")
        pb.setSequence(["a001"], stampedFrom: .olderBuild(basis: "01C"))
        XCTAssertFalse(pb.sawEveryLine(of: lines(["01C"])), "a file from before the field is not provably current")
        XCTAssertFalse(pb.sawEveryLine(of: []), "not even against an empty log")
    }

    /// A comparison of a pending basis with == or != (the old question), in
    /// a line that is not a comment.
    private static func asksTheOldQuestion(_ line: String) -> Bool {
        let code = line.trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("//") { return false }
        if code.range(of: #"[A-Za-z]*[Bb]asis[A-Za-z]*\s*[!=]=|[!=]=\s*[A-Za-z.]*[Bb]asis[A-Za-z]*\b"#,
                      options: .regularExpression) != nil { return true }
        // An ordering comparison standing in for currency (fix round 2, M4):
        // a basis against the newest line (a maximum, `newest`, the last
        // line). A line compared with a basis (`op.opId > pendingBasis`, Q6's
        // filter) is not one.
        let newest = #"(max\(\)!?|[A-Za-z]*[Nn]ewest[A-Za-z]*|\.last\??\.opId)"#
        let basis = #"[A-Za-z.!]*[Bb]asis[A-Za-z]*!?"#
        return code.range(of: basis + #"\s*(>=|<=|>|<)\s*[^\s]*"# + newest, options: .regularExpression) != nil
            || code.range(of: newest + #"\s*(>=|<=|>|<)\s*"# + basis, options: .regularExpression) != nil
    }

    /// The enclosing function of each line in `text` matching `pattern`.
    private static func enclosingFunctions(of pattern: String, in text: String) -> [String] {
        var current = "", out: [String] = []
        for line in text.components(separatedBy: "\n") {
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("//") { continue }
            if let r = code.range(of: #"func [A-Za-z_]+"#, options: .regularExpression) {
                current = String(code[r].dropFirst(5))
            }
            if code.range(of: pattern, options: .regularExpression) != nil { out.append(current) }
        }
        return out
    }

    private static let mirrorAssigned = #"_opLogMirror\s*=[^=]"#
    private static let mirrorMutated = #"_opLogMirror\.(append|insert|remove|replace|sort)"#

    /// **The lines the stamp records follow the mirror** (fix round 2, M1):
    /// `seenLinesFolded` is kept line by line, so the mirror is assigned
    /// whole only in `refoldMirror` and grows only in `appendToMirror`. A
    /// write anywhere else leaves the stamp saying the file saw lines it did
    /// not (or missed some it did).
    func test_theMirrorChangesOnlyWhereTheFoldedLinesFollowIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Maugham")
        var assigned: [String] = [], mutated: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            assigned += Self.enclosingFunctions(of: Self.mirrorAssigned, in: text).map { "\(file.lastPathComponent):\($0)" }
            mutated += Self.enclosingFunctions(of: Self.mirrorMutated, in: text).map { "\(file.lastPathComponent):\($0)" }
        }
        XCTAssertEqual(Set(assigned), ["Document.swift:refoldMirror"], "assigned whole: \(assigned)")
        XCTAssertEqual(Set(mutated), ["Document.swift:appendToMirror"], "grown: \(mutated)")
    }

    func test_theMirrorCensusFiresOnAPlantedOffender() {
        let planted = """
            func huskInMemoryState() {
                _opLogMirror = []
            }
            func merge() {
                _opLogMirror.append(op)
            }
            func refoldMirror(_ ops: [Op]) {
                _opLogMirror = ops
            }
            """
        XCTAssertEqual(Self.enclosingFunctions(of: Self.mirrorAssigned, in: planted), ["huskInMemoryState", "refoldMirror"])
        XCTAssertEqual(Self.enclosingFunctions(of: Self.mirrorMutated, in: planted), ["merge"])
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
        XCTAssertTrue(Self.asksTheOldQuestion("        if pending.basis! >= ops.map(\\.opId).max()! {"))
        XCTAssertTrue(Self.asksTheOldQuestion("        let current = newest <= basis"))
        XCTAssertTrue(Self.asksTheOldQuestion("        guard newestFoldedOpId > pendingBasis else { return }"))
        XCTAssertTrue(Self.asksTheOldQuestion("        let stale = pendingBasis < ops.last?.opId"))
    }

    // MARK: - A stale file's moves and deletions: a merge's rebase (M2, option a)

    /// C makes an unsaved order change and autosaves; B's line (minted
    /// earlier, adding "New.") reaches C's folder while C is down, before
    /// any merge; C opens again.
    private func staleOrder(
        prefix: String, peerTypesInThree: Bool = false, oldFormat: Bool = false,
        _ cChanges: (SyncMac) -> Void
    ) async throws -> SyncMac {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: prefix)
        self.rigs.append(rig)
        let (b, c) = (rig.macs[0], rig.macs[1])
        if peerTypesInThree {
            b.type("Three.", "Three, by B."); try await b.flush()
        } else {
            try await bAddsNew(b)
        }
        cChanges(c)
        try await c.doc.performAutosave()
        if oldFormat { try stripTheFieldsAnOlderBuildLacks(pendingFile(c)) }
        try b.send(to: c)
        try await c.crash()
        return c
    }

    private var rigs: [SyncRig] = []
    override func tearDown() async throws {
        for rig in rigs { await rig.closeAll() }
        rigs = []
        try await super.tearDown()
    }

    private func stripTheFieldsAnOlderBuildLacks(_ url: URL) throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for key in ["seen", "taken", "witnesses"] { json[key] = nil }
        try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: url, options: .atomic)
    }

    func test_aStaleFilesUnsavedDeletion_isKept_andThePeersParagraphStands() async throws {
        let c = try await staleOrder(prefix: "pending-saw-stale-delete") { c in c.type("\n\nThree.", "") }
        XCTAssertEqual(c.page().map(\.text), ["One.", "New.", "Two."], "the writer's deletion is kept; B's paragraph is placed")
    }

    func test_aStaleFilesUnsavedMove_isKept_andThePeersParagraphStands() async throws {
        let c = try await staleOrder(prefix: "pending-saw-stale-move") { c in
            c.type("One.\n\nTwo.\n\nThree.", "Three.\n\nOne.\n\nTwo.")
        }
        XCTAssertEqual(c.page().map(\.text), ["Three.", "One.", "New.", "Two."], "the writer's move is kept; B's paragraph is placed")
    }

    /// RULING-68: a deletion that never saw the peer's edit does not take
    /// the edited paragraph out.
    func test_aStaleFilesDeletionOfAParagraphThePeerEditedUnseen_leavesIt() async throws {
        let c = try await staleOrder(prefix: "pending-saw-stale-delete-edited", peerTypesInThree: true) { c in
            c.type("\n\nThree.", "")
        }
        XCTAssertEqual(c.page().map(\.text), ["One.", "Two.", "Three, by B."], "the peer's unseen edit keeps the paragraph")
    }

    /// A file from before the fields: the words recover, a made paragraph is
    /// placed, but a move is not reapplied (once, after the update).
    func test_anOldFormatStaleFilesMove_isNotReapplied() async throws {
        let c = try await staleOrder(prefix: "pending-saw-old-move", oldFormat: true) { c in
            c.type("One.\n\nTwo.\n\nThree.", "Three.\n\nOne.\n\nTwo.")
        }
        XCTAssertEqual(c.page().map(\.text), ["One.", "New.", "Two.", "Three."], "an older build's file does not move paragraphs")
    }

    // MARK: - The folded lines follow the mirror, and the stamp walks no log (M1)

    /// Lines appended after the load (the writer's own bursts) are in what
    /// the stamp says it saw: a file stamped after them is current, so its
    /// unsaved deletion folds.
    func test_linesAppendedSinceTheLoad_areInWhatTheStampSaw() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "pending-saw-appended")
        rigs.append(rig)
        let c = rig.macs[0]
        c.type("Two.", "Two more."); try await c.flush()
        c.type("One.", "One more."); try await c.flush()
        XCTAssertEqual(c.doc.seenLinesFolded, PendingBuffer.SeenLines(opIds: c.doc.opLogSnapshot.map(\.opId)),
                       "kept line by line, it equals the mirror's lines")
        c.type("\n\nThree.", "")
        try await c.doc.performAutosave()
        try await c.crash()
        XCTAssertEqual(c.page().map(\.text), ["One more.", "Two more."], "current, so the unsaved deletion folds")
    }

    /// M1's number: the stamp at 20,000 lines costs what it costs at three
    /// paragraphs, against a full walk of the lines.
    func test_theStampAtTwentyThousandLines_walksNoLog() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "pending-saw-20k")
        rigs.append(rig)
        let doc = try XCTUnwrap(rig.macs[0].doc)
        let original = doc.opLogSnapshot
        let filler = (0..<20_000).map { _ in
            Op(opId: ULID.generate(), docId: doc.docId, at: Date(), device: "mac-other", session: "s",
               kind: .typingBurst, changes: [])
        }
        doc.refoldMirror(original + filler)
        defer { doc.refoldMirror(original) }
        let clock = ContinuousClock()
        let full = clock.measure { _ = PendingBuffer.SeenLines(opIds: doc.opLogSnapshot.lazy.map(\.opId)) }
        var stamp: PendingBuffer.Stamp?
        let rounds = 100
        let stamps = clock.measure { for _ in 0..<rounds { stamp = doc.pendingStamp } }
        XCTAssertEqual(stamp?.seen, PendingBuffer.SeenLines(opIds: doc.opLogSnapshot.map(\.opId)))
        let perStamp = stamps / rounds
        print("M1: the stamp at \(doc.opLogSnapshot.count) lines takes \(perStamp); a full walk of them \(full)")
        XCTAssertLessThan(perStamp * 20, full, "the stamp is not a walk of the lines")
    }
}
