import XCTest
@testable import MaughamCore
@testable import Maugham

/// #152 Q6: a pending file whose basis predates this device's own later op
/// must not fold again a text that op already carries. This is the crash
/// window between a burst's append and the pending file's rewrite or removal.
/// The skip is by text (#152 I1): a differing text may be the newer one.
@MainActor
final class StalePendingFoldTests: XCTestCase {

    private func recoveries(_ project: URL, _ docId: String) async throws -> [Op] {
        try await OpLogStore(projectURL: project).load(docId: docId)
            .filter { $0.provenance?.synthesisSource == .pendingRecovery }
    }

    func test_aStalePendingChangeThisDevicesNewerOpAlreadyCarriesIsNotFoldedAgain() async throws {
        let (project, url) = try makeTestProject(
            prefix: "SPF", initialMd: "Alpha.\n\nBravo.")
        let docId: String
        let ids: [String]
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s1", presenter: nil)
            docId = doc.docId
            ids = doc.sequence
            await doc.close()
        }
        let basis = try await OpLogStore(projectURL: project)
            .load(docId: docId).map(\.opId).max()!
        // This device's burst: Alpha becomes "new", AFTER the basis.
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s2", presenter: nil)
            doc.setFullText("Alpha new.\n\nBravo.")
            try await doc.flushBurstNow()
            await doc.close()
        }
        // The crash window: the pending file the autosave wrote before that
        // burst, holding the text the burst then emitted, with the basis from
        // before it. (A file whose text DIFFERS from the op is not proof of
        // staleness, and is recovered: #152 I1,
        // `BurstFlushConcurrentEditTests.test_aCrashInsideTheAppendRecoversTextNewerThanTheBurst`.)
        let pb = PendingBuffer(projectURL: project, docId: docId, device: "m")
        pb.recordChange(paragraphId: ids[0], prior: "Alpha.", next: "Alpha new.")
        pb.setSequence(ids, basis: basis)
        try await pb.flushToDisk()

        let reopened = try await Document.load(
            url: url, device: "m", session: "s3", presenter: nil)
        XCTAssertEqual(reopened.paragraph(id: ids[0]), "Alpha new.")
        let rec = try await recoveries(project, docId)
        XCTAssertTrue(rec.flatMap(\.changes).filter { $0.paragraphId == ids[0] }.isEmpty,
            "no recovery op may be appended for the superseded paragraph")
        await reopened.close()
    }

    // Control: a paragraph with no newer op still recovers.
    func test_aStalePendingChangeForAnUntouchedParagraphStillRecovers() async throws {
        let (project, url) = try makeTestProject(
            prefix: "SPF", initialMd: "Alpha.\n\nBravo.")
        let docId: String
        let ids: [String]
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s1", presenter: nil)
            docId = doc.docId
            ids = doc.sequence
            await doc.close()
        }
        let basis = try await OpLogStore(projectURL: project)
            .load(docId: docId).map(\.opId).max()!
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s2", presenter: nil)
            doc.setFullText("Alpha new.\n\nBravo.")
            try await doc.flushBurstNow()
            await doc.close()
        }
        let pb = PendingBuffer(projectURL: project, docId: docId, device: "m")
        pb.recordChange(paragraphId: ids[1], prior: "Bravo.", next: "Bravo crashed.")
        pb.setSequence(ids, basis: basis)
        try await pb.flushToDisk()

        let reopened = try await Document.load(
            url: url, device: "m", session: "s3", presenter: nil)
        XCTAssertEqual(reopened.paragraph(id: ids[1]), "Bravo crashed.",
            "a change with no newer own op is recovered as before")
        await reopened.close()
    }

    /// **Q6's older-text shape** (#152 I1 ruling): the autosave wrote the file
    /// before the burst minted its op (here a second earlier), with an OLDER
    /// text than the burst's; the crash came after the append, before the
    /// clear. The texts differ, and the file predates the op, so the burst's
    /// newer text stands and nothing is recovered for that paragraph.
    func test_anOlderPendingTextWrittenBeforeTheBurstIsNotFoldedOverIt() async throws {
        let (project, url) = try makeTestProject(
            prefix: "SPF", initialMd: "Alpha.\n\nBravo.")
        let docId: String
        let ids: [String]
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s1", presenter: nil)
            docId = doc.docId
            ids = doc.sequence
            await doc.close()
        }
        let basis = try await OpLogStore(projectURL: project)
            .load(docId: docId).map(\.opId).max()!
        let beforeTheBurst = Date()
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s2", presenter: nil)
            doc.setFullText("Alpha newer.\n\nBravo.")
            try await doc.flushBurstNow()
            await doc.close()
        }
        let pb = PendingBuffer(projectURL: project, docId: docId, device: "m")
        pb.recordChange(paragraphId: ids[0], prior: "Alpha.", next: "Alpha new")
        pb.setSequence(ids, basis: basis)
        try await pb.flushToDisk(writtenAt: beforeTheBurst.addingTimeInterval(-1))

        let reopened = try await Document.load(
            url: url, device: "m", session: "s3", presenter: nil)
        XCTAssertEqual(reopened.paragraph(id: ids[0]), "Alpha newer.",
            "an older pending text must not be folded over the burst that followed it")
        let rec = try await recoveries(project, docId)
        XCTAssertTrue(rec.flatMap(\.changes).filter { $0.paragraphId == ids[0] }.isEmpty,
            "no recovery op for a paragraph the newer burst already carries")
        await reopened.close()
    }

    /// **A legacy file keeps the text rule** (no `writtenAt`): a differing
    /// text is recovered, because without a time nothing says it is older.
    func test_aLegacyPendingFileWithADifferingTextIsRecovered() async throws {
        let (project, url) = try makeTestProject(
            prefix: "SPF", initialMd: "Alpha.\n\nBravo.")
        let docId: String
        let ids: [String]
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s1", presenter: nil)
            docId = doc.docId
            ids = doc.sequence
            await doc.close()
        }
        let basis = try await OpLogStore(projectURL: project)
            .load(docId: docId).map(\.opId).max()!
        do {
            let doc = try await Document.load(
                url: url, device: "m", session: "s2", presenter: nil)
            doc.setFullText("Alpha newer.\n\nBravo.")
            try await doc.flushBurstNow()
            await doc.close()
        }
        // The shape a file from before the field has: no `writtenAt`.
        let legacy = """
            {"basis":"\(basis)","changes":[{"next":"Alpha typed.","paragraph_id":"\(ids[0])","prior":"Alpha."}],"sequence":["\(ids[0])","\(ids[1])"]}
            """
        let dir = project.appendingPathComponent(".maugham/pending")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(legacy.utf8).write(to: dir.appendingPathComponent(
            "\(docId).\(DeviceSlug.make(from: "m").raw).pending.jsonl"))

        let reopened = try await Document.load(
            url: url, device: "m", session: "s3", presenter: nil)
        XCTAssertEqual(reopened.paragraph(id: ids[0]), "Alpha typed.")
        await reopened.close()
    }
}
