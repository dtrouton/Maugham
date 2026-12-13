import XCTest
@testable import MaughamCore
@testable import Maugham

/// The page oracle (RULING-69 as a check): no typed words silently leave the
/// page. It watches what each writer saw and typed, by paragraph TEXT read off
/// the screens, never off op-log lines (that independence is the point), and
/// after `rig.settle()` names every typed version, and every opening paragraph,
/// that is neither on the page, nor was seen by a writer who replaced it, nor
/// is shown by a note.
///
/// Two contracts the caller keeps, each guarded by an `XCTFail`:
/// - **Typed texts are unique.** Every accounting is by text against global
///   sets, so a typed text equal to the book's opening text or to any earlier
///   typed text would let one copy excuse the other's loss. An act that types
///   such a text fails, unless the same act also replaced that text (a move
///   whose ids change stays legal; through `SyncMac.type` an unchanged
///   paragraph keeps its id, so today that exemption is belt and braces).
///   Generators stamp each version with a token. A restoring act
///   (`asyncWriterAct(on:restoring:_:)`) may bring an earlier text back, but
///   fails if that text then shows twice on its page.
/// - `shownTwice` counts the settled page's texts that show more often than
///   allowed: as often as the book began with them, and a typed text once,
///   however many records it has.
/// - `staleShown` counts the settled page's paragraphs showing a version some
///   writer replaced and no writer's act put back: a superseded version shown
///   beside its successor. A measure, not a violation; callers decide.
/// - **Only a writer's own act is wrapped**: typing (`type(on:_:_:)`, the form
///   to use), a rewind, an accept. A crash, flush, send or merge inside the
///   closure would excuse whatever it takes off the page as "seen and
///   replaced". The guard: the act fails when the Mac's `Document` applied
///   another hand's change during it (`externalChangesApplied` moved, which a
///   merge of files delivered before the act also moves, where a file-size
///   snapshot would miss it) or was replaced (a crash's reopen). Delivery
///   alone (`send`) changes no page, so it is not guarded.
@MainActor
struct PageOracle {
    struct Violation: Equatable, CustomStringConvertible {
        enum Kind {
            case leftThePage, screensDisagree, folderDisagrees
            /// A note the writer placed on a paragraph is not open on that
            /// paragraph (the one whose text holds its name) on some Mac:
            /// `text` says which note, where and how (`identityViolations`).
            case noteLeftItsParagraph
        }
        let kind: Kind
        let mac: String        // the device that typed it, "opening" for the book's own text, or whose screen differs
        let text: String       // the typed version, or "" for a disagreement
        let act: Int           // the index of the act that typed it (-1: planted or a disagreement)

        var description: String {
            "\(kind) on \(mac) at act \(act): \(text.debugDescription)"
        }
    }
    struct Report {
        var violations: [Violation]
        var shownTwice: Int
        /// Settled-page paragraphs whose text a writer replaced and no
        /// writer's act put back (see the type's comment), and their texts.
        var staleShown: Int = 0
        var staleTexts: [String] = []
        /// Of `staleTexts`, the twin instances only the over-count of
        /// `instancesReplaced` calls stale: one device's own count
        /// (`instancesSurelyReplaced`) leaves them standing. Each device
        /// replaced an instance under an id of its own, and whether that was
        /// one instance or two the text alone cannot say.
        var undecidedTwins: [String] = []
        /// Typed versions off the page excused only as words a writer saw
        /// in a note on a paragraph it took off (`seenInARemovedNote`).
        var excusedByARemovedNote = 0
    }

    private struct Typed { let mac: String; let text: String; let act: Int }
    private struct Before {
        let page: [(id: String, text: String)]
        let doc: Document?
        let applied: Int
        /// The words this Mac's replaced-version notes showed, by paragraph.
        let notedOn: [String: [String]]
    }

    private let shownByNote: (SyncMac) -> [String]
    private let notedOn: (SyncMac) -> [String: [String]]
    private var seenAndReplaced: Set<String> = []
    /// Words a writer's act saw in a note on a paragraph it took off its
    /// page, with that paragraph's id (round 2). The paragraph gone, the
    /// fold drops its note's record (a non-member's); the writer had the
    /// words in front of them. Excused only while that paragraph is off the
    /// settled page: back, its note must show them again. Counted by
    /// `excusedByARemovedNote`. Lifecycle: one history.
    private var seenInARemovedNote: [String: String] = [:]
    /// Per text, per Mac, the paragraph ids whose copy of it that Mac's
    /// writer replaced: how many INSTANCES of a twin (a line the book
    /// began with more than once) were replaced (plan 5 Task 5).
    private var replacedInstances: [String: [String: Set<String>]] = [:]
    private var typed: [Typed] = []
    private var acts = 0
    /// The texts the book began with: `shownTwice` allows each once without
    /// anyone having typed it, no writer may type one again, and `check`
    /// reports one that left the page unseen (mac "opening", act -1). Set by
    /// `begin(_:)`; otherwise taken from the page before the first act.
    private var baseline: [String]?

