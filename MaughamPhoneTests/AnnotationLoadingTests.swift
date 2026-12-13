import XCTest
@testable import MaughamPhone
import MaughamCore

/// Unit tests for the pure core of the Annotations tab (Task F.4): doc-id
/// parsing out of an `.maugham/ops/` directory listing, and the open-annotation
/// projection from a doc's op stream.
final class AnnotationLoadingTests: XCTestCase {

    // Two real-shaped doc ids as actually minted (ADR 0008): "<prefix>-<id>",
    // e.g. `doc-<8hex>` from ProjectFactory and `scene-<8hex>` for screenplay
    // scenes. These are NOT a `d_<ULID>` shape — the on-disk filenames are the
    // ground truth (see ~/Documents/Maugham/*/.maugham/ops/).
    private let docA = "doc-0f677d7e"
    private let docB = "scene-f8c9644e"

    // MARK: - docIds

    func test_docIds_parsesPerDeviceAndLegacy_ignoringNonOpLogFiles() {
        let filenames = [
            "\(docA).denvers-macbook-air-loca-8a62e7c9.jsonl",  // per-device
            "\(docA).jsonl",                                    // legacy unsuffixed, same doc
            "\(docA).mcp-cba8e063.jsonl",                       // another device, same doc
            "\(docB).phoneB.jsonl",                             // a second distinct doc
            "garbage.txt",                                      // not jsonl
            "__project__.jsonl",                                // synthetic task/checkpoint log: no annotations, excluded
            "__project__.macA.jsonl",                           // per-device synthetic, excluded
        ]
        let ids = AnnotationLoading.docIds(inOpsDirectoryFilenames: filenames)
        XCTAssertEqual(ids, [docA, docB],
            "real doc-/scene- ids are recognized; per-device + legacy files collapse to one; __project__ and non-jsonl files are excluded")
    }

    func test_docIds_emptyDirectory_isEmpty() {
        XCTAssertTrue(AnnotationLoading.docIds(inOpsDirectoryFilenames: []).isEmpty)
    }

    // MARK: - openAnnotations

    func test_openAnnotations_excludesAcceptedSuggestion() {
        let creation = suggestionOp(opId: "01CREATION", paragraphId: "k7m3", prior: "Old.", next: "New.")
        let accept = acceptOp(opId: "01ACCEPT", sourceAnnotationId: "01CREATION", paragraphId: "k7m3", prior: "Old.", next: "New.")

        let open = AnnotationLoading.openAnnotations(ops: [creation, accept], amendments: .honourEverything)
        XCTAssertTrue(open.isEmpty,
            "an accepted suggestion is resolved (status != .open) and must not appear on the triage list")
    }

    func test_openAnnotations_includesUnresolvedComment() {
        let comment = commentOp(opId: "01COMMENT", paragraphId: "k7m3", body: "nice line")

        let open = AnnotationLoading.openAnnotations(ops: [comment], amendments: .honourEverything)
        XCTAssertEqual(open.count, 1)
        XCTAssertEqual(open.first?.id, "01COMMENT")
        XCTAssertEqual(open.first?.status, .open)
        XCTAssertEqual(open.first?.body, "nice line")
    }

    // MARK: - allAnnotations

    func test_allAnnotations_includesResolvedAndOpen() {
        let creation = suggestionOp(opId: "01CREATION", paragraphId: "k7m3", prior: "Old.", next: "New.")
        let accept = acceptOp(opId: "01ACCEPT", sourceAnnotationId: "01CREATION", paragraphId: "k7m3", prior: "Old.", next: "New.")
        let comment = commentOp(opId: "01COMMENT", paragraphId: "k7m3", body: "nice line")

        let all = AnnotationLoading.allAnnotations(ops: [creation, accept, comment], amendments: .honourEverything)
        let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        XCTAssertEqual(all.count, 2, "both the resolved suggestion and the open comment are present")
        XCTAssertEqual(byId["01CREATION"]?.status, .accepted)
        XCTAssertEqual(byId["01COMMENT"]?.status, .open)
    }

