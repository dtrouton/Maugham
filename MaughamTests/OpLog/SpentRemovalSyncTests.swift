import XCTest
@testable import MaughamCore
@testable import Maugham

/// **The spent removal, through two Macs** (the project owner's rulings,
/// 2026-12-14). B edits a paragraph A has not seen while A deletes it: the
/// deletion stands down (RULING-68) and the paragraph stays, with B's words,
/// on both Macs.
/// (i) The deletion is spent: B typing the words back to exactly what A's
/// deletion saw, or ⌘Z-ing its own edit, never lets it take the paragraph.
/// (ii) A's ⌘Z of its deletion, once the paragraph is back on its page,
/// changes nothing: the merge that brought it back leaves no editor undo that
/// could re-insert the deleted words beside it.
/// Both sort orders of B's edit against A's deletion; the screen always
/// equals the log read cold.
@MainActor
final class SpentRemovalSyncTests: XCTestCase {

    private var rigs: [SyncRig] = []

    override func setUp() async throws {
        Document.checksKeptNoteMemoForTesting = true
        Document.keptNoteMemoMismatchesForTesting = []
    }

    override func tearDown() async throws {
        XCTAssertEqual(Document.keptNoteMemoMismatchesForTesting, [], "every kept note memo equals a cold derive")
        Document.checksKeptNoteMemoForTesting = false
        for rig in rigs { await rig.closeAll() }
        rigs = []
    }

    private func rig(_ md: String, _ prefix: String) async throws -> SyncRig {
        let rig = try await SyncRig.book(md, macs: 2, prefix: prefix)
        rigs.append(rig)
        return rig
    }

    private func offset(of id: String, in mac: SyncMac) -> Int {
        var at = 0
        for (pid, text) in mac.page() {
            if pid == id { return at }
            at += text.utf16.count + 2
        }
        return -1
    }

    /// Replaces `old` inside paragraph `id`, through the door.
    private func replace(_ mac: SyncMac, in id: String, _ old: String, with new: String,
                         act: CommittedEdit.Act = .typing) {
        let text = mac.page().first { $0.id == id }!.text
        let start = offset(of: id, in: mac) + (text as NSString).range(of: old).location
        let after = (mac.doc.displayText as NSString).replacingCharacters(
            in: NSRange(location: start, length: old.utf16.count), with: new)
        mac.edit([CommittedEdit(range: start..<(start + old.utf16.count), replacement: new, act: act)], to: after)
    }

    /// Deletes paragraph `id` and the break before it, through the door.
    private func deleteParagraph(_ mac: SyncMac, _ id: String) {
        let page = mac.page()
        let at = page.firstIndex { $0.id == id }!
        let start = offset(of: id, in: mac) - 2
        let length = page[at].text.utf16.count + 2
        let after = (mac.doc.displayText as NSString).replacingCharacters(
            in: NSRange(location: start, length: length), with: "")
        mac.edit([CommittedEdit(range: start..<(start + length), replacement: "", act: .typing)], to: after)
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

    /// B edits "Beta." to "Beta, B." unseen while A deletes it, in the order
    /// `bFirst` says (which line sorts first), then all settle.
    private func stoodDown(_ bFirst: Bool, _ prefix: String) async throws -> (SyncRig, String) {
        let rig = try await rig("Alpha.\n\nBeta.\n\nGamma.", prefix)
        let (a, b) = (rig.macs[0], rig.macs[1])
        let beta = a.page()[1].id
        if bFirst {
            replace(b, in: beta, "Beta.", with: "Beta, B.")
            try await b.flush()
        }
        deleteParagraph(a, beta)
        try await a.flush()
        if !bFirst {
            replace(b, in: beta, "Beta.", with: "Beta, B.")
            try await b.flush()
        }
        try await rig.settle()
        try await assertPageIsCold(rig, ["Alpha.", "Beta, B.", "Gamma."], "premise: B's unseen words keep it")
        return (rig, beta)
    }

    func test_typingTheWordsBackNeverLetsTheDeletionTakeIt_eitherOrder() async throws {
        for bFirst in [true, false] {
            for act in [CommittedEdit.Act.typing, .undo] {
                let tag = "B first \(bFirst), \(act)"
                let (rig, beta) = try await stoodDown(bFirst, "spent-retype-\(bFirst)-\(act == .undo)")
                let b = rig.macs[1]
                replace(b, in: beta, ", B.", with: ".", act: act)
                try await b.flush()
                let cold = try await b.logged()
                XCTAssertEqual(cold, "Alpha.\n\nBeta.\n\nGamma.", "\(tag): B's folder read cold")
                try await rig.settle()
                try await assertPageIsCold(rig, ["Alpha.", "Beta.", "Gamma."], tag)
                await b.doc.close()
                try await b.open()
                XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "\(tag): B reopened")
                XCTAssertEqual(b.page()[1].id, beta, "\(tag): as itself")
            }
        }
    }