    /// `shownByNote`: the texts a Mac's notes show (RULING-73). Empty until plan 2.
    /// `notedOn`: the words a Mac's replaced-version notes show, by the
    /// paragraph each is on (round 2: a writer who takes that paragraph off
    /// saw them).
    init(shownByNote: @escaping (SyncMac) -> [String] = { _ in [] },
         notedOn: @escaping (SyncMac) -> [String: [String]] = { _ in [:] }) {
        self.shownByNote = shownByNote
        self.notedOn = notedOn
    }

    /// Takes the book's opening texts from Mac 0, before any act.
    mutating func begin(_ rig: SyncRig) {
        baseline = rig.macs.first?.page().map(\.text) ?? []
    }

    /// The writer types on `mac`: `mac.type(old, new)`, wrapped. The form
    /// callers use for typing.
    mutating func type(
        on mac: SyncMac, _ old: String, _ new: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        writerAct(on: mac, file: file, line: line) {
            mac.type(old, new, file: file, line: line)
        }
    }

    /// Wrap ONE writer act. Reads the Mac's page before and after `act`.
    /// Only a writer's own act may be wrapped (see the type's comment).
    mutating func writerAct(
        on mac: SyncMac, file: StaticString = #filePath, line: UInt = #line,
        _ act: () throws -> Void
    ) rethrows {
        let before = snapshot(mac)
        try act()
        record(mac, before, restoring: false, file: file, line: line)
    }

    /// `writerAct` for a synchronous act that puts earlier text back (an
    /// undo of a deletion, the paste of a cut): see
    /// `asyncWriterAct(on:restoring:_:)`.
    /// `repeating: true` is ONLY for the same words typed on purpose on a
    /// second Mac (`doorActs`' crossing identical edits): a text another
    /// Mac already typed is recorded again, for this Mac, not failed.
    /// `moving: true` (with `restoring`) is ONLY for an act that puts a
    /// paragraph back as it was, its own id and words (a cut's paste, a
    /// deletion's ⌘Z): no words changed, so the version keeps its record,
    /// and only this Mac's own excuse for it (its cut, its deletion) is
    /// withdrawn; another writer who replaced those words having seen them
    /// keeps theirs (fix round 1: a move on one Mac under another Mac's
    /// edit of the same paragraph is not a new version).
    mutating func writerAct(
        on mac: SyncMac, restoring: Bool, repeating: Bool = false, moving: Bool = false,
        file: StaticString = #filePath, line: UInt = #line,
        _ act: () throws -> Void
    ) rethrows {
        let before = snapshot(mac)
        try act()
        record(mac, before, restoring: restoring, repeating: repeating, moving: moving, file: file, line: line)
    }

    /// Wrap ONE asynchronous writer act (a rewind, an accept). Its own name,
    /// so a synchronous `writerAct` in an async test never resolves to it.
    mutating func asyncWriterAct(
        on mac: SyncMac, file: StaticString = #filePath, line: UInt = #line,
        _ act: () async throws -> Void
    ) async rethrows {
        try await asyncWriterAct(on: mac, restoring: false, file: file, line: line, act)
    }

    /// `restoring: true` is ONLY for an act that puts earlier text back (a
    /// rewind, a restore). A text it brings back that equals an opening text
    /// or an earlier typed text is not a uniqueness failure: it is recorded
    /// again as typed by this Mac at this act (earlier records of it are
    /// dropped), so a later loss of it is reported and attributed here. A
    /// brand-new text is handled as usual.
    mutating func asyncWriterAct(
        on mac: SyncMac, restoring: Bool,
        file: StaticString = #filePath, line: UInt = #line,
        _ act: () async throws -> Void
    ) async rethrows {
        let before = snapshot(mac)
        try await act()
        record(mac, before, restoring: restoring, file: file, line: line)
    }

    private mutating func snapshot(_ mac: SyncMac) -> Before {
        let page = mac.page()
        if baseline == nil { baseline = page.map(\.text) }
        return Before(page: page, doc: mac.doc, applied: mac.doc?.externalChangesApplied ?? 0,
                      notedOn: notedOn(mac))
    }

