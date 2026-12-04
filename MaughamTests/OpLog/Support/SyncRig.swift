import XCTest
@testable import MaughamCore
@testable import Maugham

/// The sync rig: several Macs on one book, each a project folder with its own
/// `Document` on its own device stream. Sync is a copy of one Mac's own op-log
/// files into another's folder, then the presenter's call
/// (`handleExternalLogChange`). Lifted out of `ParagraphOrderTests` so the
/// page oracle's suites share it.

enum SyncRigError: Error { case didNotSettle }

/// One Mac: its folder, its device, its open document.
@MainActor
final class SyncMac {
    let device: String
    let dir: URL
    var doc: Document!

    init(device: String, dir: URL) {
        self.device = device
        self.dir = dir
    }

    var url: URL { dir.appendingPathComponent("manuscript/c1.md") }

    func open() async throws {
        doc = try await Document.load(
            url: url, device: device, session: UUID().uuidString, presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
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

    /// The screen's paragraphs, in order, as the writer reads them.
    func page() -> [(id: String, text: String)] {
        doc.sequence.map { (id: $0, text: Deriver.visibleText(doc.paragraphs[$0] ?? "")) }
    }

    /// The Mac dies: the document is dropped without `close()`, and the next
    /// launch opens the folder again (the pending file is what recovers).
    func crash() async throws {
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
    static func book(_ md: String, macs count: Int = 2, prefix: String) async throws -> SyncRig {
        let rig = SyncRig()
        let (dirA, _) = try makeTestProject(prefix: prefix, initialMd: md)
        let a = SyncMac(device: "mac-a", dir: dirA)
        try await a.open()
        await a.doc.close()
        var all = [a]
        for i in 1..<max(count, 1) {
            let device = "mac-\(Character(UnicodeScalar(UInt8(97 + i))))"
            let dir = TestTemp.root.appendingPathComponent("\(prefix)-\(device)-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: dirA, to: dir)
            all.append(SyncMac(device: device, dir: dir))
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

    /// Every Mac flushes, sends to every other and merges, until a pass
    /// changes no Mac's page.
    func settle() async throws {
        func snapshot() -> [[String]] {
            macs.map { $0.page().flatMap { [$0.id, $0.text] } }
        }
        for _ in 0..<6 {
            let before = snapshot()
            for mac in macs { try await mac.flush() }
            for mac in macs { for other in macs where other !== mac { try mac.send(to: other) } }
            for mac in macs { try await mac.merge() }
            if snapshot() == before { return }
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
        return SyncMac(device: device, dir: dir)
    }

    func closeAll() async {
        for mac in macs { await mac.doc?.close() }
    }
}
