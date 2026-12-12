import XCTest
@testable import MaughamPhone
@testable import MaughamCore

private struct AlwaysLocalDownloader: UbiquitousDownloader {
    func fileSize(at url: URL) -> Int64? { nil }
    func download(at url: URL) -> AsyncThrowingStream<Double, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(1.0)
            continuation.finish()
        }
    }
}

/// **A Mac-written book of figures, read on the phone** (#157 G3; the reverse
/// of `PhoneClaimRoundTripTests`, which reads a phone-written claim on the Mac).
///
/// The bytes in `files` were WRITTEN BY THE MAC: `MaughamTests`'
/// `MacFigureFixtureDump` (opt-in; its header says how to run it to
/// regenerate this literal, never to edit it by hand) built a book in a
/// `TestTemp` project through the real Mac writers (`ProjectStore.createFigure`
/// and `createImageFigure`, `DocumentStore.addFigureAnnotation`,
/// `TranslationWritePipeline.performCells`) and dumped every file the phone
/// reads: the manifest, each figure's op-log stream (real sealed lines, the
/// author's and the assistant's), the people and device records, the Spanish
/// translation of a cell, and the picture. The keys are throwaway software
/// keys minted for the fixture.
///
/// The book holds a table `cash` (A1 "Total", B1 `=SUM(B2:B3)`, B2 12000,
/// B3 345.6) with an open suggestion on A1 ("Totals") and a Spanish
/// translation of A1, and an image figure `map`. The suite lays those files
/// into `TestTemp` and reads them as the phone does, which proves what the
/// phone's hand-made fixtures (`PhoneFigureBookTests`) cannot: that the Mac's
/// sealed bytes are read, trusted, folded and shown by the phone's readers.
@MainActor
final class MacFigureRoundTripTests: XCTestCase {

