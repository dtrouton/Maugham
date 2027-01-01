import XCTest
@testable import MaughamCore
@testable import Maugham

// The sync rig: several Macs on one book, each a project folder with its own
// `Document` on its own device stream. Sync is a copy of one Mac's own op-log
// files into another's folder, then the presenter's call
// (`handleExternalLogChange`). Lifted out of `ParagraphOrderTests` so the
// page oracle's suites share it.

enum SyncRigError: Error { case didNotSettle }

/// One Mac: its folder, its device, its open document.
@MainActor
final class SyncMac {
    let device: String
    let dir: URL
    /// The chapter's path in the project folder.
    let docPath: String
    var doc: Document!
    /// What the safety net recorded on this Mac (RULING-69), across reopens:
    /// every open hands the document this Mac's net.
    var losses: [UnexplainedLoss.Lost] = []
    /// The editor view this Mac's door acts come from (`edit`): one per open,
    /// as one text view reports for as long as it lives. A crash's reopen is
    /// a new view, so the door forgets the old one's undo stack (it would
    /// anyway: the new `Document` starts with a blank memory).
    private(set) var reporter = EditIdentityReporter()

    init(device: String, dir: URL, docPath: String = "manuscript/c1.md") {
        self.device = device
        self.dir = dir
        self.docPath = docPath
    }

    var url: URL { dir.appendingPathComponent(docPath) }

    /// `editingAnyway`: the writer pressed Edit Anyway over a locked chapter
    /// (`Document.load`'s own flag); only an open with no log reads it.
    func open(editingAnyway: Bool = false) async throws {
        doc = try await Document.load(
            url: url, device: device, session: UUID().uuidString, presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600), editingAnyway: editingAnyway)
        doc.unexplainedLossSink = { [weak self] in self?.losses += $0 }
        reporter = EditIdentityReporter()
    }

    /// **A door act** (recorded, not guessed, plan 1 Task 10): the writer's
    /// edit as the editor hands it over, by the editor's own path. Each act
    /// starts an undo group, as the text view's undo manager opens one for a
    /// paste, a cut, a deletion or a new typing run (an undo or redo closes
    /// its own); then each committed edit (UTF-16 ranges into the text
    /// before it, after the edits before it) goes to the door from this
    /// Mac's reporter, and the binding delivers the whole text, which the
    /// door checks the edits reproduce. Never sets an identity itself: the
    /// door chooses it, or falls back counted (`doc.lastIdentityOutcome` is
    /// nil after a fallback).
    func edit(_ edits: [CommittedEdit], to text: String) {
        if !edits.contains(where: { $0.act == .undo || $0.act == .redo }) {
            doc.noteEditIdentity(.undoGroupBoundary, from: reporter)
        }
        for edit in edits { doc.recordCommittedEdit(edit, from: reporter) }
        doc.setFullText(text)
    }

    /// The writer types: one replacement in the text, as the editor sends it.
    func type(
        _ old: String, _ new: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(
            doc.displayText.contains(old), "premise: \(doc.displayText)",
            file: file, line: line)
        doc.setFullText(doc.displayText.replacingOccurrences(of: old, with: new))
    }

    func flush() async throws { try await doc.flushBurstNow() }

    func merge() async throws { try await doc.handleExternalLogChange() }

    /// iCloud delivers this Mac's own op-log files to `other` (none yet
    /// when this Mac has written nothing).
    func send(to other: SyncMac) throws {
        let slug = DeviceSlug.make(from: device).raw
        let ops = dir.appendingPathComponent(".maugham/ops")
        let theirs = other.dir.appendingPathComponent(".maugham/ops")
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        let mine = try FileManager.default.contentsOfDirectory(atPath: ops.path)
            .filter { $0.contains(".\(slug).") }
        for name in mine {
            try Data(contentsOf: ops.appendingPathComponent(name))
                .write(to: theirs.appendingPathComponent(name), options: .atomic)
        }
    }

    /// What this Mac's folder derives, read cold: a third Mac's first open.
    func logged() async throws -> String {
        let state = Document.reconcile(derived: Deriver.deriveWithSequenceFallback(
            ops: try await OpLogStore(projectURL: dir).load(docId: doc.docId)))
        return state.sequence.compactMap { state.paragraphs[$0] }
            .joined(separator: "\n\n")
    }

    /// This Mac's `.maugham/ops` files, by name, with their sizes.
    func opLogFiles() -> [(name: String, size: Int)] {
        let ops = dir.appendingPathComponent(".maugham/ops")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: ops.path)) ?? []).sorted()
        return names.map { name in
            let size = (try? FileManager.default.attributesOfItem(
                atPath: ops.appendingPathComponent(name).path)[.size] as? Int) ?? -1
            return (name: name, size: size ?? -1)
        }
    }

    /// The screen's paragraphs, in order, as the writer reads them.
    func page() -> [(id: String, text: String)] {
        doc.sequence.map { (id: $0, text: Deriver.visibleText(doc.paragraphs[$0] ?? "")) }
    }

    /// **Cancels this Mac's autosave that is still due** (not one already
    /// running). A crash made by throwing from a test hook leaves the
    /// document alive: on a slow run its 750 ms autosave rewrote the pending
    /// file after the line had landed, which no dead process can do. Call it
    /// in the hook wherever the test does anything between the throw and
    /// `crash()`.
    func die() { doc?.autosaveScheduler.cancel() }

    /// The Mac dies: the document is dropped without `close()`, and the next
    /// launch opens the folder again (the pending file is what recovers).
    func crash() async throws {
        die()
        doc = nil
        try await open()
    }
}