    private mutating func record(
        _ mac: SyncMac, _ before: Before, restoring: Bool, repeating: Bool = false, moving: Bool = false,
        file: StaticString, line: UInt
    ) {
        let after = mac.page()
        let index = acts
        acts += 1

        // A refused act teaches the oracle nothing: what it changed is
        // neither seen-and-replaced nor typed.
        if mac.doc !== before.doc {
            XCTFail(
                "not a writer's act: act \(index) on \(mac.device) replaced its Document (a crash or reopen)",
                file: file, line: line)
            return
        }
        if (mac.doc?.externalChangesApplied ?? 0) != before.applied {
            XCTFail(
                "not a writer's act: act \(index) on \(mac.device) applied another hand's change (a merge)",
                file: file, line: line)
            return
        }

        var afterById: [String: String] = [:]
        for p in after { afterById[p.id] = p.text }
        var beforeById: [String: String] = [:]
        for p in before.page { beforeById[p.id] = p.text }

        // Seen and replaced: on the page before, changed or gone after.
        var seen: Set<String> = []
        for p in before.page where afterById[p.id] != p.text {
            seen.insert(p.text)
            replacedInstances[p.text, default: [:]][mac.device, default: []].insert(p.id)
        }
        seenAndReplaced.formUnion(seen)
        for p in before.page where afterById[p.id] == nil {
            for text in before.notedOn[p.id] ?? [] where seenInARemovedNote[text] == nil {
                seenInARemovedNote[text] = p.id
            }
        }
        // Typed: on the page after, new or changed since before.
        var known = Set(baseline ?? []).union(typed.map(\.text))
        var put: Set<String> = []
        for p in after where beforeById[p.id] != p.text {
            if known.contains(p.text), !seen.contains(p.text) {
                if restoring {
                    // Restored, not repeated: but one copy on the page only,
                    // or one copy would cover the other's loss.
                    if after.filter({ $0.text == p.text }).count > 1, !put.contains(p.text) {
                        XCTFail(
                            "a restore may not leave its text on the page twice: act \(index) on \(mac.device) restored \(p.text.debugDescription)",
                            file: file, line: line)
                    }
                    if moving {
                        put.insert(p.text)
                        continue
                    }
                    typed.removeAll { $0.text == p.text }
                } else if repeating, typed.contains(where: { $0.text == p.text && $0.mac != mac.device }) {
                    // The same words, typed again on purpose on this Mac.
                } else {
                    XCTFail(
                        "typed texts must be unique: act \(index) on \(mac.device) typed \(p.text.debugDescription) again",
                        file: file, line: line)
                }
            }
            known.insert(p.text)
            put.insert(p.text)
            typed.append(Typed(mac: mac.device, text: p.text, act: index))
        }
        // What this act PUT on the page (a restored text, or one whose id
        // changed) is on a writer's screen again by a writer's act: its old
        // excuse is withdrawn, so a later silent loss of it is reported. Only
        // what the act put there: a text merely still showing on an unsynced
        // screen keeps the excuse another writer earned by replacing it.
        for text in put {
            guard moving, beforeById.values.contains(text) == false else {
                seenAndReplaced.remove(text)
                replacedInstances[text] = nil
                continue
            }
            replacedInstances[text]?[mac.device] = nil
            if replacedInstances[text]?.isEmpty ?? true {
                seenAndReplaced.remove(text)
                replacedInstances[text] = nil
            }
        }
    }

    /// How many instances of a twin `text` writers replaced: the distinct
    /// paragraph ids replaced over every Mac, at most as many as the book
    /// began with. One instance replaced on two Macs under different ids
    /// (a re-minted copy's and its original's, before the history arrived)
    /// counts twice, so the check can excuse one twin too many there; it
    /// never reports a loss that is not one.
    private func instancesReplaced(_ text: String) -> Int {
        let ids = (replacedInstances[text] ?? [:]).values.reduce(into: Set<String>()) { $0.formUnion($1) }
        return min(ids.count, (baseline ?? []).filter { $0 == text }.count)
    }

    /// The instances of a twin `text` surely replaced: the most any one
    /// device replaced, under its own ids (each one a distinct paragraph
    /// there), at most as many as the book began with. With
    /// `instancesReplaced` it bounds the truth from below.
    private func instancesSurelyReplaced(_ text: String) -> Int {
        let most = (replacedInstances[text] ?? [:]).values.map(\.count).max() ?? 0
        return min(most, (baseline ?? []).filter { $0 == text }.count)
    }