    /// Project-relative path to contents (base64 for the picture).
    static let files = #"""
{
  ".maugham/devices/9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589.json" : "{\"actors\":{\"assistant\":\"03d75d735856b8c58521d790cdf7fd6ea33dabde8c10f4216a5abd2052ff0e44\",\"author\":\"9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589\",\"maugham\":\"1d7eea852d793018be187766201589ba0b8739e3faf0fdde8afa731a01761b65\",\"translator\":\"ad072c382224c8624701927878f5eeea3ddec2657c48adfd7413c82cdaa2a8f5\"},\"device\":\"9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589\",\"kind\":\"mac\",\"madeAt\":\"2026-12-12T15:27:07.598Z\",\"name\":\"Test Mac\",\"sig\":{\"key\":\"9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589\",\"pub\":\"BE/XO23odTJmgzgFQIq7AEWu1WEQWaD8bcTIzrKbgFg0ERdBTiJ6xelIVOa2l3n68qQt3psWuid+b8TjriyHF3A=\",\"sig\":\"6f1C877i2/po3P8IlvTp358AmbWpG2WHIBYK05kFVsbjwrzCeviKl0NKSM0IFohtMVmuvLBc71dtlHdbgQDafw==\"}}",
  ".maugham/ops/fig-90af4a55.assistant-03d75d735856b8-ac6a8585.jsonl" : "{\"prev\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"at\":\"2026-12-12T15:27:07.658Z\",\"changes\":[],\"device\":\"assistant-03d75d735856b8c5\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"cell\":{\"column\":\"v9ng3eve\",\"row\":\"315he35v\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"text\":{\"_0\":\"Totals\"}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}},\"prior\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"text\":{\"_0\":\"Total\"}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"claude_suggestion\",\"op_id\":\"01M9NDTWWAZH6M3M0X0ZGQHTAT\",\"provenance\":{\"annotation_body\":\"Say Totals\",\"author_display_name\":\"Claude\",\"author_source_kind\":\"claude\",\"figure_col_id\":\"v9ng3eve\",\"figure_row_id\":\"315he35v\",\"session_id\":\"01M9NDTWWAZH6M3M0X0ZGQHTAS\"},\"session\":\"01M9NDTWWAZH6M3M0X0ZGQHTAS\"}\n{\"seal\":{\"at\":\"2026-12-12T15:27:07.664Z\",\"head\":\"9253c0226a120edbe779c97c12a196b3dcfc790b31edf3f6fcbff3d79b233137\",\"key\":\"03d75d735856b8c58521d790cdf7fd6ea33dabde8c10f4216a5abd2052ff0e44\",\"pub\":\"BG\\/D5jzW5ZN201I\\/NW0I+GdZhF+YdPcAPYI8IaMrpQ50YLPrnrVK\\/P0hzUqbnABMeBrLsaXcM68CUZMWi+\\/VskE=\",\"sig\":\"o4sZHIKU1ali96mGEtdTpRYFGFYslJ0n0mjpTMoeaX+Ap4cWPHZQFT\\/96YIvHRgNKz8k15yNe0qeTfTTFO84Dg==\"}}\n",
  ".maugham/ops/fig-90af4a55.author-9de4421132ced396-aca7e232.jsonl" : "{\"prev\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"kind\":\"table\"},\"kind\":\"figure_create\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AP\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"d127cf7e0b90c63ca1b37b8c5108bbad108e55f5dbf3a4c6157929c29c8bbdf8\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"structure\":{\"change\":\"insert_row\",\"row\":\"315he35v\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AQ\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"367166481034536d13d74380656e55aca22164ed1c7c690c59ca932a3e439066\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"structure\":{\"after\":\"315he35v\",\"change\":\"insert_row\",\"row\":\"ngzpb36n\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AR\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"259fbe61fe83032228d31775927f2d6877d515e6e4ab7648d41dd47d3e9cdf0d\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"structure\":{\"after\":\"ngzpb36n\",\"change\":\"insert_row\",\"row\":\"pg2wf5z8\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AS\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"fc7b1a9afcdc0e832f8ec0a62e56a1982d04c53ea49d1ec418a444ff4e0e9542\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"structure\":{\"change\":\"insert_column\",\"column\":\"v9ng3eve\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AT\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"b20c6c541cb837e183518d22f84f32731700d2f7ecc1118a790962328867087a\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"structure\":{\"after\":\"v9ng3eve\",\"change\":\"insert_column\",\"column\":\"wfqwf781\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AV\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"4e23298ff57fec6cd436e00249ed99d48da5cfd1fdff880dd59863dda6c1dc35\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"cell\":{\"column\":\"v9ng3eve\",\"row\":\"315he35v\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"text\":{\"_0\":\"Total\"}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"figure_cell_set\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AW\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"b25aa3537f8b973d230e12d2379a0ff761bff483d6706ee0cc7912e38991cc89\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"cell\":{\"column\":\"wfqwf781\",\"row\":\"315he35v\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"formula\":{\"_0\":{\"expr\":{\"call\":{\"arguments\":[{\"range\":{\"_0\":{\"end\":{\"anchor\":{\"id\":{\"column\":\"wfqwf781\",\"row\":\"pg2wf5z8\"}},\"columnAbsolute\":false,\"rowAbsolute\":false,\"target\":{\"this\":{}}},\"start\":{\"anchor\":{\"id\":{\"column\":\"wfqwf781\",\"row\":\"ngzpb36n\"}},\"columnAbsolute\":false,\"rowAbsolute\":false,\"target\":{\"this\":{}}}}}}],\"name\":\"SUM\"}}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"figure_cell_set\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AX\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"d4885c98c27d0552b423f64f38cf0c2ce4b700e3651295b2cc20d8de0ec809da\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"cell\":{\"column\":\"wfqwf781\",\"row\":\"ngzpb36n\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"number\":{\"_0\":12000}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"figure_cell_set\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AY\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"e5a48694e74b357fbb372a14a80da4331a04a8622f5fd4af4633897efb5c1b31\",\"at\":\"2026-12-12T15:27:07.627Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-90af4a55\",\"figure\":{\"cell\":{\"column\":\"wfqwf781\",\"row\":\"pg2wf5z8\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"number\":{\"_0\":345.6}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"figure_cell_set\",\"op_id\":\"01M9NDTWVBQEJK0325NA6TA6AZ\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"seal\":{\"at\":\"2026-12-12T15:27:07.642Z\",\"head\":\"1c108e5122ff4fd2b6b06988d5abbc3331078bbe208b077751acdc0971209bf6\",\"key\":\"9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589\",\"pub\":\"BE\\/XO23odTJmgzgFQIq7AEWu1WEQWaD8bcTIzrKbgFg0ERdBTiJ6xelIVOa2l3n68qQt3psWuid+b8TjriyHF3A=\",\"sig\":\"CY0ZvaZEdDscZ6rX9vnNrAX62zAiwaAMDAqOxIWmEFmio5m\\/FhDUHCElvoo9NuARNBPDV+9f0t59k3s3UoBOAQ==\"}}\n",
  ".maugham/ops/fig-54562758.author-9de4421132ced396-aca7e232.jsonl" : "{\"prev\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"at\":\"2026-12-12T15:27:07.696Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-54562758\",\"figure\":{\"kind\":\"image\"},\"kind\":\"figure_create\",\"op_id\":\"01M9NDTWXFWWD6JH5G90V64Y8B\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"prev\":\"93d81137e10ae4e041f5d7ea3c475dd54398bf8b899ea6d1bc0f2df14981cdf9\",\"at\":\"2026-12-12T15:27:07.696Z\",\"changes\":[],\"device\":\"author-9de4421132ced396\",\"doc_id\":\"fig-54562758\",\"figure\":{\"image\":{\"content_hash\":\"851c590da9b970b3\",\"filename\":\"map.png\"}},\"kind\":\"figure_image_set\",\"op_id\":\"01M9NDTWXGQVKJJ6A9FKC0SBNN\",\"session\":\"AD0AC662-CE9C-43DC-8450-B56E915693CD\"}\n{\"seal\":{\"at\":\"2026-12-12T15:27:07.699Z\",\"head\":\"6c1c1a40d0f35501f7740e221678d576e18555cd2f835410c688711fc56b8eda\",\"key\":\"9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589\",\"pub\":\"BE\\/XO23odTJmgzgFQIq7AEWu1WEQWaD8bcTIzrKbgFg0ERdBTiJ6xelIVOa2l3n68qQt3psWuid+b8TjriyHF3A=\",\"sig\":\"FKBy3Bxw9M1Xa8EHiCtFzlkePyHaIXj+gd17t7Ni32YccxDkOaBO7Iul9UWcH9OpgejbTxwxLNqCru6UDKR56Q==\"}}\n",
  ".maugham/people/9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589.json" : "{\"admittedAt\":\"2026-12-12T15:27:07.602Z\",\"admittedBy\":\"9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589\",\"label\":\"Test Writer\",\"ownName\":\"Test Mac\",\"person\":\"9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589\",\"role\":\"author\",\"sig\":{\"key\":\"9de4421132ced396fb94b1a819814451b4b8978ebe94dc74d8aebedc20415589\",\"pub\":\"BE/XO23odTJmgzgFQIq7AEWu1WEQWaD8bcTIzrKbgFg0ERdBTiJ6xelIVOa2l3n68qQt3psWuid+b8TjriyHF3A=\",\"sig\":\"3y+X5S1eR3pa37GYV5f5W7H4GZ+lFUpni/QacN+DmiKZbC64YbMUfdJPaZcPTjA9eqmAWcqHK8kbZkI7LRseTw==\"}}",
  ".maugham/translations/fig-90af4a55.es.translator-ad072c382224c-f2af1527.jsonl" : "{\"prev\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"at\":\"2026-12-12T15:27:07.668Z\",\"language\":\"es\",\"op_id\":\"01M9NDTWWK9BKR0XC6CM3JXKVC\",\"paragraph_id\":\"315he35v:v9ng3eve\",\"source_hash\":\"ed8ec5e3c64fa25d\",\"text\":\"Total\",\"verbatim\":false}\n{\"seal\":{\"at\":\"2026-12-12T15:27:07.671Z\",\"head\":\"6fe908d19a7d0e2a7388bcc14f95df603987999f0fe8a64b61eb6acc27e8454f\",\"key\":\"ad072c382224c8624701927878f5eeea3ddec2657c48adfd7413c82cdaa2a8f5\",\"pub\":\"BLZ97tS5eYUGbx8zzTmj+orXZEf9dHZZDeYPh1Ccio1BIyKnT7A\\/6YpmycrHviR2wCaHYl29Ct2tUT+5H9\\/b6QI=\",\"sig\":\"BVArqQML3D20wlTvukT27nsx4NYaTWP5DeCMlBqLw554ZwexHul8\\/iSuJl3qC0E3jUy3HINEahnF+rNCBTUZGQ==\"}}\n",
  "figures/map.png" : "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",
  "project.maugham.json" : "{\n  \"author\" : \"A\",\n  \"coachVacated\" : false,\n  \"created\" : \"2026-12-12T15:27:07Z\",\n  \"figures\" : [\n    {\n      \"id\" : \"fig-90af4a55\",\n      \"kind\" : \"table\",\n      \"name\" : \"cash\",\n      \"path\" : \"figures\\/cash.csv\"\n    },\n    {\n      \"id\" : \"fig-54562758\",\n      \"kind\" : \"image\",\n      \"name\" : \"map\",\n      \"path\" : \"figures\\/map.png\"\n    }\n  ],\n  \"id\" : \"01M9NDTWV8B46FP2PNZ36GEY5B\",\n  \"modified\" : \"2026-12-12T15:27:07Z\",\n  \"productionRoles\" : [\n\n  ],\n  \"research\" : [\n\n  ],\n  \"reviewPasses\" : [\n\n  ],\n  \"schemaVersion\" : 12,\n  \"statements\" : [\n\n  ],\n  \"structure\" : [\n    {\n      \"id\" : \"doc-a\",\n      \"path\" : \"manuscript\\/a.md\",\n      \"title\" : \"Chapter A\",\n      \"type\" : \"document\"\n    }\n  ],\n  \"title\" : \"T\",\n  \"type\" : \"novel\"\n}"
}
"""#

    private let docPath = "manuscript/a.md"

    private func lay() throws -> (root: URL, manifest: ProjectManifest) {
        let root = TestTemp.root.appendingPathComponent("mac-figures-\(UUID().uuidString)")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(Self.files.utf8)) as? [String: String])
        for (relative, contents) in object {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = relative.hasPrefix("figures/")
                ? try XCTUnwrap(Data(base64Encoded: contents)) : Data(contents.utf8)
            try bytes.write(to: url)
        }
        let manifest = try ProjectManifest.decodeGuardingSchema(
            try Data(contentsOf: root.appendingPathComponent(ProjectManifest.fileName)))
        return (root, manifest)
    }

    private func record(_ name: String, in manifest: ProjectManifest) throws -> FigureRecord {
        try XCTUnwrap(manifest.figures?.first { $0.name == name })
    }

    private func loadedBook(_ manifest: ProjectManifest, _ root: URL) async -> PhoneFigureBook {
        let book = PhoneFigureBook(
            downloads: DownloadCoordinator(downloader: AlwaysLocalDownloader()), region: "US")
        await book.load(manifest: manifest, projectURL: root)
        return book
    }

    /// A fixture never depends on the machine that generated it: the dump
    /// fixes the registry names ("Test Mac", "Test Writer") and refuses to
    /// write bytes holding the host's own (`MacFigureFixtureDump`); here no
    /// name the host answers to may be in the literal.
    func test_theLiteralHoldsNoNameOfTheMachineThatRunsIt() {
        XCTAssertTrue(Self.files.contains("Test Mac") && Self.files.contains("Test Writer"))
        let hostLabel = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? ""
        for name in [hostLabel, NSFullUserName()] where name.count > 3 {
            XCTAssertFalse(Self.files.contains(name), "the literal names the machine that made it: \(name)")
        }
    }

    func test_theMacsTableReadsOnThePhone_valuesFormulaAndNoteDot() async throws {
        let (root, manifest) = try lay()
        let book = await loadedBook(manifest, root)
        let card = try XCTUnwrap(book.card(forLinePath: "../figures/cash.csv", documentPath: docPath),
                                 "the Mac's sealed stream folds and shows on the phone")
        XCTAssertEqual(card.kind, .table)
        let shown = (card.headerRows + card.bodyRows).flatMap { $0 }
        XCTAssertTrue(shown.contains("Total"), "A1: \(shown)")
        XCTAssertTrue(shown.contains("12345.6"), "the formula computed: \(shown)")
        XCTAssertTrue(card.hasOpenCellNotes, "the open suggestion's dot")
        XCTAssertEqual(card.markedCells, [FigureCardModel.Position(row: 0, column: 0)], "on A1")
    }

    func test_theMacsSuggestionReadsOnThePhoneAsOpenAndAnchoredLive() async throws {
        let (root, manifest) = try lay()
        let cash = try record("cash", in: manifest)
        let judged = try await AnnotationLoading.loadJudged(
            docId: cash.id, from: OpLogStore(projectURL: root))
        let notes = AnnotationLoading.allAnnotations(judged)
        XCTAssertEqual(notes.count, 1, "one note")
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(note.kind, .suggestedChange)
        XCTAssertEqual(note.status, .open)
        XCTAssertFalse(note.isStale, "its cell is live in the folded table")
    }

    func test_theMacsCellTranslationIsFreshOnThePhone() async throws {
        let (root, manifest) = try lay()
        let cash = try record("cash", in: manifest)
        let trust = try TrustResolution.resolve(
            projectURL: root, identities: .current, cache: .shared)
        let state = try FigureCache().state(
            forFigureId: cash.id, in: root, trust: trust, facts: DocumentClass.Facts(manifest))
        let records = try TranslationStore.loadMerged(
            forDocId: cash.id, language: "es", in: root, trust: trust)
        let derived = FigureTranslationDeriver.derive(
            records: records, table: state.table, language: "es")
        XCTAssertEqual(derived.freshCount, 1, "A1's translation, current")
        XCTAssertEqual(derived.staleCount, 0)
        XCTAssertEqual(derived.missingCount, 0)
    }

    func test_theMacsPictureIsTheFileInFigures() async throws {
        let (root, manifest) = try lay()
        let map = try record("map", in: manifest)
        let book = await loadedBook(manifest, root)
        let url = try XCTUnwrap(book.imageURL(forLinePath: map.path.replacingOccurrences(
            of: "figures/", with: "../figures/"), documentPath: docPath))
        XCTAssertEqual(url.pathComponents.suffix(2), ["figures", "map.png"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the Mac's picture")
    }
}