    /// Ruling (ii). A deletes "Rain.", B rewrites it to "Rain fell." unseen;
    /// the merge brings it back onto A's page. A merge that is not a pure
    /// append already drops the editor's typing undo (ADR 0023 D1); one that
    /// only appends at the end kept it, so A's ⌘Z re-inserted "Rain." beside
    /// "Rain fell.". A merge that brings back a paragraph this page took out
    /// keeps no undo: ⌘Z reaches nothing, and "Rain fell." stays on both.
    func test_undoOfADeletionWhoseParagraphCameBackChangesNothing_eitherOrder_midAndLast() async throws {
        for last in [false, true] {
            for bFirst in [true, false] {
                let tag = "last \(last), B first \(bFirst)"
                let md = last ? "It was late.\n\nRain." : "It was late.\n\nRain.\n\nMorning came."
                let rig = try await rig(md, "spent-undo-\(last)-\(bFirst)")
                let (a, b) = (rig.macs[0], rig.macs[1])
                let rain = a.page()[1].id
                if bFirst {
                    replace(b, in: rain, "Rain.", with: "Rain fell.")
                    try await b.flush()
                }
                deleteParagraph(a, rain)
                try await a.flush()
                _ = a.doc.consumeUndoCoherentApplyFlag()
                if !bFirst {
                    replace(b, in: rain, "Rain.", with: "Rain fell.")
                    try await b.flush()
                }
                try b.send(to: a)
                try await a.merge()
                XCTAssertTrue(a.page().contains { $0.id == rain && $0.text == "Rain fell." },
                              "\(tag): premise: back on A's page")
                XCTAssertFalse(a.doc.consumeUndoCoherentApplyFlag(),
                               "\(tag): the merge that brought it back keeps no editor undo")
                let before = try await OpLogStore(projectURL: a.dir).load(docId: a.doc.docId).count
                try await a.flush()
                let after = try await OpLogStore(projectURL: a.dir).load(docId: a.doc.docId).count
                XCTAssertEqual(after, before,
                               "\(tag): nothing written")
                try await rig.settle()
                let want = last ? ["It was late.", "Rain fell."] : ["It was late.", "Rain fell.", "Morning came."]
                try await assertPageIsCold(rig, want, tag)
            }
        }
    }

    /// The rest of the Task 6 probe: A's ⌘Z lands before B's unseen edit
    /// reaches A, so A's page never had the paragraph back and its ⌘Z is a
    /// real return ("Rain." as itself). B's edit sorting between A's deletion
    /// and A's ⌘Z, or after it: whichever the fold keeps, the screen equals
    /// the log read cold on both Macs, and B's words are on the page or told
    /// as a replaced version, never lost.
    func test_undoBeforeThePeersEditArrivesShowsWhatTheFoldShows_eitherSort() async throws {
        let book = "It was late.\n\nRain.\n\nMorning came."
        let late = "It was late.".utf16.count
        for bBetween in [true, false] {
            let tag = bBetween ? "B's edit sorts between the deletion and the ⌘Z" : "B's edit sorts after the ⌘Z"
            let rig = try await rig(book, "spent-undo-early-\(bBetween)")
            let (a, b) = (rig.macs[0], rig.macs[1])
            let rain = a.page()[1].id
            deleteParagraph(a, rain)
            try await a.flush()
            if bBetween {
                replace(b, in: rain, "Rain.", with: "Rain fell.")
                try await b.flush()
            }
            a.edit([CommittedEdit(range: late..<late, replacement: "\n\nRain.", act: .undo)], to: book)
            try await a.flush()
            XCTAssertEqual(a.page().map(\.id)[1], rain, "\(tag): premise: back as itself")
            if !bBetween {
                replace(b, in: rain, "Rain.", with: "Rain fell.")
                try await b.flush()
            }
            try await rig.settle()
            let cold = try await a.logged()
            for mac in rig.macs {
                XCTAssertEqual(mac.page().map(\.text).joined(separator: "\n\n"), cold, "\(mac.device), \(tag): page == cold")
                XCTAssertEqual(mac.losses, [], "\(mac.device), \(tag)")
            }
            let state = Deriver.deriveWithSequenceFallback(
                ops: try await OpLogStore(projectURL: a.dir).load(docId: a.doc.docId))
            let told = state.replaced.contains { Deriver.visibleText($0.replacedText) == "Rain fell." }
            XCTAssertTrue(cold.contains("Rain fell.") || told, "\(tag): B's words on the page or told")
        }
    }

    /// The control: a peer's new paragraph appended at the end is still a
    /// pure append, and keeps the writer's undo (E3(b)).
    func test_aPeersNewParagraphAtTheEndStillKeepsTheUndo() async throws {
        let rig = try await rig("It was late.\n\nRain.", "spent-undo-control")
        let (a, b) = (rig.macs[0], rig.macs[1])
        let end = b.doc.displayText.utf16.count
        b.edit([CommittedEdit(range: end..<end, replacement: "\n\nMorning came.", act: .typing)],
               to: b.doc.displayText + "\n\nMorning came.")
        try await b.flush()
        _ = a.doc.consumeUndoCoherentApplyFlag()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.page().map(\.text), ["It was late.", "Rain.", "Morning came."], "premise")
        XCTAssertTrue(a.doc.consumeUndoCoherentApplyFlag(), "a pure append keeps the undo")
    }
}
