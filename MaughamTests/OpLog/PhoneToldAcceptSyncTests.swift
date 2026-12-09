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
}