    // MARK: Identity (recorded, not guessed, plan 1 Task 10)

    /// **Which paragraph each placed note belongs to**, by the writer's acts
    /// and never by an id: the note id → its paragraph's NAME, a token the
    /// generator writes at the paragraph's start and every act it makes
    /// keeps there (typing appends, a split leaves it in the first half, a
    /// join in the upper paragraph, a move, an undo, a restore or a revert
    /// carries the paragraph whole). The caller says when a note is placed
    /// (`expect`), and when the writer's own act takes its paragraph off the
    /// page (`forget`: a deletion, the lower half of a join, a revert's
    /// removal), and again when an act brings it back (`expect`).
    private var notesOn: [String: String] = [:]
    /// The notes whose paragraph the writer's own act took off the page
    /// (`forget`), by note id → the paragraph's name, until an act brings it
    /// back (`expect`). Each must be open on no paragraph on any page (fix
    /// round 1, m2): a join that kept the lower paragraph's id, or a
    /// deletion that left the note on a survivor, shows it there.
    private var forgotten: [String: String] = [:]

    mutating func expect(note: String, onParagraphNamed name: String) {
        notesOn[note] = name
        forgotten[note] = nil
    }
    mutating func forget(note: String) {
        if let name = notesOn[note] { forgotten[note] = name }
        notesOn[note] = nil
    }
    var expectedNotes: [String: String] { notesOn }

