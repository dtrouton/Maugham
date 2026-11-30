import XCTest
@testable import MaughamCore

/// RULING-33 as amended 2026-11-30, line by line.
final class RejectRepairGateTests: XCTestCase {

    private let before = "The night was dark."
    private let after = "The night was black."

    private func op(_ id: String, _ kind: OpKind, _ device: String, _ next: String?,
                    note: String? = nil, paragraph: String = "k7m3") -> Op {
        Op(opId: id, docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 0),
           device: device, session: "s", kind: kind,
           changes: next.map { [Op.ParagraphChange(paragraphId: paragraph, prior: nil, next: $0)] } ?? [],
           provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: note))
    }
    private var boot: Op { op("01A", .bootstrap, "mac", before) }
    private var accept: Op { op("01M", .claudeAccept, "mac", after, note: "01NOTE") }
    private func written(_ extra: Op...) -> Bool {
        RejectRepairGate.paragraphWasWrittenSince(accept: accept, in: [boot, accept] + extra)
    }

    func test_thePlainRaceIsNotALaterWrite() {
        XCTAssertFalse(written(op("01Z", .claudeReject, "peer", nil, note: "01NOTE")))
        XCTAssertFalse(written(op("01N", .typingBurst, "mac", after)), "the Mac accept's echo")
        XCTAssertFalse(written(op("01N", .typingBurst, "peer", "Other.", paragraph: "q2w8")),
                       "another paragraph")
        XCTAssertFalse(written(op("01N", .claudeComment, "peer", after)), "not a manuscript kind")
    }

    /// Two Macs accepted the same note: the older accept and both echoes are
    /// the accept's own.
    func test_aSecondAcceptOfTheSameNoteAndItsEchoAreNotLaterWrites() {
        XCTAssertFalse(written(op("01L", .claudeAccept, "peer", after, note: "01NOTE"),
                               op("01N", .typingBurst, "mac", after),
                               op("01P", .typingBurst, "peer", after)))
    }

    func test_anyLaterLineIsAWrite_evenOneLeavingTheSameText() {
        XCTAssertTrue(written(op("01N", .typingBurst, "mac", before)))
        XCTAssertTrue(written(op("01N", .typingBurst, "mac", before),
                              op("01P", .typingBurst, "mac", after)), "rewritten, then typed by hand")
        XCTAssertTrue(written(op("01N", .typingBurst, "peer", after)),
                      "a peer who never saw the accept typed the same change")
        XCTAssertTrue(written(op("01N", .checkpointRestore, "mac", after)), "a restore is a write")
        XCTAssertTrue(written(op("01N", .claudeAccept, "mac", after, note: "01OTHER")),
                      "another note's accept is a write")
    }

    func test_aLineThatRecordsNoChangeIsNotAWrite() {
        let noChange = Op(opId: "01N", docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 0),
                          device: "peer", session: "s", kind: .typingBurst,
                          changes: [Op.ParagraphChange(paragraphId: "k7m3", prior: after, next: after)],
                          provenance: nil)
        XCTAssertFalse(written(noChange))
    }

    /// A slow clock: the peer saw the accept, typed the change by hand, and
    /// its line sorts BEFORE the accept.
    func test_anotherDevicesSameTextSortingBeforeTheAccept_keepsTheWords() {
        XCTAssertTrue(written(op("01F", .typingBurst, "peer", after)))
        XCTAssertFalse(written(op("01F", .typingBurst, "peer", "Some other words.")),
                       "words the repair would not remove")
        XCTAssertFalse(written(op("01F", .typingBurst, "mac", after)),
                       "the accepting device's own earlier line: one clock, so truly earlier")
    }

    func test_theOrderOfTheLogDoesNotMatter() {
        let echo = op("01N", .typingBurst, "mac", after), typed = op("01P", .typingBurst, "peer", after)
        XCTAssertFalse(RejectRepairGate.paragraphWasWrittenSince(accept: accept, in: [echo, accept, boot]))
        XCTAssertTrue(RejectRepairGate.paragraphWasWrittenSince(accept: accept, in: [typed, echo, accept, boot]))
    }

    /// KNOWN LIMIT: two Macs answer differently. One has not received the
    /// typed line and repairs; the other has and stands down. The log still
    /// converges, by opId: typed words newer than the repair stand, typed
    /// words older than it are replaced in the text (they stay in the log).
    func test_twoMacsWithDifferentLogs_convergeByOpId_andAnOlderTypedLineLoses() {
        let reject = op("01Q", .claudeReject, "peer", nil, note: "01NOTE")
        let repair = op("01T", .claudeReject, "mac", before, note: "01NOTE")
        func text(_ typed: Op) -> String? {
            Deriver.derive(ops: [boot, accept, reject, repair, typed]).paragraphs["k7m3"]
        }
        XCTAssertEqual(text(op("01V", .typingBurst, "peer", after)), after, "typed after the repair: stands")
        XCTAssertEqual(text(op("01S", .typingBurst, "peer", after)), before, "typed before it: replaced")
    }
}