    // MARK: - groupByChapter

    /// Helper: a LoadedAnnotation with a chosen status, for grouping tests.
    private func loaded(_ id: String, docId: String, status: AnnotationStatus) -> LoadedAnnotation {
        let ann = Annotation(
            id: id, kind: .comment, paragraphId: "k7m3", body: "b",
            suggestedText: nil, priorText: nil,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), createdBySession: nil,
            status: status, userResponse: nil, resolvedAt: nil, isStale: false)
        return LoadedAnnotation(annotation: ann, docId: docId)
    }

    private func doc(_ id: String, _ title: String) -> StructureItem {
        StructureItem(id: id, title: title, type: .document, path: "\(title).md")
    }
    private func group(_ id: String, _ title: String, _ kids: [StructureItem]) -> StructureItem {
        StructureItem(id: id, title: title, type: .group, children: kids)
    }

    func test_groupByChapter_binderOrder_withParentGroupHeaders() {
        let structure = [
            group("g1", "Act I", [doc("doc-a", "Arrival"), doc("doc-b", "The Letter")]),
            group("g2", "Act II", [doc("doc-c", "Nightfall")]),
        ]
        let anns = [
            loaded("n3", docId: "doc-c", status: .open),
            loaded("n1", docId: "doc-a", status: .open),
            loaded("n2", docId: "doc-b", status: .open),
        ]
        let chapters = AnnotationLoading.groupByChapter(anns, structure: structure, research: [], figures: [])
        XCTAssertEqual(chapters.map(\.docId), ["doc-a", "doc-b", "doc-c"], "binder order, not annotation order")
        XCTAssertEqual(chapters.map(\.chapterTitle), ["Arrival", "The Letter", "Nightfall"])
        XCTAssertEqual(chapters.map(\.groupTitle), ["Act I", "Act I", "Act II"])
    }

    func test_groupByChapter_partitionsOpenAndResolved() {
        let structure = [doc("doc-a", "Arrival")]
        let anns = [
            loaded("n1", docId: "doc-a", status: .open),
            loaded("n2", docId: "doc-a", status: .accepted),
            loaded("n3", docId: "doc-a", status: .archived),
        ]
        let chapters = AnnotationLoading.groupByChapter(anns, structure: structure, research: [], figures: [])
        XCTAssertEqual(chapters.count, 1)
        XCTAssertEqual(chapters[0].open.map(\.id), ["n1"])
        XCTAssertEqual(Set(chapters[0].resolved.map(\.id)), ["n2", "n3"])
        XCTAssertEqual(chapters[0].openCount, 1)
        XCTAssertEqual(chapters[0].resolvedCount, 2)
    }

    func test_groupByChapter_ungroupedDocument_hasNilGroupTitle() {
        let structure = [doc("doc-a", "Loose Chapter")]
        let chapters = AnnotationLoading.groupByChapter([loaded("n1", docId: "doc-a", status: .open)], structure: structure, research: [], figures: [])
        XCTAssertEqual(chapters[0].groupTitle, nil)
    }

    func test_groupByChapter_researchFallbackTitle() {
        let research = [ResearchItem(id: "doc-r", title: "World Bible", type: .asset, kind: .document, path: "r.md")]
        let chapters = AnnotationLoading.groupByChapter([loaded("n1", docId: "doc-r", status: .open)], structure: [], research: research, figures: [])
        XCTAssertEqual(chapters.map(\.chapterTitle), ["World Bible"])
        XCTAssertEqual(chapters.map(\.groupTitle), ["Research"])
    }

    func test_groupByChapter_unmappedDocId_goesToOther_lastAndNeverDropped() {
        let structure = [doc("doc-a", "Arrival")]
        let anns = [
            loaded("n1", docId: "doc-a", status: .open),
            loaded("n2", docId: "doc-ORPHAN9999", status: .open),
        ]
        let chapters = AnnotationLoading.groupByChapter(anns, structure: structure, research: [], figures: [])
        XCTAssertEqual(chapters.map(\.docId), ["doc-a", "doc-ORPHAN9999"], "unmapped sorts last, never dropped")
        XCTAssertEqual(chapters.last?.groupTitle, "Other")
        XCTAssertTrue(chapters.last?.chapterTitle.contains("doc-ORPHAN") ?? false)
    }

    /// **A figure's notes are the figure's** (report plan 6a Task 7): a note
    /// in a figure's own stream is titled from the registry — "Table: <name>"
    /// or "Figure: <name>" under "Figures", after the manuscript and research
    /// — never "Other". A figure stream the registry does not name stays
    /// fail-visible under "Other".
    func test_groupByChapter_figureNotesAreTitledFromTheRegistry() {
        let structure = [doc("doc-a", "Arrival")]
        let research = [ResearchItem(id: "doc-r", title: "World Bible", type: .asset, kind: .document, path: "r.md")]
        let figures = [
            FigureRecord(id: "fig-0a1b2c3d", name: "cashflow", kind: .table, piece: "doc-a", path: "figures/cashflow.csv"),
            FigureRecord(id: "fig-1a2b3c4d", name: "map", kind: .image, piece: nil, path: "figures/map.png"),
        ]
        let anns = [
            loaded("n4", docId: "fig-9z9z9z9z", status: .open),
            loaded("n3", docId: "fig-1a2b3c4d", status: .open),
            loaded("n2", docId: "fig-0a1b2c3d", status: .open),
            loaded("n0", docId: "doc-r", status: .open),
            loaded("n1", docId: "doc-a", status: .open),
        ]
        let chapters = AnnotationLoading.groupByChapter(
            anns, structure: structure, research: research, figures: figures)
        XCTAssertEqual(chapters.map(\.docId),
                       ["doc-a", "doc-r", "fig-0a1b2c3d", "fig-1a2b3c4d", "fig-9z9z9z9z"])
        XCTAssertEqual(chapters.map(\.chapterTitle).prefix(4),
                       ["Arrival", "World Bible", "Table: cashflow", "Figure: map"])
        XCTAssertEqual(chapters.map(\.groupTitle).prefix(4), [nil, "Research", "Figures", "Figures"])
        XCTAssertEqual(chapters.last?.groupTitle, "Other", "an unregistered figure stream stays visible")
    }

    func test_groupByChapter_empty_isEmpty() {
        XCTAssertTrue(AnnotationLoading.groupByChapter([], structure: [], research: [], figures: []).isEmpty)
    }

    // MARK: - mode filters

    private func chapter(_ docId: String, open: Int, resolved: Int) -> ChapterAnnotations {
        ChapterAnnotations(
            docId: docId, chapterTitle: docId, groupTitle: nil,
            open: (0..<open).map { loaded("o\(docId)\($0)", docId: docId, status: .open) },
            resolved: (0..<resolved).map { loaded("r\(docId)\($0)", docId: docId, status: .accepted) })
    }

    func test_visibleChapters_open_hidesZeroOpen() {
        let chapters = [chapter("doc-a", open: 2, resolved: 1), chapter("doc-b", open: 0, resolved: 3)]
        XCTAssertEqual(AnnotationLoading.visibleChapters(chapters, mode: .open).map(\.docId), ["doc-a"])
        XCTAssertEqual(AnnotationLoading.visibleChapters(chapters, mode: .all).map(\.docId), ["doc-a", "doc-b"])
    }

    func test_visibleProjects_open_dropsFullyResolvedProject_all_keepsIt() {
        let p = ProjectAnnotations(
            id: "p1", projectName: "Novel", projectURL: URL(fileURLWithPath: "/tmp/p1"),
            chapters: [chapter("doc-b", open: 0, resolved: 3)])
        XCTAssertTrue(AnnotationLoading.visibleProjects([p], mode: .open).isEmpty)
        let all = AnnotationLoading.visibleProjects([p], mode: .all)
        XCTAssertEqual(all.map(\.id), ["p1"])
        XCTAssertEqual(all.first?.chapters.map(\.docId), ["doc-b"])
    }

    // MARK: - Notes follow a join (recorded, not guessed, plan 2a Task 2)

    /// A Mac joined "Rain." into "It was late." (a rule-5 join record): the
    /// phone's judged read puts the note left on "Rain." on the survivor,
    /// stale because it was joined (RULING-13), through Core's homes.
    func test_thePhoneReadsANoteOnTheSurvivor() throws {
        func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }
        let mint = Op(opId: u(1), docId: docA, at: Date(timeIntervalSince1970: 1), device: "mac-a", session: "s",
                      kind: .bootstrap,
                      changes: [Op.ParagraphChange(paragraphId: "pppp", prior: nil, next: "It was late."),
                                Op.ParagraphChange(paragraphId: "qqqq", prior: nil, next: "Rain.")],
                      sequence: ["pppp", "qqqq"], orderRule: Op.currentOrderRule, created: ["pppp", "qqqq"])
        let note = Op(opId: u(2), docId: docA, at: Date(timeIntervalSince1970: 2), device: "mac-a", session: "s",
                      kind: .claudeComment,
                      changes: [Op.ParagraphChange(paragraphId: "qqqq", prior: "Rain.", next: "")],
                      provenance: Op.Provenance(sessionId: "s", annotationBody: "Wet?"))
        let join = Op(opId: u(3), docId: docA, at: Date(timeIntervalSince1970: 3), device: "mac-a", session: "s",
                      kind: .typingBurst,
                      changes: [Op.ParagraphChange(paragraphId: "pppp", prior: "It was late.", next: "It was late. Rain.")],
                      sequence: ["pppp"],
                      removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "pppp")],
                      orderRule: Op.currentOrderRule)
        let read = AnnotationLoading.read(
            AnnotationLoading.JudgedOps(ops: [mint, note, join], amendments: .honourEverything), docId: docA)
        let onRain = try XCTUnwrap(read.annotations.first { $0.id == u(2) })
        XCTAssertEqual(onRain.paragraphId, "pppp")
        XCTAssertEqual(onRain.staleReason, .joined)
        XCTAssertTrue(onRain.isStale)
    }

    // MARK: - Op builders (mirrors AnnotationWriterTests' shape)

    private func suggestionOp(opId: String, paragraphId: String, prior: String, next: String) -> Op {
        Op(
            opId: opId, docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 1_700_000_000),
            device: "phone:TEST", session: "s", kind: .claudeSuggestion,
            changes: [Op.ParagraphChange(paragraphId: paragraphId, prior: prior, next: next)],
            sequence: nil,
            provenance: Op.Provenance(sessionId: "s", annotationBody: "consider this"))
    }

    private func acceptOp(opId: String, sourceAnnotationId: String, paragraphId: String, prior: String, next: String) -> Op {
        Op(
            opId: opId, docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 1_700_000_100),
            device: "phone:TEST", session: "s", kind: .claudeAccept,
            changes: [Op.ParagraphChange(paragraphId: paragraphId, prior: prior, next: next)],
            sequence: nil,
            provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: sourceAnnotationId))
    }

    private func commentOp(opId: String, paragraphId: String, body: String) -> Op {
        Op(
            opId: opId, docId: "doc-0f677d7e", at: Date(timeIntervalSince1970: 1_700_000_000),
            device: "phone:TEST", session: "s", kind: .claudeComment,
            changes: [Op.ParagraphChange(paragraphId: paragraphId, prior: nil, next: "")],
            sequence: nil,
            provenance: Op.Provenance(sessionId: "s", annotationBody: body))
    }
}
