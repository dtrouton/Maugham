import XCTest
@testable import MaughamCore
@testable import Maugham

final class MaughamSidecarPathTests: XCTestCase {
    let projectURL = URL(fileURLWithPath: "/tmp/test-project")

    func testClassifies_publishTemplate() {
        let url = projectURL.appendingPathComponent(".maugham/publish/template.tex")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publishTemplate(relativePath: ".maugham/publish/template.tex")
        )
    }

    func testClassifies_publishStyles() {
        let url = projectURL.appendingPathComponent(".maugham/publish/styles.css")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publishStyles(relativePath: ".maugham/publish/styles.css")
        )
    }

    func testClassifies_publishConfig() {
        let url = projectURL.appendingPathComponent(".maugham/publish/config.json")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publishConfig
        )
    }

    func testClassifies_publishPartial_preamble() {
        let url = projectURL.appendingPathComponent(".maugham/publish/preamble.tex")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publishTemplate(relativePath: ".maugham/publish/preamble.tex")
        )
    }

    func testClassifies_publishCover() {
        let url = projectURL.appendingPathComponent(".maugham/publish/cover.jpg")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publishAsset(relativePath: ".maugham/publish/cover.jpg")
        )
    }

    func testClassifies_publishFont() {
        let url = projectURL.appendingPathComponent(".maugham/publish/fonts/EBGaramond-Regular.otf")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publishAsset(relativePath: ".maugham/publish/fonts/EBGaramond-Regular.otf")
        )
    }

    func testClassifies_publishBuild_isTransient() {
        let url = projectURL.appendingPathComponent(".maugham/publish/build/body.tex")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publishBuild(relativePath: ".maugham/publish/build/body.tex")
        )
    }

    func testClassifies_publicationsLog() {
        let url = projectURL.appendingPathComponent(".maugham/publications.jsonl")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publicationsLog
        )
    }

    func testClassifies_publicationSnapshot() {
        let url = projectURL.appendingPathComponent(".maugham/publications/snap-abc123.json")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publicationSnapshot(relativePath: ".maugham/publications/snap-abc123.json")
        )
    }

    func testClassifies_pendingBuffer_isIgnoredSidecar() {
        // `.maugham/pending/<docId>.<slug>.pending.jsonl` — the crash-recovery
        // buffer, relocated out of `.maugham/ops/` so it can't match the op-log
        // glob. Routing intent: ignore (derived/ephemeral).
        let rel = ".maugham/pending/d_01HQ7T3JKM2N4P5R6S8VWX0Y2Z.somemac-1a2b3c4d.pending.jsonl"
        let url = projectURL.appendingPathComponent(rel)
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .pending(relativePath: rel)
        )
    }

    func testPublishStoreRoundTrip_doesNotPolluteUnknownSidecar() async throws {
        let store = await PublicationStore(projectURL: projectURL)
        try await store.append(Publication(
            publicationID: "pub_x", version: "0.1", label: nil,
            format: .pdf, outputPath: "Exports/x.pdf",
            snapshotID: "snap_x", checkpointID: "chk", republishedFrom: nil,
            compiledAt: Date(), maughamVersion: "0",
            tectonicVersion: "0.15.0"))

        // Classify the file the store ACTUALLY wrote. FM-1 partitioned the
        // stream, so that is `publications.<deviceSlug>.jsonl`; asserting the
        // unsuffixed path here would have passed while the real file routed to
        // `.unknownSidecar`.
        let written = PublicationStore.fileURL(
            deviceSlug: DeviceIdentity.author.slug, in: projectURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: written.path))
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: written, projectURL: projectURL),
            .publicationsLog
        )
    }

    func testSnapshotFile_classifiesAsPublicationSnapshot() async throws {
        let store = PublicationSnapshotStore(projectURL: projectURL)
        let snap = PublicationSnapshot(
            snapshotID: "snap-cls",
            createdAt: Date(),
            publishFiles: [],
            config: PublishConfig(metadata: .init(title: "X", author: "Y")),
            maughamVersion: "0", tectonicVersion: "0.15.0")
        try await store.save(snap)

        let url = projectURL.appendingPathComponent(".maugham/publications/snap-cls.json")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .publicationSnapshot(relativePath: ".maugham/publications/snap-cls.json")
        )
    }

    /// Another device's let-go record (`.maugham/let-go/let-go.<slug>.jsonl`)
    /// has an arm of its own, so its arrival re-derives Removed Elsewhere
    /// rather than waiting for the next structure or Trash change.
    func testClassifies_letGoRecord() {
        let url = LetGoRecord.fileURL(
            for: DeviceSlug.unsafeForTesting("other-mac"), in: projectURL)
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .letGo(relativePath: ".maugham/let-go/let-go.other-mac.jsonl")
        )
    }

    /// A Research table's sidecar (report plan 6b Task 6) has a case of its
    /// own, so it is never mistaken for an unknown sidecar.
    func testClassifies_researchTableSidecar() throws {
        let url = try ResearchTableSidecar.fileURL(forItem: "res-1a2b3c4d", in: projectURL)
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .researchTable(relativePath: ".maugham/research-tables/res-1a2b3c4d.json")
        )
    }
    /// A kept Research table version (report plan 9d Task 1) has a case of
    /// its own, so it is never mistaken for an unknown sidecar.
    func testClassifies_researchVersion() throws {
        let url = projectURL.appendingPathComponent(
            ".maugham/research-versions/res-1a2b3c4d/20270115-080000-mac-a.csv")
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .researchVersion(relativePath: ".maugham/research-versions/res-1a2b3c4d/20270115-080000-mac-a.csv")
        )
    }

    /// A Research note's record (note versions plan 2) has a case of its own,
    /// so it is never mistaken for an unknown sidecar.
    func testClassifies_researchNoteRecord() throws {
        let url = try ResearchNoteRecord.fileURL(forItem: "res-1a2b3c4d", in: projectURL)
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .researchNote(relativePath: ".maugham/research-notes/res-1a2b3c4d.json")
        )
    }

    /// A notebook's record (handwritten pages plan 2) has a case of its
    /// own, so it is never mistaken for an unknown sidecar.
    func testClassifies_notebookRecord() throws {
        let url = try NotebookRecord.fileURL(forNotebook: "res-1a2b3c4d", in: projectURL)
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .notebook(relativePath: ".maugham/notebooks/res-1a2b3c4d.json")
        )
    }

    /// A render's companion (recorded, not guessed, plan 1 Task 9) has a
    /// case of its own, so it is never mistaken for an unknown sidecar.
    func testClassifies_renderIds() throws {
        let url = try RenderIds.fileURL(
            projectRoot: projectURL, docId: "d_01ABC", device: DeviceSlug.make(from: "mac-a"))
        XCTAssertEqual(
            MaughamSidecarPath.classify(url: url, projectURL: projectURL),
            .renderIds(relativePath: ".maugham/render-ids/\(url.lastPathComponent)")
        )
    }
}
