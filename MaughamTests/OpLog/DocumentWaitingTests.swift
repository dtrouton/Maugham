import XCTest
@testable import Maugham
@testable import MaughamCore

/// **The load seam** (signed op log P3a Task 8, spec §4.6, and the controller's
/// ruling on Task 5's census).
///
/// Two halves, and they are separate claims.
///
/// **Attribution.** Five things the load path or a derivation emits on its own
/// account — `Bootstrap`'s opening op, the two pending-recovery folds, the task
/// anchors spliced back into the paragraphs, and a `taskCreate` beside each —
/// used to be signed by whichever actor opened the document. Through MCP that
/// is `assistant`, and every one of those kinds is one the permission table
/// refuses to the assistant: the permit partition would set them aside on the
/// next read, and a document whose `bootstrap` leaves the book derives EMPTY.
/// They are the writer's own words arriving through whichever door was first,
/// so they are the AUTHOR's.
///
/// **Permission.** Where this device's own hand may not write the piece at all
/// — a reviewer's Mac, or an author of some pieces standing in somebody else's
/// — nothing is emitted: no bootstrap (the load waits instead), no pending
/// fold (the file is left byte-for-byte where it is), no anchor mint and no
/// `taskCreate`.
@MainActor
final class DocumentWaitingTests: XCTestCase {

    private var projectURL: URL!
    private var identities: LocalIdentities!
    private var cacheURL: URL!

    override func setUp() async throws {
        projectURL = TestTemp.root
            .appendingPathComponent("docwait-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent("manuscript"),
            withIntermediateDirectories: true)
        cacheURL = TestTemp.root
            .appendingPathComponent("docwait-cache-\(UUID().uuidString).json")
        identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: projectURL.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: cacheURL, identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: projectURL.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
    }

    override func tearDown() async throws {
        // Process-wide seams: a leak silently changes what every later test's
        // load can vouch for (and where it looks for a registry).
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        try? FileManager.default.removeItem(at: projectURL)
        try? FileManager.default.removeItem(at: cacheURL)
    }

    // MARK: - Fixture

    private static let docId = "doc-wait-test"
    private static let otherDocId = "doc-wait-other"
    private static let docPath = "manuscript/c1.md"
    private static let otherPath = "manuscript/c2.md"

    @discardableResult
    private func makeProject(
        body: String = "First paragraph.\n\nSecond paragraph.\n"
    ) throws -> URL {
        let docURL = projectURL.appendingPathComponent(Self.docPath)
        try body.write(to: docURL, atomically: true, encoding: .utf8)
        try "Another piece.\n".write(
            to: projectURL.appendingPathComponent(Self.otherPath),
            atomically: true, encoding: .utf8)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A",
            created: Date(), modified: Date(),
            structure: [
                StructureItem(
                    id: Self.docId, title: "C1", type: .document, path: Self.docPath),
                StructureItem(
                    id: Self.otherDocId, title: "C2", type: .document,
                    path: Self.otherPath),
            ],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(
            to: projectURL.appendingPathComponent(ProjectManifest.fileName))
        return docURL
    }

