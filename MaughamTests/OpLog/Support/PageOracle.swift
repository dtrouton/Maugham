import XCTest
@testable import MaughamCore
@testable import Maugham

/// The page oracle (RULING-69 as a check): no typed words silently leave the
/// page. It watches what each writer saw and typed, by paragraph TEXT read off
/// the screens, never off op-log lines (that independence is the point), and
/// after `rig.settle()` names every typed version that is neither on the page,
/// nor was seen by a writer who replaced it, nor is shown by a note.
@MainActor
struct PageOracle {
    struct Violation: Equatable, CustomStringConvertible {
        enum Kind { case leftThePage, screensDisagree, folderDisagrees }
        let kind: Kind
        let mac: String        // the device that typed it (or whose screen differs)
        let text: String       // the typed version, or "" for a disagreement
        let act: Int           // the index of the act that typed it (-1: planted or a disagreement)

        var description: String {
            "\(kind) on \(mac) at act \(act): \(text.debugDescription)"
        }
    }
    struct Report { var violations: [Violation]; var shownTwice: Int }

    private struct Typed { let mac: String; let text: String; let act: Int }

    private let shownByNote: (SyncMac) -> [String]
    private var seenAndReplaced: Set<String> = []
    private var typed: [Typed] = []
    private var acts = 0
    /// The first page any writer act saw: the texts the book began with,
    /// which `shownTwice` allows once each without anyone having typed them.
    private var baseline: [String]?

    /// `shownByNote`: the texts a Mac's notes show (RULING-73). Empty until plan 2.
    init(shownByNote: @escaping (SyncMac) -> [String] = { _ in [] }) {
        self.shownByNote = shownByNote
    }

    /// Wrap ONE writer act. Reads the Mac's page before and after `act`.
    mutating func writerAct(on mac: SyncMac, _ act: () throws -> Void) rethrows {
        let before = mac.page()
        if baseline == nil { baseline = before.map(\.text) }
        try act()
        let after = mac.page()
        let index = acts
        acts += 1

        var afterById: [String: String] = [:]
        for p in after { afterById[p.id] = p.text }
        var beforeById: [String: String] = [:]
        for p in before { beforeById[p.id] = p.text }

        // Seen and replaced: on the page before, changed or gone after.
        for p in before where afterById[p.id] != p.text {
            seenAndReplaced.insert(p.text)
        }
        // Typed: on the page after, new or changed since before.
        for p in after where beforeById[p.id] != p.text {
            typed.append(Typed(mac: mac.device, text: p.text, act: index))
        }
    }

    /// A test seam: a typed version no screen ever showed, so a check that
    /// cannot see a loss is caught by `test_aPlantedLossIsReported`.
    mutating func plantTyped(_ text: String, mac: String) {
        typed.append(Typed(mac: mac, text: text, act: -1))
    }

    /// After `rig.settle()`.
    func check(_ rig: SyncRig) async throws -> Report {
        var violations: [Violation] = []
        guard let first = rig.macs.first else { return Report(violations: [], shownTwice: 0) }
        let page = first.page().map(\.text)

        // Agreement: every screen equals Mac 0's, every folder its own screen.
        for mac in rig.macs {
            let screen = mac.page().map(\.text)
            if screen != page {
                violations.append(Violation(kind: .screensDisagree, mac: mac.device, text: "", act: -1))
            }
            let logged = try await mac.logged()
            if logged != screen.joined(separator: "\n\n") {
                violations.append(Violation(kind: .folderDisagrees, mac: mac.device, text: "", act: -1))
            }
        }

        // Left the page: typed, not on the page, not seen-and-replaced, not shown by a note.
        let onPage = Set(page)
        var byNote: Set<String> = []
        for mac in rig.macs { byNote.formUnion(shownByNote(mac)) }
        for t in typed
        where !onPage.contains(t.text) && !seenAndReplaced.contains(t.text) && !byNote.contains(t.text) {
            violations.append(Violation(kind: .leftThePage, mac: t.mac, text: t.text, act: t.act))
        }

        // Shown twice: texts on the page more often than the book began with
        // them plus the times writers typed them.
        var allowed: [String: Int] = [:]
        for text in baseline ?? [] { allowed[text, default: 0] += 1 }
        for t in typed { allowed[t.text, default: 0] += 1 }
        var shown: [String: Int] = [:]
        for text in page { shown[text, default: 0] += 1 }
        let shownTwice = shown.filter { $0.value > allowed[$0.key, default: 0] }.count

        return Report(violations: violations, shownTwice: shownTwice)
    }
}
