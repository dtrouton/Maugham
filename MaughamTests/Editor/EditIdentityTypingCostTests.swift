import AppKit
import XCTest
@testable import MaughamCore
@testable import Maugham

/// **What the identity door costs a keystroke** (recorded, not guessed, plan
/// 1 Task 4), on the spike's 300 KB screenplay (`longScreenplay`, 7,780
/// paragraphs). The same mounted editor types in blocks with the door wired
/// (its ids chosen from the edit) and unwired (every delivery the matcher's,
/// counted `.noReport`), interleaved so drift falls on both; each sample is
/// one keystroke's `setFullText`, where the door and the matcher run. The
/// door's median must stay within 1.25 × the matcher's (Debug). A Release
/// run reports its medians through the same `EDIT-IDENTITY-COST` line.
@MainActor
final class EditIdentityTypingCostTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    static func longScreenplay(targetBytes: Int = 300_000) -> String {
        var scenes: [String] = []
        var size = 0
        var i = 0
        while size < targetBytes {
            i += 1
            let scene = [
                "INT. ROOM \(i) - DAY",
                "Mara crosses the room number \(i) and looks at the window for a while.",
                "MARA\nThis is line \(i), and it is not the last one.",
                "CUT TO:",
            ].joined(separator: "\n\n")
            scenes.append(scene)
            size += scene.utf8.count + 2
        }
        return scenes.joined(separator: "\n\n")
    }

    func test_theDoorCostsAKeystrokeNoMoreThanAQuarterOverTheMatcher() async throws {
        let rig = try await EditIdentityRig.mount(Self.longScreenplay(), screenplay: true)
        rig.recordsDeliveries = false
        let onEdit = rig.coordinator.onCommittedEdit
        let onNote = rig.coordinator.onEditIdentityNote
        let caretAt = NSMaxRange(rig.range(of: "looks at the window", occurrence: 1200))
        XCTAssertNotEqual(caretAt, NSNotFound)

        var samples: [String: [Double]] = [:]
        var keystrokes: [String: [Double]] = [:]
        func one(_ block: String, insert: Bool) {
            let t0 = DispatchTime.now().uptimeNanoseconds
            if insert {
                rig.event { rig.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }
            } else {
                rig.event { rig.textView.doCommand(by: #selector(NSResponder.deleteBackward(_:))) }
            }
            let whole = Double(DispatchTime.now().uptimeNanoseconds &- t0) / 1_000_000
            samples[block, default: []].append(Double(rig.lastSetFullTextNanos) / 1_000_000)
            keystrokes[block, default: []].append(whole)
        }
        func wire(_ on: Bool) {
            rig.coordinator.onCommittedEdit = on ? onEdit : nil
            rig.coordinator.onEditIdentityNote = on ? onNote : nil
        }
        wire(true)
        rig.caret(caretAt)
        for _ in 0..<6 { one("warmup", insert: true); one("warmup", insert: false) }
        for block in ["door", "matcher", "door", "matcher", "door", "matcher"] {
            wire(block == "door")
            rig.caret(caretAt)
            for _ in 0..<9 { one(block, insert: true); one(block, insert: false) }
        }
        wire(true)

        func median(_ v: [Double]) -> Double {
            let s = v.sorted()
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        let door = median(samples["door"] ?? []), matcher = median(samples["matcher"] ?? [])
        let line = String(format: "EDIT-IDENTITY-COST setFullText median door %.2f ms, matcher %.2f ms (ratio %.2f); "
                          + "keystroke median door %.2f ms, matcher %.2f ms; n=%d each",
                          door, matcher, door / matcher,
                          median(keystrokes["door"] ?? []), median(keystrokes["matcher"] ?? []),
                          samples["door"]?.count ?? 0)
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(rig.fallbacks["inconsistent"], nil, "the door's blocks were chosen")
        XCTAssertEqual(rig.fallbacks["staleBaseline"], nil)
        XCTAssertGreaterThan(rig.fallbacks["noReport"] ?? 0, 0, "the matcher's blocks were the matcher's")
        #if DEBUG
        XCTAssertLessThanOrEqual(door, matcher * 1.25, line)
        #endif
        await rig.tearDown()
    }
}
