import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A deletion's emptying takes only the words it saw, through two Macs**
/// (RULING-68; the lead's ruling (a) of 2026-12-17). A deletion whose own
/// line also empties the paragraph (`prior` → "") witnesses its removal by
/// itself: `deleteParagraph(id:)`, whose production caller is the ⌘Z of a
/// safety-net Restore. B's edit A never saw,
/// sorting before or after A's line, stays on both Macs and in the log read
/// cold; before the fix, sorting before, it was lost unrecorded.
@MainActor
final class EmptyingOverUnseenWordsSyncTests: XCTestCase {

    private var rigs: [SyncRig] = []

    override func tearDown() async throws {
        for rig in rigs { await rig.closeAll() }
        rigs = []
    }

    private func offset(of id: String, in mac: SyncMac) -> Int {
        var at = 0
        for (pid, text) in mac.page() {
            if pid == id { return at }
            at += text.utf16.count + 2
        }
        return -1
    }

    private func replace(_ mac: SyncMac, in id: String, _ old: String, with new: String) {
        let text = mac.page().first { $0.id == id }!.text
        let start = offset(of: id, in: mac) + (text as NSString).range(of: old).location
        let after = (mac.doc.displayText as NSString).replacingCharacters(
            in: NSRange(location: start, length: old.utf16.count), with: new)
        mac.edit([CommittedEdit(range: start..<(start + old.utf16.count), replacement: new, act: .typing)], to: after)
    }

    private func assertPageIsCold(_ rig: SyncRig, _ want: [String], _ tag: String,
                                  file: StaticString = #filePath, line: UInt = #line) async throws {
        for mac in rig.macs {
            XCTAssertEqual(mac.page().map(\.text), want, "\(mac.device), \(tag): the page", file: file, line: line)
            let cold = try await mac.logged()
            XCTAssertEqual(cold, want.joined(separator: "\n\n"), "\(mac.device), \(tag): cold",
                           file: file, line: line)
            XCTAssertEqual(mac.losses, [], "\(mac.device), \(tag)", file: file, line: line)
        }
    }

    func test_bsUnseenWordsStayWhicheverSortsFirst() async throws {
        do {
            for bFirst in [true, false, nil] as [Bool?] {
                let tag = "B first \(String(describing: bFirst))"
                let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", macs: 2,
                                                 prefix: "emptying-\(String(describing: bFirst))")
                rigs.append(rig)
                let (a, b) = (rig.macs[0], rig.macs[1])
                let beta = a.page()[1].id
                if bFirst == true {
                    replace(b, in: beta, "Beta.", with: "Beta, B.")
                    try await b.flush()
                }
                a.doc.deleteParagraph(id: beta)
                try await a.flush()
                // Premise: A's line empties Beta and removes it, witnessed by itself.
                let line = try XCTUnwrap(a.doc.opLogSnapshot.last { $0.removed?.isEmpty == false }, tag)
                XCTAssertTrue(line.removed?.contains { $0.paragraphId == beta && $0.witness == line.opId } == true,
                              "\(tag): premise, self-witnessed")
                XCTAssertTrue(line.changes.contains { $0.paragraphId == beta && $0.next.isEmpty },
                              "\(tag): premise, the line empties it")
                if bFirst == false {
                    replace(b, in: beta, "Beta.", with: "Beta, B.")
                    try await b.flush()
                }
                try await rig.settle()
                if bFirst == nil {
                    try await assertPageIsCold(rig, ["Alpha.", "Gamma."], "\(tag): control, the deletion takes it")
                } else {
                    try await assertPageIsCold(rig, ["Alpha.", "Beta, B.", "Gamma."], "\(tag): B's words stay")
                }
            }
        }
    }
}
