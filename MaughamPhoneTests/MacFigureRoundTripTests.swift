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
  ".maugham/devices/4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2.json" : "{\"actors\":{\"assistant\":\"1c0ced34f71bd58cb8a403836d483031eb946a8dcf4990f9d1f45e91ebfac219\",\"author\":\"4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2\",\"maugham\":\"40a4eb55d6d89166baa7f22963a46f8f89e1b4bf43e485e00688bccefec87885\",\"translator\":\"b03fc6acd3a2478638fa32a6f9a24c5b47a053a4887f57ae2f0cd939b2c0fef1\"},\"device\":\"4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2\",\"kind\":\"mac\",\"madeAt\":\"2026-12-12T14:26:33.255Z\",\"name\":\"Denver’s MacBook Air\",\"sig\":{\"key\":\"4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2\",\"pub\":\"BNMbD8J1XFyyVSU/b3imje4s7TiUC1Le3xA/wDK+KSZnQwv7IolVi9HjcJqjnhg6PE1vkSQetpLUTIDjcFXGRKQ=\",\"sig\":\"GtKE4aBN6B0OUjJLfaZ3YXgCRSoqNuYvKOOnpQtlGWJUBJkB0RN1b4ymRvxpM9bDWZoEPVTaktJezV0appFErQ==\"}}",
  ".maugham/ops/fig-6acf9e9b.assistant-1c0ced34f71bd5-9c5f9e27.jsonl" : "{\"prev\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"at\":\"2026-12-12T14:26:33.316Z\",\"changes\":[],\"device\":\"assistant-1c0ced34f71bd58c\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"cell\":{\"column\":\"q92m9y3x\",\"row\":\"zp6b62gt\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"text\":{\"_0\":\"Totals\"}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}},\"prior\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"text\":{\"_0\":\"Total\"}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"claude_suggestion\",\"op_id\":\"01M9NABZQ49MR6YQFJKSXYEGMM\",\"provenance\":{\"annotation_body\":\"Say Totals\",\"author_display_name\":\"Claude\",\"author_source_kind\":\"claude\",\"figure_col_id\":\"q92m9y3x\",\"figure_row_id\":\"zp6b62gt\",\"session_id\":\"01M9NABZQ49MR6YQFJKSXYEGMK\"},\"session\":\"01M9NABZQ49MR6YQFJKSXYEGMK\"}\n{\"seal\":{\"at\":\"2026-12-12T14:26:33.321Z\",\"head\":\"6ae9641fdbf10a79bcf41d853abe36d4c13c9995f06e1b878f16a73e560f3ce2\",\"key\":\"1c0ced34f71bd58cb8a403836d483031eb946a8dcf4990f9d1f45e91ebfac219\",\"pub\":\"BE0Mo0CLEn\\/47oYPlw5N3\\/mByn5rrridGnqkLy+kKsNMcEZZjKbFhpN95zd1wlOeFZdItRBC20tRooYX9ftzQVY=\",\"sig\":\"DRNEM3su89SS97tJ01WXh18Gg4hwSTNk4kkhzT+WKL4P5WHZbGdDt61qOeGEbw6aRlZETZyLR8FdbYhTYEQKJg==\"}}\n",
  ".maugham/ops/fig-6acf9e9b.author-4f35778d212689ae-87c21059.jsonl" : "{\"prev\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"kind\":\"table\"},\"kind\":\"figure_create\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3K\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"97e7a4af5a0fdf9431588c209ac4bd5b51c4c941c66f9b8824c3105bdfb6f8dd\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"structure\":{\"change\":\"insert_row\",\"row\":\"zp6b62gt\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3M\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"017a63071f82a755b57676afa013425e98637284193304e9431a65010df02c69\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"structure\":{\"after\":\"zp6b62gt\",\"change\":\"insert_row\",\"row\":\"xv8b7t1j\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3N\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"7b910614fbc9979b62400ac02141cc31025a961544dcefdf1f2e5fad3c580c3b\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"structure\":{\"after\":\"xv8b7t1j\",\"change\":\"insert_row\",\"row\":\"xfvvk5fj\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3P\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"015fa56f511ed8ce75a375ce380217762ea460377e95c1d0f5ab607c569abe8d\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"structure\":{\"change\":\"insert_column\",\"column\":\"q92m9y3x\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3Q\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"dd9f5ea8ce197dbee94217f93a1e02daf3cea291970840112c911b70f5f354f8\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"structure\":{\"after\":\"q92m9y3x\",\"change\":\"insert_column\",\"column\":\"w4m5snfq\"}},\"kind\":\"figure_structure\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3R\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"3108f6a29c152b9a0cacb876f006eae7762af89ede4825a319a176a0df5c19d6\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"cell\":{\"column\":\"q92m9y3x\",\"row\":\"zp6b62gt\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"text\":{\"_0\":\"Total\"}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"figure_cell_set\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3S\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"e5e8b1212409adab82ddda35f7641794ab10cd1b1b26f65b124b626ba1cd5e6a\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"cell\":{\"column\":\"w4m5snfq\",\"row\":\"zp6b62gt\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"formula\":{\"_0\":{\"expr\":{\"call\":{\"arguments\":[{\"range\":{\"_0\":{\"end\":{\"anchor\":{\"id\":{\"column\":\"w4m5snfq\",\"row\":\"xfvvk5fj\"}},\"columnAbsolute\":false,\"rowAbsolute\":false,\"target\":{\"this\":{}}},\"start\":{\"anchor\":{\"id\":{\"column\":\"w4m5snfq\",\"row\":\"xv8b7t1j\"}},\"columnAbsolute\":false,\"rowAbsolute\":false,\"target\":{\"this\":{}}}}}}],\"name\":\"SUM\"}}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"figure_cell_set\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3T\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"c2f885b614b3e2b7f51ccbc24c3fe55a7dd849df3f3436165f201694766c96cd\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"cell\":{\"column\":\"w4m5snfq\",\"row\":\"xv8b7t1j\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"number\":{\"_0\":12000}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"figure_cell_set\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3V\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"7f709f33cbf6c9c775a6876a71600896b4c773c56e9b5dec47161aa34fdf0287\",\"at\":\"2026-12-12T14:26:33.285Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-6acf9e9b\",\"figure\":{\"cell\":{\"column\":\"w4m5snfq\",\"row\":\"xfvvk5fj\"},\"next\":{\"alignment\":\"automatic\",\"content\":{\"value\":{\"_0\":{\"number\":{\"_0\":345.6}}}},\"format\":{\"negatives\":\"minus\",\"number\":{\"general\":{}},\"zeroAsDash\":false}}},\"kind\":\"figure_cell_set\",\"op_id\":\"01M9NABZP5MNAF1X10A668AK3W\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"seal\":{\"at\":\"2026-12-12T14:26:33.300Z\",\"head\":\"3b5b774ce6c63e0105ff776e6740765c7aa1a511278a63734e20bfee8abe5048\",\"key\":\"4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2\",\"pub\":\"BNMbD8J1XFyyVSU\\/b3imje4s7TiUC1Le3xA\\/wDK+KSZnQwv7IolVi9HjcJqjnhg6PE1vkSQetpLUTIDjcFXGRKQ=\",\"sig\":\"jhpqgHP4G5EaP5wf0TpLon4kkFA6yhiaFJnEo5bsDq4BqBCwywkm6tz++qU3xgetfJsh2+ViVn3KWPLSpFfhlA==\"}}\n",
  ".maugham/ops/fig-5027ddab.author-4f35778d212689ae-87c21059.jsonl" : "{\"prev\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"at\":\"2026-12-12T14:26:33.343Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-5027ddab\",\"figure\":{\"kind\":\"image\"},\"kind\":\"figure_create\",\"op_id\":\"01M9NABZQZ9QY6N37HR6Z7NNH4\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"prev\":\"6a1ed7633a93b098dfd8b1f9c9316db4d552e6129d4b42f8b2fc2ece8fdd463d\",\"at\":\"2026-12-12T14:26:33.344Z\",\"changes\":[],\"device\":\"author-4f35778d212689ae\",\"doc_id\":\"fig-5027ddab\",\"figure\":{\"image\":{\"content_hash\":\"851c590da9b970b3\",\"filename\":\"map.png\"}},\"kind\":\"figure_image_set\",\"op_id\":\"01M9NABZQZ9QY6N37HR6Z7NNH5\",\"session\":\"88A6782A-7111-4721-A6BA-24F040CA7386\"}\n{\"seal\":{\"at\":\"2026-12-12T14:26:33.347Z\",\"head\":\"a74c15c2a66629b90d376500e9962945a9b34f9e256109cd49a34c665293dade\",\"key\":\"4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2\",\"pub\":\"BNMbD8J1XFyyVSU\\/b3imje4s7TiUC1Le3xA\\/wDK+KSZnQwv7IolVi9HjcJqjnhg6PE1vkSQetpLUTIDjcFXGRKQ=\",\"sig\":\"rDoGvdGc4ggCq6\\/OGtpp7SwGhrNqYQz1C\\/nqoc6WqKzGeU+L6WL9bqnuFdsbJ\\/zEJdL19KicVlR9G6p290wcbg==\"}}\n",
  ".maugham/people/4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2.json" : "{\"admittedAt\":\"2026-12-12T14:26:33.258Z\",\"admittedBy\":\"4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2\",\"label\":\"Denver Trouton\",\"ownName\":\"Denver’s MacBook Air\",\"person\":\"4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2\",\"role\":\"author\",\"sig\":{\"key\":\"4f35778d212689ae0cc8cd48a07d762e2f1a939a75ffc7161d000749b40612e2\",\"pub\":\"BNMbD8J1XFyyVSU/b3imje4s7TiUC1Le3xA/wDK+KSZnQwv7IolVi9HjcJqjnhg6PE1vkSQetpLUTIDjcFXGRKQ=\",\"sig\":\"QMeoltqAPdbY54oDKLT9Yl1ObVcTqZPyLFNBLcRd3tPXaDFcv1Bu9hXYHViuM1nX/UARtC577OnG2aN9efKdLQ==\"}}",
  ".maugham/translations/fig-6acf9e9b.es.translator-b03fc6acd3a24-c5810301.jsonl" : "{\"prev\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\",\"at\":\"2026-12-12T14:26:33.325Z\",\"language\":\"es\",\"op_id\":\"01M9NABZQC7F1FDQBJ6RT409JF\",\"paragraph_id\":\"zp6b62gt:q92m9y3x\",\"source_hash\":\"ed8ec5e3c64fa25d\",\"text\":\"Total\",\"verbatim\":false}\n{\"seal\":{\"at\":\"2026-12-12T14:26:33.328Z\",\"head\":\"722bfc6070030cffacb2fe1ee01cf81e8bc364ab30636cc36767820a04381ffa\",\"key\":\"b03fc6acd3a2478638fa32a6f9a24c5b47a053a4887f57ae2f0cd939b2c0fef1\",\"pub\":\"BNjF1lyL51kEmtDhOzV6PEQ0CJ7\\/3u+qsq89sv\\/oGxj9C\\/MO1ipUheHsWZ0g8sfYK\\/JCxKsAxTJMgnwLIvbc6HA=\",\"sig\":\"4OdQjGmh5waBozgauOF8kXtt3JO0YoxbnAeblB2I3wtk3cXO+dhdkduRd6G2ZbSEJcqmIcjE5TA5TleofFEQCg==\"}}\n",
  "figures/map.png" : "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",
  "project.maugham.json" : "{\n  \"author\" : \"A\",\n  \"coachVacated\" : false,\n  \"created\" : \"2026-12-12T14:26:33Z\",\n  \"figures\" : [\n    {\n      \"id\" : \"fig-6acf9e9b\",\n      \"kind\" : \"table\",\n      \"name\" : \"cash\",\n      \"path\" : \"figures\\/cash.csv\"\n    },\n    {\n      \"id\" : \"fig-5027ddab\",\n      \"kind\" : \"image\",\n      \"name\" : \"map\",\n      \"path\" : \"figures\\/map.png\"\n    }\n  ],\n  \"id\" : \"01M9NABZP2TJC79H67S265HJF3\",\n  \"modified\" : \"2026-12-12T14:26:33Z\",\n  \"productionRoles\" : [\n\n  ],\n  \"research\" : [\n\n  ],\n  \"reviewPasses\" : [\n\n  ],\n  \"schemaVersion\" : 12,\n  \"statements\" : [\n\n  ],\n  \"structure\" : [\n    {\n      \"id\" : \"doc-a\",\n      \"path\" : \"manuscript\\/a.md\",\n      \"title\" : \"Chapter A\",\n      \"type\" : \"document\"\n    }\n  ],\n  \"title\" : \"T\",\n  \"type\" : \"novel\"\n}"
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
