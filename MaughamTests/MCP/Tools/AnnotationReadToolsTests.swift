import XCTest
import MaughamCore
@testable import Maugham

@MainActor
final class AnnotationReadToolsTests: XCTestCase {

    private struct Harness {
        let projectURL: URL
        let projectId: String
        let projectStore: ProjectStore
        let documentStore: DocumentStore
        let registry: ProjectRegistry
        let doc: Document
        let docPath: String
    }

    private func makeHarness() async throws -> Harness {
        let tmp = TestTemp.root
            .appendingPathComponent("ART-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: tmp.appendingPathComponent("manuscript"),
            withIntermediateDirectories: true)

        let docPath = "manuscript/c1.md"
        let docId = "doc-read-test"
        try "First paragraph.".write(
            to: tmp.appendingPathComponent(docPath),
            atomically: true, encoding: .utf8)

        let item = StructureItem(
            id: docId, title: "Chapter 1", type: .document, path: docPath)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A",
            created: Date(), modified: Date(),
            structure: [item], research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(
            to: tmp.appendingPathComponent("project.maugham.json"))

        let pStore = try await ProjectStore.load(from: tmp)
        let ds = try await DocumentStore.open(url: tmp)
        pStore.documentStore = ds

        let docURL = tmp.appendingPathComponent(docPath)
        let doc = try await Document.load(
            url: docURL, device: "test", session: "s", presenter: nil)
        ds.register(document: doc, for: docPath)

        let reg = ProjectRegistry()
        reg.register(url: tmp, store: pStore)
        let projectId = ProjectIdentifier.id(for: tmp)

        return Harness(
            projectURL: tmp,
            projectId: projectId,
            projectStore: pStore,
            documentStore: ds,
            registry: reg,
            doc: doc,
            docPath: docPath)
    }

    // MARK: - list_annotations