    private func fileURL(for identity: DeviceIdentity, docId: String = docId) -> URL {
        try! OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: identity.slug, in: projectURL)
    }

    private func lines(of identity: DeviceIdentity, docId: String = docId) throws -> [Data] {
        try Data(contentsOf: fileURL(for: identity, docId: docId))
            .split(separator: UInt8(0x0A), omittingEmptySubsequences: true)
            .map { Data($0) }
    }

    private func ops(of identity: DeviceIdentity, docId: String = docId) throws -> [Op] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        return try lines(of: identity, docId: docId).compactMap { line in
            OpLogChain.isSealLine(line) ? nil : try? dec.decode(Op.self, from: line)
        }
    }

    private func opsIfAny(of identity: DeviceIdentity) -> [Op] {
        (try? ops(of: identity)) ?? []
    }

    // MARK: - Registry fixture: this device, admitted by a foreign root

    /// A second Mac's key, standing as the book's root. It must not be one of
    /// this device's keys: `TrustTable.resolve` skips events whose subject is a
    /// root, because a book must not end up with no author.
    private func makeRoot() throws -> DeviceIdentity {
        let root = DeviceIdentity.softwareForTesting()
        try RegistryWriter.write(
            DeviceRecord(
                device: root.fingerprint, name: "The other Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: root.fingerprint],
                madeAt: Date(timeIntervalSince1970: 1_000)),
            signedBy: root, in: projectURL)
        try RegistryWriter.write(
            PersonRecord(
                person: root.fingerprint, label: "Sam", ownName: "The other Mac",
                role: Permit.authorRole,
                admittedAt: Date(timeIntervalSince1970: 1_000),
                admittedBy: root.fingerprint),
            signedBy: root, in: projectURL)
        // This device declares itself, and the root admits it.
        try RegistryWriter.write(
            DeviceRecord(
                device: identities.author.fingerprint, name: "This Mac", kind: .mac,
                actors: Dictionary(uniqueKeysWithValues: DeviceActor.allCases.map {
                    ($0.rawValue, identities[$0].fingerprint)
                }),
                madeAt: Date(timeIntervalSince1970: 2_000)),
            signedBy: identities.author, in: projectURL)
        try RegistryWriter.write(
            PersonRecord(
                person: identities.author.fingerprint, label: "Denver",
                ownName: "This Mac", role: Permit.authorRole,
                admittedAt: Date(timeIntervalSince1970: 2_000),
                admittedBy: root.fingerprint),
            signedBy: root, in: projectURL)
        return root
    }

    /// Narrow this device's permit with a signed event from the root.
    private func narrow(
        by root: DeviceIdentity, role: String, scope: String, pieces: [String] = [],
        mark: [String: PermitMark.StreamMark] = [:]
    ) throws {
        try RegistryWriter.write(
            PermitEvent(
                event: PermitEvent.mintID(subject: identities.author.fingerprint),
                kind: role == Permit.reviewerRole ? .roleChanged : .scopeChanged,
                subject: identities.author.fingerprint,
                role: role, scope: scope, pieces: pieces, mark: mark,
                at: Date(timeIntervalSince1970: 3_000), by: root.fingerprint),
            signedBy: root, in: projectURL)
    }

    /// **Where this Mac's own streams had got to** — what
    /// `RegistryAdmission.changePermit` will compute when it writes a real
    /// event (P3a Task 7), through the production door.
    ///
    /// A narrowing event with no mark says *nothing had been applied when this
    /// changed*, and P3a Task 5's partition then refuses everything this device
    /// wrote before it. That is the correct reading of an empty mark and the
    /// wrong fixture for a test about what happens AFTERWARDS.
    private func appliedSoFar() throws -> [String: PermitMark.StreamMark] {
        try OpLogStore.appliedPositions(
            ofDeviceIds: Set(identities.all.map(\.deviceId)),
            in: projectURL,
            trust: try TrustResolution.resolve(
                projectURL: projectURL, identities: identities)).streams
    }

    // MARK: - (1) Attribution

    /// **The census's path A, fixed.** An MCP transient load of an unanchored
    /// manuscript bootstraps — `BootstrapWiringTests` pins that it must — and
    /// the op is the AUTHOR's: in the author's file, sealed by the author's
    /// key, with not one manuscript-text op in the assistant's.
    func test_anAssistantLoadBootstrapsIntoTheAuthorsFile() async throws {
        let docURL = try makeProject()

        let doc = try await Document.load(
            url: docURL, actor: .assistant, session: "mcp-1", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        await doc.close()

        let authored = try ops(of: identities.author)
        let bootstraps = authored.filter { $0.kind == .bootstrap }
        XCTAssertEqual(bootstraps.count, 1, "one bootstrap, in the author's own file")
        XCTAssertEqual(
            bootstraps[0].device, identities.author.deviceId,
            "the load's own emission is the writer's hand, not the door it came through")

        for op in opsIfAny(of: identities.assistant) {
            XCTAssertNotEqual(
                Permit.group(of: op.kind), .manuscriptText,
                "the assistant may never sign manuscript text: \(op.kind)")
        }

        // Sealed by the author's key — the chained append derives both the file
        // and the signer from `op.device`, so the seal follows the attribution.
        let seal = try XCTUnwrap(
            OpLogChain.Seal.parse(try XCTUnwrap(lines(of: identities.author).last)),
            "the author's tail ends on a seal")
        XCTAssertTrue(seal.verifies())
        XCTAssertEqual(seal.key, identities.author.fingerprint)

        // And the writer's own next load vouches for the whole of it.
        let reopened = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let provenance = try XCTUnwrap(reopened.provenance)
        XCTAssertEqual(provenance.quarantinedLines, 0)
        XCTAssertGreaterThan(provenance.verifiedLines, 0)
        XCTAssertEqual(reopened.displayText.contains("First paragraph."), true)
        await reopened.close()
    }

    /// **The census's path B.** A pending buffer left behind by a crashed
    /// session is folded back into a real op by the next load. The words are
    /// the writer's; so is the op.
    func test_anAssistantLoadRecoversThePendingBufferAsTheAuthors() async throws {
        let docURL = try makeProject()
        // Bootstrap first, so the recovery arm is what we are watching.
        let first = try await Document.load(
            url: docURL, actor: .assistant, session: "mcp-0", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let firstLog = try await first.opLog()
        let pid = try XCTUnwrap(
            firstLog.first { $0.kind == .bootstrap }?.changes.first?.paragraphId)
        await first.close()

        // A crashed session's un-bursted keystrokes, under the slug the NEXT
        // load will look for (the buffer is per device, `PendingBuffer.file`).
        let pending = PendingBuffer(
            projectURL: projectURL, docId: Self.docId,
            device: identities.assistant.deviceId)
        pending.recordChange(
            paragraphId: pid, prior: "First paragraph.",
            next: "First paragraph, and then some more.")
        try await pending.flushToDisk()

        let doc = try await Document.load(
            url: docURL, actor: .assistant, session: "mcp-1", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertTrue(
            doc.displayText.contains("and then some more"),
            "the recovered words are in the derived document")
        await doc.close()

        let recovered = try XCTUnwrap(
            try ops(of: identities.author).first {
                $0.kind == .typingBurst
                    && $0.changes.contains { $0.next.contains("and then some more") }
            },
            "the recovery fold lands in the author's own file")
        XCTAssertEqual(recovered.device, identities.author.deviceId)
    }

    /// **The census's paths D and E.** `rebuildTasksCache` runs from a plain
    /// `tasks(filter:)` READ; the anchor it splices and the `taskCreate` beside
    /// it are the author's, whichever actor is reading.
    func test_aTaskReadMintsItsAnchorAndBreadcrumbAsTheAuthors() async throws {
        let docURL = try makeProject(body: """
        - [ ] an unanchored task

        Some prose.
        """)
        let doc = try await Document.load(
            url: docURL, actor: .assistant, session: "mcp-tasks", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        _ = doc.tasks(filter: .init(
            scope: .document(docId: Self.docId),
            statuses: Set(TaskStatus.allCases)))
        await doc.close()

        let authored = try ops(of: identities.author)
        let created = authored.filter { $0.kind == .taskCreate }
        XCTAssertEqual(created.count, 1, "one anchor minted, one breadcrumb")
        XCTAssertEqual(created[0].device, identities.author.deviceId)
        // And the anchored paragraph rode out in the author's burst.
        XCTAssertTrue(
            authored.contains {
                $0.kind == .typingBurst
                    && $0.changes.contains { $0.next.contains("<!--t-") }
            },
            "the anchor splice is manuscript text and is the author's too")
        for op in opsIfAny(of: identities.assistant) {
            XCTAssertNotEqual(Permit.group(of: op.kind), .manuscriptText)
            XCTAssertNotEqual(Permit.group(of: op.kind), .task)
        }
    }

    // MARK: - (2) Permission

    /// **A reviewer's Mac mints nothing.** The load refuses in its own word,
    /// no `.bootstrap` line is written anywhere, and nothing is read from the
    /// `.md` as truth (tripwire 20 — there is no Document to read it into).
    func test_aReviewersLoadOfAPieceWithNoHistoryWaitsAndMintsNothing() async throws {
        let docURL = try makeProject()
        let root = try makeRoot()
        try narrow(by: root, role: Permit.reviewerRole, scope: Permit.bookScope)

        do {
            _ = try await Document.load(
                url: docURL, actor: .author, session: "s", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600))
            XCTFail("a reviewer may not bootstrap a piece")
        } catch let error as DocumentLoadError {
            XCTAssertEqual(
                error, .waitingForPiece(docId: Self.docId, from: "Sam"),
                "typed, and it names the root that would add the piece")
            XCTAssertEqual(
                error.localizedDescription,
                "Waiting for this piece to arrive from Sam.")
        }

        XCTAssertTrue(
            OpLogStore.opLogFileURLs(forDocId: Self.docId, in: projectURL).isEmpty,
            "not one line was written for this document")
        // The `.md` is untouched too: no anchors were minted into it.
        let onDisk = try String(contentsOf: docURL, encoding: .utf8)
        XCTAssertTrue(ParagraphParser.parse(onDisk).allSatisfy { $0.id == nil })
    }

    /// The same device, the same book, under the harsher half of the same
    /// rule: the pending file is not folded, not cleared and not read — its
    /// bytes are exactly what they were — and the writer is told, once, through
    /// the channel the load already has.
    func test_aReviewersLoadLeavesThePendingFileByteForByte() async throws {
        let docURL = try makeProject()
        // History first, so the load itself succeeds and only the FOLD is at
        // stake. Written while this device is still an author.
        let seeded = try await Document.load(
            url: docURL, actor: .author, session: "s0", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let seededLog = try await seeded.opLog()
        let pid = try XCTUnwrap(
            seededLog.first { $0.kind == .bootstrap }?.changes.first?.paragraphId)
        await seeded.close()

        let pending = PendingBuffer(
            projectURL: projectURL, docId: Self.docId,
            device: identities.author.deviceId)
        pending.recordChange(
            paragraphId: pid, prior: "First paragraph.",
            next: "First paragraph, crashed mid-sentence")
        try await pending.flushToDisk()
        let pendingURL = projectURL
            .appendingPathComponent(".maugham/pending")
            .appendingPathComponent(
                "\(Self.docId).\(identities.author.slug.raw).pending.jsonl")
        let before = try Data(contentsOf: pendingURL)

        let root = try makeRoot()
        try narrow(by: root, role: Permit.reviewerRole, scope: Permit.bookScope)

        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s1", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertFalse(
            doc.displayText.contains("crashed mid-sentence"),
            "nothing was folded")
        let failure = try XCTUnwrap(
            doc.consumePendingRecoveryFailure(),
            "and the writer is told, through the channel the load already has")
        XCTAssertEqual(failure.cause, .notPermitted)
        XCTAssertEqual(failure.name, pendingURL.lastPathComponent)
        await doc.close()

        XCTAssertEqual(
            try Data(contentsOf: pendingURL), before,
            "the words stay safe on disk, byte for byte")
    }

    /// **And one keystroke does not undo it** (fix round 1's C1).
    ///
    /// The load's promise is not *untouched until the Document closes*, it is
    /// *untouched until a load that may fold it*. A burst's EMISSION is
    /// deliberately not permit-guarded — refusing a keystroke silently is
    /// P3c's membrane's job — but `flushBurstNow` ends in `pending.clear()`,
    /// which UNLINKS the file. So on a device that may not write this piece the
    /// writer could be told in a notice that an earlier session's keystrokes
    /// were safe, type one character, and have them deleted by the burst that
    /// followed. Reachable today precisely because the membrane does not exist
    /// yet: the piece HAS history, so there is no waiting state and the editor
    /// is writable.
    ///
    /// The bytes are compared at every step — after the load, after a burst,
    /// after the close, and after a second load — because each of those is a
    /// different writer of that file.
    func test_oneKeystrokeDoesNotDeleteThePendingFileTheLoadLeft() async throws {
        let docURL = try makeProject()
        let seeded = try await Document.load(
            url: docURL, actor: .author, session: "s0", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let seededLog = try await seeded.opLog()
        let pid = try XCTUnwrap(
            seededLog.first { $0.kind == .bootstrap }?.changes.first?.paragraphId)
        await seeded.close()

        let crashed = PendingBuffer(
            projectURL: projectURL, docId: Self.docId,
            device: identities.author.deviceId)
        crashed.recordChange(
            paragraphId: pid, prior: "First paragraph.",
            next: "First paragraph, crashed mid-sentence")
        try await crashed.flushToDisk()
        let pendingURL = projectURL
            .appendingPathComponent(".maugham/pending")
            .appendingPathComponent(
                "\(Self.docId).\(identities.author.slug.raw).pending.jsonl")
        let before = try Data(contentsOf: pendingURL)

        let root = try makeRoot()
        try narrow(by: root, role: Permit.reviewerRole, scope: Permit.bookScope)

        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s1", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertEqual(try Data(contentsOf: pendingURL), before, "after the load")

        // The writer types, and the burst fires.
        doc.setFullText(doc.displayText + "\n\nTyped anyway.")
        try await doc.flushBurstNow()
        XCTAssertEqual(
            try Data(contentsOf: pendingURL), before,
            "after a burst — the burst's own words go to the op log, and the "
            + "crashed session's stay in the file it was told they were safe in")
        // The burst's own text IS in the log: the emission is not refused here.
        XCTAssertTrue(
            try ops(of: identities.author).contains {
                $0.kind == .typingBurst
                    && $0.changes.contains { $0.next.contains("Typed anyway.") }
            },
            "the keystroke is not swallowed — refusing one is P3c's membrane")
        // And the buffer was forgotten, so the next burst does not re-emit it.
        XCTAssertTrue(doc.pending.isEmpty(), "in memory, cleared")

        await doc.close()
        XCTAssertEqual(try Data(contentsOf: pendingURL), before, "after the close")

        let reopened = try await Document.load(
            url: docURL, actor: .author, session: "s2", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertFalse(
            reopened.displayText.contains("crashed mid-sentence"),
            "still not folded")
        await reopened.close()
        XCTAssertEqual(
            try Data(contentsOf: pendingURL), before,
            "after a second load — untouched until a load that may fold it")
    }

    /// A read must not write where this device may not write: no anchor is
    /// minted into the paragraph and no `taskCreate` is filed, while the tasks
    /// themselves still derive and show.
    func test_aReviewersTaskReadMintsNoAnchorAndNoBreadcrumb() async throws {
        let docURL = try makeProject(body: """
        - [ ] an unanchored task

        Some prose.
        """)
        let seeded = try await Document.load(
            url: docURL, actor: .author, session: "s0", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        await seeded.close()
        // Clear what the writer's own session anchored, so the next read has
        // something to mint: re-write the `.md`'s paragraph un-anchored through
        // the op log is not possible, so assert against a FRESH count instead.
        let createdBefore = try ops(of: identities.author)
            .filter { $0.kind == .taskCreate }.count

        let root = try makeRoot()
        // With the mark this Mac's own streams had reached, so the permit
        // partition (Task 5) leaves what the writer wrote BEFORE the demotion
        // in the book — which is what this test is about what happens after.
        try narrow(by: root, role: Permit.reviewerRole, scope: Permit.bookScope,
                   mark: try appliedSoFar())

        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s1", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let tasks = doc.tasks(filter: .init(
            scope: .document(docId: Self.docId),
            statuses: Set(TaskStatus.allCases)))
        XCTAssertFalse(tasks.isEmpty, "the tasks still derive and still show")
        await doc.close()

        XCTAssertEqual(
            try ops(of: identities.author).filter { $0.kind == .taskCreate }.count,
            createdBefore,
            "a reviewer's READ files no creation breadcrumb")
    }

    /// **An author of SOME pieces**: her own piece opens and bootstraps as it
    /// always did; somebody else's waits.
    func test_anAuthorOfSomePiecesBootstrapsHersAndWaitsForTheRest() async throws {
        _ = try makeProject()
        let root = try makeRoot()
        try narrow(
            by: root, role: Permit.authorRole, scope: Permit.piecesScope,
            pieces: [Self.docId])

        let hers = try await Document.load(
            url: projectURL.appendingPathComponent(Self.docPath),
            actor: .author, session: "s", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertTrue(hers.displayText.contains("First paragraph."))
        await hers.close()
        XCTAssertEqual(
            try ops(of: identities.author).filter { $0.kind == .bootstrap }.count, 1)

        do {
            _ = try await Document.load(
                url: projectURL.appendingPathComponent(Self.otherPath),
                actor: .author, session: "s", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600))
            XCTFail("a piece outside her scope is not hers to open")
        } catch let error as DocumentLoadError {
            XCTAssertEqual(error, .waitingForPiece(docId: Self.otherDocId, from: "Sam"))
        }
        XCTAssertTrue(
            OpLogStore.opLogFileURLs(forDocId: Self.otherDocId, in: projectURL).isEmpty)
    }

    // MARK: - What the PANE says (Task 7, pinned in fix round 1's I5)

    /// **A scoped author is not waiting for a file, she is waiting for a
    /// person** — and the placeholder says so. The load error keeps its own
    /// generic sentence (it is a channel with no reader; MCP returns it over a
    /// socket), and the pane spends one registry read to be exact.
    func test_thePaneTellsAScopedAuthorWhoWouldAddThePiece() async throws {
        _ = try makeProject()
        let root = try makeRoot()
        try narrow(
            by: root, role: Permit.authorRole, scope: Permit.piecesScope,
            pieces: [Self.docId])

        let error = DocumentLoadError.waitingForPiece(
            docId: Self.otherDocId, from: "Sam")
        XCTAssertEqual(
            Document.waitingSentence(
                error, docId: Self.otherDocId, in: projectURL, noun: .piece),
            "Waiting for Sam to say this piece is yours.",
            "Denver's words (P3c plan 2, Option A): the standing line over a "
            + "piece she started says the same")
        XCTAssertEqual(
            Document.waitingSentence(
                .waitingForPiece(docId: Self.otherDocId, from: nil),
                docId: Self.otherDocId, in: projectURL, noun: .piece),
            "Waiting for the book\u{2019}s author to say this piece is yours.",
            "a root not yet read is named by what it is")
        // In the project's word (wording round 2): Denver's sentence, a novel's chapter.
        XCTAssertEqual(
            Document.waitingSentence(error, docId: Self.otherDocId, in: projectURL, noun: .chapter),
            "Waiting for Sam to say this chapter is yours.")
        XCTAssertEqual(Document.arrivalSentence(root: "Sam", noun: .chapter),
                       "Waiting for this chapter to arrive from Sam.")
    }

    // MARK: - Option A (P3c plan 2 Task 4): only the starter mints

    /// Record who started `docId` in the manifest on disk — what a creation
    /// writes (`ProjectStore.thisMacAsAStarter`).
    private func recordStarter(_ deviceId: String, of docId: String) throws {
        let url = projectURL.appendingPathComponent(ProjectManifest.fileName)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var manifest = try dec.decode(ProjectManifest.self, from: Data(contentsOf: url))
        manifest.structure = TreeWalk.mutate(id: docId, in: manifest.structure) {
            var item = $0
            item.startedBy = deviceId
            return item
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: url)
    }

    /// **A piece she started mints on her Mac, outside her scope** (OA-1/OA-3),
    /// where the same piece with no recorded starter waits
    /// (`test_anAuthorOfSomePiecesBootstrapsHersAndWaitsForTheRest`).
    func test_aPieceSheStartedMintsOnHerMacOutsideHerScope() async throws {
        _ = try makeProject()
        let root = try makeRoot()
        try narrow(
            by: root, role: Permit.authorRole, scope: Permit.piecesScope,
            pieces: [Self.docId])
        try recordStarter(identities.author.deviceId, of: Self.otherDocId)

        let started = try await Document.load(
            url: projectURL.appendingPathComponent(Self.otherPath),
            actor: .author, session: "s", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertTrue(started.displayText.contains("Another piece."))
        XCTAssertTrue(started.localWritePermit.isWaitingToBeClaimed,
                      "hers to write while the root decides")
        await started.close()
        XCTAssertEqual(
            try ops(of: identities.author, docId: Self.otherDocId)
                .filter { $0.kind == .bootstrap }.count, 1,
            "her Mac minted the opening")
    }

    /// **Her OWN piece, started on another Mac, waits for its ops** — the
    /// starter mints it, not whichever Mac opens it first — and the pane
    /// says she is waiting for the piece, not for a person: nobody is deciding
    /// anything about it.
    func test_herOwnPieceStartedElsewhereWaitsForItsOpeningAndSaysSo() async throws {
        _ = try makeProject()
        let root = try makeRoot()
        try narrow(
            by: root, role: Permit.authorRole, scope: Permit.piecesScope,
            pieces: [Self.docId])
        try recordStarter(root.deviceId, of: Self.docId)

        do {
            _ = try await Document.load(
                url: projectURL.appendingPathComponent(Self.docPath),
                actor: .author, session: "s", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600))
            XCTFail("a piece another Mac started is minted there")
        } catch let error as DocumentLoadError {
            XCTAssertEqual(error, .waitingForPiece(docId: Self.docId, from: "Sam"))
            XCTAssertEqual(
                Document.waitingSentence(error, docId: Self.docId, in: projectURL, noun: .piece),
                "Waiting for this piece to arrive from Sam.",
                "the starter (here the root) is who the wait is for")
        }
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: Self.docId, in: projectURL).isEmpty,
                      "nothing minted")
    }

    /// **And a REVIEWER keeps P3a's sentence, byte for byte.** She may write no
    /// piece of this book, so no piece is ever going to become hers: what she
    /// is waiting for really is the ops.
    func test_thePaneTellsAReviewerExactlyWhatItAlwaysDid() async throws {
        _ = try makeProject()
        let root = try makeRoot()
        try narrow(by: root, role: Permit.reviewerRole, scope: Permit.bookScope)

        let error = DocumentLoadError.waitingForPiece(
            docId: Self.docId, from: "Sam")
        XCTAssertEqual(
            Document.waitingSentence(error, docId: Self.docId, in: projectURL, noun: .piece),
            "Waiting for this piece to arrive from Sam.")
        XCTAssertEqual(
            Document.waitingSentence(error, docId: Self.docId, in: projectURL, noun: .piece),
            error.localizedDescription,
            "the error's own words, unchanged")
    }

    // MARK: - (3) The automation (final fix wave, W4)

    /// **The orphan sweep is the app's own act and signs as the author.**
    ///
    /// `sweepOrphanedAnnotations` archives a note whose paragraph a merge took
    /// away. Nobody disposed of it — the app did — so the `claudeArchive` it
    /// writes is the writer's hand, not whichever actor happened to have the
    /// document open. Under MCP it used to sign `assistant-…`, which is a
    /// disposition the actor rows refuse: every device would file a set-aside
    /// record blaming the assistant for the app's own tidying.
    func test_theOrphanSweepSignsAsTheAuthorEvenUnderMCP() async throws {
        let docURL = try makeProject()
        let doc = try await Document.load(
            url: docURL, actor: .assistant, session: "mcp-sweep", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let log = try await doc.opLog()
        let pid = try XCTUnwrap(
            log.first { $0.kind == .bootstrap }?.changes.first?.paragraphId)
        try await doc.addAnnotation(
            kind: .comment, paragraphId: pid, body: "a note on this paragraph",
            author: AnnotationAuthor(sourceKind: .human, displayName: "Denver"))
        await doc.sweepOrphanedAnnotations(reason: SweepReason(removed: [pid]))
        await doc.close()

        let archives = try ops(of: identities.author).filter { $0.kind == .claudeArchive }
        XCTAssertEqual(archives.count, 1, "the sweep archived the orphan")
        XCTAssertEqual(archives[0].device, identities.author.deviceId)
        for op in opsIfAny(of: identities.assistant) {
            XCTAssertNotEqual(
                Permit.group(of: op.kind), .disposition,
                "the assistant's file holds no disposition")
        }
    }

    /// **And on a Mac that may not write here, it is not made at all.**
    ///
    /// A reviewer with somebody else's piece open would otherwise have her Mac
    /// sign a disposition the table refuses — a set-aside record in her name
    /// for the app's own act — and her live document would diverge from every
    /// other copy until she reloaded. The piece's own author makes the same
    /// repair the next time she opens it.
    func test_aReviewersMacMakesNoOrphanSweepAtAll() async throws {
        let docURL = try makeProject()
        let seeded = try await Document.load(
            url: docURL, actor: .author, session: "s0", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let log = try await seeded.opLog()
        let pid = try XCTUnwrap(
            log.first { $0.kind == .bootstrap }?.changes.first?.paragraphId)
        try await seeded.addAnnotation(
            kind: .comment, paragraphId: pid, body: "a note",
            author: AnnotationAuthor(sourceKind: .human, displayName: "Denver"))
        await seeded.close()

        let root = try makeRoot()
        try narrow(
            by: root, role: Permit.reviewerRole, scope: Permit.bookScope,
            mark: try appliedSoFar())

        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s1", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let before = try ops(of: identities.author).count
        await doc.sweepOrphanedAnnotations(reason: SweepReason(removed: [pid]))
        await doc.close()

        XCTAssertEqual(
            try ops(of: identities.author).filter { $0.kind == .claudeArchive }.count, 0,
            "a reviewer's Mac archives nobody's note")
        XCTAssertEqual(try ops(of: identities.author).count, before,
                       "and writes no line at all")
    }

    // MARK: - (3b) The to-do reopen is an automation (Task 8 fix round 2, N1)

    private struct Interrupted: Error {}

    private var allToDos: TaskFilter {
        TaskFilter(scope: .document(docId: Self.docId), statuses: Set(TaskStatus.allCases))
    }

    /// The author deletes a to-do paragraph (its deletion archives the
    /// to-do, "user-deleted") and brings it back as itself; the return's line
    /// reaches the disk and the Mac stops before its reopen is written. A
    /// reopen is owed to the next load of this device.
    private func owedToDoReopen() async throws -> (url: URL, toDo: String) {
        let docURL = try makeProject(body: "First paragraph.\n\n- [ ] Second, to do.\n")
        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s-todo", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let toDo = try XCTUnwrap(doc.tasks(filter: allToDos).first?.id)
        try await doc.flushBurstNow()
        let ids = doc.sequence
        let second = try XCTUnwrap(doc.paragraphs[ids[1]])
        let display = doc.displayText as NSString
        let cut = display.range(of: "\n\n- [ ]")
        doc.recordCommittedEdit(CommittedEdit(range: cut.location..<display.length, replacement: "", act: .typing))
        doc.setFullText(display.substring(to: cut.location))
        try await doc.flushBurstNow()
        XCTAssertEqual(doc.sequence, [ids[0]], "premise: deleted")
        await doc.drainTaskAppends()
        XCTAssertTrue(try ops(of: identities.author).contains {
            $0.kind == .taskArchive && $0.provenance?.userResponse == "user-deleted"
        }, "premise: the deletion archived the to-do")
        doc.burstAppendDidLandForTesting = { throw Interrupted() }
        XCTAssertTrue(doc.returnParagraph(id: ids[1], after: ids[0], text: second))
        do { try await doc.flushBurstNow(); XCTFail("premise: the Mac stops after the line") } catch {}
        XCTAssertTrue(try ops(of: identities.author).contains { $0.restored == [ids[1]] }, "premise: the return is on disk")
        XCTAssertFalse(try ops(of: identities.author).contains(where: Self.isToDoReopen), "premise: its reopen is not")
        return (docURL, toDo)
    }

    private static func isToDoReopen(_ op: Op) -> Bool {
        op.kind == .taskStatusChange && op.provenance?.synthesisSource == .paragraphDeleted
    }

    private func assertNothingSaid(_ doc: Document, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(doc._declinedUndosSinceLastReport.isEmpty, "\(when): nothing said to the writer", file: file, line: line)
        XCTAssertNil(doc._undoDeclineReportTask, "\(when): no sentence scheduled", file: file, line: line)
    }

    /// **Loaded under another actor, the reopen is the author's.** An MCP
    /// load of the chapter answers the author's own deletion archive with the
    /// author's hand (`Document.authorEmissionDevice`), never the assistant's.
    func test_anOwedToDoReopenAtAnAssistantLoadIsTheAuthorsLine() async throws {
        let owed = try await owedToDoReopen()
        let doc = try await Document.load(
            url: owed.url, actor: .assistant, session: "mcp-todo", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        assertNothingSaid(doc, "the load")
        XCTAssertEqual(doc.tasks(filter: allToDos).first { $0.id == owed.toDo }?.status, .open, "reopened")
        await doc.close()
        let reopens = try ops(of: identities.author).filter(Self.isToDoReopen)
        XCTAssertEqual(reopens.map(\.device), [identities.author.deviceId], "in the author's file, the author's hand")
        XCTAssertFalse(opsIfAny(of: identities.assistant).contains { $0.kind == .taskStatusChange },
                       "the assistant's file holds no to-do line")
    }

    /// **Where this device may sign no to-do, the reopen is not made and
    /// nothing is said** — at the load, at a merge, and at a revert (refused
    /// whole by the restore door before anything is written: a piece whose
    /// text this device may revert is one whose to-dos it may sign).
    func test_aReviewersMacMakesNoToDoReopenAndSaysNothing() async throws {
        let owed = try await owedToDoReopen()
        let root = try makeRoot()
        try narrow(by: root, role: Permit.reviewerRole, scope: Permit.bookScope, mark: try appliedSoFar())
        let before = try ops(of: identities.author).count

        let doc = try await Document.load(
            url: owed.url, actor: .author, session: "s-reviewer", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        assertNothingSaid(doc, "the load")
        try await doc.handleExternalLogChange()
        assertNothingSaid(doc, "a merge")
        let pointer = try XCTUnwrap(doc.opLogSnapshot.first?.opId)
        _ = try? await doc.revertToCheckpoint(pointer: pointer, checkpointId: "ckpt-r")
        assertNothingSaid(doc, "a revert")
        await doc.close()

        XCTAssertFalse(try ops(of: identities.author).contains(where: Self.isToDoReopen), "no reopen line")
        XCTAssertEqual(try ops(of: identities.author).count, before, "and no line at all")
    }

    // MARK: - (4) A merged reject writes nothing here

    /// A suggestion accepted here (its text spliced in), then a peer's reject
    /// that never saw the accept, newer, arriving through the shared log.
    /// Made open, BEFORE the merge that brings the reject.
    private struct SplicedRace {
        let doc: Document
        let pid: String
        let annotationId: String
        let original: String
        let suggested: String
    }

    private func makeSplicedRace() async throws -> SplicedRace {
        let docURL = try makeProject()
        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s-race", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        let pid = try XCTUnwrap(doc.sequence.first)
        let original = try XCTUnwrap(doc.paragraph(id: pid))
        let suggested = "A replaced paragraph."
        let aid = try await doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "try this",
            suggestedText: suggested,
            author: AnnotationAuthor(sourceKind: .human, displayName: "Denver"))
        try await doc.acceptAnnotation(id: aid, userResponse: nil)
        XCTAssertEqual(doc.paragraph(id: pid), suggested,
                       "precondition: the accept spliced the suggestion in")
        return SplicedRace(doc: doc, pid: pid, annotationId: aid,
                           original: original, suggested: suggested)
    }

    /// The stamp `LocalWritePermitBuilder` gives a book author's hand in a
    /// piece somebody else started and nobody has claimed (Ruling U). Built
    /// by hand here, as `DocumentStorePostureTests` does for the pure half:
    /// the builder's own derivation of it is pinned there.
    private static let unsettled = LocalWritePermit(
        permit: .bookAuthor, actor: .author, documentClass: .piece(docId),
        startedHere: false,
        unsettledStarter: .init(deviceId: "author-kit", name: "Kit"))

    /// The same hand once the piece is settled — the starter arm has closed,
    /// and everything else about the stamp is as it was.
    private static let settled = LocalWritePermit(
        permit: .bookAuthor, actor: .author, documentClass: .piece(docId),
        startedHere: false)

    private func status(_ doc: Document, _ id: String) -> AnnotationStatus? {
        doc.annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }?.status
    }

    /// **Settled or unsettled, this Mac signs nothing for the note.** A book
    /// author's text in an unsettled piece would CLAIM it and set the
    /// starter's held words aside on every Mac, so a merge writing any would
    /// be an act nobody performed (#84).
    func test_aMergedRejectSignsNothing_settledOrUnsettled() async throws {
        for (arm, permit) in [("unsettled", Self.unsettled), ("settled", Self.settled)] {
            let race = try await makeSplicedRace()
            race.doc.stamp(localWritePermit: permit)
            // The accept's own burst; flushed so the count sees only the merge.
            try await race.doc.flushBurstNow()
            let linesBefore = try ops(of: identities.author).count

            try await OpLogStore(projectURL: projectURL).append(
                Op(opId: ULID.generate(), docId: race.doc.docId, at: Date(),
                   device: "peer-mac", session: "peer-session", kind: .claudeReject,
                   changes: [], sequence: nil,
                   provenance: Op.Provenance(
                    sessionId: "peer-session", sourceAnnotationId: race.annotationId)))
            try await race.doc.handleExternalLogChange()

            XCTAssertEqual(try ops(of: identities.author).count, linesBefore,
                           "\(arm): this Mac signed nothing")
            XCTAssertEqual(race.doc.paragraph(id: race.pid), race.suggested, "\(arm): the text")
            XCTAssertEqual(status(race.doc, race.annotationId), .rejected, "\(arm): the status")
            await race.doc.close()
            // A fresh book for the second permit.
            try FileManager.default.removeItem(at: projectURL.appendingPathComponent(".maugham"))
        }
    }

    // MARK: - Neutrality

    /// **A keyless / P2-era / registry-less book is exactly what it was.** No
    /// registry at all: the load bootstraps, folds and anchors as it always
    /// did. (`BootstrapWiringTests`' four tests are the other half of this
    /// claim, and they are untouched.)
    func test_aBookWithNoRegistryIsUnchanged() async throws {
        let docURL = try makeProject()
        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertEqual(doc.localWritePermit, .unrestricted,
                       "nothing was resolved, because nothing could turn on it")
        XCTAssertTrue(doc.displayText.contains("First paragraph."))
        await doc.close()
        XCTAssertEqual(
            try ops(of: identities.author).filter { $0.kind == .bootstrap }.count, 1)
    }

    /// **The root is never refused** (constitution must #1). This device writes
    /// its own root record; a permit event naming it counts for nothing, and
    /// the load behaves as it always did.
    func test_thisMacsOwnRootIsNeverRefused() async throws {
        let docURL = try makeProject()
        try RegistryWriter.write(
            DeviceRecord(
                device: identities.author.fingerprint, name: "This Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: identities.author.fingerprint],
                madeAt: Date(timeIntervalSince1970: 1_000)),
            signedBy: identities.author, in: projectURL)
        try RegistryWriter.write(
            PersonRecord(
                person: identities.author.fingerprint, label: "Denver",
                ownName: "This Mac", role: Permit.authorRole,
                admittedAt: Date(timeIntervalSince1970: 1_000),
                admittedBy: identities.author.fingerprint),
            signedBy: identities.author, in: projectURL)

        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertTrue(doc.displayText.contains("First paragraph."))
        await doc.close()
        XCTAssertEqual(
            try ops(of: identities.author).filter { $0.kind == .bootstrap }.count, 1)
    }

    /// **A trust resolution that THROWS must never refuse a load that did not
    /// refuse before** (RULING-54's other side). A registry record that is
    /// present and unreadable makes `TrustResolution.resolve` throw; the permit
    /// question falls back to the keyless table — P1's behaviour exactly — and
    /// the load goes on. The READ's own refusal, if there is one, arrives
    /// through its own door with its own sentence.
    func test_anUnreadableRegistryRecordDoesNotRefuseTheLoad() async throws {
        let docURL = try makeProject()
        let devices = RegistryWriter.directoryURL(.devices, in: projectURL)
        try FileManager.default.createDirectory(
            at: devices, withIntermediateDirectories: true)
        try Data("not a record".utf8).write(
            to: devices.appendingPathComponent("\(String(repeating: "a", count: 64)).json"))

        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertTrue(doc.displayText.contains("First paragraph."),
                      "the writer's manuscript opens whatever the registry says")
        await doc.close()
    }

    /// **…but it does not forget who this device is** (fix round 1's I2).
    ///
    /// Never-refusing and never-forgetting are different promises, and falling
    /// straight to the keyless table keeps only the first: keyless answers
    /// *author of the whole book* about everybody, so a REVIEWER's Mac meeting
    /// one momentarily unreadable record would bootstrap a piece and mint
    /// anchors into it that every other device then sets aside. The bytes this
    /// device last verified are still in `RegistryCache`, so they answer first.
    ///
    /// The record is made unreadable AFTER a good resolve has remembered it,
    /// which is the real shape: a permissions error, a half-downloaded iCloud
    /// file, a folder caught mid-sync.
    func test_theFallbackPrefersTheRegisterThisDeviceRemembers() async throws {
        _ = try makeProject()
        // A piece with history, written while this device is still an author,
        // so the reviewer's load of it succeeds and this device's cache has a
        // verified register in it.
        let seeded = try await Document.load(
            url: projectURL.appendingPathComponent(Self.docPath),
            actor: .author, session: "s0", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        await seeded.close()

        let root = try makeRoot()
        try narrow(by: root, role: Permit.reviewerRole, scope: Permit.bookScope)
        // One good resolve, which remembers the register byte for byte.
        let warm = try await Document.load(
            url: projectURL.appendingPathComponent(Self.docPath),
            actor: .author, session: "s1", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        await warm.close()

        // Now the folder hiccups: one record present and unreadable, which is
        // what `TrustResolution.resolve` throws over (RULING-54).
        let devices = RegistryWriter.directoryURL(.devices, in: projectURL)
        let record = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(
                at: devices, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0], ofItemAtPath: record.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: record.path)
        }

        // The OTHER piece has no history, so it is the bootstrap question — and
        // the answer must still be *no*, from what this device remembers.
        // Any error is caught rather than a typed one, because what is being
        // pinned is what was WRITTEN. Keyless would answer *author of the whole
        // book*, mint the bootstrap, and only then meet the unreadable folder
        // through `loadDiagnosed`'s own RULING-54 refusal — a load that refuses
        // AND leaves a line behind, which is the worst of both.
        var thrown: Error?
        do {
            _ = try await Document.load(
                url: projectURL.appendingPathComponent(Self.otherPath),
                actor: .author, session: "s2", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600))
        } catch { thrown = error }
        XCTAssertTrue(
            OpLogStore.opLogFileURLs(forDocId: Self.otherDocId, in: projectURL).isEmpty,
            "a hiccup in the folder must not promote a reviewer: nothing is minted")
        XCTAssertTrue(
            thrown is DocumentLoadError,
            "and the refusal is the waiting state, from the register this "
            + "device remembers — not a read failure: "
            + "\(String(describing: thrown))")
    }
    // MARK: - RULING-71: a book nobody is narrowed in shows the chapter, locked

    /// The words the fixture's `.md` holds, as the locked pane shows them.
    private static let fixtureParagraphs = ["First paragraph.", "Second paragraph."]

    /// **A chapter another device started, with no history here, in a book
    /// with a register and nobody narrowed: it waits, carries its text, offers
    /// Edit Anyway — and writes nothing.** No op-log file, no `bootstrap`
    /// anywhere, the `.md` byte for byte.
    func test_anUnNarrowedBooksChapterStartedElsewhereWaitsWithItsTextAndWritesNothing()
        async throws
    {
        let docURL = try makeProject()
        let root = try makeRoot()
        try recordStarter(root.deviceId, of: Self.docId)
        let before = try Data(contentsOf: docURL)

        do {
            _ = try await Document.load(
                url: docURL, actor: .author, session: "s", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600))
            XCTFail("a chapter Sam started is minted on Sam's Mac")
        } catch let error as DocumentLoadError {
            XCTAssertEqual(
                error,
                .waitingForPiece(
                    docId: Self.docId, from: "Sam",
                    locked: LockedChapter(
                        paragraphs: Self.fixtureParagraphs,
                        starter: .somebodyElse(name: "Sam"), mayEditAnyway: true)))
            XCTAssertTrue(error.mayEditAnyway)
            XCTAssertEqual(
                Document.waitingSentence(error, docId: Self.docId, in: projectURL, noun: .chapter),
                "This chapter's history hasn't arrived from Sam yet.")
        }
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: Self.docId, in: projectURL).isEmpty,
                      "not one line was written for this chapter")
        XCTAssertEqual(try Data(contentsOf: docURL), before, "and the `.md` is untouched")
    }

    /// **Edit Anyway mints the opening, as today** — under
    /// `LocalWritePermit.mintingAnyway()`, in this Mac's own author file.
    func test_editAnywayMintsTheOpeningOfALockedChapter() async throws {
        let docURL = try makeProject()
        let root = try makeRoot()
        try recordStarter(root.deviceId, of: Self.docId)

        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600), editingAnyway: true)
        XCTAssertTrue(doc.displayText.contains("Second paragraph."))
        XCTAssertTrue(doc.mayWriteItsText)
        await doc.close()
        XCTAssertEqual(
            try ops(of: identities.author).filter { $0.kind == .bootstrap }.count, 1,
            "the writer chose to write it: the opening is this Mac's")
    }

    /// **Edit Anyway lifts nothing in a narrowed book** (R-D): the same
    /// chapter, Sam's, on a Mac Sam has narrowed to some pieces, waits as
    /// before — no preview, no Edit Anyway, and an override changes nothing.
    func test_editAnywayLiftsNothingInANarrowedBook() async throws {
        let docURL = try makeProject()
        let root = try makeRoot()
        try narrow(
            by: root, role: Permit.authorRole, scope: Permit.piecesScope,
            pieces: [Self.docId])
        try recordStarter(root.deviceId, of: Self.docId)

        do {
            _ = try await Document.load(
                url: docURL, actor: .author, session: "s", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600), editingAnyway: true)
            XCTFail("a narrowed book's wait has no way past it")
        } catch let error as DocumentLoadError {
            XCTAssertEqual(error, .waitingForPiece(docId: Self.docId, from: "Sam"),
                           "Option A's wait, word for word")
            XCTAssertFalse(error.mayEditAnyway)
        }
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: Self.docId, in: projectURL).isEmpty)
    }

    /// **When the history arrives, the retry loads it — and this Mac minted
    /// nothing meanwhile.** Sam's Mac opens the chapter it started (and so
    /// mints its opening); this Mac's next load — what the editor's retry on
    /// `.maughamAnnotationsChanged` runs — opens Sam's history, and no
    /// `bootstrap` of this device exists in the log.
    func test_whenTheHistoryArrivesTheRetryOpensItAndThisMacMintedNothing() async throws {
        let docURL = try makeProject()
        let root = try makeRoot()
        try recordStarter(root.deviceId, of: Self.docId)

        do {
            _ = try await Document.load(
                url: docURL, actor: .author, session: "s1", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600))
            XCTFail("premise: it waits first")
        } catch DocumentLoadError.waitingForPiece {}

        // Sam's Mac, which started it, opens it there.
        let mine = (identities!, Document.deviceStateForTesting, Document.registryCacheForTesting,
                    Document.admissionMemoryForTesting)
        let sams = LocalIdentities.forTesting(author: root)
        Document.localIdentitiesForTesting = sams
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: projectURL.appendingPathComponent("sam-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: projectURL.appendingPathComponent("sam-cache.json"),
            identity: root.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: projectURL.appendingPathComponent("sam-memory.json"),
            identity: root.fingerprint)
        let onSams = try await Document.load(
            url: docURL, actor: .author, session: "sam", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        await onSams.close()
        XCTAssertEqual(try ops(of: root).filter { $0.kind == .bootstrap }.count, 1,
                       "premise: the starter minted it")

        // Back on this Mac: the history has arrived.
        Document.localIdentitiesForTesting = mine.0
        Document.deviceStateForTesting = mine.1
        Document.registryCacheForTesting = mine.2
        Document.admissionMemoryForTesting = mine.3
        let opened = try await Document.load(
            url: docURL, actor: .author, session: "s2", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        XCTAssertTrue(opened.displayText.contains("First paragraph."))
        await opened.close()
        XCTAssertEqual(
            opsIfAny(of: identities.author).filter { $0.kind == .bootstrap }.count, 0,
            "this Mac minted no second opening")
    }

    /// **The three sentences** (RULING-71), each from the permit's placing of
    /// the starter and in the project's word.
    func test_theLockedSentenceNamesWhoTheChapterWaitsFor() {
        XCTAssertEqual(
            Document.lockedSentence(starter: .anotherOfThisWritersDevices, noun: .chapter),
            "This chapter's history hasn't arrived from your other device yet.")
        XCTAssertEqual(
            Document.lockedSentence(starter: .somebodyElse(name: "Sam"), noun: .chapter),
            "This chapter's history hasn't arrived from Sam yet.")
        XCTAssertEqual(
            Document.lockedSentence(starter: .cannotBePlaced, noun: .chapter),
            "This chapter's history hasn't arrived yet.")
        XCTAssertEqual(
            Document.lockedSentence(starter: .somebodyElse(name: nil), noun: .chapter),
            "This chapter's history hasn't arrived yet.")
        XCTAssertEqual(
            Document.lockedSentence(starter: .cannotBePlaced, noun: PieceNoun.of(nil, in: storyManifest())),
            "This story's history hasn't arrived yet.",
            "in the project's own word")
    }

    private func storyManifest() -> ProjectManifest {
        ProjectManifest(
            type: .shortStory, title: "T", author: "A",
            created: Date(), modified: Date(), structure: [], research: [])
    }

    /// **This writer's other device** — admitted under her own label — is who
    /// the chapter waits for, and the load says so through the permit.
    func test_aChapterHerOtherDeviceStartedWaitsForHerOtherDevice() async throws {
        let docURL = try makeProject()
        let root = try makeRoot()
        let other = LocalIdentities.softwareForTesting()
        try RegistryWriter.write(
            DeviceRecord(
                device: other.author.fingerprint, name: "Denver’s iMac", kind: .mac,
                actors: [DeviceActor.author.rawValue: other.author.fingerprint],
                madeAt: Date(timeIntervalSince1970: 2_500)),
            signedBy: other.author, in: projectURL)
        try RegistryWriter.write(
            PersonRecord(
                person: other.author.fingerprint, label: "Denver",
                ownName: "Denver’s iMac", role: Permit.authorRole,
                admittedAt: Date(timeIntervalSince1970: 2_500),
                admittedBy: root.fingerprint),
            signedBy: root, in: projectURL)
        try recordStarter(other.author.deviceId, of: Self.docId)

        do {
            _ = try await Document.load(
                url: docURL, actor: .author, session: "s", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600))
            XCTFail("her other device started it: it mints there")
        } catch let error as DocumentLoadError {
            guard case .waitingForPiece(_, let from, let locked?) = error else {
                return XCTFail("a locked chapter: \(error)")
            }
            XCTAssertNil(from, "she is not waiting for anybody")
            XCTAssertEqual(locked.starter, .anotherOfThisWritersDevices)
            XCTAssertTrue(locked.mayEditAnyway)
            XCTAssertEqual(
                Document.waitingSentence(error, docId: Self.docId, in: projectURL, noun: .chapter),
                "This chapter's history hasn't arrived from your other device yet.")
        }
    }

    /// **Claude is told the chapter is waiting, and never its words.** The MCP
    /// annotation tools transient-load as the assistant; the refusal comes
    /// back as `waiting_for_piece`, and neither its payload nor the error's own
    /// description carries a word of the preview (the RULING-71 re-decision of
    /// `test_anAssistantLoadBootstrapsIntoTheAuthorsFile`, which keeps its
    /// meaning for a chapter with no starter recorded).
    func test_anAssistantLoadOfAChapterStartedElsewhereWaitsAndCarriesNoWords()
        async throws
    {
        let docURL = try makeProject()
        let root = try makeRoot()
        try recordStarter(root.deviceId, of: Self.docId)

        do {
            _ = try await Document.load(
                url: docURL, actor: .assistant, session: "mcp-1", presenter: nil,
                burstIdle: .seconds(3600), burstMax: .seconds(3600))
            XCTFail("Claude's door mints no opening of Sam's chapter")
        } catch {
            let payload = MCPToolsCallHandler.toolErrorPayload(for: error)
            XCTAssertEqual(payload.error, "waiting_for_piece")
            let said = String(decoding: payload.encodedJSON(), as: UTF8.self)
                + "\(error)" + String(reflecting: error) + error.localizedDescription
            XCTAssertFalse(said.contains("paragraph."),
                           "no word of the locked chapter reaches Claude or a log: \(said)")
        }
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: Self.docId, in: projectURL).isEmpty)
    }
}