@MainActor
final class SyncRig {
    private(set) var macs: [SyncMac] = []

    init() {}

    /// Mac A makes the book and closes it, the folder is copied to each other
    /// Mac, and all open it.
    static func book(
        _ md: String, macs count: Int = 2, prefix: String,
        docPath: String = "manuscript/c1.md", type: ProjectType = .novel
    ) async throws -> SyncRig {
        let rig = SyncRig()
        let (dirA, _) = try makeTestProject(prefix: prefix, initialMd: md, docPath: docPath, type: type)
        let a = SyncMac(device: "mac-a", dir: dirA, docPath: docPath)
        try await a.open()
        await a.doc.close()
        var all = [a]
        for i in 1..<max(count, 1) {
            let device = "mac-\(Character(UnicodeScalar(UInt8(97 + i))))"
            let dir = TestTemp.root.appendingPathComponent("\(prefix)-\(device)-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: dirA, to: dir)
            all.append(SyncMac(device: device, dir: dir, docPath: docPath))
        }
        for mac in all { try await mac.open() }
        rig.macs = all
        return rig
    }

    /// A's lines to B, B's to A, each merged.
    func exchange(_ a: SyncMac, _ b: SyncMac) async throws {
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
    }

    /// Every Mac flushes, sends to every other and merges, until two passes in
    /// a row change no Mac's page and no Mac's op-log files (names and sizes).
    /// The logs count as well as the pages: a merge can write lines that
    /// change no screen, and those lines wait for the next flush and send. Two
    /// quiet passes, because the last pass's merges can emit lines only the
    /// next flush sends. Macs that still disagree on the page are not an
    /// error here: that is the oracle's finding to report.
    func settle() async throws {
        func state() -> [[String]] {
            macs.map { mac in
                mac.page().flatMap { [$0.id, $0.text] } + mac.opLogFiles().map { "\($0.name):\($0.size)" }
            }
        }
        var quiet = 0
        for _ in 0..<10 {
            let before = state()
            for mac in macs { try await mac.flush() }
            for mac in macs { for other in macs where other !== mac { try mac.send(to: other) } }
            for mac in macs { try await mac.merge() }
            quiet = state() == before ? quiet + 1 : 0
            if quiet == 2 { return }
        }
        throw SyncRigError.didNotSettle
    }

    /// A copy of `a`'s folder with its op log and pending file removed: the
    /// `.md` reached a new Mac before `.maugham/ops/` did, so its open
    /// re-mints every id. The caller opens it.
    func reMintedCopy(of a: SyncMac, device: String = "mac-b") throws -> SyncMac {
        let dir = TestTemp.root.appendingPathComponent("SyncRig-\(device)-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: a.dir, to: dir)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(".maugham/ops"))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(".maugham/pending"))
        return SyncMac(device: device, dir: dir, docPath: a.docPath)
    }

    func closeAll() async {
        for mac in macs { await mac.doc?.close() }
    }
}