    /// Each expected note, on each Mac: open, and on the paragraph whose
    /// text holds its name (its id read through the Mac's re-mint aliases);
    /// each forgotten note open on no paragraph the page shows. `read` names
    /// the reading in the message ("live", "cold"). `excusing`: names whose
    /// paragraph two Macs' acts both edited (`doorActs`' shared ownership),
    /// where which edit stands is the told rule's to say, not the writer's
    /// acts': their notes are not followed.
    func identityViolations(_ rig: SyncRig, read: String, excusing: Set<String> = []) -> [Violation] {
        var out: [Violation] = []
        for mac in rig.macs {
            guard let doc = mac.doc else { continue }
            let notes = Dictionary(
                doc.annotations(filter: AnnotationFilter(statuses: nil)).map { ($0.id, $0) },
                uniquingKeysWith: { a, _ in a })
            let page = Dictionary(mac.page().map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
            for (note, name) in forgotten.sorted(by: { $0.key < $1.key }) where !excusing.contains(name) {
                guard let found = notes[note], found.status == .open,
                      let pid = found.paragraphId.map({ doc.aliases[$0] ?? $0 }), let text = page[pid] else { continue }
                out.append(Violation(
                    kind: .noteLeftItsParagraph, mac: mac.device,
                    text: "\(read): note \(note) for \(name), whose paragraph the writer took off the page, is open on \(text.debugDescription)",
                    act: -1))
            }
            for (note, name) in notesOn.sorted(by: { $0.key < $1.key }) where !excusing.contains(name) {
                let found = notes[note]
                let pid = found?.paragraphId.map { doc.aliases[$0] ?? $0 }
                let text = pid.flatMap { page[$0] }
                guard let found, found.status == .open, let text, text.contains(name) else {
                    let shows = mac.page().first { $0.text.contains(name) }?.text ?? "nothing"
                    let how = found.map { "\($0.status) on \(text.map(\.debugDescription) ?? "no paragraph on the page")" }
                        ?? "missing"
                    out.append(Violation(
                        kind: .noteLeftItsParagraph, mac: mac.device,
                        text: "\(read): note \(note) for \(name) is \(how); \(name) shows \(shows.debugDescription)",
                        act: -1))
                    continue
                }
            }
        }
        return out
    }

    /// A test seam: a typed version no screen ever showed, so a check that
    /// cannot see a loss is caught by `test_aPlantedLossIsReported`.
    mutating func plantTyped(_ text: String, mac: String) {
        typed.append(Typed(mac: mac, text: text, act: -1))
    }

    /// After `rig.settle()`.
    /// `twinsReplaced`: for a twin text, how many of its instances writers
    /// replaced, where the caller knows by the writers' acts; the oracle's
    /// id-based bounds stand in for any text it leaves out.
    func check(_ rig: SyncRig, twinsReplaced: [String: Int] = [:]) async throws -> Report {
        var violations: [Violation] = []
        guard let first = rig.macs.first else { return Report(violations: [], shownTwice: 0) }
        let page = first.page().map(\.text)

        // Agreement: every screen equals Mac 0's, every folder its own screen.
        for mac in rig.macs {
            let screen = mac.page().map(\.text)
            if screen != page {
                violations.append(Violation(kind: .screensDisagree, mac: mac.device, text: "", act: -1))
            }
            // `logged()` is the raw derived text, the screen `visibleText`:
            // equal while the book holds no markup `visibleText` strips (these
            // books hold none), so a difference here means the folder differs.
            let logged = try await mac.logged()
            if logged != screen.joined(separator: "\n\n") {
                violations.append(Violation(kind: .folderDisagrees, mac: mac.device, text: "", act: -1))
            }
        }

        // Left the page: typed, not on the page, not seen-and-replaced, not shown by a note.
        let onPage = Set(page)
        var byNote: Set<String> = []
        for mac in rig.macs { byNote.formUnion(shownByNote(mac)) }
        let settledIds = Set(rig.macs.flatMap { $0.page().map(\.id) })
        var excusedByARemovedNote = 0
        for t in typed
        where !onPage.contains(t.text) && !seenAndReplaced.contains(t.text) && !byNote.contains(t.text) {
            if let pid = seenInARemovedNote[t.text], !settledIds.contains(pid) {
                excusedByARemovedNote += 1
                continue
            }
            violations.append(Violation(kind: .leftThePage, mac: t.mac, text: t.text, act: t.act))
        }
        // An opening paragraph is the writer's words too, typed before act 0.
        // One with no typed record (a restore makes one, checked above) must
        // stand as often as the book began with it, unless a writer saw and
        // replaced it or a note shows it: each missing copy is a loss.
        // A twin (an opening text the book holds k > 1 times, the
        // edit-anyway books since plan 5 Task 5) is counted by instance: of
        // its k copies, those a writer replaced are excused
        // (`instancesReplaced`), and each other one missing
        // from the page is a loss, so one watched copy no longer excuses
        // its twin vanishing unseen.
        var opening: [String: Int] = [:]
        for text in baseline ?? [] { opening[text, default: 0] += 1 }
        let typedTexts = Set(typed.map(\.text))
        var onPageCount: [String: Int] = [:]
        for text in page { onPageCount[text, default: 0] += 1 }
        var asked: Set<String> = []
        for text in baseline ?? []
        where asked.insert(text).inserted
            && !typedTexts.contains(text) && !byNote.contains(text)
            && (opening[text, default: 0] > 1 || !seenAndReplaced.contains(text)) {
            let replaced = opening[text, default: 0] > 1 ? instancesReplaced(text) : 0
            let missing = opening[text, default: 0] - replaced - onPageCount[text, default: 0]
            for _ in 0..<max(missing, 0) {
                violations.append(Violation(kind: .leftThePage, mac: "opening", text: text, act: -1))
            }
        }

        // Shown twice: texts on the page more often than allowed. A text may
        // show as often as the book began with it, and a typed text once,
        // however many records it has (an id-only change or a restore adds
        // a record, never a second copy): uniqueness makes once the most any
        // writer can legitimately type a text.
        var allowed: [String: Int] = [:]
        for text in baseline ?? [] { allowed[text, default: 0] += 1 }
        for t in typed { allowed[t.text] = max(allowed[t.text] ?? 0, 1) }
        let shownTwice = onPageCount.filter { $0.value > allowed[$0.key, default: 0] }.count

        // Stale shown: what a writer replaced, back on the page with no
        // writer's act to put it there (such an act withdraws the excuse).
        // A twin (a line the book began with k > 1 times) may still stand
        // k minus the instances replaced (`instancesReplaced`).
        func stale(_ replaced: (String) -> Int) -> [String] {
            var standing: [String: Int] = [:]
            for (text, k) in opening where k > 1 {
                standing[text] = max(k - replaced(text), 0)
            }
            return page.filter { text in
                guard seenAndReplaced.contains(text) else { return false }
                guard let left = standing[text], left > 0 else { return true }
                standing[text] = left - 1
                return false
            }
        }
        let staleTexts = stale { twinsReplaced[$0] ?? instancesReplaced($0) }
        var surely = stale { twinsReplaced[$0] ?? instancesSurelyReplaced($0) }
        let undecided = staleTexts.filter { text in
            guard let i = surely.firstIndex(of: text) else { return true }
            surely.remove(at: i)
            return false
        }

        return Report(
            violations: violations, shownTwice: shownTwice,
            staleShown: staleTexts.count, staleTexts: staleTexts, undecidedTwins: undecided,
            excusedByARemovedNote: excusedByARemovedNote)
    }
}
