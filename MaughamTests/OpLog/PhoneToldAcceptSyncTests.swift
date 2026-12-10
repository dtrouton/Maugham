import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A phone Accept over a Mac edit the phone had not seen is told on every
/// Mac** (told-not-silent plan 3, Task 5). Two open Macs on one book; Mac A
/// edits a paragraph and has not synced; the phone accepts Claude's
/// suggestion on the same paragraph from the older text. Once everything
/// meets, both Macs show one page and one open note holding Mac A's words.
///
/// The phone's line is built here to the shape the phone's production writer
/// appends (`AnnotationWriter.makeAccept`); `PhoneToldAcceptTests.
/// test_theAcceptIsTheShapeTheMacPinReads` (phone target) holds the writer
/// to exactly this shape, so the two cannot drift.
@MainActor
final class PhoneToldAcceptSyncTests: XCTestCase {
    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    /// The phone's accept as `AnnotationWriter.makeAccept` writes it: its own
    /// device, its own session, the forensic versions, no order, marked through
    /// `markedStepTwo` with no marks. `prior` is what the phone held.
    static func phoneAccept(
        docId: String, paragraphId: String, prior: String, next: String,
        annotationId: String, device: String
    ) -> Op {
        Op(opId: ULID.generate(), docId: docId, at: Date(),
           device: device, session: "phone-session", kind: .claudeAccept,
           changes: [.init(paragraphId: paragraphId, prior: prior, next: next)], sequence: nil,
           provenance: Op.Provenance(
               sessionId: "phone-session", sourceAnnotationId: annotationId,
               appVersion: "0.17.0", osVersion: "iOS 17.4")
        ).markedStepTwo()
    }

    /// iCloud delivers the phone's file into a Mac's folder: chained and
    /// sealed by the phone's own key.
    private func deliver(_ op: Op, from phone: DeviceIdentity, to mac: SyncMac) async throws {
        let url = try OpLogStore.opLogFileURL(
            forDocId: mac.doc.docId, deviceSlug: phone.slug, in: mac.dir)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = JSONLAppendStore<Op>(
            fileURL: url,
            chain: ChainPolicy(identity: phone, state: .shared, docId: mac.doc.docId, projectURL: mac.dir))
        try await store.append(op)
        try await store.appendSeal()
    }

    func test_aPhoneAcceptOverAnUnsyncedMacEditIsToldOnBothMacs() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", prefix: "phone-told")
        self.rig = rig
        let a = rig.macs[0]
        let pid = try XCTUnwrap(a.page().first { $0.text == "Two." }?.id)

        a.type("Two.", "Two A.")
        try await a.flush()   // written on A, not yet sent anywhere

        let phone = DeviceIdentity.softwareForTesting()
        let accept = Self.phoneAccept(
            docId: a.doc.docId, paragraphId: pid, prior: "Two.", next: "Two B.",
            annotationId: "01B000000000000000000SUGG", device: phone.deviceId)
        for mac in rig.macs { try await deliver(accept, from: phone, to: mac) }
        try await rig.settle()