    func test_listAnnotations_filtersByKindAndStatus() async throws {
        let h = try await makeHarness()

        // Obtain a real paragraph id from the bootstrap op.
        let pid = try await h.doc.opLog()
            .first(where: { $0.kind == .bootstrap })!
            .changes.first!.paragraphId

        let commentId = try await h.doc.addAnnotation(
            kind: .comment, paragraphId: pid, body: "comment")
        _ = try await h.doc.addAnnotation(
            kind: .craftNote, paragraphId: nil, body: "craft")
        try await h.doc.archiveAnnotation(id: commentId)

        // Default (open only) — should show only the craftNote.
        let allOpenData = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId
            ])
        let openResult = try await ListAnnotationsTool.handle(
            paramsJSON: allOpenData, registry: h.registry)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let openList = try dec.decode(
            [ListAnnotationsTool.Item].self, from: openResult)
        XCTAssertEqual(openList.count, 1)
        XCTAssertEqual(openList[0].kind, "craft_note")

        // Filter for archived.
        let archivedData = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId,
                "statuses": ["archived"]
            ])
        let archivedResult = try await ListAnnotationsTool.handle(
            paramsJSON: archivedData, registry: h.registry)
        let archivedList = try dec.decode(
            [ListAnnotationsTool.Item].self, from: archivedResult)
        XCTAssertEqual(archivedList.count, 1)
        XCTAssertEqual(archivedList[0].kind, "comment")
        XCTAssertEqual(archivedList[0].status, "archived")

        await h.documentStore.close()
    }

    // MARK: - get_annotation

    func test_getAnnotation_returnsFullRecord() async throws {
        let h = try await makeHarness()

        let pid = try await h.doc.opLog()
            .first(where: { $0.kind == .bootstrap })!
            .changes.first!.paragraphId

        let id = try await h.doc.addAnnotation(
            kind: .comment, paragraphId: pid, body: "specific text")

        let data = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId,
                "annotation_id": id
            ])
        let resultData = try await GetAnnotationTool.handle(
            paramsJSON: data, registry: h.registry)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let result = try dec.decode(
            GetAnnotationTool.Result.self, from: resultData)
        XCTAssertEqual(result.id, id)
        XCTAssertEqual(result.body, "specific text")
        XCTAssertEqual(result.status, "open")
        XCTAssertFalse(result.history.isEmpty)  // at least the creation op

        await h.documentStore.close()
    }

    // MARK: - the writer's marks come back (M3 P3 Task 8)

    /// RAW JSON, not the tool's own `Codable` type: decoding through `Item`
    /// cannot tell an OMITTED key from an emitted `null`, and "untriaged" has
    /// to be distinguishable from "this tool does not report triage".
    private func rawArray(_ data: Data) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func rawObject(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func test_listAnnotations_reportsTriageAndTheReviewPassStamp() async throws {
        let h = try await makeHarness()
        let pid = try await h.doc.opLog()
            .first(where: { $0.kind == .bootstrap })!
            .changes.first!.paragraphId

        let stamped = try await h.doc.addAnnotation(
            kind: .comment, paragraphId: pid, body: "stamped",
            reviewPassId: "line")
        try await h.doc.triageAnnotation(id: stamped, mark: .do)

        let data = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId,
            ])
        let items = try rawArray(
            try await ListAnnotationsTool.handle(paramsJSON: data, registry: h.registry))
        let item = try XCTUnwrap(items.first { $0["id"] as? String == stamped })
        XCTAssertEqual(item["triage"] as? String, "do")
        XCTAssertEqual(item["review_pass_id"] as? String, "line")
        // **The wire census.** `Item.encode` is hand-written, so a field added
        // to the struct and forgotten in the encoder vanishes with nothing
        // red. This is the shape of an open, triaged, stamped comment — the
        // nil optionals below it use `encodeIfPresent` and are absent by
        // design (`suggested_text`, `user_response`, `resolved_at`, and
        // `lesson_heading`, which this note was not raised under).
        XCTAssertEqual(Set(item.keys), [
            "id", "kind", "paragraph_id", "body", "status", "created_at",
            "is_stale", "triage", "review_pass_id",
        ], "get the encoder and this list back in step before changing either")

        await h.documentStore.close()
    }

    /// An untriaged note written before passes existed. Both keys are emitted
    /// carrying JSON `null` — an unstamped note was written under no pass, which
    /// is a fact a reader has to be able to read off the wire.
    func test_listAnnotations_unstampedUntriagedNoteEmitsBothKeysAsNull() async throws {
        let h = try await makeHarness()
        let pid = try await h.doc.opLog()
            .first(where: { $0.kind == .bootstrap })!
            .changes.first!.paragraphId
        let legacy = try await h.doc.addAnnotation(
            kind: .comment, paragraphId: pid, body: "legacy")

        let data = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId,
            ])
        let items = try rawArray(
            try await ListAnnotationsTool.handle(paramsJSON: data, registry: h.registry))
        let item = try XCTUnwrap(items.first { $0["id"] as? String == legacy })
        XCTAssertTrue(item.keys.contains("triage"),
                      "triage must be emitted as null, not omitted")
        XCTAssertTrue(item["triage"] is NSNull)
        XCTAssertTrue(item.keys.contains("review_pass_id"),
                      "review_pass_id must be emitted as null, not omitted")
        XCTAssertTrue(item["review_pass_id"] is NSNull)

        await h.documentStore.close()
    }

    func test_getAnnotation_agreesWithTheListOnTriageAndPass() async throws {
        let h = try await makeHarness()
        let pid = try await h.doc.opLog()
            .first(where: { $0.kind == .bootstrap })!
            .changes.first!.paragraphId

        let stamped = try await h.doc.addAnnotation(
            kind: .query, paragraphId: pid, body: "q", reviewPassId: "copyedit")
        try await h.doc.triageAnnotation(id: stamped, mark: .discuss)
        let legacy = try await h.doc.addAnnotation(
            kind: .comment, paragraphId: pid, body: "legacy")

        func fetch(_ id: String) async throws -> [String: Any] {
            let data = try JSONSerialization.data(
                withJSONObject: [
                    "project_id": h.projectId,
                    "document_id": h.doc.docId,
                    "annotation_id": id,
                ])
            return try rawObject(
                try await GetAnnotationTool.handle(paramsJSON: data, registry: h.registry))
        }

        let marked = try await fetch(stamped)
        XCTAssertEqual(marked["triage"] as? String, "discuss")
        XCTAssertEqual(marked["review_pass_id"] as? String, "copyedit")
        // The census, as above — `Result.encode` is hand-written too. The
        // single-record sibling carries two keys the list has no field for:
        // `history`, and `prior_text`, which an anchored note takes from the
        // paragraph it was written against. The `encodeIfPresent` absentees
        // here are `suggested_text`, `user_response`, `resolved_at` and
        // `lesson_heading`.
        XCTAssertEqual(Set(marked.keys), [
            "id", "kind", "paragraph_id", "body", "prior_text", "status",
            "created_at", "is_stale", "triage", "review_pass_id", "history",
        ], "get the encoder and this list back in step before changing either")

        let bare = try await fetch(legacy)
        XCTAssertTrue(bare.keys.contains("triage"))
        XCTAssertTrue(bare["triage"] is NSNull)
        XCTAssertTrue(bare.keys.contains("review_pass_id"))
        XCTAssertTrue(bare["review_pass_id"] is NSNull)

        await h.documentStore.close()
    }

    /// The P2 staleness the survey caught: `stetted` shipped as a status and
    /// the tool's own description never learned about it.
    func test_bothDescriptions_nameTheStettedStatusAndTheTwoSemantics() {
        XCTAssertTrue(ListAnnotationsTool.description.contains("stetted"))
        XCTAssertTrue(ListAnnotationsTool.description.contains("review_pass_id"))
        for text in [ListAnnotationsTool.description, GetAnnotationTool.description] {
            XCTAssertTrue(text.contains("triage"),
                          "the description must say Claude never sets triage")
        }
    }


    // MARK: - The ledger heading (editorial letter P2 Task 2)

    /// **A read widened, not a new tool**: a note raised under a habit reports
    /// the heading it was raised under, so an outside reader can see what a
    /// letter question came out of. The pair is asserted together — the
    /// single-record sibling agreeing with the list is what keeps two answers
    /// about one note from existing.
    func test_bothToolsReportTheLedgerHeadingOfANoteRaisedUnderOne() async throws {
        let h = try await makeHarness()
        let pid = try await h.doc.opLog()
            .first(where: { $0.kind == .bootstrap })!
            .changes.first!.paragraphId

        let raised = try await h.doc.addAnnotation(
            kind: .query, paragraphId: pid, body: "Whose fear is this?",
            compilerLessonHeading: "filter words")

        let listData = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId,
            ])
        let items = try rawArray(
            try await ListAnnotationsTool.handle(paramsJSON: listData, registry: h.registry))
        let item = try XCTUnwrap(items.first { $0["id"] as? String == raised })
        XCTAssertEqual(item["lesson_heading"] as? String, "filter words",
                       "list_annotations dropped the heading the note carries")

        let getData = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId,
                "annotation_id": raised,
            ])
        let record = try rawObject(
            try await GetAnnotationTool.handle(paramsJSON: getData, registry: h.registry))
        XCTAssertEqual(record["lesson_heading"] as? String, "filter words",
                       "get_annotation and list_annotations disagree about one "
                       + "note \u{2014} get the two encoders back in step")

        await h.documentStore.close()
    }

    /// **A note raised under no habit carries no key.** Unlike `triage` and
    /// `review_pass_id`, whose absence means something a reader must not have
    /// to guess at, "no heading" is exactly what it looks like — so the wire
    /// every existing note goes out on is unchanged.
    func test_aNoteRaisedUnderNoHabitOmitsTheKeyInBothTools() async throws {
        let h = try await makeHarness()
        let pid = try await h.doc.opLog()
            .first(where: { $0.kind == .bootstrap })!
            .changes.first!.paragraphId
        let plain = try await h.doc.addAnnotation(
            kind: .comment, paragraphId: pid, body: "plain")

        let listData = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId,
            ])
        let items = try rawArray(
            try await ListAnnotationsTool.handle(paramsJSON: listData, registry: h.registry))
        let item = try XCTUnwrap(items.first { $0["id"] as? String == plain })
        XCTAssertFalse(item.keys.contains("lesson_heading"),
                       "a note with no heading emitted the key anyway: \(item.keys)")

        let getData = try JSONSerialization.data(
            withJSONObject: [
                "project_id": h.projectId,
                "document_id": h.doc.docId,
                "annotation_id": plain,
            ])
        let record = try rawObject(
            try await GetAnnotationTool.handle(paramsJSON: getData, registry: h.registry))
        XCTAssertFalse(record.keys.contains("lesson_heading"),
                       "get_annotation emitted a key the list omits")

        await h.documentStore.close()
    }

    /// The carry the handoff named: `list_annotations`' own description says
    /// what the new field is, and that `workshop` is the coach's lane — the
    /// one pass id `get_outline` never lists.
    func test_theListDescriptionNamesTheHeadingAndTheCoachsLane() {
        XCTAssertTrue(ListAnnotationsTool.description.contains("lesson_heading"))
        XCTAssertTrue(ListAnnotationsTool.description.contains("workshop"),
                      "a reader filtering by pass id must be told the coach's "
                      + "lane exists and is not in get_outline's list")
    }

    // MARK: - Maugham's own notes (told-not-silent plan 3, Task 6)

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    /// The project folder of Mac A in a two-Mac book whose paragraphs were all
    /// changed on both Macs and synced, registered with A's live document.
    private struct NotesHarness {
        let registry: ProjectRegistry
        let projectId: String
        let doc: Document
        let documentStore: DocumentStore
    }

    private func notesHarness(
        paragraphs: [String], suffixLength: Int = 0
    ) async throws -> NotesHarness {
        let rig = try await SyncRig.book(paragraphs.joined(separator: "\n\n"), prefix: "MNRead")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        let pad = String(repeating: "x", count: suffixLength)
        func edited(_ mac: SyncMac, _ tag: String) {
            var text = mac.doc.displayText
            for p in paragraphs { text = text.replacingOccurrences(of: p, with: "\(p) \(tag)\(pad)") }
            mac.doc.setFullText(text)
        }
        edited(a, "from A")
        edited(b, "from B")
        try await a.flush()
        try await b.flush()
        try await rig.settle()
        let pStore = try await ProjectStore.load(from: a.dir)
        let ds = try await DocumentStore.open(url: a.dir)
        pStore.documentStore = ds
        ds.projectStore = pStore   // the research tools' controls save through it
        ds.register(document: a.doc, for: "manuscript/c1.md")
        let reg = ProjectRegistry()
        reg.register(url: a.dir, store: pStore)
        return NotesHarness(
            registry: reg, projectId: ProjectIdentifier.id(for: a.dir), doc: a.doc, documentStore: ds)
    }

    private func listRaw(
        _ h: NotesHarness, _ extra: [String: Any] = [:]
    ) async throws -> [[String: Any]] {
        var args: [String: Any] = ["project_id": h.projectId, "document_id": h.doc.docId]
        args.merge(extra) { _, new in new }
        let data = try await ListAnnotationsTool.handle(
            paramsJSON: try JSONSerialization.data(withJSONObject: args), registry: h.registry)
        return try rawArray(data)
    }

    func test_aChapterWithNoNotesListsNoneAndStaysABareArray() async throws {
        let h = try await makeHarness()
        let pid = try await h.doc.opLog().first(where: { $0.kind == .bootstrap })!.changes.first!.paragraphId
        _ = try await h.doc.addAnnotation(kind: .comment, paragraphId: pid, body: "c")
        let data = try await ListAnnotationsTool.handle(
            paramsJSON: try JSONSerialization.data(withJSONObject: [
                "project_id": h.projectId, "document_id": h.doc.docId]),
            registry: h.registry)
        let rows = try rawArray(data)
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0]["source"], "an ordinary annotation gains no field")
        await h.documentStore.close()
    }

    func test_anOpenNoteEndsTheListWithBothTextsAndASettledOneCarriesAnsweredAt() async throws {
        let h = try await notesHarness(paragraphs: ["Alpha."])
        let note = try XCTUnwrap(h.doc.maughamNotes().first)
        let pid = h.doc.sequence[0]
        _ = try await h.doc.addAnnotation(kind: .comment, paragraphId: pid, body: "ordinary")

        let rows = try await listRaw(h)
        XCTAssertEqual(rows.count, 2)
        XCTAssertNil(rows[0]["source"], "annotations first")
        let n = rows[1]
        XCTAssertEqual(n["source"] as? String, "maugham")
        XCTAssertEqual(n["kind"] as? String, "replaced_version")
        XCTAssertEqual(n["id"] as? String, note.id)
        XCTAssertEqual(n["paragraph_id"] as? String, note.paragraphId)
        XCTAssertEqual(n["status"] as? String, "open")
        XCTAssertEqual(n["standing_text"] as? String, note.standingText)
        XCTAssertEqual(n["can_use_the_other"] as? Bool, true, "the page still shows standing_text")
        XCTAssertEqual(n["replaced_text"] as? String, note.replacedText)
        XCTAssertNotNil(n["created_at"] as? String)
        XCTAssertTrue(n["answered_at"] is NSNull, "no answer yet: null, not absent")

        // The default status is open; a closed-style status selects settled notes.
        try await h.doc.keepThis(noteId: note.id, undoManager: nil)
        let afterKeep = try await listRaw(h)
        XCTAssertFalse(afterKeep.contains { $0["source"] as? String == "maugham" })
        let settled = try await listRaw(h, ["statuses": ["stetted"]])
            .first { $0["source"] as? String == "maugham" }
        XCTAssertEqual(settled?["status"] as? String, "settled")
        XCTAssertNotNil(settled?["answered_at"] as? String)

        // Kind filters: ordinary kinds exclude notes; replaced_version selects only them.
        let both: [String: Any] = ["statuses": ["open", "stetted"]]
        let ordinaryOnly = try await listRaw(h, both.merging(["kinds": ["comment"]]) { $1 })
        XCTAssertEqual(ordinaryOnly.count, 1)
        let onlyNotes = try await listRaw(h, both.merging(["kinds": ["replaced_version"]]) { $1 })
        XCTAssertEqual(onlyNotes.map { $0["source"] as? String }, ["maugham"])
        await h.documentStore.close()
    }

    func test_getAnnotationReturnsANoteWithItsAnswerHistoryAndAnUnknownMnIdIsNotFound() async throws {
        let h = try await notesHarness(paragraphs: ["Alpha."])
        let note = try XCTUnwrap(h.doc.maughamNotes().first)
        func get(_ id: String) async throws -> [String: Any] {
            try rawObject(try await GetAnnotationTool.handle(
                paramsJSON: try JSONSerialization.data(withJSONObject: [
                    "project_id": h.projectId, "document_id": h.doc.docId, "annotation_id": id]),
                registry: h.registry))
        }
        var got = try await get(note.id)
        XCTAssertEqual(got["source"] as? String, "maugham")
        XCTAssertEqual(got["standing_text"] as? String, note.standingText)
        XCTAssertEqual(got["can_use_the_other"] as? Bool, note.canUseTheOther)
        XCTAssertEqual(got["replaced_text"] as? String, note.replacedText)
        XCTAssertEqual((got["history"] as? [Any])?.count, 0)

        try await h.doc.keepThis(noteId: note.id, undoManager: nil)
        try await h.doc.reopenMaughamNote(noteId: note.id, undoManager: nil)
        try await h.doc.keepThis(noteId: note.id, undoManager: nil)
        got = try await get(note.id)
        let kinds = (got["history"] as? [[String: Any]])?.compactMap { $0["kind"] as? String }
        XCTAssertEqual(kinds, ["annotation_stet", "annotation_reopen", "annotation_stet"])
        XCTAssertEqual(got["status"] as? String, "settled")

        do {
            _ = try await get("mn-" + String(repeating: "0", count: 26))
            XCTFail("an unknown note id must be not-found")
        } catch let error as MCPError {
            guard case .invalidArgument(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.hasPrefix("annotation_id not found"), message)
        }
        await h.documentStore.close()
    }

    /// Final re-review: a note whose paragraph has changed since says so on
    /// the wire, because its `standing_text` is then not what the page shows;
    /// and the descriptions say what `standing_text` is.
    func test_aNoteWhoseParagraphChangedSinceSaysSoOnTheWire() throws {
        let note = MaughamNote(
            id: "mn-0123456789abcdef0123456789", kind: .replacedVersion, paragraphId: "ab12",
            replacedText: "The old line.", standingText: "The new line.", replacedBy: "op-1",
            createdAt: Date(timeIntervalSince1970: 0), status: .open, answeredAt: nil,
            canUseTheOther: false)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let row = try rawObject(try encoder.encode(MaughamNoteWire(note)))
        XCTAssertEqual(row["can_use_the_other"] as? Bool, false)
        XCTAssertEqual(row["standing_text"] as? String, "The new line.")
        for description in [ListAnnotationsTool.description, GetAnnotationTool.description] {
            XCTAssertTrue(description.contains("can_use_the_other"), description)
            XCTAssertFalse(description.contains("`standing_text` (the version on the page)"), description)
        }
    }

    /// Whole-branch review m1: Claude usually reads a chapter that is not
    /// open, through the transient load as the assistant. The list and each
    /// note's `get_annotation` answer what the open document answers (the
    /// same notes, statuses and history), and the read appends no line to
    /// the op log.
    func test_aChapterThatIsNotOpenReadsTheSameNotesAndWritesNothing() async throws {
        let h = try await notesHarness(paragraphs: ["Alpha.", "Beta."])
        let notes = h.doc.maughamNotes()
        XCTAssertEqual(notes.count, 2, "premise: two notes")
        try await h.doc.keepThis(noteId: notes[0].id, undoManager: nil)
        func read(_ via: NotesHarness) async throws -> (list: NSArray, gets: NSArray) {
            let list = try await listRaw(via, ["statuses": ["open", "stetted"]])
                .filter { $0["source"] as? String == "maugham" }
            var gets: [[String: Any]] = []
            for note in notes {
                gets.append(try rawObject(try await GetAnnotationTool.handle(
                    paramsJSON: try JSONSerialization.data(withJSONObject: [
                        "project_id": via.projectId, "document_id": via.doc.docId, "annotation_id": note.id]),
                    registry: via.registry)))
            }
            return (list as NSArray, gets as NSArray)
        }
        let open = try await read(h)
        XCTAssertEqual(open.list.compactMap { ($0 as? [String: Any])?["status"] as? String }.sorted(),
                       ["open", "settled"], "premise: one of each")

        // The same project with no document open in it.
        let dir = try XCTUnwrap(rig?.macs[0].dir)
        let pStore = try await ProjectStore.load(from: dir)
        let ds = try await DocumentStore.open(url: dir)
        pStore.documentStore = ds
        ds.projectStore = pStore
        let reg = ProjectRegistry()
        reg.register(url: dir, store: pStore)
        let closed = NotesHarness(registry: reg, projectId: h.projectId, doc: h.doc, documentStore: ds)
        XCTAssertNil(ds.document(forDocId: h.doc.docId), "premise: the transient load's arm")
        func opsBytes() throws -> [String: Data] {
            let ops = dir.appendingPathComponent(".maugham/ops")
            var out: [String: Data] = [:]
            for sub in try FileManager.default.subpathsOfDirectory(atPath: ops.path) {
                let url = ops.appendingPathComponent(sub)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                    out[sub] = try Data(contentsOf: url)
                }
            }
            return out
        }
        let before = try opsBytes()
        let unopened = try await read(closed)
        XCTAssertEqual(unopened.list, open.list, "the list: the same notes and statuses")
        XCTAssertEqual(unopened.gets, open.gets, "each note: the same answer and history")
        XCTAssertEqual(try opsBytes(), before, "the read appended no line")
        await ds.close()
        await h.documentStore.close()
    }

    /// Review Focus 4: no tool takes a note's id and writes. Each write tool
    /// that names a record by an id is given a real note's `mn-` id where it
    /// would take an annotation, research or paragraph id: each refuses with
    /// its own unknown-id answer, and the document's op log has the same lines
    /// afterwards. Whole-branch review I3: a row passes only on that answer
    /// (`refusal`), and the same call with a real id succeeds (the control),
    /// so no row can pass on a validation error thrown before the id is
    /// looked up. (`link_research` is not here: it files a link row for any
    /// research id, a note's or a made-up one, and writes no op-log line and
    /// no annotation.)
    func test_noWriteToolActsOnANoteId() async throws {
        let h = try await notesHarness(paragraphs: ["Alpha."])
        let mn = try XCTUnwrap(h.doc.maughamNotes().first).id
        let pid = h.projectId, did = h.doc.docId
        let reg = h.registry
        let paragraph = h.doc.sequence[0]
        // The controls' real targets, made through their own tools.
        func json(_ args: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: args) }
        let noteData = try await AddNoteTool.handle(
            paramsJSON: try json(["project_id": pid, "title": "N", "body": "b"]), registry: reg)
        let researchNote = try XCTUnwrap(try rawObject(noteData)["id"] as? String)
        let tableData = try await CreateResearchTableTool.handle(
            paramsJSON: try json(["project_id": pid, "title": "T", "cells": [["a1": "A1", "value": "x"]]]),
            registry: reg)
        let table = try XCTUnwrap(try rawObject(tableData)["item_id"] as? String)

        struct Row {
            let name: String
            let args: (String) -> [String: Any]
            let real: String
            let call: (Data) async throws -> Data
            /// The tool's own unknown-id answer, for `mn`.
            let refusal: (String) -> Bool
        }
        func names(_ id: String) -> (String) -> Bool { { $0.contains(id) } }
        let rows: [Row] = [
            Row(name: "update_note", args: { ["project_id": pid, "research_id": $0, "body": "x"] },
                real: researchNote, call: { try await UpdateNoteTool.handle(paramsJSON: $0, registry: reg) },
                refusal: names(mn)),
            Row(name: "update_research_citation",
                args: { ["project_id": pid, "research_id": $0, "citation": ["key": "k"]] },
                real: researchNote,
                call: { try await UpdateResearchCitationTool.handle(paramsJSON: $0, registry: reg) },
                refusal: names(mn)),
            Row(name: "write_research_cells",
                args: { ["project_id": pid, "item_id": $0, "cells": [["a1": "B1", "value": "y"]]] },
                real: table, call: { try await WriteResearchCellsTool.handle(paramsJSON: $0, registry: reg) },
                refusal: names(mn)),
            Row(name: "add_comment",
                args: { ["project_id": pid, "document_id": did, "paragraph_id": $0, "body": "x"] },
                real: paragraph, call: { try await AddCommentTool.handle(paramsJSON: $0, registry: reg) },
                refusal: names(mn)),
            Row(name: "add_suggested_change",
                args: { ["project_id": pid, "document_id": did, "paragraph_id": $0, "body": "x",
                         "suggested_text": "y"] },
                real: paragraph, call: { try await AddSuggestedChangeTool.handle(paramsJSON: $0, registry: reg) },
                refusal: names(mn)),
            Row(name: "add_query",
                args: { ["project_id": pid, "document_id": did, "paragraph_id": $0, "body": "x"] },
                real: paragraph, call: { try await AddQueryTool.handle(paramsJSON: $0, registry: reg) },
                refusal: names(mn)),
            Row(name: "add_craft_note", args: { ["project_id": pid, "document_id": $0, "body": "x"] },
                real: did, call: { try await AddCraftNoteTool.handle(paramsJSON: $0, registry: reg) },
                refusal: names(mn)),
            Row(name: "write_translation",
                args: { ["project_id": pid, "document_id": did, "language": "es",
                         "entries": [["paragraph_id": $0, "text": "Alfa."]]] },
                real: paragraph, call: { try await WriteTranslationTool.handle(paramsJSON: $0, registry: reg) },
                refusal: names(mn)),
        ]
        let before = try await h.doc.opLog()
        for row in rows {
            do {
                _ = try await row.call(try json(row.args(mn)))
                XCTFail("\(row.name) accepted a note's id")
            } catch {
                let said = String(describing: error)
                XCTAssertTrue(row.refusal(said), "\(row.name) refused for another reason: \(said)")
            }
            let after = try await h.doc.opLog()
            XCTAssertEqual(after.count, before.count, "\(row.name) wrote a line")
        }
        XCTAssertEqual(h.doc.maughamNotes().map(\.id), [mn], "the note is untouched")

        // The controls: the same calls with real ids succeed.
        for row in rows {
            do {
                _ = try await row.call(try json(row.args(row.real)))
            } catch {
                XCTFail("\(row.name) refused a real id, so its row proves nothing: \(error)")
            }
        }

        // A known allowance: a translation DELETE is exempt from the unknown-id
        // check (so an orphan can be purged; TranslationTools), and for an
        // `mn-` id, in a language the chapter already has (the control above
        // wrote one), it files a tombstone in the translation layer. Harmless:
        // it writes no manuscript line and nothing a note's reader sees.
        let beforeDelete = try await h.doc.opLog()
        _ = try await WriteTranslationTool.handle(paramsJSON: try json([
            "project_id": pid, "document_id": did, "language": "es",
            "entries": [["paragraph_id": mn, "delete": true]]]), registry: reg)
        let translations = try XCTUnwrap(rig?.macs[0].dir).appendingPathComponent(".maugham/translations")
        let tombstone = try FileManager.default.subpathsOfDirectory(atPath: translations.path)
            .map { translations.appendingPathComponent($0) }
            .filter { (try? String(contentsOf: $0, encoding: .utf8))?.contains(mn) == true }
        XCTAssertFalse(tombstone.isEmpty, "premise: the allowance is real, a record naming the note's id")
        let afterDelete = try await h.doc.opLog()
        XCTAssertEqual(afterDelete, beforeDelete, "a translation delete writes no manuscript line")
        XCTAssertEqual(h.doc.maughamNotes().map(\.id), [mn], "nor touches the note")
        await h.documentStore.close()
    }

    /// Review Focus 5: 400 notes. Paragraphs this long make the whole listing
    /// pass the budget, which says so with the existing `payload_too_large`
    /// error and its hint; a paragraph filter narrows it to a complete answer.
    func test_fourHundredNotesGoThroughTheOneBudget() async throws {
        let paragraphs = (0..<400).map { "Paragraph \(String(format: "%04d", $0)) has its own words." }
        let h = try await notesHarness(paragraphs: paragraphs, suffixLength: 1500)
        XCTAssertEqual(h.doc.maughamNotes().count, 400, "premise: 400 notes")
        do {
            _ = try await listRaw(h)
            XCTFail("expected payload_too_large")
        } catch let error as MCPError {
            guard case .toolError(let payload) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(payload.error, "payload_too_large")
            XCTAssertTrue(payload.hint?.contains("paragraph_id") ?? false)
        }
        let one = try XCTUnwrap(h.doc.maughamNotes().first)
        let rows = try await listRaw(h, ["paragraph_id": one.paragraphId])
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, [one.id])
        await h.documentStore.close()
    }
}
