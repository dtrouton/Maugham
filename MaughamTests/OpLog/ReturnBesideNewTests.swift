import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A paragraph brought back beside a new one keeps the place the screen
/// shows.** Cut "Two.", save, type "New." there, save, paste "Two." before
/// it: the line said it was arranged from an order without "Two.", so the
/// log read a return to its old place, "New." still hung on "One.", and the
/// two had changed places at the next open. A return beside a paragraph the
/// last order holding it did not have now carries no such order, so its own
/// order arranges (`Document.recordedLine`). Every other return still
/// carries it, and leaves another Mac's unseen move alone
/// (`ArrangementRecordTests`). Through the door, as the editor reports it.
@MainActor
final class ReturnBesideNewTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private var rigs: [SyncRig] = []

    override func tearDown() async throws {
        for rig in rigs { await rig.closeAll() }
        rigs = []
    }

    private func rig(_ book: [String], macs: Int = 1, script: Bool = false) async throws -> SyncRig {
        let rig = try await SyncRig.book(
            book.joined(separator: "\n\n"), macs: macs, prefix: "return-new",
            docPath: script ? "manuscript/s1.fountain" : "manuscript/c1.md", type: script ? .screenplay : .novel)
        rigs.append(rig)
        return rig
    }

    // MARK: - One edit, as the editor reports it

    private func paragraphs(_ mac: SyncMac) -> [String] {
        mac.doc.displayText.isEmpty ? [] : mac.doc.displayText.components(separatedBy: "\n\n")
    }

    private func start(_ all: [String], _ i: Int) -> Int { all[..<i].reduce(0) { $0 + $1.utf16.count + 2 } }

    /// The edit that takes `range` of `all` off the page, and the page after.
    private func taking(_ range: Range<Int>, from all: [String], _ act: CommittedEdit.Act) -> (CommittedEdit, [String]) {
        var after = all
        after.removeSubrange(range)
        let lo = range.upperBound < all.count || range.lowerBound == 0
            ? start(all, range.lowerBound) : start(all, range.lowerBound) - 2
        let hi = range.upperBound < all.count ? start(all, range.upperBound) : all.joined(separator: "\n\n").utf16.count
        return (CommittedEdit(range: lo..<hi, replacement: "", act: act), after)
    }

    /// The edit that puts `words` on the page before paragraph `i` of `all`.
    private func putting(_ words: [String], at i: Int, in all: [String], _ act: CommittedEdit.Act) -> (CommittedEdit, [String]) {
        var after = all
        after.insert(contentsOf: words, at: i)
        let block = words.joined(separator: "\n\n")
        if all.isEmpty { return (CommittedEdit(range: 0..<0, replacement: block, act: act), after) }
        if i < all.count {
            let at = start(all, i)
            return (CommittedEdit(range: at..<at, replacement: block + "\n\n", act: act), after)
        }
        let end = all.joined(separator: "\n\n").utf16.count
        return (CommittedEdit(range: end..<end, replacement: "\n\n" + block, act: act), after)
    }

    private func cut(_ mac: SyncMac, _ words: [String], act: CommittedEdit.Act? = nil,
                     file: StaticString = #filePath, line: UInt = #line) throws {
        let all = paragraphs(mac)
        let i = try XCTUnwrap(all.firstIndex(of: words[0]), file: file, line: line)
        let (edit, after) = taking(i..<(i + words.count), from: all, act ?? .cut(token: words.joined()))
        mac.edit([edit], to: after.joined(separator: "\n\n"))
    }

    private func put(_ mac: SyncMac, _ words: [String], after place: String?, act: CommittedEdit.Act? = nil,
                     file: StaticString = #filePath, line: UInt = #line) throws {
        let all = paragraphs(mac)
        let i = try place.map { try XCTUnwrap(all.firstIndex(of: $0), file: file, line: line) + 1 } ?? 0
        let (edit, after) = putting(words, at: i, in: all, act ?? .paste(token: words.joined()))
        mac.edit([edit], to: after.joined(separator: "\n\n"))
    }

    /// Screen, read cold, and reopened, all `want`.
    private func assertPage(_ mac: SyncMac, _ want: [String], _ leg: String,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertEqual(mac.page().map(\.text), want, "the screen, \(leg)", file: file, line: line)
        try await mac.flush()
        let cold = try await mac.logged()
        XCTAssertEqual(cold, want.joined(separator: "\n\n"), "read cold, \(leg)", file: file, line: line)
        await mac.doc.close()
        try await mac.open()
        XCTAssertEqual(mac.page().map(\.text), want, "reopened, \(leg)", file: file, line: line)
    }

    private func lastBase(_ mac: SyncMac) -> [String]? { mac.doc.opLogSnapshot.last { $0.sequence != nil }?.arrangedFrom }

    // MARK: - One Mac

    /// "New." typed where "Two." was cut, and "Two." pasted on either side of
    /// it, elsewhere, and put back by ⌘Z; in prose and in a screenplay.
    func test_aPasteBesideANewParagraph() async throws {
        for script in [false, true] {
            for (newAfter, pasteAfter, act, want) in [
                ("One.", "One.", nil, ["One.", "Two.", "New.", "Three.", "Four."]),
                ("One.", "New.", nil, ["One.", "New.", "Two.", "Three.", "Four."]),
                ("One.", "Three.", nil, ["One.", "New.", "Three.", "Two.", "Four."]),
                ("One.", nil, nil, ["Two.", "One.", "New.", "Three.", "Four."]),
                ("One.", "One.", .undo, ["One.", "Two.", "New.", "Three.", "Four."]),
                ("One.", "One.", .typing, ["One.", "Two.", "New.", "Three.", "Four."]),
                (nil, "One.", nil, ["New.", "One.", "Two.", "Three.", "Four."]),
                ("Three.", "Three.", nil, ["One.", "Three.", "Two.", "New.", "Four."]),
            ] as [(String?, String?, CommittedEdit.Act?, [String])] {
                let leg = "\(want), \(String(describing: act)), script \(script)"
                let a = try await rig(["One.", "Two.", "Three.", "Four."], script: script).macs[0]
                try cut(a, ["Two."])
                try await a.flush()
                try put(a, ["New."], after: newAfter, act: .typing)
                try await a.flush()
                try put(a, ["Two."], after: pasteAfter, act: act)
                try await assertPage(a, want, leg)
            }
        }
    }

    /// ⌘Z twice, in the undo manager's own order: "New." leaves, "Two." is back.
    func test_undoingTheTypingAndThenTheCut() async throws {
        let a = try await rig(["One.", "Two.", "Three."]).macs[0]
        try cut(a, ["Two."])
        try await a.flush()
        try put(a, ["New."], after: "One.", act: .typing)
        try await a.flush()
        try cut(a, ["New."], act: .undo)
        try await a.flush()
        try put(a, ["Two."], after: "One.", act: .undo)
        try await a.flush()
        XCTAssertNotNil(lastBase(a), "nothing new beside it: the line keeps its base")
        try await assertPage(a, ["One.", "Two.", "Three."], "undone")
        // And both redone, the typing after the cut.
        try cut(a, ["Two."], act: .redo)
        try await a.flush()
        try put(a, ["New."], after: "One.", act: .redo)
        try await assertPage(a, ["One.", "New.", "Three."], "redone")
    }

    /// Two cut together, or one after the other, and pasted back together, or
    /// apart with "New." between or outside them.
    func test_twoCutAndPastedBack() async throws {
        for together in [true, false] {
            for want in [["One.", "Two.", "Three.", "New.", "Four."], ["One.", "New.", "Two.", "Three.", "Four."],
                         ["One.", "Two.", "New.", "Three.", "Four."], ["One.", "Three.", "New.", "Two.", "Four."],
                         ["One.", "Three.", "Two.", "New.", "Four."], ["Three.", "One.", "Two.", "New.", "Four."]] {
                for savedBetween in [true, false] {
                    let a = try await rig(["One.", "Two.", "Three.", "Four."]).macs[0]
                    if together {
                        try cut(a, ["Two.", "Three."])
                    } else {
                        try cut(a, ["Two."])
                        try await a.flush()
                        try cut(a, ["Three."])
                    }
                    try await a.flush()
                    try put(a, ["New."], after: "One.", act: .typing)
                    try await a.flush()
                    for i in want.indices where ["Two.", "Three."].contains(want[i]) {
                        try put(a, [want[i]], after: i == 0 ? nil : want[i - 1],
                                act: .paste(token: together ? "Two.Three." : want[i]))
                        if savedBetween { try await a.flush() }
                    }
                    try await assertPage(a, want, "cut together \(together), saved between \(savedBetween)")
                }
            }
        }
    }

    /// A drag, unsaved between its two halves, beside a new paragraph; and a
    /// return beside one new paragraph while another old one is dragged.
    func test_aDragBesideANewParagraph() async throws {
        for saved in [false, true] {
            let a = try await rig(["One.", "Two.", "Three.", "Four."]).macs[0]
            try put(a, ["New."], after: "One.", act: .typing)
            if saved { try await a.flush() }
            try cut(a, ["Four."])
            try put(a, ["Four."], after: "One.")
            try await assertPage(a, ["One.", "Four.", "New.", "Two.", "Three."], "a drag, saved \(saved)")

            let b = try await rig(["One.", "Two.", "Three.", "Four."]).macs[0]
            try cut(b, ["Two."])
            try await b.flush()
            try put(b, ["New."], after: "One.", act: .typing)
            if saved { try await b.flush() }
            try cut(b, ["Four."])
            try put(b, ["Four."], after: nil)
            try put(b, ["Two."], after: "One.")
            try await assertPage(b, ["Four.", "One.", "Two.", "New.", "Three."], "with a drag, saved \(saved)")
        }
    }

    /// "New." typed in the same save as the cut; and a "Two." whose removal
    /// recorded no order (a rewind's line took it out).
    func test_whereTheRemovalHoldsNewOrRecordedNoOrder() async throws {
        let a = try await rig(["One.", "Two.", "Three."]).macs[0]
        try cut(a, ["Two."])
        try put(a, ["New."], after: "One.", act: .typing)
        try await a.flush()
        try put(a, ["Two."], after: "One.")
        try await assertPage(a, ["One.", "Two.", "New.", "Three."], "one save")

        let b = try await rig(["One.", "Three."]).macs[0]
        let before = try XCTUnwrap(b.doc.opLogSnapshot.last?.opId)
        try put(b, ["Two."], after: "One.", act: .typing)
        try await b.flush()
        try cut(b, ["Two."])
        try put(b, ["Two."], after: "One.")   // the door has seen it cut
        _ = try await b.doc.restoreToOp(opId: before)
        XCTAssertEqual(b.page().map(\.text), ["One.", "Three."], "premise")
        try put(b, ["New."], after: "One.", act: .typing)
        try await b.flush()
        try put(b, ["Two."], after: "One.")
        try await assertPage(b, ["One.", "Two.", "New.", "Three."], "taken out by a rewind")
    }

    /// The Mac dies before the paste is saved: the recovery writes the line.
    func test_aCrashBeforeThePasteIsSaved() async throws {
        let a = try await rig(["One.", "Two.", "Three."]).macs[0]
        try cut(a, ["Two."])
        try await a.flush()
        try put(a, ["New."], after: "One.", act: .typing)
        try await a.flush()
        try put(a, ["Two."], after: "One.")
        try await a.doc.performAutosave()
        try await a.crash()
        try await assertPage(a, ["One.", "Two.", "New.", "Three."], "recovered")
    }

    /// The rule's edge: the base is left off only beside a paragraph the last
    /// order holding the returning one did not have.
    func test_onlyAReturnBesideANewOneLeavesItsBaseOff() async throws {
        for (pasteAfter, kept) in [("One.", false), ("New.", false), ("Three.", true), (nil, true)] as [(String?, Bool)] {
            let a = try await rig(["One.", "Two.", "Three.", "Four."]).macs[0]
            try cut(a, ["Two."])
            try await a.flush()
            try put(a, ["New."], after: "One.", act: .typing)
            try await a.flush()
            XCTAssertNotNil(lastBase(a), "premise: typing keeps it")
            try put(a, ["Two."], after: pasteAfter)
            try await a.flush()
            XCTAssertEqual(a.doc.opLogSnapshot.last { $0.sequence != nil }?.restored?.count, 1, "premise: a return")
            XCTAssertEqual(lastBase(a) != nil, kept, "after \(String(describing: pasteAfter))")
        }
    }

    /// A re-minted copy's id is its original's, wherever it stands: in the
    /// marks, the base, the order remembered and beside the return.
    func test_aCopysIdIsItsOriginals() {
        let homes = ParagraphHomes(aliases: ["c2c2": "b2b2", "e4e4": "d4d4"])
        func beside(_ restored: String, on order: [String], base: [String], last: [String]) -> Bool {
            Document.returnsBesideANewOne([restored], on: order, base: base, homes: homes, lastOrder: { _ in last })
        }
        let new = ["a2a2", "b2b2", "f5f5"], known = ["a2a2", "b2b2", "d4d4"]
        XCTAssertTrue(beside("c2c2", on: new, base: ["a2a2", "f5f5"], last: known), "the mark's copy")
        XCTAssertFalse(beside("b2b2", on: new, base: ["a2a2", "c2c2"], last: known), "in the base as a copy: no return")
        XCTAssertFalse(beside("b2b2", on: known, base: ["a2a2", "d4d4"], last: ["a2a2", "b2b2", "e4e4"]), "remembered as a copy")
        XCTAssertFalse(beside("b2b2", on: ["a2a2", "b2b2", "e4e4"], base: ["a2a2", "d4d4"], last: known), "beside a copy")
    }

    /// Two thousand brought back from one removal are read against one set of
    /// the order it recorded.
    func test_manyReturnsFromOneRemoval_makeOneSet() {
        let old = (0..<4_100).map { "p\($0)" }, back = old[1_000..<3_000]
        let base = old.filter { !back.contains($0) }
        let cut = Op(
            opId: "01", docId: "d_x", at: Date(timeIntervalSince1970: 0), device: "a", session: "s",
            kind: .typingBurst, changes: [], sequence: base,
            removed: back.map { Op.Removal(paragraphId: $0, witness: "00") }, arrangedFrom: old)
        let log = RevertLog(ops: [cut])
        var sets = 0
        XCTAssertFalse(Document.returnsBesideANewOne(
            Set(back), on: old, base: base, homes: .none,
            lastOrder: { log.lastOrder(holding: $0, homes: .none) }, setMade: { sets += 1 }))
        XCTAssertEqual(sets, 1)
        XCTAssertLessThanOrEqual(log.work, 2 * old.count, "the log's orders are read once")
    }

    /// Returns from two removals, interleaved: each against its own order.
    func test_interleavedRemovals_eachReadAgainstItsOwnOrder() {
        let first = ["a2a2", "k2k2", "k3k3", "k4k4", "n2n2", "c2c2"], second = ["b2b2", "k2k2", "k3k3", "k4k4", "d2d2"]
        func beside(_ order: [String]) -> (Bool, sets: Int) {
            var sets = 0
            let answer = Document.returnsBesideANewOne(
                ["a2a2", "b2b2", "c2c2", "d2d2"], on: order, base: ["k2k2", "k3k3", "k4k4", "n2n2"], homes: .none,
                lastOrder: { first.contains($0) ? first : second }, setMade: { sets += 1 })
            return (answer, sets)
        }
        let apart = beside(["a2a2", "k2k2", "b2b2", "k3k3", "c2c2", "k4k4", "d2d2"])
        XCTAssertFalse(apart.0)
        XCTAssertEqual(apart.sets, 4)
        XCTAssertFalse(beside(["a2a2", "n2n2", "c2c2", "k2k2", "b2b2", "k3k3", "d2d2"]).0, "beside one its own order held")
        XCTAssertTrue(beside(["a2a2", "k2k2", "b2b2", "n2n2", "c2c2", "k4k4", "d2d2"]).0, "one only the other's held")
    }

    // MARK: - Two Macs

    /// A cuts, types and pastes while B, unsynced, moves a neighbour. Both
    /// end on one page, every word once: the newer line's order stands, with
    /// "New." after "Two." as A put it.
    func test_theOtherMacMovesANeighbourUnseen() async throws {
        for (moved, to, bOrder) in [
            ("Three.", nil, ["Three.", "One.", "Two.", "New.", "Four."]),
            ("One.", "Four.", ["Two.", "New.", "Three.", "Four.", "One."]),
            ("Two.", "Four.", ["One.", "Three.", "Four.", "Two.", "New."]),
        ] as [(String, String?, [String])] {
            for bFirst in [true, false] {
                let leg = "\(moved) moved, B first \(bFirst)"
                let rig = try await rig(["One.", "Two.", "Three.", "Four."], macs: 2)
                let a = rig.macs[0], b = rig.macs[1]
                func bMoves() async throws {
                    try cut(b, [moved])
                    try put(b, [moved], after: to)
                    try await b.flush()
                }
                try cut(a, ["Two."])
                try await a.flush()
                try put(a, ["New."], after: "One.", act: .typing)
                try await a.flush()
                if bFirst { try await bMoves() }
                try put(a, ["Two."], after: "One.")
                try await a.flush()
                if !bFirst { try await bMoves() }
                try await rig.settle()
                let want = bFirst ? ["One.", "Two.", "New.", "Three.", "Four."] : bOrder
                for mac in [a, b] { try await assertPage(mac, want, "\(mac.device), \(leg)") }
            }
        }
    }

    // MARK: - Random histories

    /// SplitMix64: a run is its seed.
    private struct RNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The seeds to run: fixed, unless a wider hunt asks for its own, about
    /// 900 to a two-minute test
    /// (`TEST_RUNNER_MAUGHAM_RETURN_SEEDS=900-1800 ./scripts/test.sh only ReturnBesideNewTests`).
    private func seeds(_ usual: Int) -> Range<Int> {
        let asked = (ProcessInfo.processInfo.environment["MAUGHAM_RETURN_SEEDS"] ?? "").split(separator: "-").compactMap { Int($0) }
        return asked.count == 2 && asked[0] < asked[1] ? asked[0]..<asked[1] : 0..<usual
    }

    private var made = 0
    private func word() -> String { made += 1; return "W\(made)." }

    /// The words on the page more than once.
    private func doubled(_ page: [String]) -> [String] {
        Dictionary(grouping: page, by: { $0 }).filter { $0.value.count > 1 && !$0.key.isEmpty }.keys.sorted()
    }

    /// The screen, an accepted split read as the paragraphs it makes.
    private func shown(_ mac: SyncMac) -> [String] {
        mac.page().flatMap { $0.text.components(separatedBy: "\n\n") }.filter { !$0.isEmpty }
    }

    private func cold(_ mac: SyncMac) async throws -> [String] {
        try await mac.logged().components(separatedBy: "\n\n").filter { !$0.isEmpty }
    }

    /// One writer's act on the page: typing a new paragraph, deleting one,
    /// cutting one or two, pasting them, a drag; never cutting what `held`
    /// names, on the other Mac's pasteboard. `moved` gathers what it cut or
    /// dragged. `alone`: also changes words, and now and then delivers an
    /// edit unreported, whose identity is guessed. Its name, for a failure.
    private func act(_ mac: SyncMac, clipboard: inout [String], deleted: inout Set<String>, held: [String] = [],
                     moved: inout Set<String>, alone: Bool = false, _ rng: inout RNG) -> String {
        let all = paragraphs(mac)
        let unreported = alone && Int.random(in: 0..<8, using: &rng) == 0
        func write(_ e: (CommittedEdit, [String])) {
            let text = e.1.joined(separator: "\n\n")
            if unreported { mac.doc.setFullText(text) } else { mac.edit([e.0], to: text) }
        }
        let place = Int.random(in: 0...all.count, using: &rng)
        switch Int.random(in: 0..<10, using: &rng) {
        case 2 where alone && !all.isEmpty:
            let i = Int.random(in: 0..<all.count, using: &rng)
            var after = all
            after[i] = "x" + all[i]
            let at = start(all, i)
            write((CommittedEdit(range: at..<at, replacement: "x", act: .typing), after))
            return "change \(all[i])"
        case 3 where all.count > 3:
            let i = Int.random(in: 0..<all.count, using: &rng)
            deleted.insert(all[i])
            write(taking(i..<(i + 1), from: all, .typing))
            return "delete \(all[i])"
        case 4...6 where !clipboard.isEmpty:
            let words = clipboard
            clipboard = []
            write(putting(words, at: place, in: all, .paste(token: words.joined())))
            return "paste \(words) at \(place)"
        case 4...6 where all.count > 3:
            let i = Int.random(in: 0..<(all.count - 1), using: &rng)
            let range = i..<(i + Int.random(in: 1...2, using: &rng))
            if all[range].contains(where: held.contains) { return "nothing" }
            clipboard = Array(all[range])
            moved.formUnion(clipboard)
            write(taking(range, from: all, .cut(token: clipboard.joined())))
            return "cut \(clipboard)"
        case 7 where all.count > 2:
            let i = Int.random(in: 0..<all.count, using: &rng)
            if held.contains(all[i]) { return "nothing" }
            moved.insert(all[i])
            let (off, rest) = taking(i..<(i + 1), from: all, .cut(token: all[i]))
            let to = Int.random(in: 0...rest.count, using: &rng)
            let (on, after) = putting([all[i]], at: to, in: rest, .paste(token: all[i]))
            mac.edit([off], to: rest.joined(separator: "\n\n"))
            mac.edit([on], to: after.joined(separator: "\n\n"))
            return "drag \(all[i]) to \(to)"
        default:
            let new = word()
            write(putting([new], at: place, in: all, .typing))
            return "type \(new) at \(place)"
        }
    }

    /// One Mac: the writer's acts, suggestions accepted and reverted, rewinds
    /// and reopens. After every save the log reads as the screen does. A wide
    /// hunt still finds a run in some hundreds that does not: M9-OL-066 says
    /// which.
    func test_randomHistories_theLogReadsAsTheScreen() async throws {
        var bad: [String] = []
        for seed in seeds(40) {
            var rng = RNG(state: UInt64(seed) &+ 1), clipboard: [String] = [], deleted: Set<String> = []
            var moved: Set<String> = []
            made = 0
            let rig = try await rig((0..<4).map { _ in word() })
            let a = rig.macs[0]
            var notes: [String] = [], said: [String] = []
            for _ in 0..<24 where said.last != "BAD" {
                switch Int.random(in: 0..<20, using: &rng) {
                case 0:
                    guard let id = a.doc.sequence.randomElement(using: &rng) else { break }
                    let next = ["", "\(word())\n\n\(word())", word()].randomElement(using: &rng)!
                    let note = try await a.doc.addAnnotation(
                        kind: .suggestedChange, paragraphId: id, body: "b", suggestedText: next)
                    try? await a.doc.acceptAnnotation(id: note)
                    notes.append(note)
                    clipboard = []
                    said.append("accept \(next.debugDescription) on \(a.doc.sequence.firstIndex(of: id).map(String.init) ?? "-")")
                case 1:
                    guard let note = notes.randomElement(using: &rng) else { break }
                    let pressed = await ResolveNoteVerbs.revert(note, in: a.doc, undoManager: nil, mayWrite: nil)
                    clipboard = []
                    said.append("revert \(notes.firstIndex(of: note)!): \(pressed)")
                case 2:
                    guard let op = a.doc.opLogSnapshot.suffix(12).randomElement(using: &rng) else { break }
                    _ = try? await a.doc.restoreToOp(opId: op.opId)
                    clipboard = []
                    said.append("rewind")
                case 3:
                    await a.doc.close()
                    try await a.open()
                    said.append("reopen")
                default:
                    said.append(act(a, clipboard: &clipboard, deleted: &deleted, moved: &moved, alone: true, &rng))
                }
                if Int.random(in: 0..<3, using: &rng) == 0 { continue }
                try await a.flush()
                let screen = shown(a), read = try await cold(a)
                said.append("saved \(screen)")
                if screen != read || !doubled(screen).isEmpty {
                    said.append("COLD \(read)")
                    said.append("BAD")
                }
            }
            if said.last == "BAD" { bad.append("seed \(seed):\n  " + said.joined(separator: "\n  ")) }
            await rig.closeAll()
            rigs = []
        }
        XCTAssertTrue(bad.isEmpty, "\(bad.count) of \(seeds(40).count) runs:\n" + bad.prefix(4).joined(separator: "\n"))
    }

    /// Two Macs, each acting and saving, synced now and then: they end on one
    /// page, which the log reads too, no word twice and none lost.
    func test_randomHistoriesOnTwoMacs_endOnOnePage() async throws {
        var bad: [String] = []
        for seed in seeds(20) {
            var rng = RNG(state: UInt64(seed) &+ 1_000_001), deleted: Set<String> = []
            made = 0
            let rig = try await rig((0..<4).map { _ in word() }, macs: 2)
            var clipboards: [[String]] = [[], []], said: [String] = [], moved: [Set<String>] = [[], []]
            for _ in 0..<16 {
                let i = Int.random(in: 0..<2, using: &rng), mac = rig.macs[i]
                if Int.random(in: 0..<6, using: &rng) == 0 {
                    try await mac.flush()
                    try mac.send(to: rig.macs[1 - i])
                    try await rig.macs[1 - i].merge()
                    said.append("\(mac.device) syncs to the other: \(shown(rig.macs[1 - i]))")
                    continue
                }
                said.append("\(mac.device) \(act(mac, clipboard: &clipboards[i], deleted: &deleted, held: clipboards[1 - i], moved: &moved[i], &rng)): \(shown(mac))")
                if Bool.random(using: &rng) { try await mac.flush(); said.append("\(mac.device) saves") }
            }
            for (i, mac) in rig.macs.enumerated() where !clipboards[i].isEmpty {
                let (edit, after) = putting(clipboards[i], at: 0, in: paragraphs(mac), .paste(token: clipboards[i].joined()))
                mac.edit([edit], to: after.joined(separator: "\n\n"))
                said.append("\(mac.device) paste \(clipboards[i]) at 0")
            }
            try await rig.settle()
            let pages = rig.macs.map(shown), read = try await cold(rig.macs[0])
            let lost = (1...made).map { "W\($0)." }.filter { !deleted.contains($0) && !pages[0].contains($0) }
            // A paragraph both Macs moved while apart can stand twice, where
            // the merge brought it back before the second paste: not asked.
            let twice = doubled(pages[0]).filter { !moved[0].intersection(moved[1]).contains($0) }
            if pages[0] != pages[1] || pages[0] != read || !twice.isEmpty || !lost.isEmpty {
                bad.append("seed \(seed):\n  " + (said + [
                    "A \(pages[0])", "B \(pages[1])", "COLD \(read)", "LOST \(lost)", "TWICE \(twice)",
                ]).joined(separator: "\n  "))
            }
            await rig.closeAll()
            rigs = []
        }
        XCTAssertTrue(bad.isEmpty, "\(bad.count) of \(seeds(20).count) runs:\n" + bad.prefix(4).joined(separator: "\n"))
    }
}