        for mac in rig.macs {
            XCTAssertEqual(mac.page().map(\.text), ["One.", "Two B.", "Three."], mac.device)
            let notes = mac.doc.maughamNotes()
            XCTAssertEqual(notes.count, 1, "\(mac.device): told, not silent")
            XCTAssertEqual(notes.first?.replacedText, "Two A.", mac.device)
            XCTAssertEqual(notes.first?.standingText, "Two B.", mac.device)
            XCTAssertEqual(notes.first?.status, .open, mac.device)
            XCTAssertEqual(notes.first?.replacedBy, accept.opId, mac.device)
        }
    }

    // MARK: - A revert over words its writer never saw (plan 4, Task 4)

    /// The phone's Reopen & Revert as `AnnotationWriter.makeAcceptRevert`
    /// writes it: `prior` is what the phone held at the press, `next` the
    /// accept's `prior`, marked through `markedStepTwo` with no marks.
    static func phoneRevert(
        docId: String, paragraphId: String, prior: String, next: String,
        annotationId: String, device: String
    ) -> Op {
        Op(opId: ULID.generate(), docId: docId, at: Date(),
           device: device, session: "phone-session", kind: .claudeAcceptRevert,
           changes: [.init(paragraphId: paragraphId, prior: prior, next: next)], sequence: nil,
           provenance: Op.Provenance(
               sessionId: "phone-session", sourceAnnotationId: annotationId,
               appVersion: "0.17.0", osVersion: "iOS 17.4")
        ).markedStepTwo()
    }

    /// Where the revert arrives against Mac A's edit.
    private enum Arrival { case revertFirst, macEditFirst }

    /// The phone accepted "Two B." and both Macs have it; Mac A types "Two A."
    /// on top and has not synced; the phone, not having "Two A.", reverts its
    /// accept from "Two B." to "Two.". Once everything meets, in either
    /// arrival order and read cold, both Macs show "Two." and one open note
    /// holding "Two A.", and the folder's lines derive the same note through
    /// Core's `MaughamNotes.derive` over a plain `OpLogStore.load`: every
    /// line, with no permit partition and no amendments, so it is not the
    /// phone's judged read (that read, through the phone's own writer, is
    /// pinned in `PhoneToldAcceptTests`).
    private func revertOverAnUnseenMacEdit(_ arrival: Arrival) async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", prefix: "phone-revert")
        self.rig = rig
        let a = rig.macs[0]
        let pid = try XCTUnwrap(a.page().first { $0.text == "Two." }?.id)
        let phone = DeviceIdentity.softwareForTesting()
        let suggestionId = "01B000000000000000000SUGG"

        let accept = Self.phoneAccept(
            docId: a.doc.docId, paragraphId: pid, prior: "Two.", next: "Two B.",
            annotationId: suggestionId, device: phone.deviceId)
        for mac in rig.macs { try await deliver(accept, from: phone, to: mac) }
        try await rig.settle()
        for mac in rig.macs {
            XCTAssertEqual(mac.page().map(\.text), ["One.", "Two B.", "Three."], "premise: \(mac.device)")
        }

        a.type("Two B.", "Two A.")
        try await a.flush()   // written on A, not yet sent anywhere

        let revert = Self.phoneRevert(
            docId: a.doc.docId, paragraphId: pid, prior: "Two B.", next: "Two.",
            annotationId: suggestionId, device: phone.deviceId)
        switch arrival {
        case .revertFirst:
            for mac in rig.macs {
                try await deliver(revert, from: phone, to: mac)
                try await mac.merge()
            }
            try await rig.settle()
        case .macEditFirst:
            try await rig.settle()
            for mac in rig.macs {
                XCTAssertEqual(mac.page().map(\.text), ["One.", "Two A.", "Three."], "premise: \(mac.device)")
            }
            for mac in rig.macs { try await deliver(revert, from: phone, to: mac) }
            try await rig.settle()
        }

        func assertTold(_ mac: SyncMac, _ label: String) {
            XCTAssertEqual(mac.page().map(\.text), ["One.", "Two.", "Three."], "\(label): the revert stands")
            let notes = mac.doc.maughamNotes()
            XCTAssertEqual(notes.count, 1, "\(label): told, not silent")
            XCTAssertEqual(notes.first?.replacedText, "Two A.", label)
            XCTAssertEqual(notes.first?.standingText, "Two.", label)
            XCTAssertEqual(notes.first?.status, .open, label)
            XCTAssertEqual(notes.first?.replacedBy, revert.opId, label)
        }
        for mac in rig.macs { assertTold(mac, "\(arrival) \(mac.device)") }
        let ids = rig.macs.map { $0.doc.maughamNotes().map(\.id) }
        XCTAssertEqual(Set(ids.map { $0.joined(separator: ",") }).count, 1, "the same note on every Mac")

        for mac in rig.macs {
            let logged = try await mac.logged()
            XCTAssertEqual(logged, "One.\n\nTwo.\n\nThree.", "\(mac.device): read cold")
            let ops = try await OpLogStore(projectURL: mac.dir).load(docId: mac.doc.docId)
            let cold = MaughamNotes.derive(
                ops: ops, state: Deriver.deriveWithSequenceFallback(ops: ops), docId: mac.doc.docId)
            XCTAssertEqual(cold.map(\.id), ids[0], "\(mac.device): Core's notes from the folder")
            XCTAssertEqual(cold.map(\.replacedText), ["Two A."], mac.device)
            await mac.doc.close()
            try await mac.open()
            assertTold(mac, "\(arrival) \(mac.device) reopened")
        }
    }

    func test_aPhoneRevertOverAnUnseenMacEditIsTold_revertFirst() async throws {
        try await revertOverAnUnseenMacEdit(.revertFirst)
    }

    func test_aPhoneRevertOverAnUnseenMacEditIsTold_macEditFirst() async throws {
        try await revertOverAnUnseenMacEdit(.macEditFirst)
    }
}
