import XCTest
@testable import MaughamCore
@testable import MaughamPhone

/// Every file already local, as the other phone suites' private copies are.
private struct AlwaysLocalDownloader: UbiquitousDownloader {
    func fileSize(at url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) }
    }

    func download(at url: URL) -> AsyncThrowingStream<Double, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(1.0)
            continuation.finish()
        }
    }
}

/// Told-not-silent plan 3, Task 2: the phone works out Maugham's notes (the
/// notes the app derives itself when one paragraph was changed on two devices)
/// beside the annotations it already loads — from the same judged read, with
/// the one derived state, through Core's `MaughamNotes.derive` (tripwire 19).
@MainActor
final class PhoneMaughamNotesTests: XCTestCase {
    private let docId = PhoneNarrowedBook.docId

    // MARK: - Builders (the told collision, by hand, as Core's own tests build it)

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String?, String)] = [], seq: [String]? = nil,
        created: [String]? = nil, provenance: Op.Provenance? = nil
    ) -> Op {
        Op(opId: u(n), docId: docId, at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, provenance: provenance,
           orderRule: kind == .typingBurst || kind == .bootstrap ? Op.toldOrderRule : nil,
           created: created)
    }

    private func collision(device a: String = "mac-a", _ b: String = "mac-b") -> [Op] {
        [line(1, .bootstrap, device: a, changes: [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
         line(2, device: a, changes: [("pppp", "One.", "One A.")]),
         line(3, device: b, changes: [("pppp", "One.", "One B.")])]
    }

    private var theNoteId: String {
        MaughamNotes.id(docId: docId, paragraphId: "pppp", replaced: u(2), replacedBy: u(3))
    }

    private func answer(_ n: Int, _ kind: OpKind, device: String = "mac-a") -> Op {
        line(n, kind, device: device,
             provenance: Op.Provenance(sessionId: "s", sourceAnnotationId: theNoteId))
    }

    private func judged(_ ops: [Op]) -> AnnotationLoading.JudgedOps {
        AnnotationLoading.JudgedOps(ops: ops, amendments: .honourEverything)
    }

    // MARK: - Derive

    func test_aToldCollisionYieldsOneOpenNoteWithBothTexts() throws {
        let read = AnnotationLoading.read(judged(collision()), docId: docId)
        let note = try XCTUnwrap(read.notes.first)
        XCTAssertEqual(read.notes.count, 1)
        XCTAssertEqual(note.id, theNoteId)
        XCTAssertEqual(note.status, .open)
        XCTAssertEqual(note.replacedText, "One A.")
        XCTAssertEqual(note.standingText, "One B.")
        XCTAssertTrue(read.annotations.isEmpty, "a note is no annotation")
    }

    func test_aStetNamingItSettlesIt() throws {
        let read = AnnotationLoading.read(
            judged(collision() + [answer(4, .annotationStet)]), docId: docId)
        XCTAssertEqual(try XCTUnwrap(read.notes.first).status, .settled)
    }

    func test_aBookWithNoCollisionHasNoNotes() {
        let read = AnnotationLoading.read(judged(Array(collision().prefix(2))), docId: docId)
        XCTAssertTrue(read.notes.isEmpty)
    }

    // MARK: - Grouping

    private func loadedNote(_ ops: [Op], title: String = "C1") throws -> LoadedMaughamNote {
        LoadedMaughamNote(
            note: try XCTUnwrap(AnnotationLoading.read(judged(ops), docId: docId).notes.first),
            docId: docId, chapterTitle: title)
    }

    private func structure() -> [StructureItem] {
        [StructureItem(id: docId, title: "C1", type: .document, path: "manuscript/c1.md")]
    }

    func test_groupingSortsOpenAndSettledNotesIntoTheirChapter() throws {
        let open = try loadedNote(collision())
        let settled = try loadedNote(collision() + [answer(4, .annotationStet)])
        let chapters = AnnotationLoading.groupByChapter(
            [], notes: [open], structure: structure(), research: [], figures: [])
        XCTAssertEqual(chapters.map(\.docId), [docId])
        XCTAssertEqual(chapters.first?.maughamOpen.map(\.note.id), [theNoteId])
        XCTAssertEqual(chapters.first?.maughamSettled.count, 0)
        let after = AnnotationLoading.groupByChapter(
            [], notes: [settled], structure: structure(), research: [], figures: [])
        XCTAssertEqual(after.first?.maughamOpen.count, 0)
        XCTAssertEqual(after.first?.maughamSettled.map(\.note.id), [theNoteId])
    }

    func test_aChapterWithOnlyAnOpenNoteIsCountedAndVisibleInOpen() throws {
        let chapters = AnnotationLoading.groupByChapter(
            [], notes: [try loadedNote(collision())],
            structure: structure(), research: [], figures: [])
        XCTAssertEqual(chapters.first?.openCount, 1)
        let project = ProjectAnnotations(
            id: "p1", projectName: "Novel", projectURL: URL(fileURLWithPath: "/tmp/p1"),
            chapters: chapters)
        XCTAssertEqual(project.openCount, 1, "the project's open count includes the note")
        XCTAssertEqual(AnnotationLoading.visibleProjects([project], mode: .open).count, 1)
    }

    func test_aSettledNoteCountsAsResolvedAndShowsInAll() throws {
        let chapters = AnnotationLoading.groupByChapter(
            [], notes: [try loadedNote(collision() + [answer(4, .annotationStet)])],
            structure: structure(), research: [], figures: [])
        XCTAssertEqual(chapters.first?.openCount, 0)
        XCTAssertEqual(chapters.first?.resolvedCount, 1)
        let project = ProjectAnnotations(
            id: "p1", projectName: "Novel", projectURL: URL(fileURLWithPath: "/tmp/p1"),
            chapters: chapters)
        XCTAssertTrue(AnnotationLoading.visibleProjects([project], mode: .open).isEmpty)
        XCTAssertEqual(AnnotationLoading.visibleProjects([project], mode: .all).count, 1)
    }

    // MARK: - Through the store, off a real book

    /// A project with no annotation at all and one open note is listed, with
    /// the chapter's title on the note.
    func test_aProjectWithNoAnnotationsAndOneOpenNoteIsListed() async throws {
        let book = try PhoneNarrowedBook()
        defer { book.remove() }
        try book.writeRegister()
        try book.writeFile(by: book.root.author, ops: [
            book.typing("01B000000000000000000000A1", .bootstrap, by: book.root.author, at: 1,
                        [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
            book.typing("01B000000000000000000000A2", .typingBurst, by: book.root.author, at: 2,
                        [("pppp", "One.", "One A.")]),
        ])
        try book.writeFile(by: book.denverPhone, ops: [
            book.typing("01B000000000000000000000A3", .typingBurst, by: book.denverPhone, at: 3,
                        [("pppp", "One.", "One B.")]),
        ])

        let downloads = DownloadCoordinator(downloader: AlwaysLocalDownloader())
        let browser = ProjectsBrowser(downloads: downloads)
        await browser.refresh(root: book.projectURL.deletingLastPathComponent())
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "maugham-notes-\(UUID().uuidString)"))
        let store = AnnotationsStore(
            projectsBrowser: browser, downloads: downloads,
            recents: RecentsTracker(defaults: defaults))
        await store.reload()

        let project = try XCTUnwrap(store.projects.first {
            $0.projectURL.standardizedFileURL == book.projectURL.standardizedFileURL })
        XCTAssertEqual(project.openCount, 1)
        let note = try XCTUnwrap(project.chapters.first?.maughamOpen.first)
        XCTAssertEqual(note.chapterTitle, "C1")
        XCTAssertEqual(note.docId, PhoneNarrowedBook.docId)
        XCTAssertEqual(note.note.replacedText, "One A.")
        XCTAssertEqual(note.note.standingText, "One B.")
        XCTAssertTrue(project.chapters.first?.open.isEmpty ?? false)
    }

    // MARK: - The judgement reaches the notes

    /// **The amendments `loadJudged` returns are the ones the notes are read
    /// under.** A reviewer's reopen of a settled note is not an author's
    /// say-so (`honoursAsDisposition`), so the note stays settled, as on the
    /// Mac; under `.honourEverything` it would reopen.
    func test_aReviewersReopenIsSetAsideSoTheNoteStaysSettled() async throws {
        let book = try PhoneNarrowedBook()
        defer { book.remove() }
        try book.writeRegister()
        try book.narrow()
        let rootDevice = book.root.author.deviceId
        let mn = MaughamNotes.id(docId: docId, paragraphId: "pppp",
                                 replaced: "01B000000000000000000000A2",
                                 replacedBy: "01B000000000000000000000A3")
        func answer(_ id: String, _ kind: OpKind, at: TimeInterval, by: String) -> Op {
            Op(opId: id, docId: docId, at: Date(timeIntervalSince1970: at), device: by,
               session: "s", kind: kind, changes: [],
               provenance: .init(sessionId: "s", sourceAnnotationId: mn))
        }
        try book.writeFile(by: book.root.author, ops: [
            book.typing("01B000000000000000000000A1", .bootstrap, by: book.root.author, at: 1,
                        [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
            book.typing("01B000000000000000000000A2", .typingBurst, by: book.root.author, at: 2,
                        [("pppp", "One.", "One A.")]),
            answer("01B000000000000000000000A4", .annotationStet, at: 4, by: rootDevice),
        ])
        try book.writeFile(by: book.denverPhone, ops: [
            book.typing("01B000000000000000000000A3", .typingBurst, by: book.denverPhone, at: 3,
                        [("pppp", "One.", "One B.")]),
        ])
        try book.writeFile(by: book.samMac, ops: [
            answer("01B000000000000000000000A5", .annotationReopen, at: 5,
                   by: book.samMac.deviceId),
        ])

        let judged = try await book.phoneRead(as: book.samPhone)
        let read = AnnotationLoading.read(judged, docId: docId)
        XCTAssertEqual(read.notes.map(\.id), [mn])
        XCTAssertEqual(read.notes.first?.status, .settled,
                       "the reviewer's reopen is set aside by the amendments")
        let unjudged = MaughamNotes.derive(
            ops: judged.ops, state: Deriver.deriveWithSequenceFallback(ops: judged.ops),
            docId: docId, amendments: .honourEverything)
        XCTAssertEqual(unjudged.first?.status, .open, "control: unjudged, it would reopen")
    }

    // MARK: - The assistant's answer is set aside before the notes see it

    /// A rooted book with a told collision, then a stet naming the note
    /// signed by `signer` (nil: nobody answers). The register lists the
    /// root's assistant key, so a line sealed by it is the assistant's.
    private func rootedBook(stetSignedBy signer: (PhoneNarrowedBook) -> DeviceIdentity?)
        async throws -> [MaughamNote]
    {
        let book = try PhoneNarrowedBook()
        defer { book.remove() }
        try book.writeRegister()
        try RegistryWriter.write(
            DeviceRecord(
                device: book.root.author.fingerprint, name: "Denver’s MacBook", kind: .mac,
                actors: [DeviceActor.author.rawValue: book.root.author.fingerprint,
                         DeviceActor.assistant.rawValue: book.root.assistant.fingerprint],
                madeAt: Date(timeIntervalSince1970: 1)),
            signedBy: book.root.author, in: book.projectURL)
        let mn = MaughamNotes.id(docId: docId, paragraphId: "pppp",
                                 replaced: "01B000000000000000000000A2",
                                 replacedBy: "01B000000000000000000000A3")
        try book.writeFile(by: book.root.author, ops: [
            book.typing("01B000000000000000000000A1", .bootstrap, by: book.root.author, at: 1,
                        [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
            book.typing("01B000000000000000000000A2", .typingBurst, by: book.root.author, at: 2,
                        [("pppp", "One.", "One A.")]),
        ])
        var phoneLines = [
            book.typing("01B000000000000000000000A3", .typingBurst, by: book.denverPhone, at: 3,
                        [("pppp", "One.", "One B.")]),
        ]
        if let who = signer(book) {
            let stet = Op(
                opId: "01B000000000000000000000A4", docId: docId,
                at: Date(timeIntervalSince1970: 4), device: who.deviceId, session: "s",
                kind: .annotationStet, changes: [],
                provenance: .init(sessionId: "s", sourceAnnotationId: mn))
            if who.fingerprint == book.denverPhone.fingerprint {
                phoneLines.append(stet)
            } else {
                try book.writeFile(by: who, ops: [stet])
            }
        }
        try book.writeFile(by: book.denverPhone, ops: phoneLines)
        let judged = try await book.phoneRead(as: book.denverPhone)
        let notes = AnnotationLoading.read(judged, docId: docId).notes
        XCTAssertEqual(notes.map(\.id), [mn])
        return notes
    }

    /// **A stet the assistant's key signs is set aside in a rooted book** —
    /// by the permit partition, before the ops reach `read` — so the note
    /// stays open on the phone as on the Mac. Control: the same stet signed
    /// by the author settles it.
    func test_anAssistantSignedStetLeavesTheNoteOpen() async throws {
        let setAside = try await rootedBook { $0.root.assistant }
        XCTAssertEqual(setAside.first?.status, .open)
        let kept = try await rootedBook { $0.denverPhone }
        XCTAssertEqual(kept.first?.status, .settled, "control: an author's stet settles it")
    }
}
