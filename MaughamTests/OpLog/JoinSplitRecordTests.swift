import XCTest
@testable import MaughamCore
@testable import Maugham

/// **The Mac writes its joins and splits** (recorded, not guessed, plan 2a
/// Task 6). A Backspace that joins "Rain." into the paragraph above writes
/// the removal of "Rain." with `into` the survivor; a Return that splits a
/// paragraph writes `SplitRecord{from, into}` beside the half's creation.
/// Both through the door, on two Macs (`SyncMac.edit`): the join's notes
/// follow it to the survivor, open, on both Macs and cold; it holds over the
/// other Mac's unseen edit of "Rain." (RULING-75); ⌘Z brings "Rain." back as
/// itself; a crash keeps it (the pending file).
@MainActor
final class JoinSplitRecordTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private var rigs: [SyncRig] = []

    override func tearDown() async throws {
        for rig in rigs { await rig.closeAll() }
        rigs = []
    }

    private static let book = "It was late.\n\nRain.\n\nMorning came."
    private static let joined = "It was late.Rain.\n\nMorning came."
    /// Where the Backspace at the start of "Rain." lands.
    private static let seam = "It was late.".utf16.count

    private func rig(_ prefix: String, md: String = book) async throws -> SyncRig {
        let rig = try await SyncRig.book(md, prefix: prefix)
        rigs.append(rig)
        return rig
    }

    /// Backspace at the start of "Rain.", through the door.
    private func join(_ mac: SyncMac) {
        mac.edit([CommittedEdit(range: Self.seam..<(Self.seam + 2), replacement: "", act: .typing)], to: Self.joined)
        XCTAssertNotNil(mac.doc.lastIdentityOutcome, "premise: the door chose, no fallback")
    }

    /// ⌘Z of that Backspace.
    private func undoJoin(_ mac: SyncMac) {
        mac.edit([CommittedEdit(range: Self.seam..<Self.seam, replacement: "\n\n", act: .undo)], to: Self.book)
        XCTAssertNotNil(mac.doc.lastIdentityOutcome, "premise: the door chose, no fallback")
    }

    private func annotation(_ mac: SyncMac, _ id: String) -> Annotation? {
        mac.doc.annotations(filter: .init(statuses: nil)).first { $0.id == id }
    }

    private func ops(_ mac: SyncMac) async throws -> [Op] {
        try await OpLogStore(projectURL: mac.dir).load(docId: mac.doc.docId)
    }

    /// The note as a third Mac's first open reads it.
    private func coldNote(_ mac: SyncMac, _ id: String) async throws -> Annotation? {
        AnnotationAggregation.allAnnotations(ops: try await ops(mac)).first { $0.id == id }
    }

    private func removals(_ mac: SyncMac, of id: String) async throws -> [Op.Removal] {
        try await ops(mac).flatMap { $0.removed ?? [] }.filter { $0.paragraphId == id }
    }

    // MARK: - Joins

    func test_aJoinCarriesItsNoteToTheSurvivor_openOnBothMacsAndCold() async throws {
        let rig = try await rig("join-note")
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.page().map(\.id)
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Rain")
        try await rig.settle()

        join(a)
        XCTAssertEqual(a.page().map(\.text), ["It was late.Rain.", "Morning came."], "premise: joined")
        XCTAssertEqual(annotation(a, note)?.paragraphId, ids[0], "on the survivor at once, before the flush")
        XCTAssertEqual(annotation(a, note)?.status, .open)

        try await a.flush()
        let written = try await removals(a, of: ids[1])
        XCTAssertEqual(written.map(\.into), [ids[0]], "the removal names the survivor")
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["It was late.Rain.", "Morning came."], mac.device)
            let n = try XCTUnwrap(annotation(mac, note), mac.device)
            XCTAssertEqual(n.paragraphId, ids[0], mac.device)
            XCTAssertEqual(n.status, .open, "\(mac.device): never archived")
            XCTAssertEqual(n.staleReason, .joined, mac.device)
            let cold = try await coldNote(mac, note)
            XCTAssertEqual(cold?.paragraphId, ids[0], "\(mac.device): cold")
            XCTAssertEqual(cold?.status, .open, "\(mac.device): cold")
            XCTAssertEqual(cold?.staleReason, .joined, "\(mac.device): cold")
        }
    }

    /// RULING-75: B rewrites "Rain." unseen while A joins it. Whichever line
    /// sorts last, "Rain." stays absorbed on both Macs and B's words are held
    /// (an `AbsorbedVersion`), and neither Mac's net calls them lost.
    func test_aJoinHoldsOverTheOtherMacsUnseenEdit_eitherOrder() async throws {
        for aFirst in [true, false] {
            let rig = try await rig("join-ruling75-\(aFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            let ids = a.page().map(\.id)
            let rainFell = "It was late.\n\nRain fell.\n\nMorning came."
            let at = "It was late.\n\nRain".utf16.count
            if aFirst { join(a); try await a.flush() }
            b.edit([CommittedEdit(range: at..<at, replacement: " fell", act: .typing)], to: rainFell)
            try await b.flush()
            if !aFirst { join(a); try await a.flush() }
            try await rig.settle()

            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), ["It was late.Rain.", "Morning came."],
                               "\(mac.device), A first \(aFirst): Rain. stays absorbed")
                XCTAssertEqual(mac.losses, [], "\(mac.device), A first \(aFirst): the join holds B's words")
                let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
                XCTAssertTrue(state.absorbedVersions.contains {
                    $0.absorbed == ids[1] && Deriver.visibleText($0.otherText) == "Rain fell."
                }, "\(mac.device), A first \(aFirst): B's words held: \(state.absorbedVersions)")
            }
        }
    }

    /// **Held words are shown** (close-out piece A; closing review 1.1). The
    /// review's steps: B rewrites "Rain." to "Rain fell." and saves; A, not
    /// having seen it, joins "Rain." into the paragraph above. On both Macs
    /// and cold, B's words are one open "changed on two devices" note on the
    /// survivor, its words readable, nothing offered to swap them in; the
    /// net calls nothing lost. Keep This on one Mac settles it on both, and
    /// a later merge leaves it settled. Every kept note memo equals a cold
    /// derive.
    func test_aJoinOverTheOtherMacsUnseenEditTellsTheirWordsOnTheSurvivor_eitherOrder() async throws {
        Document.checksKeptNoteMemoForTesting = true
        Document.keptNoteMemoMismatchesForTesting = []
        defer { Document.checksKeptNoteMemoForTesting = false }
        for aFirst in [true, false] {
            let rig = try await rig("join-held-note-\(aFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            let ids = a.page().map(\.id)
            let at = "It was late.\n\nRain".utf16.count
            if aFirst { join(a); try await a.flush() }
            b.edit([CommittedEdit(range: at..<at, replacement: " fell", act: .typing)],
                   to: "It was late.\n\nRain fell.\n\nMorning came.")
            try await b.flush()
            if !aFirst { join(a); try await a.flush() }
            try await rig.settle()

            var noteId = ""
            for mac in [a, b] {
                let tag = "\(mac.device), A first \(aFirst)"
                XCTAssertEqual(mac.page().map(\.text), ["It was late.Rain.", "Morning came."], "\(tag): premise")
                XCTAssertEqual(mac.losses, [], "\(tag): the net calls nothing lost")
                let log = try await ops(mac)
                let cold = MaughamNotes.derive(ops: log, state: Deriver.deriveWithSequenceFallback(ops: log),
                                               docId: mac.doc.docId)
                for (place, notes) in [("open", mac.doc.maughamNotes()), ("cold", cold)] {
                    XCTAssertEqual(notes.count, 1, "\(tag), \(place): \(notes)")
                    let note = try XCTUnwrap(notes.first, "\(tag), \(place)")
                    XCTAssertEqual(note.paragraphId, ids[0], "\(tag), \(place): on the survivor")
                    XCTAssertEqual(note.status, .open, "\(tag), \(place)")
                    guard case .replacedVersion(let facts) = note.kind else {
                        XCTFail("\(tag), \(place): a replaced version: \(note.kind)"); continue
                    }
                    XCTAssertEqual(facts.replacedText, "Rain fell.", "\(tag), \(place): B's words")
                    XCTAssertFalse(facts.canUseTheOther, "\(tag), \(place)")
                    XCTAssertEqual(MaughamNoteRowVerbs.decide(posture: .author, mayAct: true).otherVersion(for: note),
                                   .changedSince, "\(tag), \(place): Keep This only, the row says why")
                    noteId = note.id
                }
            }

            await XCTAssertThrowsErrorAsync(try await a.doc.useTheOther(noteId: noteId, undoManager: nil),
                                            "nothing swaps the held words in")
            try await a.doc.keepThis(noteId: noteId, undoManager: nil)
            try await rig.settle()
            b.type("Morning came.", "Morning came, again.")
            try await b.flush()
            try await rig.settle()
            for mac in [a, b] {
                XCTAssertEqual(mac.doc.maughamNotes().map(\.id), [noteId], "\(mac.device): the same note")
                XCTAssertEqual(mac.doc.maughamNotes().map(\.status), [.settled], "\(mac.device): stays kept")
                XCTAssertEqual(mac.losses, [], "\(mac.device): still nothing lost once kept")
            }
        }
        XCTAssertEqual(Document.keptNoteMemoMismatchesForTesting, [], "every kept note memo equals a cold derive")
    }

    /// The held note's memo (close-out piece A): with a held note standing,
    /// A's own line deleting the survivor ends the join's hold (B's words
    /// stand again as themselves, RULING-75's family), so the kept note memo
    /// must re-derive on a line naming the survivor. Checked against a cold
    /// derive at every append.
    func test_aLocalLineRemovingTheSurvivorOfAHeldVersionReDerivesTheNotes() async throws {
        Document.checksKeptNoteMemoForTesting = true
        Document.keptNoteMemoMismatchesForTesting = []
        defer { Document.checksKeptNoteMemoForTesting = false }
        let rig = try await rig("join-held-memo")
        let a = rig.macs[0], b = rig.macs[1]
        let at = "It was late.\n\nRain".utf16.count
        b.edit([CommittedEdit(range: at..<at, replacement: " fell", act: .typing)],
               to: "It was late.\n\nRain fell.\n\nMorning came.")
        try await b.flush()
        join(a)
        try await a.flush()
        try await rig.settle()
        XCTAssertEqual(a.doc.maughamNotes().count, 1, "premise: the held note")
        a.type("It was late.Rain.\n\n", "")
        try await a.flush()
        XCTAssertEqual(Document.keptNoteMemoMismatchesForTesting, [], "every kept note memo equals a cold derive")
    }

    /// Review I4: B joins "Rain." into the paragraph above and saves; A,
    /// unseen, types in "Rain." and merges B's line before saving. A's page
    /// equals the cold derive after the merge, after A's save and after the
    /// adoption: "Rain." is not kept on A's page beside the survivor holding
    /// its words. A's typing is written and held as an `AbsorbedVersion`
    /// (RULING-75), once, never lost.
    func test_aPeersJoinOfAParagraphTheWriterIsTypingIn_thePageIsColdsAtEachStep() async throws {
        let rig = try await rig("join-typed-in")
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.page().map(\.id)
        join(b)
        try await b.flush()
        let at = "It was late.\n\nRain".utf16.count
        a.edit([CommittedEdit(range: at..<at, replacement: " fell", act: .typing)],
               to: "It was late.\n\nRain fell.\n\nMorning came.")
        // The page the merge publishes, before its own save of A's typing.
        var published: [[String]] = []
        a.doc.publishedStateWillChangeForTesting = { published.append($0) }
        try b.send(to: a)
        try await a.merge()
        a.doc.publishedStateWillChangeForTesting = nil
        XCTAssertEqual(published.first, [ids[0], ids[2]],
                       "at the merge: Rain. is not kept beside the survivor showing its words")
        XCTAssertEqual(a.page().map(\.text), ["It was late.Rain.", "Morning came."], "after the merge")
        try await a.flush()
        let afterFlush = try await a.logged()
        XCTAssertEqual(a.page().map(\.text).joined(separator: "\n\n"), afterFlush, "after the save: the page is cold's")
        let written = try await ops(a).filter { $0.device == a.device && $0.kind != .bootstrap }
            .flatMap(\.changes).filter { $0.paragraphId == ids[1] }
        XCTAssertEqual(written.map(\.next), ["Rain fell."], "A's typing is written, once")
        try await rig.settle()
        for mac in [a, b] {
            let cold = try await mac.logged()
            XCTAssertEqual(mac.page().map(\.text).joined(separator: "\n\n"), cold, "\(mac.device): after the adoption")
            XCTAssertEqual(mac.page().map(\.text), ["It was late.Rain.", "Morning came."], mac.device)
            XCTAssertEqual(mac.losses, [], "\(mac.device): nothing lost")
            let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
            XCTAssertEqual(state.absorbedVersions.filter {
                $0.absorbed == ids[1] && Deriver.visibleText($0.otherText) == "Rain fell."
            }.count, 1, "\(mac.device): A's words held once: \(state.absorbedVersions)")
        }
    }

    /// Review, cannot-verify 1: a version a join held (B's unseen "Rain
    /// fell.") explains nothing once ⌘Z brings "Rain." back. A fault that
    /// then drops "Rain." at a merge is reported lost.
    func test_aHeldVersionExplainsNoLossOnceTheJoinIsUndone() async throws {
        let rig = try await rig("join-held-undone")
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.page().map(\.id)
        let at = "It was late.\n\nRain".utf16.count
        b.edit([CommittedEdit(range: at..<at, replacement: " fell", act: .typing)],
               to: "It was late.\n\nRain fell.\n\nMorning came.")
        try await b.flush()
        join(a)
        try await a.flush()
        try await rig.settle()
        let held = Deriver.deriveWithSequenceFallback(ops: try await ops(a)).absorbedVersions
        XCTAssertTrue(held.contains { $0.absorbed == ids[1] }, "premise: the join held B's words: \(held)")
        undoJoin(a)
        try await a.flush()
        try await rig.settle()
        let rain = try XCTUnwrap(a.page().first { $0.id == ids[1] }, "premise: Rain is back as itself")
        let after = Deriver.deriveWithSequenceFallback(ops: try await ops(a)).absorbedVersions
        XCTAssertEqual(rig.macs.flatMap(\.losses), [], "premise: nothing lost yet")
        // A fault drops it at B's next merge into A.
        b.type("Morning came.", "Morning came, again.")
        try await b.flush()
        a.doc.publishedStateWillChangeForTesting = { $0.removeAll { $0 == ids[1] } }
        try b.send(to: a)
        try await a.merge()
        a.doc.publishedStateWillChangeForTesting = nil
        XCTAssertEqual(a.losses.map(\.paragraphId), [ids[1]],
                       "\"\(rain.text)\" dropped by a fault is lost, not held (versions held now: \(after))")
    }

    /// Re-review N2: A's own join, taken in by a merge, then ⌘Z'd and the
    /// paragraph deleted again (saved between, or not). The deletion is a
    /// real removal: "Rain." gone on both Macs and cold, nothing held as
    /// another device's version.
    func test_aParagraphBroughtBackFromTheWritersOwnJoinThenDeletedIsRemoved() async throws {
        let late = "It was late.".utf16.count
        // A merge before the ⌘Z ends the door's memory of the join (the ⌘Z
        // falls back to words, a new paragraph), so the merge comes between
        // the ⌘Z and the deletion, with A's typing in the returned paragraph
        // unsaved across it.
        for (typesIn, flushBetween) in [(true, false), (true, true), (false, false), (false, true)] {
            let mergeBeforeUndo = false
            let tag = "types in Rain \(typesIn), flush between \(flushBetween)"
            let rig = try await rig("own-join-undone-deleted-\(typesIn)-\(flushBetween)")
            let a = rig.macs[0], b = rig.macs[1]
            let ids = a.page().map(\.id)
            join(a)
            try await a.flush()
            try await rig.settle()
            // A merge takes the join in: B's line adds a paragraph at the
            // end (a pure append, so A's ⌘Z stack stands).
            func bAppends() async throws {
                let end = b.doc.displayText.utf16.count
                b.edit([CommittedEdit(range: end..<end, replacement: "\n\nFour.", act: .typing)],
                       to: b.doc.displayText + "\n\nFour.")
                try await b.flush()
                try b.send(to: a)
                try await a.merge()
            }
            if mergeBeforeUndo {
                try await bAppends()
                XCTAssertEqual(a.doc.homes.cause(of: ids[1]), .joined, "\(tag): premise: the take-in reads Rain as joined")
            }
            a.edit([CommittedEdit(range: Self.seam..<Self.seam, replacement: "\n\n", act: .undo)],
                   to: a.doc.displayText.replacingOccurrences(of: "It was late.Rain.", with: "It was late.\n\nRain."))
            XCTAssertNotNil(a.doc.lastIdentityOutcome, "\(tag): premise: the door chose")
            var rain = "Rain."
            if typesIn {
                let at = "It was late.\n\nRain".utf16.count
                a.edit([CommittedEdit(range: at..<at, replacement: " again", act: .typing)],
                       to: a.doc.displayText.replacingOccurrences(of: "\n\nRain.", with: "\n\nRain again."))
                rain = "Rain again."
            }
            if !mergeBeforeUndo {
                try await bAppends()
                XCTAssertEqual(a.page().first { $0.id == ids[1] }?.text, rain,
                               "\(tag): A's own returned paragraph stays on A's page at the merge")
            }
            XCTAssertEqual(a.page().map(\.id).prefix(3), ids[...], "\(tag): premise: Rain back as itself")
            if flushBetween { try await a.flush() }
            let text = a.doc.displayText
            a.edit([CommittedEdit(range: late..<(late + "\n\n\(rain)".utf16.count), replacement: "", act: .typing)],
                   to: text.replacingOccurrences(of: "\n\n\(rain)", with: ""))
            try await a.flush()
            let removals = try await removals(a, of: ids[1])
            XCTAssertTrue(removals.contains { $0.into == nil }, "\(tag): a plain removal: \(removals)")
            try await rig.settle()
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), ["It was late.", "Morning came.", "Four."], "\(mac.device), \(tag)")
                let cold = try await mac.logged()
                XCTAssertEqual(cold, "It was late.\n\nMorning came.\n\nFour.", "\(mac.device), \(tag): cold")
                let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
                XCTAssertEqual(state.absorbedVersions, [], "\(mac.device), \(tag): nothing held")
                XCTAssertEqual(mac.losses, [], "\(mac.device), \(tag)")
            }
        }
    }

    /// Fix round 2 (lead's ruling, RULING-70): B rewrites "Rain." unseen
    /// while A joins it away; A's ⌘Z of the join, saved, is A's own told
    /// line. It stands ("Rain." on every Mac and cold) and B's "Rain fell.",
    /// which the join held, becomes one replaced version on "Rain.". Either
    /// sort order of B's rewrite against the join.
    func test_undoingAJoinOverAHeldVersionTellsTheHeldWordsAsReplaced_eitherOrder() async throws {
        for bFirst in [true, false] {
            let rig = try await rig("join-held-undo-\(bFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            let ids = a.page().map(\.id)
            let at = "It was late.\n\nRain".utf16.count
            if !bFirst { join(a); try await a.flush() }
            b.edit([CommittedEdit(range: at..<at, replacement: " fell", act: .typing)],
                   to: "It was late.\n\nRain fell.\n\nMorning came.")
            try await b.flush()
            if bFirst { join(a); try await a.flush() }
            try await rig.settle()
            for mac in [a, b] {
                let cold = try await mac.logged()
                XCTAssertEqual(mac.page().map(\.text).joined(separator: "\n\n"), cold, "\(mac.device), B first \(bFirst): joined")
            }
            let held = Deriver.deriveWithSequenceFallback(ops: try await ops(a)).absorbedVersions
            XCTAssertTrue(held.contains { $0.absorbed == ids[1] }, "premise: the join held B's words: \(held)")
            undoJoin(a)
            try await a.flush()
            try await rig.settle()
            for mac in [a, b] {
                let tag = "\(mac.device), B first \(bFirst)"
                let log = try await ops(mac)
                let state = Deriver.deriveWithSequenceFallback(ops: log)
                let dump = log.map { "\($0.device) \($0.kind) \($0.changes.map { "\($0.paragraphId)=\($0.prior ?? "nil")>\($0.next)" }) rm \(($0.removed ?? []).map { "\($0.paragraphId)->\($0.into ?? "-")" }) restored \($0.restored ?? [])" }
                let cold = try await mac.logged()
                XCTAssertEqual(mac.page().map(\.text).joined(separator: "\n\n"), cold, "\(tag): page == cold\n\(dump)")
                XCTAssertEqual(mac.page().map(\.text), ["It was late.", "Rain.", "Morning came."], "\(tag): A's return stands\n\(dump)")
                XCTAssertEqual(state.absorbedVersions, [], "\(tag): the survivor holds nothing")
                let replaced = state.replaced.filter { Deriver.visibleText($0.replacedText) == "Rain fell." }
                XCTAssertEqual(replaced.map(\.paragraphId), [ids[1]], "\(tag): B's words, once, replaced on Rain: \(state.replaced)")
                let notes = mac.doc.maughamNotes().filter {
                    if case .replacedVersion(let r) = $0.kind { return Deriver.visibleText(r.replacedText) == "Rain fell." }
                    return false
                }
                XCTAssertEqual(notes.map(\.paragraphId), [ids[1]], "\(tag): told once, on Rain")
                XCTAssertEqual(mac.losses, [], tag)
            }
        }
    }

    /// Re-review N2 at the seam: A's own join is taken in by a merge
    /// (`homes` reads Rain as joined) and the buffer holds a change of A's
    /// to Rain, off the page, that no merge took off (the state the review
    /// traced: a return's change left after the paragraph left again). The
    /// door writes a plain removal of it, so the fold holds nothing as
    /// another device's version. Driven at the buffer: no door history
    /// reaches it today (a ⌘Z after the merge falls back to a new id; one
    /// before it is flushed by the merge first).
    func test_aChangeOfTheWritersOwnToAParagraphTheirJoinTookOutIsRemovedPlainly() async throws {
        let rig = try await rig("own-join-change-off-page")
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.page().map(\.id)
        join(a)
        try await a.flush()
        let end = b.doc.displayText.utf16.count
        b.edit([CommittedEdit(range: end..<end, replacement: "\n\nFour.", act: .typing)], to: b.doc.displayText + "\n\nFour.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.doc.homes.cause(of: ids[1]), .joined, "premise: the take-in reads Rain as joined")
        XCTAssertFalse(a.doc.takenOffByAMerge.contains(ids[1]), "premise: no merge took Rain off A's page")
        a.doc.pending.recordChange(paragraphId: ids[1], prior: "Rain.", next: "Rain, pasted.")
        try await a.flush()
        let written = try await removals(a, of: ids[1]).filter { $0.into == nil }
        XCTAssertEqual(written.count, 1, "a plain removal of A's own")
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["It was late.Rain.", "Morning came.", "Four."], mac.device)
            let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
            XCTAssertEqual(state.absorbedVersions, [], "\(mac.device): A's own words are no other device's version")
        }
    }

    enum EditSorts: CaseIterable { case beforeTheJoin, betweenJoinAndUndo, afterTheUndo }

    /// Fix round 2 (the lead's ruling, RULING-70 over RULING-75): B rewrites
    /// "Rain." to "Rain fell." unseen while A joins it away and ⌘Z's that,
    /// saving each; B's line sorts before the join, between join and ⌘Z, or
    /// after the ⌘Z. Where the join held B's words (B's line sorts before
    /// the ⌘Z), A's "Rain." stands on every Mac and cold and B's words are
    /// told once as a replaced version on it; sorting after the ⌘Z, B's
    /// edit is simply newer and stands. Nothing held, nothing lost, and the
    /// page is cold's after each settle.
    func test_undoingAJoinOverAnUnseenEditShowsWhatTheFoldShows_wheneverTheEditSorts() async throws {
        for when in EditSorts.allCases {
            let tag = "B's edit \(when)"
            let rig = try await rig("undo-join-over-unseen-\(when)")
            let a = rig.macs[0], b = rig.macs[1]
            let ids = a.page().map(\.id)
            func bEdits() async throws {
                let at = "It was late.\n\nRain".utf16.count
                b.edit([CommittedEdit(range: at..<at, replacement: " fell", act: .typing)],
                       to: "It was late.\n\nRain fell.\n\nMorning came.")
                try await b.flush()
            }
            if when == .beforeTheJoin { try await bEdits() }
            join(a)
            try await a.flush()
            if when == .betweenJoinAndUndo { try await bEdits() }
            if when != .afterTheUndo {
                try await rig.settle()
                try await assertPageIsCold(rig, "\(tag): joined")
            }
            undoJoin(a)
            try await a.flush()
            if when == .afterTheUndo { try await bEdits() }
            try await rig.settle()
            try await assertPageIsCold(rig, "\(tag): undone")
            // Sorting after the ⌘Z, B's edit folds over "Rain." already back:
            // the join held nothing of it, so it is a newer edit that stands,
            // untold.
            let held = when != .afterTheUndo
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), ["It was late.", held ? "Rain." : "Rain fell.", "Morning came."],
                               "\(mac.device), \(tag)")
                XCTAssertEqual(mac.page().map(\.id), ids, "\(mac.device), \(tag): Rain as itself")
                let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
                XCTAssertEqual(state.absorbedVersions, [], "\(mac.device), \(tag): nothing held")
                let told = state.replaced.filter { Deriver.visibleText($0.replacedText) == "Rain fell." }
                XCTAssertEqual(told.map(\.paragraphId), held ? [ids[1]] : [],
                               "\(mac.device), \(tag): B's held words told once: \(state.replaced)")
                XCTAssertEqual(mac.losses, [], "\(mac.device), \(tag)")
            }
        }
    }

    private func assertPageIsCold(_ rig: SyncRig, _ tag: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        for mac in rig.macs {
            let cold = try await mac.logged()
            XCTAssertEqual(mac.page().map(\.text).joined(separator: "\n\n"), cold, "\(mac.device), \(tag): page == cold",
                           file: file, line: line)
        }
    }

    func test_undoOfAJoinBringsRainBackAsItselfWithItsNote_beforeAndAfterTheFlush() async throws {
        for flushFirst in [false, true] {
            let rig = try await rig("join-undo-\(flushFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            let ids = a.page().map(\.id)
            let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Rain")
            try await rig.settle()
            join(a)
            if flushFirst { try await a.flush(); try await rig.settle() }
            undoJoin(a)
            try await a.flush()
            try await rig.settle()
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.id), ids, "\(mac.device), flushed \(flushFirst): Rain. as itself")
                XCTAssertEqual(mac.page().map(\.text), ["It was late.", "Rain.", "Morning came."], mac.device)
                XCTAssertEqual(annotation(mac, note)?.paragraphId, ids[1], "\(mac.device), flushed \(flushFirst)")
                XCTAssertEqual(annotation(mac, note)?.status, .open, mac.device)
            }
            if !flushFirst {
                let written = try await removals(a, of: ids[1])
                XCTAssertEqual(written, [], "an undone join before the flush writes nothing of it")
            }
        }
    }

    /// Review I4, cold: A types in "Rain.", autosaves and dies; B's join of
    /// it arrives before A opens again. The recovered line writes A's typing
    /// and no removal of its own (the join took it out), so the fold holds
    /// A's words once and the page is cold's.
    func test_aRecoveredTypingInAParagraphAPeerJoinedIsHeld() async throws {
        let rig = try await rig("join-typed-in-crash")
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.page().map(\.id)
        join(b)
        try await b.flush()
        let at = "It was late.\n\nRain".utf16.count
        a.edit([CommittedEdit(range: at..<at, replacement: " fell", act: .typing)],
               to: "It was late.\n\nRain fell.\n\nMorning came.")
        try await a.doc.performAutosave()
        try b.send(to: a)
        try await a.crash()
        let recovered = try await ops(a).filter { $0.provenance?.synthesisSource == .pendingRecovery }
        XCTAssertEqual(recovered.flatMap(\.changes).filter { $0.paragraphId == ids[1] }.map(\.next), ["Rain fell."],
                       "A's typing is recovered, once")
        XCTAssertEqual(recovered.flatMap { $0.removed ?? [] }.filter { $0.paragraphId == ids[1] }, [],
                       "the join took it out: no removal of A's")
        try await rig.settle()
        for mac in [a, b] {
            let cold = try await mac.logged()
            XCTAssertEqual(mac.page().map(\.text).joined(separator: "\n\n"), cold, mac.device)
            XCTAssertEqual(mac.page().map(\.text), ["It was late.Rain.", "Morning came."], mac.device)
            let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
            XCTAssertEqual(state.absorbedVersions.filter {
                $0.absorbed == ids[1] && Deriver.visibleText($0.otherText) == "Rain fell."
            }.count, 1, "\(mac.device): A's words held once")
        }
    }

    func test_aCrashBetweenTheJoinAndTheFlushWritesTheJoinAtRecovery() async throws {
        let rig = try await rig("join-crash")
        let a = rig.macs[0]
        let ids = a.page().map(\.id)
        join(a)
        try await a.doc.performAutosave()
        try await a.crash()
        XCTAssertEqual(a.page().map(\.text), ["It was late.Rain.", "Morning came."])
        let recovered = try await ops(a).filter { $0.provenance?.synthesisSource == .pendingRecovery }
        let removal = try XCTUnwrap(recovered.flatMap { $0.removed ?? [] }.first { $0.paragraphId == ids[1] })
        XCTAssertEqual(removal.into, ids[0], "the recovered line carries the join")
    }

    /// C into B, then B into A, before one flush: both went into A.
    func test_aChainOfJoinsBeforeOneFlushNamesWhereTheWordsStand() async throws {
        let rig = try await rig("join-chain", md: "A1.\n\nB1.\n\nC1.")
        let a = rig.macs[0]
        let ids = a.page().map(\.id)
        a.edit([CommittedEdit(range: 8..<10, replacement: "", act: .typing)], to: "A1.\n\nB1.C1.")
        XCTAssertNotNil(a.doc.lastIdentityOutcome, "premise: the door chose")
        a.edit([CommittedEdit(range: 3..<5, replacement: "", act: .typing)], to: "A1.B1.C1.")
        XCTAssertNotNil(a.doc.lastIdentityOutcome, "premise: the door chose")
        try await a.flush()
        let b1 = try await removals(a, of: ids[1]), c1 = try await removals(a, of: ids[2])
        XCTAssertEqual(b1.map(\.into), [ids[0]])
        XCTAssertEqual(c1.map(\.into), [ids[0]], "C1's survivor left: its words stand in A1")
    }

    func test_typingInTheSurvivorBeforeTheFlushKeepsTheJoin() async throws {
        let rig = try await rig("join-then-type")
        let a = rig.macs[0]
        let ids = a.page().map(\.id)
        join(a)
        let end = "It was late.Rain.".utf16.count
        a.edit([CommittedEdit(range: end..<end, replacement: " Yes.", act: .typing)],
               to: "It was late.Rain. Yes.\n\nMorning came.")
        try await a.flush()
        let written = try await removals(a, of: ids[1])
        XCTAssertEqual(written.map(\.into), [ids[0]])
    }

    /// The survivor deleted before the flush: "Rain."'s words went with it,
    /// so its removal is plain (no paragraph on the page holds them).
    func test_aJoinWhoseSurvivorIsDeletedBeforeTheFlushIsAPlainRemoval() async throws {
        let rig = try await rig("join-survivor-gone")
        let a = rig.macs[0]
        let ids = a.page().map(\.id)
        join(a)
        a.edit([CommittedEdit(range: 0..<"It was late.Rain.\n\n".utf16.count, replacement: "", act: .typing)],
               to: "Morning came.")
        try await a.flush()
        let written = try await removals(a, of: ids[1])
        XCTAssertEqual(written.count, 1)
        XCTAssertNil(written.first?.into)
    }

    /// Cut "Rain." and paste it after "Morning came.": a move, not a join.
    func test_aCutAndPasteElsewhereIsAMoveNotAJoin() async throws {
        let rig = try await rig("join-move")
        let a = rig.macs[0]
        let ids = a.page().map(\.id)
        let start = "It was late.\n\n".utf16.count
        a.edit([CommittedEdit(range: start..<(start + "Rain.\n\n".utf16.count), replacement: "",
                              act: .cut(token: "move"))], to: "It was late.\n\nMorning came.")
        let end = "It was late.\n\nMorning came.".utf16.count
        a.edit([CommittedEdit(range: end..<end, replacement: "\n\nRain.", act: .paste(token: "move"))],
               to: "It was late.\n\nMorning came.\n\nRain.")
        try await a.flush()
        XCTAssertEqual(a.page().map(\.id), [ids[0], ids[2], ids[1]], "premise: moved as itself")
        let lines = try await ops(a)
        XCTAssertFalse(lines.contains { ($0.removed ?? []).contains { $0.into != nil } }, "no join")
        XCTAssertFalse(lines.contains { !($0.splits ?? []).isEmpty }, "no split")
    }

    // MARK: - Splits

    private static let whole = "It was late. Rain fell.\n\nMorning came."
    private static let cut = "It was late.\n\nRain fell.\n\nMorning came."
    private let rainSpan = SpanAnchor(quote: "Rain fell", prefix: "It was late. ", suffix: ".", posHint: 13)

    /// Return before "Rain": the space becomes the paragraph break.
    private func split(_ mac: SyncMac) {
        mac.edit([CommittedEdit(range: 12..<13, replacement: "\n\n", act: .typing)], to: Self.cut)
        XCTAssertNotNil(mac.doc.lastIdentityOutcome, "premise: the door chose, no fallback")
    }

    func test_aSplitCarriesASpanNoteToTheHalf_onBothMacs() async throws {
        let rig = try await rig("split-note", md: Self.whole)
        let a = rig.macs[0], b = rig.macs[1]
        let first = a.page()[0].id
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: first, body: "on Rain fell", span: rainSpan)
        try await rig.settle()
        split(a)
        let half = a.page()[1].id
        XCTAssertNotEqual(half, first, "premise: a new paragraph")
        XCTAssertEqual(annotation(a, note)?.paragraphId, half, "on the half at once, before the flush")
        try await a.flush()
        let all = try await ops(a)
        let line = try XCTUnwrap(all.last { !($0.splits ?? []).isEmpty })
        XCTAssertEqual(line.splits, [Op.SplitRecord(from: first, into: half)])
        XCTAssertEqual(line.created, [half], "beside the half's creation")
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["It was late.", "Rain fell.", "Morning came."], mac.device)
            XCTAssertEqual(annotation(mac, note)?.paragraphId, half, mac.device)
            XCTAssertEqual(annotation(mac, note)?.staleReason, .split, mac.device)
            XCTAssertEqual(annotation(mac, note)?.status, .open, mac.device)
            let cold = try await coldNote(mac, note)
            XCTAssertEqual(cold?.paragraphId, half, "\(mac.device): cold")
        }
    }

    /// B adds " hard" to the paragraph A splits, unseen: the two Macs agree,
    /// and B's words are not lost (the page or a held version keeps them).
    func test_aSplitAgainstTheOtherMacsUnseenEditKeepsTheirWords() async throws {
        let rig = try await rig("split-unseen", md: Self.whole)
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.page().map(\.id)
        split(a)
        try await a.flush()
        let at = "It was late. Rain fell".utf16.count
        b.edit([CommittedEdit(range: at..<at, replacement: " hard", act: .typing)],
               to: "It was late. Rain fell hard.\n\nMorning came.")
        try await b.flush()
        try await rig.settle()
        XCTAssertEqual(a.page().map(\.text), b.page().map(\.text), "the Macs agree")
        XCTAssertEqual(a.losses + b.losses, [])
        // RULING-70 as it stands (review M2): one replaced version on the
        // split paragraph holding B's whole text, open on both Macs and cold.
        let p = ids[0], bsText = "It was late. Rain fell hard."
        for mac in [a, b] {
            let onP = mac.doc.maughamNotes().filter { $0.paragraphId == p }
            XCTAssertEqual(onP.count, 1, "\(mac.device): one note on the split paragraph: \(onP)")
            guard let note = onP.first, case .replacedVersion(let r) = note.kind else {
                XCTFail("\(mac.device): a replaced version: \(onP)"); continue
            }
            XCTAssertEqual(note.status, .open, mac.device)
            XCTAssertTrue([r.replacedText, r.standingText].map(Deriver.visibleText).contains(bsText),
                          "\(mac.device): B's whole text: \(r)")
            let cold = Deriver.deriveWithSequenceFallback(ops: try await ops(mac)).replaced.filter { $0.paragraphId == p }
            XCTAssertEqual(cold.count, 1, "\(mac.device): cold: \(cold)")
            XCTAssertTrue(cold.contains { [$0.replacedText, $0.replacingText].map(Deriver.visibleText).contains(bsText) },
                          "\(mac.device): cold holds B's whole text: \(cold)")
        }
    }

    /// Return at the end of a paragraph cuts nothing: no split is written,
    /// so a whole-paragraph suggestion on it still applies (carry (c)).
    func test_returnAtAParagraphsEndWritesNoSplit() async throws {
        let rig = try await rig("split-at-end")
        let a = rig.macs[0]
        a.edit([CommittedEdit(range: Self.seam..<Self.seam, replacement: "\n\nThen.", act: .typing)],
               to: "It was late.\n\nThen.\n\nRain.\n\nMorning came.")
        try await a.flush()
        XCTAssertEqual(a.page().count, 4, "premise: a new paragraph")
        let lines = try await ops(a)
        XCTAssertFalse(lines.contains { !($0.splits ?? []).isEmpty })
    }

    /// Return then Backspace in one burst: no split and no join is written.
    func test_returnThenBackspaceInOneBurstWritesNeither() async throws {
        let rig = try await rig("split-then-join", md: Self.whole)
        let a = rig.macs[0]
        split(a)
        a.edit([CommittedEdit(range: 12..<14, replacement: " ", act: .typing)], to: Self.whole)
        try await a.flush()
        XCTAssertEqual(a.page().map(\.text), ["It was late. Rain fell.", "Morning came."])
        let lines = try await ops(a)
        XCTAssertFalse(lines.contains { !($0.splits ?? []).isEmpty }, "no split")
        XCTAssertFalse(lines.contains { ($0.removed ?? []).contains { $0.into != nil } }, "no join")
        XCTAssertTrue(a.doc.pending.joinMarks().isEmpty && a.doc.pending.splitMarks().isEmpty, "nothing pending")
    }
}
