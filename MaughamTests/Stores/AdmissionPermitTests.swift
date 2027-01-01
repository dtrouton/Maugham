// MaughamTests/Stores/AdmissionPermitTests.swift
import XCTest
@testable import MaughamCore
@testable import Maugham

/// **The sheet's Admit carries a permit, and pays for it only where it is
/// owed** (signed op log P3b Task 4, spec §7.1).
///
/// The store verb is where the three prices of a narrowing admission meet: the
/// book's unsigned photograph (Task 1), the schema gate that shuts older builds
/// out (Task 3), and the event itself. All three belong to an act that WRITES a
/// permit — and `RegistryAdmission.admit` over somebody already standing here
/// writes none, whatever it is asked for (Task 1's review, Minor 7). This suite
/// drives both directions against a real project, a real registry folder and a
/// real stranger's sealed file.
@MainActor
final class AdmissionPermitTests: XCTestCase {

    private var projectURL: URL!
    private var cache: RegistryCache!
    private var memory: AdmissionMemory!
    private var strangerDevice: LocalIdentities!
    private var stranger: DeviceIdentity!
    private var strangerState: OpLogDeviceState!

    override func setUp() async throws {
        let (dir, _) = try makeTestProject(prefix: "APERMIT", initialMd: "Hello.\n")
        projectURL = dir
        strangerDevice = .softwareForTesting()
        stranger = strangerDevice.author
        strangerState = OpLogDeviceState(
            fileURL: dir.appendingPathComponent("stranger-state.json"))
        cache = RegistryCache(
            fileURL: dir.appendingPathComponent("registry-cache.json"),
            identity: "test")
        memory = AdmissionMemory(
            fileURL: dir.appendingPathComponent("admission-memory.json"),
            identity: "test")
        Document.registryCacheForTesting = cache
        Document.admissionMemoryForTesting = memory
    }

    override func tearDown() async throws {
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        // The fixtures below chmod a file to nothing; put it back or the
        // removal leaves the fixture behind (the $TMPDIR leak, 2026-09-11).
        for url in unreadable {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: url.path)
        }
        unreadable = []
        if let projectURL { try? FileManager.default.removeItem(at: projectURL) }
        projectURL = nil
    }

    // MARK: - Fixtures

    @discardableResult
    private func beThisMac() -> LocalIdentities {
        let identities = LocalIdentities.forTesting(author: .softwareForTesting())
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: projectURL.appendingPathComponent("op-log-state.json"))
        return identities
    }

    private var docURL: URL { projectURL.appendingPathComponent("manuscript/c1.md") }
    private var manifestURL: URL {
        projectURL.appendingPathComponent(ProjectManifest.fileName)
    }

    private func manifestBytes() throws -> Data { try Data(contentsOf: manifestURL) }

    /// A book written by an older build, so the gate has something to do.
    /// Called AFTER the open: since told-not-silent plan 4 the open raises
    /// every book to this build's number, so a book below the narrowing
    /// number under an open store is one an older Mac's save lowered.
    ///
    /// The store's own heal is held from here on: it is started unawaited and
    /// would raise a narrowed book whenever it got round to it, over whatever
    /// the verb under test did or did not write (CI, 2027-01-01).
    private func manifestFromAnOlderBuild(under store: DocumentStore) throws {
        store.holdsTheSchemaHealForTesting = true
        var manifest = try ProjectManifest.makeDecoder()
            .decode(ProjectManifest.self, from: Data(contentsOf: manifestURL))
        manifest.schemaVersion = ProjectManifest.narrowingSchemaVersion - 1
        try ProjectManifest.makeEncoder().encode(manifest).write(to: manifestURL)
    }

    private func manifestSchemaOnDisk() throws -> Int {
        try ProjectManifest.makeDecoder()
            .decode(ProjectManifest.self, from: Data(contentsOf: manifestURL))
            .schemaVersion
    }

    private func registry() throws -> Registry {
        try RegistryReader.load(projectURL: projectURL)
    }

    private func events() throws -> [PermitEvent] {
        try registry().events.sorted { $0.event < $1.event }
    }

    private func writeStrangerFile(docId: String, opIds: [String]) async throws {
        let store = OpLogStore(
            projectURL: projectURL, identity: stranger, state: strangerState)
        for id in opIds {
            try await store.append(Op(
                opId: id, docId: docId, at: Date(timeIntervalSince1970: 0),
                device: stranger.deviceId, session: "s", kind: .typingBurst,
                changes: [.init(paragraphId: "aaaa", prior: nil, next: id)],
                sequence: ["aaaa"]))
        }
        _ = try await store.sealChain(docId: docId)
    }

    /// **A file only the WHOLE-BOOK sweep reads, and cannot.**
    ///
    /// The one observable difference between *the photograph was taken* and
    /// *it was not* is the sweep's own refusal — and it has to be a refusal the
    /// PERSON sweep does not share, or the test cannot tell the two sweeps
    /// apart. `seenPositions` skips a file whose slug is not the subject's
    /// before it reads a byte (`positions`' `slugs.contains(slug)` guard);
    /// `unattributablePositions` reads every stream in the book. So: a third
    /// machine's op-log file, present and unreadable.
    ///
    /// (An unreadable `.maugham/translations` — the fixture the P3a admission
    /// tests use — refuses BOTH, because the mark sweep lists that folder too.
    /// It proved nothing about which sweep ran.)
    private func makeTheWholeBookSweepRefuse(docId: String) throws {
        let ghost = projectURL.appendingPathComponent(
            ".maugham/ops/\(docId).ghostmac-0badf00d.jsonl")
        try Data("{}\n".utf8).write(to: ghost)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: ghost.path)
        unreadable.append(ghost)
    }

    /// Files this suite made unreadable, put back in `tearDown` so the fixture
    /// can be removed.
    private var unreadable: [URL] = []

    /// The piece's id **without opening it** (fix round 1, C2).
    ///
    /// `docId()` below LOADS the document, and on this Mac — the root, an
    /// author of the whole book — a load of a piece with no history bootstraps
    /// it. That is a book author writing the piece's text, which is exactly
    /// what makes §4.5 stop applying: the piece becomes claimed and her lines
    /// are refused rather than held. So a test about the unclaimed case has to
    /// learn the id from the manifest and leave the file alone.
    private func pieceIdFromManifest() throws -> String {
        let manifest = try ProjectManifest.makeDecoder()
            .decode(ProjectManifest.self, from: Data(contentsOf: manifestURL))
        return try XCTUnwrap(
            TreeWalk.collect(in: manifest.structure) { $0.type == .document }
                .first?.id)
    }

    private func docId() async throws -> String {
        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil)
        let id = doc.docId
        await doc.close()
        return id
    }

    // MARK: - A reviewer admission writes the rung, the photograph and the gate

    func test_admittingAReviewerWritesTheRungTheSnapshotAndTheGate() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        try manifestFromAnOlderBuild(under: store)
        try await writeStrangerFile(docId: try await docId(), opIds: ["02"])

        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .reviewer, pieces: []))

        let event = try XCTUnwrap(try events().last)
        XCTAssertEqual(event.subject, stranger.fingerprint)
        XCTAssertEqual(event.kind, .admitted)
        XCTAssertEqual(Permit(event: event), .reviewer,
                       "the rung the sheet asked for is the rung the book records")
        XCTAssertNotNil(event.unsigned,
                        "a narrowing event carries the book's photograph")
        XCTAssertEqual(
            try manifestSchemaOnDisk(), ProjectManifest.narrowingSchemaVersion,
            "and older builds are shut out before the event exists")
        XCTAssertEqual(try registry().person(stranger.fingerprint)?.role,
                       Permit.reviewerRole)
    }

    func test_admittingAnAuthorOfSomePiecesWritesTheList() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        try await writeStrangerFile(docId: piece, opIds: ["02"])

        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .somePieces, pieces: [piece]))

        let event = try XCTUnwrap(try events().last)
        XCTAssertEqual(Permit(event: event), .author(.pieces([piece])))
    }

    /// **The ordinary admission is untouched** — no photograph, no gate, and
    /// the manifest byte-identical. Every admission before this milestone was
    /// this one, and the default the sheet opens on still is.
    func test_anAdmissionOfAnAuthorOfTheWholeBookPaysForNothing() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        try manifestFromAnOlderBuild(under: store)
        let piece = try await docId()
        try await writeStrangerFile(docId: piece, opIds: ["02"])
        let before = try manifestBytes()
        // The photograph, if one were taken, would refuse over this file.
        try makeTheWholeBookSweepRefuse(docId: piece)

        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .wholeBook, pieces: []))

        XCTAssertEqual(try manifestBytes(), before, "nothing gates")
        XCTAssertNil(try events().last?.unsigned, "and nothing is photographed")
        XCTAssertNotNil(try registry().person(stranger.fingerprint))
    }

    // MARK: - Ruling Q: one photograph per book (P3c Task 7, carry 7)

    /// An unsealed, chained stream — the shape a Mac with no Secure Enclave
    /// writes, or a signing Mac before its first seal has synced — at
    /// `<docId>.ghostmac.jsonl`. Appends when the file exists, so a test can
    /// grow it after a narrowing.
    private func appendToUnsignedStream(docId: String, opIds: [String]) throws -> URL {
        let url = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: DeviceSlug.unsafeForTesting("ghostmac"),
            in: projectURL)
        var bytes = (try? Data(contentsOf: url)) ?? Data()
        var head = bytes.split(separator: 0x0A, omittingEmptySubsequences: true)
            .last.map { OpLogChain.lineHash(Data($0)) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        for id in opIds {
            let element = try encoder.encode(Op(
                opId: id, docId: docId, at: Date(timeIntervalSince1970: 0),
                device: "author-ghostmac", session: "s", kind: .typingBurst,
                changes: [.init(paragraphId: "aaaa", prior: nil, next: id)],
                sequence: ["aaaa"]))
            let line = OpLogChain.chainedLine(
                elementJSON: element, prev: head ?? OpLogChain.genesis)
            bytes.append(line)
            bytes.append(0x0A)
            head = OpLogChain.lineHash(line)
        }
        try bytes.write(to: url, options: .atomic)
        return url
    }

    private func lines(of url: URL) throws -> [Data] {
        try Data(contentsOf: url)
            .split(separator: 0x0A, omittingEmptySubsequences: true)
            .map { Data($0) }
    }

    /// **A later narrowing carries the governing photograph forward, and
    /// sweeps nothing** (Ruling Q). Three pins over one real book:
    ///
    /// 1. *No sweep ran* on the second narrowing — the observer counts one,
    ///    the first's — and its event carries the FIRST's photograph, although
    ///    the unsigned stream has grown since and a fresh sweep would have
    ///    drawn the line further on.
    /// 2. **The skew.** The second event with an `at` EARLIER than the first's
    ///    — two adopted roots whose clocks disagree, or a clock that stepped
    ///    back — is the one `UnsignedSnapshot.governing` picks, and it judges
    ///    every line exactly as the true first does: the P1-era text stays
    ///    applied (*old*), the line written after it stays held (*new*).
    /// 3. **The sync order.** A fresh Mac holding only the second event — its
    ///    sync delivered that file first — judges the same.
    func test_aLaterNarrowingCarriesTheGoverningPhotographAndSweepsNothing() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        let ghost = try appendToUnsignedStream(docId: piece, opIds: ["g1", "g2"])

        // This folder's own count (Task 9: keyed and locked, so no other
        // test's sweep can land in it and nothing needs clearing).
        let url = projectURL!
        let baseline = DocumentStore.unsignedSweepsForTesting.count(in: url)
        struct Sweeps { let url: URL; let baseline: Int
            var value: Int { DocumentStore.unsignedSweepsForTesting.count(in: url) - baseline }
        }
        let sweeps = Sweeps(url: url, baseline: baseline)

        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .reviewer, pieces: []))
        XCTAssertEqual(sweeps.value, 1, "premise: the first narrowing sweeps")
        let first = try XCTUnwrap(try events().last)
        let photographed = try XCTUnwrap(first.unsigned)
        XCTAssertNotNil(photographed[try XCTUnwrap(PermitMark.streamKey(of: ghost))],
                        "premise: the first photograph names the ghost stream")

        // The unsigned stream writes on after the first narrowing.
        _ = try appendToUnsignedStream(docId: piece, opIds: ["g3"])

        let kim = LocalIdentities.softwareForTesting().author
        _ = try await store.admit(
            device: kim.fingerprint, label: "Kim", ownName: "Kim’s Mac",
            permit: PermitControl.permit(for: .reviewer, pieces: []))
        let second = try XCTUnwrap(try events().first { $0.subject == kim.fingerprint })

        // 1. No sweep, and the governor's own photograph.
        XCTAssertEqual(sweeps.value, 1, "the second narrowing swept nothing")
        XCTAssertEqual(second.unsigned, photographed,
                       "it carries the governing photograph forward")

        // 2. The skewed later event governs, and judges as the first does.
        let key = try XCTUnwrap(PermitMark.streamKey(of: ghost))
        let ghostLines = try lines(of: ghost)
        func judged(_ events: [PermitEvent]) throws -> [PermitMark.Judgement.Side] {
            try XCTUnwrap(UnsignedSnapshot.governing(events: events))
                .side(streamKey: key, fileIsSegmentWithDigest: nil,
                      lines: ghostLines).sides
        }
        let truth = try judged([first])
        XCTAssertEqual(truth, [.old, .old, .new],
                       "premise: g1 and g2 are P1-era text, g3 is held")
        let skewed = PermitEvent(
            event: second.event, kind: second.kind, subject: second.subject,
            role: second.role, scope: second.scope, pieces: second.pieces,
            mark: second.mark, unsigned: second.unsigned,
            at: first.at.addingTimeInterval(-60), by: second.by)
        XCTAssertEqual(UnsignedSnapshot.governing(events: [first, skewed])?.event,
                       skewed.event, "premise: the skewed later event governs")
        XCTAssertEqual(try judged([first, skewed]), truth,
                       "a clock that reads earlier cannot move the cliff")

        // 3. A fresh Mac that has only the later event.
        XCTAssertEqual(try judged([second]), truth,
                       "nor can the order the files happened to sync in")
    }

    // MARK: - Minor 7: no sweep, no gate, where no event will be written

    /// **`admit` over somebody already standing here moves no permit** — Core
    /// carries their own stored role back into their record and writes no
    /// event at all. So the two prices of a narrowing act must not be paid:
    /// the book must not be gated, and the project's op log must not be swept.
    ///
    /// The sweep is observed by making it REFUSE: a folder it cannot read
    /// throws, and an act that swept would fail here. It succeeds.
    func test_anAdmitOverAStandingPersonSweepsNothingAndGatesNothing() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        try manifestFromAnOlderBuild(under: store)
        let piece = try await docId()
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac")
        let before = try manifestBytes()
        let eventsBefore = try events().map(\.event)
        try makeTheWholeBookSweepRefuse(docId: piece)

        // The same device, a corrected machine name, and a permit that would
        // narrow the book if this act installed one. It does not.
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam",
            ownName: "Sam’s new Mac",
            permit: PermitControl.permit(for: .reviewer, pieces: []))

        XCTAssertEqual(try manifestBytes(), before,
                       "a rename does not shut older builds out of the book")
        XCTAssertEqual(try events().map(\.event), eventsBefore,
                       "and it writes no permit event")
        XCTAssertEqual(try registry().person(stranger.fingerprint)?.role,
                       Permit.authorRole,
                       "a standing person's permit is changePermit's to move")
        XCTAssertEqual(try registry().person(stranger.fingerprint)?.ownName,
                       "Sam’s new Mac", "the rename itself still happened")
    }

    /// **The converse, so the saving cannot quietly widen**: the same narrowing
    /// permit over somebody NOT standing here does sweep, and refuses over the
    /// same unreadable folder with nothing written.
    func test_theSameNarrowingOverAStrangerStillSweepsAndRefusesLoudly() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        try manifestFromAnOlderBuild(under: store)
        let before = try manifestBytes()
        try makeTheWholeBookSweepRefuse(docId: try await docId())

        do {
            _ = try await store.admit(
                device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
                permit: PermitControl.permit(for: .reviewer, pieces: []))
            XCTFail("a book this Mac could only half read must not be narrowed")
        } catch let error as RegistryAdmissionError {
            guard case .historyUnreadable(let name, let act) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(act, .admission)
            XCTAssertTrue(name.contains("ghostmac"),
                          "the refusal names the file the photograph tripped "
                          + "on, which is one the person sweep never reads: "
                          + "\(name)")
        }

        XCTAssertEqual(try manifestBytes(), before, "and nothing was gated")
        XCTAssertNil(try registry().person(stranger.fingerprint))
    }

    /// **A REVOKED record is not a standing one** — a re-admission is the
    /// revocation's inverse and installs the permit it is given, so it pays
    /// both prices. This is also the store-side drive of the P3a pin that a P2
    /// author let back in as a reviewer keeps the chapters she wrote.
    func test_readmittingSomebodyRevokedAsAReviewerWritesTheRungAndThePhotograph()
        async throws
    {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        try manifestFromAnOlderBuild(under: store)
        let piece = try await docId()
        try await writeStrangerFile(docId: piece, opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac")
        _ = try await store.revoke(person: stranger.fingerprint)

        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .reviewer, pieces: []))

        let event = try XCTUnwrap(try events().last)
        XCTAssertEqual(event.kind, .readmitted,
                       "never `admitted` — an admitted event's permit would "
                       + "reach back through everything she ever wrote")
        XCTAssertEqual(Permit(event: event), .reviewer)
        XCTAssertNotNil(event.unsigned)
        XCTAssertFalse(event.mark.isEmpty,
                       "and the mark says where the new permit begins")
        XCTAssertEqual(
            try manifestSchemaOnDisk(), ProjectManifest.narrowingSchemaVersion)
    }

    // MARK: - The silent admission stays outside all of it (Task 3's carry)

    /// **`admitRemembered` admits book authors and nothing else.** It reaches
    /// Core directly, with no Mac store between it and the folder, so it is
    /// outside the gate by construction — which is harmless exactly as long as
    /// it can never narrow a book. Both halves pinned: the record it writes is
    /// an author of the whole book, and the manifest is byte-identical.
    func test_aRememberedAdmissionIsABookAuthorAndGatesNothing() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        try manifestFromAnOlderBuild(under: store)
        try await writeStrangerFile(docId: try await docId(), opIds: ["02"])
        memory.remember(
            stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            at: Date(timeIntervalSince1970: 1))
        // `RegistryPresence.admitRemembered` walks the folder's DEVICE
        // records: a key no record names cannot be silently admitted, because
        // there is nothing there to have remembered.
        try RegistryWriter.write(
            DeviceRecord(
                device: stranger.fingerprint, name: "Sam’s Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: stranger.fingerprint],
                madeAt: Date(timeIntervalSince1970: 5)),
            signedBy: stranger, in: projectURL)
        let before = try manifestBytes()

        let admitted = await store.admitRemembered()

        XCTAssertEqual(admitted.map(\.person), [stranger.fingerprint])
        let record = try XCTUnwrap(try registry().person(stranger.fingerprint))
        XCTAssertEqual(
            Permit.parse(role: record.role, scope: record.scope,
                         pieces: record.pieces),
            .author(.book),
            "a device let in without being asked about is let in whole")
        XCTAssertEqual(try manifestBytes(), before)
        XCTAssertNil(try events().last?.unsigned)
    }

    // MARK: - The union the sheet decides from

    /// **The held-lines union carries the stream each holder was held in** —
    /// the fact `AdmissionDecision.standing` needs and the one only a file can
    /// supply.
    func test_theHeldLinesUnionNamesTheStreamTheLinesWereHeldIn() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil)
        let id = doc.docId
        await doc.close()
        try await writeStrangerFile(docId: id, opIds: ["02"])

        let held = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil)
        store.register(document: held, for: "manuscript/c1.md")

        let union = store.heldLines()
        XCTAssertEqual(union.counts[stranger.fingerprint], 1)
        XCTAssertEqual(
            union.streams[stranger.fingerprint],
            [stranger.slug.raw],
            "the slug of the file her lines are in, which is what says "
            + "whether her key is a person's at all")
        XCTAssertEqual(store.heldLinesByDevice(), union.counts,
                       "one walk, two readers")
        // **And what those lines ARE, in which piece** (P3b smoke find F2):
        // the load's description, joined to the docId only this fold knows.
        let what = try XCTUnwrap(union.waiting[stranger.fingerprint]?[id])
        XCTAssertEqual(what.phrase?.text, "1 paragraph")
        XCTAssertEqual(what.peek, "02")
        let order = [(id: id, title: "Chapter 1")]
        XCTAssertEqual(
            AdmissionWaiting.describe(
                holder: stranger.fingerprint, waiting: union.waiting,
                captures: union.captures, order: order)?.line,
            "1 paragraph waiting in \u{201C}Chapter 1\u{201D}")
        await held.close()
    }

    // MARK: - P3b Task 5: the pane's verbs, driven from the store

    /// **The pane's verb reaches every machine of one writer** — and the
    /// single-record primitive is never what a surface presses (the census in
    /// `TripwireGrepTests` is the other half of this).
    func test_thepanesPermitChangeMovesEveryRecordUnderOneLabel() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let herPhone = DeviceIdentity.softwareForTesting()
        try await writeStrangerFile(docId: try await docId(), opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac")
        _ = try await store.admit(
            device: herPhone.fingerprint, label: "Sam", ownName: "Sam’s iPhone")

        _ = try await store.changePermit(
            everyRecordOf: stranger.fingerprint, to: .reviewer)

        let registry = try self.registry()
        XCTAssertEqual(registry.person(stranger.fingerprint)?.role,
                       Permit.reviewerRole)
        XCTAssertEqual(registry.person(herPhone.fingerprint)?.role,
                       Permit.reviewerRole,
                       "her phone moved too, or she goes on writing from it")
    }

    // MARK: - The question reaches a window (fix round 1, C2)

    /// **A piece start is ANNOUNCED.** Before this the only trigger was the
    /// stranger narrowing, and a person who may write some of this book is not
    /// a stranger — so §4.5's question had no way of reaching a window
    /// mid-session at all, which is to say it was never shown to anybody.
    ///
    /// Asserted on the EVENT rather than on a mounted sheet (tripwire 33): the
    /// post is the wiring, and what the window then does with it is
    /// `LoadQuestions`', pinned without a window of its own.
    func test_aPieceStartAnnouncesItselfToTheWindow() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try pieceIdFromManifest()
        try await writeStrangerFile(docId: piece, opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .somePieces, pieces: ["ch-A"]))

        var posts = 0
        let token = NotificationCenter.default.addObserver(
            forName: Notification.Name.maughamAdmissionRequested, object: nil,
            queue: .main) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        // A load of the piece she opened: the walk stamps her on it, and
        // registering the finished load is what tells the window.
        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil)
        store.register(document: doc, for: "manuscript/c1.md")
        XCTAssertFalse(doc.startedAPiece.isEmpty, "the walk said so")
        XCTAssertEqual(posts, 1, "and the window was told once")

        // **A second load of the same document does not ask again.** The
        // memory is per (holder, piece) and is never emptied.
        store.register(document: doc, for: "manuscript/c1.md")
        XCTAssertEqual(posts, 1)
        await doc.close()
    }

    /// **A question the writer has already closed never posts.** *Not now* is
    /// remembered on this Mac for good; a load that finds the same held span
    /// says nothing about it.
    func test_aPieceQuestionPutOffIsNeverAnnouncedAgain() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try pieceIdFromManifest()
        try await writeStrangerFile(docId: piece, opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .somePieces, pieces: ["ch-A"]))
        store.notNowAboutPiece(person: stranger.fingerprint, docId: piece)

        var posts = 0
        let token = NotificationCenter.default.addObserver(
            forName: Notification.Name.maughamAdmissionRequested, object: nil,
            queue: .main) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        let doc = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil)
        store.register(document: doc, for: "manuscript/c1.md")
        XCTAssertFalse(doc.startedAPiece.isEmpty, "it is still held")
        XCTAssertEqual(posts, 0, "and the writer has already been asked")
        await doc.close()
    }

    // MARK: - Option A end to end (P3c plan 2 Task 4)

    /// One Mac of this two-Mac book: whose keys, and what it remembers.
    private struct Mac {
        let identities: LocalIdentities
        let state: OpLogDeviceState
        let cache: RegistryCache
        let memory: AdmissionMemory
    }

    /// Point every load seam at `mac`, as if the next call ran there.
    private func be(_ mac: Mac) {
        Document.localIdentitiesForTesting = mac.identities
        Document.deviceStateForTesting = mac.state
        Document.registryCacheForTesting = mac.cache
        Document.admissionMemoryForTesting = mac.memory
    }

    /// This Mac as the book's root (the first Mac in an empty book writes the
    /// root record at open) and the stranger as an author of `ch-A` only.
    private func aRootAndHer() async throws -> (root: Mac, her: Mac, rootStore: DocumentStore) {
        let rootIds = beThisMac()
        let root = Mac(
            identities: rootIds, state: try XCTUnwrap(Document.deviceStateForTesting),
            cache: cache, memory: memory)
        let rootStore = try await DocumentStore.open(url: projectURL)
        _ = try await rootStore.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .somePieces, pieces: ["ch-A"]))
        // Her Mac's own DEVICE record is deliberately NOT written: the
        // manifest recording her as starter arrives before it (Ruling M).
        // The root's person record for her is what this register knows her by.
        let her = Mac(
            identities: strangerDevice, state: strangerState,
            cache: RegistryCache(
                fileURL: projectURL.appendingPathComponent("her-cache.json"),
                identity: stranger.fingerprint),
            memory: AdmissionMemory(
                fileURL: projectURL.appendingPathComponent("her-memory.json"),
                identity: stranger.fingerprint))
        return (root, her, rootStore)
    }

    private func load(_ url: URL, session: String) async throws -> Document {
        try await Document.load(
            url: url, actor: .author, session: session, presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
    }

    private func occurrences(of text: String, in doc: Document) -> Int {
        doc.displayText.components(separatedBy: text).count - 1
    }

    /// **She starts a piece and writes it while the root decides; the root
    /// waits for a piece it did not start** (OA-1, OA-2, OA-3; Review Focus 2
    /// and 4). Real disk, two identities, every step through the production
    /// door:
    ///
    /// 1. She creates X on her Mac: the manifest ON DISK records her as its
    ///    starter before anything opens it (the creation saves first).
    /// 2. Her load opens it, she types, and her own Mac applies her words.
    /// 3. The root opens X before her ops have arrived: it WAITS and mints
    ///    nothing (OA-2) — the `.md` beside it is not truth (tripwire 20).
    /// 4. Her ops arrive: the root holds them and is asked; her Mac is not.
    /// 5. *Theirs*: both Macs apply her words, exactly once.
    func test_sheStartsAPieceAndWritesItWhileTheRootWaitsAndThenDecides() async throws {
        let (root, her, rootStore) = try await aRootAndHer()
        let words = "Her first words in the orchard."

        // 1. She creates X.
        be(her)
        let herProject = try await ProjectStore.load(from: projectURL)
        let x = try await herProject.addStructureItem(
            parentId: nil, title: "The Orchard", kind: .document(.markdown))
        XCTAssertEqual(x.startedBy, her.identities.author.deviceId)
        XCTAssertEqual(
            OpLogStore.startedBy(ofPiece: x.id, in: projectURL),
            her.identities.author.deviceId,
            "saved before its first open: her own load reads the disk")
        let xURL = projectURL.appendingPathComponent(try XCTUnwrap(x.path))

        // 2. Her load, and she types.
        let typing = try await load(xURL, session: "her")
        XCTAssertTrue(typing.mayWriteItsText, "hers to write while the root decides")
        XCTAssertEqual(Posture(typing.localWritePermit).reason, .waitingToBeClaimed)
        typing.setFullText(words)
        try await typing.flushBurstNow()
        await typing.close()
        // The derived render, as iCloud would carry it ahead of the ops.
        try Data((words + "\n").utf8).write(to: xURL)
        let reread = try await load(xURL, session: "her-2")
        XCTAssertEqual(occurrences(of: words, in: reread), 1, "her Mac applies her words")
        await reread.close()
        let herFiles = OpLogStore.opLogFileURLs(forDocId: x.id, in: projectURL)
        XCTAssertFalse(herFiles.isEmpty)

        // 3. The root opens X before her ops arrive.
        let aside = projectURL.appendingPathComponent("not-yet-synced", isDirectory: true)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        for file in herFiles {
            try FileManager.default.moveItem(
                at: file, to: aside.appendingPathComponent(file.lastPathComponent))
        }
        be(root)
        do {
            let minted = try await load(xURL, session: "root")
            await minted.close()
            XCTFail("the root minted an opening in a piece it did not start")
        } catch let error as DocumentLoadError {
            XCTAssertEqual(error, .waitingForPiece(docId: x.id, from: "Sam"),
                           "and names who it is waiting for — the starter, "
                           + "never this Mac's own root label (fix round 1, M2)")
            XCTAssertEqual(
                Document.waitingSentence(error, docId: x.id, in: projectURL, noun: .piece),
                "Waiting for this piece to arrive from Sam.")
        }
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: x.id, in: projectURL).isEmpty,
                      "nothing minted on the root's Mac")

        // 4. Her ops arrive.
        for file in herFiles {
            try FileManager.default.moveItem(
                at: aside.appendingPathComponent(file.lastPathComponent), to: file)
        }
        let asked = try await load(xURL, session: "root-2")
        XCTAssertEqual(asked.startedAPiece, [stranger.fingerprint], "the root holds them")
        XCTAssertEqual(occurrences(of: words, in: asked), 0)
        rootStore.register(document: asked, for: try XCTUnwrap(x.path))
        let held = rootStore.heldLines()
        XCTAssertEqual(
            NewPieceModifier.questions(
                held: held, registry: try registry(), titles: [x.id: x.title],
                declined: [], thisDevice: root.identities.author.fingerprint)
                .map(\.docId),
            [x.id], "and the root is asked")
        XCTAssertEqual(
            NewPieceModifier.questions(
                held: held, registry: try registry(), titles: [x.id: x.title],
                declined: [], thisDevice: her.identities.author.fingerprint),
            [], "her own Mac is never asked about herself")
        await asked.close()

        // 5. Theirs.
        _ = try await rootStore.pieceIsTheirs(person: stranger.fingerprint, docId: x.id)
        let onTheRoot = try await load(xURL, session: "root-3")
        XCTAssertEqual(occurrences(of: words, in: onTheRoot), 1, "the root applies, once")
        XCTAssertTrue(onTheRoot.startedAPiece.isEmpty)
        await onTheRoot.close()
        be(her)
        let onHers = try await load(xURL, session: "her-3")
        XCTAssertEqual(occurrences(of: words, in: onHers), 1, "her Mac too, once")
        XCTAssertNil(Posture(onHers.localWritePermit).reason,
                     "hers now: nothing is waiting")
        XCTAssertTrue(onHers.mayWriteItsText)
        await onHers.close()
    }

    // MARK: - Ruling U (fix wave): the root's hand in her unclaimed piece

    /// Steps 1–2 of the end-to-end test above: she creates *The Orchard* on
    /// her Mac and writes in it, so her lines are on disk for the root.
    private func sheStartsTheOrchard(
        _ her: Mac, words: String
    ) async throws -> (item: StructureItem, url: URL) {
        be(her)
        let herProject = try await ProjectStore.load(from: projectURL)
        let x = try await herProject.addStructureItem(
            parentId: nil, title: "The Orchard", kind: .document(.markdown))
        let xURL = projectURL.appendingPathComponent(try XCTUnwrap(x.path))
        let typing = try await load(xURL, session: "her")
        typing.setFullText(words)
        try await typing.flushBurstNow()
        await typing.close()
        try Data((words + "\n").utf8).write(to: xURL)
        return (x, xURL)
    }

    /// **After *Not now*, the root's editor over her piece YIELDS to her —
    /// and *Edit Anyway* is how he claims it on purpose** (Ruling U; the
    /// whole-branch review's C1). Real disk, two identities, both directions:
    ///
    /// 1. The root holds her lines and is asked; he presses *Not now*.
    /// 2. His posture on the piece yields to its starter: the editor offers
    ///    no writing verb, the standing line says whose piece is unsettled
    ///    and offers Edit Anyway — in every window of his, and at the acting
    ///    door as well as the drawing one.
    /// 3. Her lines are still held, and still askable in People & Devices.
    /// 4. Edit Anyway, in ONE window: that window offers his words again, a
    ///    second window still yields. He types; her words are set aside on
    ///    his Mac and on hers (§4.5 — he chose it), and nothing yields any
    ///    more.
    func test_afterNotNowTheRootYieldsToHerAndEditAnywayClaimsThePiece() async throws {
        let (root, her, rootStore) = try await aRootAndHer()
        let words = "Her week in the orchard."
        let (x, xURL) = try await sheStartsTheOrchard(her, words: words)

        // 1. The root holds her lines, is asked, and puts it off.
        be(root)
        let held = try await load(xURL, session: "root")
        XCTAssertEqual(held.startedAPiece, [stranger.fingerprint])
        XCTAssertEqual(occurrences(of: words, in: held), 0)
        rootStore.register(document: held, for: try XCTUnwrap(x.path))
        rootStore.notNowAboutPiece(person: stranger.fingerprint, docId: x.id)

        // 2. The yield — acting door and drawing door alike.
        let acting = await rootStore.settledPosture(forDocId: x.id)
        XCTAssertEqual(acting.reason, .yieldingToItsStarter("Sam"))
        XCTAssertFalse(acting.allows(.writeText), "no stray keystroke claims it")
        XCTAssertTrue(acting.allows(.annotate))
        let drawn = rootStore.posture(forDocId: x.id)
        XCTAssertEqual(drawn.reason, .yieldingToItsStarter("Sam"))
        let line = try XCTUnwrap(PostureStandingLine.line(
            for: drawn, title: x.title, docId: x.id))
        XCTAssertEqual(line.sentence(root: nil),
                       "Sam started this piece — it isn’t settled whose it is yet.")
        XCTAssertTrue(line.offersEditAnyway)
        let secondWindow = try await DocumentStore.open(url: projectURL)
        let elsewhere = await secondWindow.settledPosture(forDocId: x.id)
        XCTAssertEqual(elsewhere.reason, .yieldingToItsStarter("Sam"),
                       "every window of his yields until he says otherwise")

        // 3. Still held, still askable.
        await held.close()
        let stillHeld = try await load(xURL, session: "root-2")
        XCTAssertEqual(stillHeld.startedAPiece, [stranger.fingerprint], "held, not set aside")
        rootStore.register(document: stillHeld, for: try XCTUnwrap(x.path))
        XCTAssertEqual(
            LoadQuestions.newPieces(
                held: rootStore.heldLines(), registry: try registry(),
                titles: [x.id: x.title], declined: [],
                me: root.identities.author.fingerprint).map(\.docId),
            [x.id], "the question still stands — Not now only stopped the announcing")

        // 4. Edit Anyway, in this window only — and he types.
        rootStore.overrideYield(docId: x.id)
        let overridden = await rootStore.settledPosture(forDocId: x.id)
        XCTAssertNil(overridden.reason)
        XCTAssertTrue(overridden.allows(.writeText))
        let stillYielding = await secondWindow.settledPosture(forDocId: x.id)
        XCTAssertEqual(stillYielding.reason, .yieldingToItsStarter("Sam"),
                       "per window, per session")
        stillHeld.setFullText("TODO — outline")
        try await stillHeld.flushBurstNow()
        await stillHeld.close()

        let claimed = try await load(xURL, session: "root-3")
        XCTAssertEqual(occurrences(of: words, in: claimed), 0)
        XCTAssertTrue(claimed.startedAPiece.isEmpty,
                      "her lines are set aside now, not held — §4.5, and he chose it")
        XCTAssertNil(claimed.localWritePermit.unsettledStarter,
                     "and there is nothing left to yield over")
        await claimed.close()
        be(her)
        let onHers = try await load(xURL, session: "her-2")
        XCTAssertEqual(occurrences(of: words, in: onHers), 0, "set aside on her Mac too")
        XCTAssertFalse(onHers.localWritePermit.writesAsItsStarter)
        await onHers.close()
    }

    /// The root, holding her lines over *The Orchard*, puts the question off —
    /// and admits a colleague ("Kit") as an author of the whole book, whose
    /// Mac can then write into the piece.
    private func theRootYieldsToHerWithKitAdmitted() async throws -> (
        rootStore: DocumentStore, doc: Document, docId: String,
        kit: DeviceIdentity, kitState: OpLogDeviceState
    ) {
        let (root, her, rootStore) = try await aRootAndHer()
        let (x, xURL) = try await sheStartsTheOrchard(her, words: "Her week in the orchard.")
        be(root)
        let held = try await load(xURL, session: "root")
        rootStore.register(document: held, for: try XCTUnwrap(x.path))
        rootStore.notNowAboutPiece(person: stranger.fingerprint, docId: x.id)
        let kit = DeviceIdentity.softwareForTesting()
        _ = try await rootStore.admit(
            device: kit.fingerprint, label: "Kit", ownName: "Kit’s Mac")
        await rootStore.postureSettled()
        XCTAssertNotNil(held.localWritePermit.unsettledStarter, "premise: unsettled")
        XCTAssertEqual(rootStore.posture(forDocId: x.id).reason,
                       .yieldingToItsStarter("Sam"), "premise: the root yields")
        let kitState = OpLogDeviceState(
            fileURL: projectURL.appendingPathComponent("kit-state.json"))
        return (rootStore, held, x.id, kit, kitState)
    }

    /// **Another book author's text arriving lifts the yield at that
    /// re-read** (Ruling U; Review Focus 4). The root pressed *Not now*; Kit's
    /// words for the piece arrive as a file Kit's Mac wrote, and
    /// `reReadAfterExternalChange` runs — no reopen, no trust change. A book
    /// author has now written the piece's text, so it is no longer a piece
    /// nobody has claimed: the stamp's `unsettledStarter` goes, the drawn
    /// posture stops yielding, and the epoch moves so every surface redraws.
    func test_anotherBookAuthorsTextArrivingLiftsTheYieldAtTheReRead() async throws {
        let (rootStore, doc, docId, kit, kitState) = try await theRootYieldsToHerWithKitAdmitted()
        let epoch = rootStore.postureEpoch

        let kitStore = OpLogStore(projectURL: projectURL, identity: kit, state: kitState)
        let added = ParagraphID.mintUnique(excluding: Set(doc.sequence))
        try await kitStore.append(Op(
            opId: ULID.generate(), docId: docId, at: Date(),
            device: kit.deviceId, session: "kit", kind: .typingBurst,
            changes: [.init(paragraphId: added, prior: nil, next: "Kit’s line.")],
            sequence: doc.sequence + [added]))
        _ = try await kitStore.sealChain(docId: docId)
        try await rootStore.reReadAfterExternalChange(doc)

        XCTAssertTrue(doc.displayText.contains("Kit’s line."), "premise: applied")
        XCTAssertNil(doc.localWritePermit.unsettledStarter, "the stamp followed the lines")
        XCTAssertGreaterThan(rootStore.postureEpoch, epoch, "and every surface redraws")
        XCTAssertNotEqual(rootStore.posture(forDocId: docId).reason,
                          .yieldingToItsStarter("Sam"), "the yield is lifted")
        await doc.close()
    }

    /// **The converse: an unrelated re-read keeps the yield.** Kit's Mac
    /// takes a checkpoint of the piece — applied, past the echo guard, but no
    /// book author has written its TEXT, so it is still nobody's: the
    /// re-stamp is asked and answers as before, and nothing redraws.
    func test_anUnrelatedReReadOnAYieldingPieceKeepsTheYield() async throws {
        let (rootStore, doc, docId, kit, kitState) = try await theRootYieldsToHerWithKitAdmitted()
        let epoch = rootStore.postureEpoch
        let applied = doc.externalChangesApplied
        let restamps = doc.starterRestampsForTesting

        let kitStore = OpLogStore(projectURL: projectURL, identity: kit, state: kitState)
        try await kitStore.append(Op(
            opId: ULID.generate(), docId: docId, at: Date(),
            device: kit.deviceId, session: "kit", kind: .checkpoint, changes: []))
        _ = try await kitStore.sealChain(docId: docId)
        try await rootStore.reReadAfterExternalChange(doc)

        XCTAssertGreaterThan(doc.externalChangesApplied, applied, "premise: applied")
        XCTAssertGreaterThan(doc.starterRestampsForTesting, restamps,
                             "the re-stamp was ASKED — so what follows is its answer, not a skip")
        XCTAssertNotNil(doc.localWritePermit.unsettledStarter, "still nobody's")
        XCTAssertEqual(rootStore.postureEpoch, epoch, "nothing redraws")
        XCTAssertEqual(rootStore.posture(forDocId: docId).reason,
                       .yieldingToItsStarter("Sam"), "the yield stands")
        await doc.close()
    }

    /// ***Theirs* ends the unsettled yield** (Ruling U, the other direction):
    /// the piece joins her scope, so it is hers — the root's posture then
    /// yields to its OWNER, plan 1's ordinary cooperative yield (*This is
    /// Sam's piece*), and never again says it is unsettled.
    func test_afterTheirsTheRootNoLongerYieldsAsIfItWereUnsettled() async throws {
        let (root, her, rootStore) = try await aRootAndHer()
        let (x, xURL) = try await sheStartsTheOrchard(her, words: "Hers.")
        be(root)
        let held = try await load(xURL, session: "root")
        rootStore.register(document: held, for: try XCTUnwrap(x.path))
        let before = await rootStore.settledPosture(forDocId: x.id)
        XCTAssertEqual(before.reason, .yieldingToItsStarter("Sam"), "premise")
        await held.close()

        _ = try await rootStore.pieceIsTheirs(person: stranger.fingerprint, docId: x.id)
        let after = await rootStore.settledPosture(forDocId: x.id)
        XCTAssertEqual(after.reason, .yielding(to: "Sam"),
                       "hers now: plan 1's owner yield, not the unsettled one")
        let onTheRoot = try await load(xURL, session: "root-2")
        XCTAssertNil(onTheRoot.localWritePermit.unsettledStarter)
        await onTheRoot.close()
    }

    /// **The manifest arrives before the `.md` and the op log** (Ruling U's
    /// second entry). The root's load has nothing to mint and nothing to wait
    /// for — the document opens empty — and his posture yields to her all
    /// the same, because the yield is decided from `startedBy`, not from what
    /// has synced.
    func test_theManifestBeforeTheMdStillYields() async throws {
        let (root, her, rootStore) = try await aRootAndHer()
        be(her)
        let herProject = try await ProjectStore.load(from: projectURL)
        let x = try await herProject.addStructureItem(
            parentId: nil, title: "The Orchard", kind: .document(.markdown))
        let xURL = projectURL.appendingPathComponent(try XCTUnwrap(x.path))
        try? FileManager.default.removeItem(at: xURL)  // the `.md` has not synced

        be(root)
        let opened = try await load(xURL, session: "root")
        XCTAssertEqual(opened.displayText, "", "nothing to mint, nothing to wait for")
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: x.id, in: projectURL).isEmpty)
        rootStore.register(document: opened, for: try XCTUnwrap(x.path))
        let posture = await rootStore.settledPosture(forDocId: x.id)
        XCTAssertEqual(posture.reason, .yieldingToItsStarter("Sam"))
        XCTAssertFalse(posture.allows(.writeText))
        await opened.close()
    }

    // MARK: - Ruling L: a piece nobody opens, and a starter that is gone

    /// **(a) A creation WITH content mints its opening at creation** — a
    /// duplicated GROUP's children, which nobody on the starter's Mac ever
    /// opens, still open on another Mac straight away.
    func test_aDuplicatedGroupsChildOpensOnTheOtherMacWithoutItsStarterOpeningIt()
        async throws
    {
        let (root, her, rootStore) = try await aRootAndHer()
        let project = try await ProjectStore.load(from: projectURL)
        project.documentStore = rootStore
        let group = try await project.addStructureItem(
            parentId: nil, title: "Part", kind: .group)
        let child = try await project.addStructureItem(
            parentId: group.id, title: "Scene", kind: .document(.markdown))
        try Data("The scene's words.\n".utf8)
            .write(to: projectURL.appendingPathComponent(try XCTUnwrap(child.path)))

        let copy = try await project.duplicateStructureItem(id: group.id)
        let copied = try XCTUnwrap(copy.children?.first)
        XCTAssertEqual(copied.startedBy, root.identities.author.deviceId)
        XCTAssertFalse(
            OpLogStore.opLogFileURLs(forDocId: copied.id, in: projectURL).isEmpty,
            "the opening was minted at creation, on the starter's Mac")
        let render = try String(
            contentsOf: projectURL.appendingPathComponent(try XCTUnwrap(copied.path)),
            encoding: .utf8)
        XCTAssertFalse(render.contains("¶"),
                       "and the `.md` it leaves is the clean render (ADR 0019)")

        be(her)
        let onHers = try await load(
            projectURL.appendingPathComponent(try XCTUnwrap(copied.path)), session: "her")
        XCTAssertTrue(onHers.displayText.contains("The scene's words."),
                      "her Mac opens it: nothing is waiting")
        await onHers.close()
    }

    /// **An EMPTY new piece needs no opening** — it loads on every Mac exactly
    /// as before, the root's included, whoever started it and whether or not
    /// its starter ever opened it.
    func test_anEmptyNewPieceNeedsNoOpeningAndOpensOnEveryMac() async throws {
        let (root, her, _) = try await aRootAndHer()
        be(her)
        let herProject = try await ProjectStore.load(from: projectURL)
        let x = try await herProject.addStructureItem(
            parentId: nil, title: "Blank", kind: .document(.markdown))
        let xURL = projectURL.appendingPathComponent(try XCTUnwrap(x.path))

        be(root)
        let onTheRoot = try await load(xURL, session: "root")
        XCTAssertEqual(onTheRoot.displayText, "")
        await onTheRoot.close()
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: x.id, in: projectURL).isEmpty,
                      "nothing to mint, and nothing minted")
    }

    /// **(b) and Ruling M: where the starter stands decides who mints** — on
    /// real disk, on the root's Mac, a piece with words and no history:
    ///
    /// - standing (her admitted device) → the root waits and ONLY she mints;
    /// - unknown to this register (no record of it at all yet) → still
    ///   coming: the root waits;
    /// - a stranger (a device record, never admitted) → waits too (Ruling N);
    /// - her retired device and her revoked device → gone: today's rule, and
    ///   the root mints.
    func test_whereTheStarterStandsDecidesWhoMints() async throws {
        let (root, her, rootStore) = try await aRootAndHer()
        let project = try await ProjectStore.load(from: projectURL)
        project.documentStore = rootStore
        /// A piece with words and no history, recorded as started by `deviceId`.
        func aPiece(startedBy deviceId: String) async throws -> (id: String, url: URL) {
            be(root)
            let item = try await project.addStructureItem(
                parentId: nil, title: "P", kind: .document(.markdown))
            let url = projectURL.appendingPathComponent(try XCTUnwrap(item.path))
            try Data("Somebody's words.\n".utf8).write(to: url)
            project.manifest.structure = TreeWalk.mutate(
                id: item.id, in: project.manifest.structure
            ) { var node = $0; node.startedBy = deviceId; return node }
            try await project.saveManifest()
            return (item.id, url)
        }
        func mints(_ piece: (id: String, url: URL), on mac: Mac) async throws -> Bool {
            be(mac)
            do {
                let doc = try await load(piece.url, session: "s-\(UUID().uuidString)")
                await doc.close()
            } catch DocumentLoadError.waitingForPiece {
                return false
            }
            return !OpLogStore.opLogFileURLs(forDocId: piece.id, in: projectURL).isEmpty
        }
        let herId = her.identities.author.deviceId

        let hers = try await aPiece(startedBy: herId)
        let rootMintedHers = try await mints(hers, on: root)
        XCTAssertFalse(rootMintedHers, "standing: the root waits")
        let sheMintedHers = try await mints(hers, on: her)
        XCTAssertTrue(sheMintedHers, "and only she mints")

        let unknown = try await aPiece(
            startedBy: "author-" + String(repeating: "0f", count: 8))
        let rootMintedUnknown = try await mints(unknown, on: root)
        XCTAssertFalse(rootMintedUnknown,
                       "unknown to this register: still coming, so the root waits")

        let passerBy = LocalIdentities.forTesting(author: .softwareForTesting())
        try RegistryWriter.write(
            DeviceRecord(
                device: passerBy.author.fingerprint, name: "A stranger's Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: passerBy.author.fingerprint],
                madeAt: Date(timeIntervalSince1970: 3_000)),
            signedBy: passerBy.author, in: projectURL)
        let stranger = try await mints(
            try await aPiece(startedBy: passerBy.author.deviceId), on: root)
        XCTAssertFalse(stranger,
                       "a stranger nobody admitted: not the root's to open (Ruling N)")

        let beforeRetiring = try await aPiece(startedBy: herId)
        be(her)
        // Her device record has arrived by now; a device retires its own.
        try RegistryWriter.write(
            DeviceRecord(
                device: self.stranger.fingerprint, name: "Sam’s Mac", kind: .mac,
                actors: Dictionary(uniqueKeysWithValues: DeviceActor.allCases.map {
                    ($0.rawValue, strangerDevice[$0].fingerprint)
                }),
                madeAt: Date(timeIntervalSince1970: 2_000)),
            signedBy: self.stranger, in: projectURL)
        _ = try RegistryAdmission.retire(
            device: self.stranger.fingerprint, in: projectURL,
            by: self.stranger, cache: her.cache)
        let retired = try await mints(beforeRetiring, on: root)
        XCTAssertTrue(retired, "her retired device: gone, today's rule")

        let beforeRevoking = try await aPiece(startedBy: herId)
        _ = try await rootStore.revoke(person: self.stranger.fingerprint)
        let revoked = try await mints(beforeRevoking, on: root)
        XCTAssertTrue(revoked, "her revoked device: gone, today's rule")
    }

    /// **Ruling N on a NON-root Mac**: Ada, an admitted author of the whole
    /// book, holds Kit's device record (his Mac declared itself when it first
    /// opened the book) but not yet the root's person record admitting him —
    /// and the manifest naming him as a piece's starter has arrived first.
    /// Ada's Mac cannot tell *never admitted* from *not synced yet*, so it
    /// WAITS rather than minting a competing opening in Kit's piece.
    func test_anAdmittedMacWaitsForAStarterWhoseAdmissionHasNotArrived() async throws {
        let (root, _, rootStore) = try await aRootAndHer()
        let adaIds = LocalIdentities.forTesting(author: .softwareForTesting())
        _ = try await rootStore.admit(
            device: adaIds.author.fingerprint, label: "Ada", ownName: "Ada’s Mac",
            permit: .bookAuthor)
        let ada = Mac(
            identities: adaIds,
            state: OpLogDeviceState(
                fileURL: projectURL.appendingPathComponent("ada-state.json")),
            cache: RegistryCache(
                fileURL: projectURL.appendingPathComponent("ada-cache.json"),
                identity: adaIds.author.fingerprint),
            memory: AdmissionMemory(
                fileURL: projectURL.appendingPathComponent("ada-memory.json"),
                identity: adaIds.author.fingerprint))
        // Kit's Mac: its own device record only — the root's person record
        // for Kit has not reached this folder.
        let kit = LocalIdentities.forTesting(author: .softwareForTesting())
        try RegistryWriter.write(
            DeviceRecord(
                device: kit.author.fingerprint, name: "Kit’s Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: kit.author.fingerprint],
                madeAt: Date(timeIntervalSince1970: 3_000)),
            signedBy: kit.author, in: projectURL)
        be(root)
        let project = try await ProjectStore.load(from: projectURL)
        project.documentStore = rootStore
        let item = try await project.addStructureItem(
            parentId: nil, title: "Kit's", kind: .document(.markdown))
        project.manifest.structure = TreeWalk.mutate(
            id: item.id, in: project.manifest.structure
        ) { var node = $0; node.startedBy = kit.author.deviceId; return node }
        try await project.saveManifest()
        let url = projectURL.appendingPathComponent(try XCTUnwrap(item.path))
        try Data("Kit's words.\n".utf8).write(to: url)

        be(ada)
        do {
            let minted = try await load(url, session: "ada")
            await minted.close()
            XCTFail("Ada minted an opening in a piece Kit started")
        } catch let error as DocumentLoadError {
            // RULING-71's one classifier (`LocalWritePermit.starter`): a
            // starter this register cannot yet place is `.cannotBePlaced`,
            // which names nobody — the locked chapter's "hasn't arrived yet."
            // Before it, the Mac's own classifier named Kit by his code.
            XCTAssertEqual(
                error, .waitingForPiece(docId: item.id, from: nil),
                "a Mac this register cannot place yet is named by nobody")
        }
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: item.id, in: projectURL).isEmpty)
    }

    /// **A rename on the root's Mac SAYS it left a link in a piece it is
    /// waiting for** (fix round 1, M4): the piece a collaborator started has
    /// no history here yet, so its links cannot be rewritten — and the rename
    /// names it rather than leaving the old link silently.
    func test_aRenameNamesAPieceItIsWaitingFor() async throws {
        let (root, her, rootStore) = try await aRootAndHer()
        let project = try await ProjectStore.load(from: projectURL)
        project.documentStore = rootStore
        let target = try await project.addStructureItem(
            parentId: nil, title: "Old", kind: .document(.markdown))
        project.documentStore = nil

        be(her)
        let herProject = try await ProjectStore.load(from: projectURL)
        let x = try await herProject.addStructureItem(
            parentId: nil, title: "The Orchard", kind: .document(.markdown))
        // Her words' render has arrived; their ops have not.
        try Data("See [[Old]].\n".utf8)
            .write(to: projectURL.appendingPathComponent(try XCTUnwrap(x.path)))

        be(root)
        let rootProject = try await ProjectStore.load(from: projectURL)
        rootProject.documentStore = rootStore
        let outcome = try await rootProject.renameStructureItem(
            id: target.id, newTitle: "New")
        XCTAssertEqual(outcome.linksLeftIn, ["The Orchard"])
        XCTAssertNotNil(outcome.sentence)
    }

    // MARK: - RULING-71: the bystanders, in a book nobody is narrowed in

    /// This Mac as the root, and Ada admitted as an author of the WHOLE book:
    /// a register, and nobody narrowed. The window's two stores are wired to
    /// each other, as a window wires them.
    private func aRootAndAda() async throws -> (
        root: Mac, ada: Mac, rootStore: DocumentStore, project: ProjectStore
    ) {
        let rootIds = beThisMac()
        let root = Mac(
            identities: rootIds, state: try XCTUnwrap(Document.deviceStateForTesting),
            cache: cache, memory: memory)
        let rootStore = try await DocumentStore.open(url: projectURL)
        let adaIds = LocalIdentities.forTesting(author: .softwareForTesting())
        _ = try await rootStore.admit(
            device: adaIds.author.fingerprint, label: "Ada", ownName: "Ada’s Mac",
            permit: .bookAuthor)
        XCTAssertFalse(
            TrustTable.resolve(registry: try registry(), mine: rootIds, joinedRoot: nil)
                .hasNarrowingPermits,
            "premise: a register, and nobody narrowed")
        let ada = Mac(
            identities: adaIds,
            state: OpLogDeviceState(
                fileURL: projectURL.appendingPathComponent("ada-state.json")),
            cache: RegistryCache(
                fileURL: projectURL.appendingPathComponent("ada-cache.json"),
                identity: adaIds.author.fingerprint),
            memory: AdmissionMemory(
                fileURL: projectURL.appendingPathComponent("ada-memory.json"),
                identity: adaIds.author.fingerprint))
        let project = try await ProjectStore.load(from: projectURL)
        project.documentStore = rootStore
        rootStore.projectStore = project
        return (root, ada, rootStore, project)
    }

    /// A chapter Ada started whose words' render has reached this Mac and
    /// whose history has not.
    private func adasChapter(
        _ words: String, title: String, ada: Mac, in project: ProjectStore
    ) async throws -> StructureItem {
        let item = try await project.addStructureItem(
            parentId: nil, title: title, kind: .document(.markdown))
        try Data(words.utf8).write(
            to: projectURL.appendingPathComponent(try XCTUnwrap(item.path)))
        project.manifest.structure = TreeWalk.mutate(
            id: item.id, in: project.manifest.structure
        ) { var node = $0; node.startedBy = ada.identities.author.deviceId; return node }
        try await project.saveManifest()
        return try XCTUnwrap(TreeWalk.find(id: item.id, in: project.manifest.structure))
    }

    /// **Edit Anyway is remembered per window, per chapter, for the session**
    /// — and is not the starter yield's override, which is another question.
    func test_editAnywayIsRememberedPerWindowAndApartFromTheYieldOverride() async throws {
        let (_, _, rootStore, _) = try await aRootAndAda()
        let otherWindow = try await DocumentStore.open(url: projectURL)
        XCTAssertFalse(rootStore.isEditingAnyway(docId: "ch-1"))
        rootStore.editAnyway(docId: "ch-1")
        XCTAssertTrue(rootStore.isEditingAnyway(docId: "ch-1"))
        XCTAssertFalse(rootStore.isEditingAnyway(docId: "ch-2"), "per chapter")
        XCTAssertFalse(otherWindow.isEditingAnyway(docId: "ch-1"), "per window")
        XCTAssertTrue(rootStore.postureBook.overridden.isEmpty,
                      "the yield's override is untouched: a different set")
        await otherWindow.close()
    }

    /// **The editor's door, with and without Edit Anyway** — through
    /// `DocumentStore.loadManuscript`, the one door (tripwire 59): without it
    /// the locked chapter waits with its text; with it the opening is minted
    /// on this Mac.
    func test_theLoadDoorWaitsWithTheTextAndEditAnywayMints() async throws {
        let (_, ada, rootStore, project) = try await aRootAndAda()
        let chapter = try await adasChapter(
            "Ada's opening line.\n", title: "Ada's", ada: ada, in: project)
        let path = try XCTUnwrap(chapter.path)
        let url = projectURL.appendingPathComponent(path)
        do {
            _ = try await DocumentStore.loadManuscript(
                path: path, url: url, actor: .author, session: "s",
                presenter: nil, through: rootStore)
            XCTFail("Ada started it: it waits for her history")
        } catch let error as DocumentLoadError {
            guard case .waitingForPiece(_, "Ada", let locked?) = error else {
                return XCTFail("a locked chapter waiting for Ada: \(error)")
            }
            XCTAssertEqual(locked.paragraphs, ["Ada's opening line."])
            XCTAssertTrue(locked.mayEditAnyway)
        }
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: chapter.id, in: projectURL).isEmpty)

        rootStore.editAnyway(docId: chapter.id)
        let doc = try await DocumentStore.loadManuscript(
            path: path, url: url, actor: .author, session: "s2", presenter: nil,
            editingAnyway: rootStore.isEditingAnyway(docId: chapter.id),
            through: rootStore)
        XCTAssertTrue(doc.displayText.contains("Ada's opening line."))
        XCTAssertEqual(doc.opLogSnapshot.first?.kind, .bootstrap)
        await doc.close()
    }

    /// **The rename sweep names a locked chapter and mints nothing** — its
    /// pre-check falls through to the load for an empty derived body, and the
    /// load now waits rather than bootstrapping the copy Ada's history will
    /// meet.
    func test_inAnUnNarrowedBookTheRenameSweepNamesALockedChapterAndMintsNothing()
        async throws
    {
        let (_, ada, _, project) = try await aRootAndAda()
        let target = try await project.addStructureItem(
            parentId: nil, title: "Old", kind: .document(.markdown))
        let chapter = try await adasChapter(
            "See [[Old]].\n", title: "Ada's", ada: ada, in: project)

        let outcome = try await project.renameStructureItem(id: target.id, newTitle: "New")
        XCTAssertEqual(outcome.linksLeftIn, ["Ada's"])
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: chapter.id, in: projectURL).isEmpty,
                      "nothing minted")
    }

    /// Fix wave M3 (FW-c): a locked chapter holding no link to the renamed
    /// piece is not named under "links left in": its words, as the locked
    /// pane shows them, are matched first. The one holding the link still is.
    func test_theRenameSweepNamesOnlyALockedChapterThatHoldsTheLink() async throws {
        let (_, ada, _, project) = try await aRootAndAda()
        let target = try await project.addStructureItem(
            parentId: nil, title: "Old", kind: .document(.markdown))
        _ = try await adasChapter("See [[Old]].\n", title: "Ada's", ada: ada, in: project)
        let quiet = try await adasChapter(
            "Nothing links here.\n", title: "Ada's other", ada: ada, in: project)

        let outcome = try await project.renameStructureItem(id: target.id, newTitle: "New")
        XCTAssertEqual(outcome.linksLeftIn, ["Ada's"], "only the chapter holding the link")
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: quiet.id, in: projectURL).isEmpty,
                      "nothing minted")
    }

    /// **Replace refuses a locked chapter** and mints nothing.
    func test_inAnUnNarrowedBookReplaceRefusesALockedChapter() async throws {
        let (_, ada, _, project) = try await aRootAndAda()
        let chapter = try await adasChapter(
            "A line to replace.\n", title: "Ada's", ada: ada, in: project)
        do {
            let held = try await project.openManuscriptForWriting(
                path: try XCTUnwrap(chapter.path), title: chapter.title, session: "replace")
            await held.release()
            XCTFail("a locked chapter is not Replace's to write")
        } catch let refused as ProjectStore.ManuscriptReplaceRefused {
            XCTAssertEqual(refused.titles, ["Ada's"])
        }
        XCTAssertTrue(OpLogStore.opLogFileURLs(forDocId: chapter.id, in: projectURL).isEmpty)
    }

    /// **A copy still mints its opening at creation** (`mintOpenings`): this
    /// Mac started it, so the starter rule lets it mint, and Ada's Mac opens
    /// it straight away.
    func test_inAnUnNarrowedBookACopyStillMintsItsOpeningAtCreation() async throws {
        let (_, ada, _, project) = try await aRootAndAda()
        let source = try await project.addStructureItem(
            parentId: nil, title: "Mine", kind: .document(.markdown))
        try Data("Words to copy.\n".utf8)
            .write(to: projectURL.appendingPathComponent(try XCTUnwrap(source.path)))
        let copy = try await project.duplicateStructureItem(id: source.id)
        XCTAssertFalse(OpLogStore.opLogFileURLs(forDocId: copy.id, in: projectURL).isEmpty,
                       "minted at creation, on the starter's Mac")
        be(ada)
        let onAdas = try await load(
            projectURL.appendingPathComponent(try XCTUnwrap(copy.path)), session: "ada")
        XCTAssertTrue(onAdas.displayText.contains("Words to copy."))
        await onAdas.close()
    }

    /// **A restored chapter renders from its history** (`renderRestoredPiece`):
    /// a piece removed elsewhere is one whose history is here, so its load has
    /// no opening in question and nothing waits — even where Ada started it.
    func test_inAnUnNarrowedBookARestoredChapterRendersFromItsHistory() async throws {
        let (root, ada, rootStore, project) = try await aRootAndAda()
        let chapter = try await adasChapter(
            "Ada's kept words.\n", title: "Ada's", ada: ada, in: project)
        let path = try XCTUnwrap(chapter.path)
        be(ada)
        let onAdas = try await load(projectURL.appendingPathComponent(path), session: "ada")
        await onAdas.close()
        be(root)

        // An older build's outline without it, adopted by this window.
        var stale = project.manifest
        stale.structure = TreeWalk.remove(id: chapter.id, in: stale.structure)
        try ProjectManifest.makeEncoder().encode(stale).write(to: manifestURL, options: [.atomic])
        rootStore.presenterDidChangeSubitem(at: manifestURL)
        XCTAssertNil(TreeWalk.find(id: chapter.id, in: project.manifest.structure))
        try? FileManager.default.removeItem(at: projectURL.appendingPathComponent(path))

        await project.refreshRemovedElsewhere()
        try await project.restoreRemovedElsewhere(id: chapter.id)
        let restored = try XCTUnwrap(TreeWalk.find(id: chapter.id, in: project.manifest.structure))
        let rendered = try String(
            contentsOf: projectURL.appendingPathComponent(try XCTUnwrap(restored.path)),
            encoding: .utf8)
        XCTAssertTrue(rendered.contains("Ada's kept words."), "rendered from her history")
        let rootsFiles = OpLogStore.opLogFileURLs(forDocId: chapter.id, in: projectURL)
            .filter { $0.lastPathComponent.contains(root.identities.author.slug.raw) }
        for file in rootsFiles {
            XCTAssertFalse(
                try String(decoding: Data(contentsOf: file), as: UTF8.self)
                    .contains("\"bootstrap\""),
                "this Mac minted no opening of its own")
        }
    }

    /// **A narrowed author duplicating her own piece mints the copy's opening
    /// on her Mac, through Option A's arm** (fix round 3, Minor 3). The copy is
    /// a new piece she started that nobody has claimed, so her Mac may write
    /// its text — its opening included — and the copy is hers to write while
    /// the root decides. Were it refused, her copy would wait on every Mac.
    func test_aNarrowedAuthorsDuplicateOfHerOwnPieceMintsOnHerMac() async throws {
        let (_, her, _) = try await aRootAndHer()
        be(her)
        let herStore = try await DocumentStore.open(url: projectURL)
        let herProject = try await ProjectStore.load(from: projectURL)
        herProject.documentStore = herStore
        let x = try await herProject.addStructureItem(
            parentId: nil, title: "The Orchard", kind: .document(.markdown))
        let typing = try await load(
            projectURL.appendingPathComponent(try XCTUnwrap(x.path)), session: "her")
        typing.setFullText("Her words to copy.")
        try await typing.flushBurstNow()
        try await typing.performAutosave()
        await typing.close()

        let copy = try await herProject.duplicateStructureItem(id: x.id)
        XCTAssertEqual(copy.startedBy, her.identities.author.deviceId)
        let copied = try await load(
            projectURL.appendingPathComponent(try XCTUnwrap(copy.path)), session: "her-2")
        let opening = try XCTUnwrap(copied.opLogSnapshot.first)
        XCTAssertEqual(opening.kind, .bootstrap, "minted at creation")
        XCTAssertEqual(opening.device, her.identities.author.deviceId, "by her hand")
        XCTAssertTrue(copied.displayText.contains("Her words to copy."))
        XCTAssertTrue(copied.localWritePermit.isWaitingToBeClaimed,
                      "hers to write while the root decides")
        await copied.close()
        await herStore.close()
    }

    /// **Every creation records this Mac, and only a creation does** (OA-1):
    /// a new document and a duplicate (every document in it — never the
    /// original's starter); a group records nobody; a rename and a move leave
    /// the field as it was.
    func test_everyCreationRecordsThisMacAndARenameOrMoveNeverRewritesIt() async throws {
        let identities = beThisMac()
        let me = identities.author.deviceId
        let project = try await ProjectStore.load(from: projectURL)
        let documentStore = try await DocumentStore.open(url: projectURL)
        project.documentStore = documentStore

        let doc = try await project.addStructureItem(
            parentId: nil, title: "New", kind: .document(.markdown))
        XCTAssertEqual(doc.startedBy, me)
        let group = try await project.addStructureItem(
            parentId: nil, title: "Part", kind: .group)
        XCTAssertNil(group.startedBy, "a group holds no text; nothing asks")
        let inside = try await project.addStructureItem(
            parentId: group.id, title: "Inside", kind: .document(.markdown))
        XCTAssertEqual(inside.startedBy, me)

        // Somebody else started the original; the copy is this Mac's.
        let other = "author-" + String(repeating: "0f", count: 8)
        project.manifest.structure = TreeWalk.mutate(
            id: group.id, in: project.manifest.structure
        ) { node in
            var node = node
            node.children = node.children?.map { var c = $0; c.startedBy = other; return c }
            return node
        }
        let copy = try await project.duplicateStructureItem(id: group.id)
        XCTAssertNil(copy.startedBy)
        XCTAssertEqual(copy.children?.map(\.startedBy), [me],
                       "a copy is a new piece, started here")
        XCTAssertEqual(
            TreeWalk.find(id: inside.id, in: project.manifest.structure)?.startedBy,
            other, "and the original keeps its own")

        _ = try await project.renameStructureItem(id: doc.id, newTitle: "Renamed")
        try await project.moveStructureItem(id: doc.id, toParentId: group.id, atIndex: 0)
        XCTAssertEqual(
            TreeWalk.find(id: doc.id, in: project.manifest.structure)?.startedBy, me,
            "a rename and a move carry it as it is")
        let onDisk = try ProjectManifest.makeDecoder()
            .decode(ProjectManifest.self, from: manifestBytes())
        XCTAssertEqual(TreeWalk.find(id: doc.id, in: onDisk.structure)?.startedBy, me)
        XCTAssertEqual(
            TreeWalk.find(id: copy.children?.first?.id ?? "", in: onDisk.structure)?
                .startedBy, me, "saved")
        await documentStore.close()
    }

    /// The other two creation sites: a new book's first piece and a
    /// Collection's loose piece record this Mac too.
    func test_aNewBooksFirstPieceAndALoosePieceRecordThisMac() async throws {
        let me = beThisMac().author.deviceId
        let parent = projectURL.appendingPathComponent("made-here", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let novel = try await ProjectFactory.createNovelProject(named: "Novel", in: parent)
        let novelManifest = try ProjectManifest.makeDecoder().decode(
            ProjectManifest.self,
            from: Data(contentsOf: novel.appendingPathComponent(ProjectManifest.fileName)))
        XCTAssertEqual(novelManifest.structure.map(\.startedBy), [me])

        let story = try await ProjectFactory.createShortStoryProject(named: "Story", in: parent)
        let storyManifest = try ProjectManifest.makeDecoder().decode(
            ProjectManifest.self,
            from: Data(contentsOf: story.appendingPathComponent(ProjectManifest.fileName)))
        XCTAssertEqual(storyManifest.structure.map(\.startedBy), [me])

        let collection = try await ProjectFactory.createCollectionProject(
            named: "Collection", in: parent)
        let store = try await ProjectStore.load(from: collection)
        let piece = try await store.addLoosePiece(title: "A Piece", format: .markdown)
        XCTAssertEqual(piece.startedBy, me)
        let onDisk = try ProjectManifest.makeDecoder().decode(
            ProjectManifest.self,
            from: Data(contentsOf: collection.appendingPathComponent(ProjectManifest.fileName)))
        XCTAssertEqual(TreeWalk.find(id: piece.id, in: onDisk.structure)?.startedBy, me,
                       "saved before its first open")
    }

    // MARK: - §4.5's answer (Task 7 fix round 1, I1)

    /// **`pieceIsTheirs` ADDS a piece — it does not replace her scope.**
    ///
    /// The defect this pins is one line long and silent in the worst
    /// direction: building the new permit from `[docId]` alone rather than
    /// from what she already holds would answer *yes, this piece is hers* by
    /// taking every other piece away from her, and the writer pressed a button
    /// that said *Nothing else they may write changes*.
    func test_sayingAPieceIsTheirsAddsItToWhatTheyAlreadyHold() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        try await writeStrangerFile(docId: piece, opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .somePieces, pieces: ["ch-A"]))

        _ = try await store.pieceIsTheirs(
            person: stranger.fingerprint, docId: piece)

        let record = try XCTUnwrap(registry().person(stranger.fingerprint))
        XCTAssertEqual(record.role, Permit.authorRole)
        XCTAssertEqual(record.scope, Permit.piecesScope)
        XCTAssertEqual(
            Set(record.pieces ?? []), ["ch-A", piece],
            "she keeps the piece she already had AND gains this one")
    }

    /// And it records the question ANSWERED on this Mac, so nothing puts it
    /// again — the signed event is what makes it true for the book; this is
    /// only what stops this window asking about what it has written down.
    func test_answeringThePieceQuestionClosesItOnThisMac() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        try await writeStrangerFile(docId: piece, opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .somePieces, pieces: ["ch-A"]))
        XCTAssertTrue(store.closedPieceQuestions().isEmpty)

        _ = try await store.pieceIsTheirs(
            person: stranger.fingerprint, docId: piece)

        XCTAssertTrue(store.closedPieceQuestions().contains(
            .init(person: stranger.fingerprint, docId: piece)))
    }

    /// **Theirs brings her words in — the smoke's own route, end to end**
    /// (P3b smoke find F9). A stranger opens a piece and writes in it; the
    /// root lets her in as an author of a DIFFERENT piece, so the admission's
    /// mark names her line; the load asks *is it theirs?*; the writer answers
    /// Theirs; and the next load applies what she wrote. Before the fix her
    /// line fell under the admission's mark and was judged for good by the
    /// permit that could not place it; the answer now re-judges it BY REASON
    /// (Denver's ruling of 2026-09-23).
    func test_theirsBringsAStrangersHeldWordsIntoThePieceSheStarted() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try pieceIdFromManifest()
        try await writeStrangerFile(docId: piece, opIds: ["herOpening"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: PermitControl.permit(for: .somePieces, pieces: ["ch-A"]))

        let asked = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil)
        XCTAssertEqual(asked.startedAPiece, [stranger.fingerprint], "the question is put")
        XCTAssertFalse(asked.opLogSnapshot.contains { $0.opId == "herOpening" })
        await asked.close()

        _ = try await store.pieceIsTheirs(person: stranger.fingerprint, docId: piece)

        let answered = try await Document.load(
            url: docURL, actor: .author, session: "s", presenter: nil)
        defer { Task { await answered.close() } }
        XCTAssertTrue(
            answered.opLogSnapshot.contains { $0.opId == "herOpening" },
            "her words came in")
        XCTAssertTrue(answered.startedAPiece.isEmpty, "and nothing of hers is waiting")
    }

    /// **A reviewer is refused, and refused in the act's own words.** §4.5 can
    /// only hold a line for somebody who may already write SOME of this book,
    /// so a reviewer reaching this verb means the permit moved under the
    /// question — and answering it anyway would install a rung nobody chose.
    func test_sayingAPieceIsAReviewersIsRefused() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        try await writeStrangerFile(docId: piece, opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: .reviewer)

        do {
            _ = try await store.pieceIsTheirs(
                person: stranger.fingerprint, docId: piece)
            XCTFail("a reviewer may write no piece of this book")
        } catch is PieceIsTheirsRefused {
            XCTAssertEqual(
                try registry().person(stranger.fingerprint)?.role,
                Permit.reviewerRole, "and nothing was changed")
        }
    }

    /// Somebody this book has never let in is refused too, by the registry's
    /// own word rather than by this verb's.
    func test_sayingAPieceIsAStrangersIsRefused() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()

        do {
            _ = try await store.pieceIsTheirs(
                person: stranger.fingerprint, docId: piece)
            XCTFail("there is nobody here to give a piece to")
        } catch let error as RegistryAdmissionError {
            XCTAssertEqual(
                error, .notAdmitted(fingerprint: stranger.fingerprint))
        }
    }

    /// **Re-admission installs what the writer confirmed, not the default**
    /// (Task 4's review, the Critical). The pane reads her permit off her
    /// timeline and hands it back; `DocumentStore.admit`'s own default is the
    /// whole book, which is what she would silently have come back as.
    func test_areadmissionInstallsThePermitItIsGivenAndNotTheWholeBook() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        try await writeStrangerFile(docId: piece, opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: .author(.pieces([piece])))
        _ = try await store.revoke(person: stranger.fingerprint)

        // What the pane reads off her timeline, which is what it proposes.
        let held = PermitTimeline(
            about: stranger.fingerprint, in: try registry()).current
        XCTAssertEqual(held, .author(.pieces([piece])))

        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac",
            permit: held)

        XCTAssertEqual(
            try registry().person(stranger.fingerprint).map(Permit.permit(recordedIn:)),
            .author(.pieces([piece])),
            "she comes back as what she was, never as an author of the novel")
        XCTAssertEqual(try events().last?.kind, .readmitted)
    }

    /// **Bringing a record up to its history writes no event and pays for
    /// nothing** — there is no permit change here, so no photograph and no
    /// gate are owed, and neither is taken.
    func test_theresignVerbWritesARecordAndNoEventAndGatesNothing() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        try manifestFromAnOlderBuild(under: store)
        try await writeStrangerFile(docId: try await docId(), opIds: ["02"])
        _ = try await store.admit(
            device: stranger.fingerprint, label: "Sam", ownName: "Sam’s Mac")
        // Spec §3.2's crash window: the event landed, the record did not.
        try RegistryWriter.write(
            PermitEvent(
                event: PermitEvent.mintID(subject: stranger.fingerprint),
                kind: .roleChanged, subject: stranger.fingerprint,
                role: Permit.reviewerRole, scope: Permit.bookScope, pieces: [],
                mark: [:], at: Date(timeIntervalSince1970: 99),
                by: Document.loadIdentities.author.fingerprint),
            signedBy: Document.loadIdentities.author, in: projectURL)
        let before = try events().count
        let manifest = try manifestBytes()

        _ = try await store.resignRecord(person: stranger.fingerprint)

        XCTAssertEqual(
            try registry().person(stranger.fingerprint).map(Permit.permit(recordedIn:)),
            .reviewer)
        XCTAssertEqual(try events().count, before, "no event")
        XCTAssertEqual(try manifestBytes(), manifest,
                       "and no gate: nothing narrowed, so nothing is owed")
    }

    /// **F4's press, end to end.** The record on disk will not verify and this
    /// Mac holds no earlier bytes for it; afterwards the reader accepts it.
    func test_thismacWritesItsOwnDeviceRecordAgainThroughTheStore() async throws {
        let mine = beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let ref = RecordRef(directory: .devices,
                            fingerprint: mine.author.fingerprint)
        let url = RegistryWriter.url(
            .devices, fingerprint: mine.author.fingerprint, in: projectURL)
        var object = try JSONSerialization.jsonObject(
            with: try Data(contentsOf: url)) as! [String: Any]
        object["name"] = "tampered"
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            .write(to: url)
        XCTAssertFalse(try registry().malformed.isEmpty)

        _ = try await store.writeOwnRecordAgain(ref)

        XCTAssertTrue(try registry().malformed.isEmpty,
                      "the reader accepts it now")
        XCTAssertNotNil(try registry().devices
            .first { $0.device == mine.author.fingerprint })
    }

    /// And the reading both surfaces share: what a narrowing would cost this
    /// book, and which of its streams answer to no key.
    func test_theunsignedReadingNamesTheStreamNoKeyCanName() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        // A file with a slug no device record names — the unsigned door's own
        // subject, and the one this Mac cannot attribute. Named the way THIS
        // build names a writer (v0.41.1: any other spelling is older history).
        let slug = Self.signingEraGhost
        let ghost = projectURL.appendingPathComponent(
            ".maugham/ops/\(piece).\(slug).jsonl")
        try Data("{\"opId\":\"01\"}\n".utf8).write(to: ghost)

        let reading = await store.unsignedReading()

        XCTAssertNil(reading.refusal)
        XCTAssertFalse(reading.alreadyNarrowed)
        XCTAssertTrue(reading.holdsAnUnsignedStream)
        XCTAssertTrue(reading.streams.contains(slug),
                      "named by the SLUG, as the held-line door names it: "
                      + "\(reading.streams)")
        XCTAssertNil(reading.narrowedAt,
                     "nobody has been narrowed, so there is no day to date "
                     + "History's unsigned entry with")
    }

    static let signingEraGhost = DeviceSlug.make(
        from: DeviceIdentity.deviceId(
            actor: DeviceActor.author.rawValue,
            fingerprint: String(repeating: "5a", count: 32))).raw

    /// **The released book's pre-signing history** (v0.41.1). A legacy
    /// unsuffixed `<docId>.jsonl` and a hostname-era file are unsigned
    /// streams, and the reading names them — but never by the document id,
    /// which People & Devices printed as though a document signed something;
    /// and they are no Mac writing in the book, so the first-narrowing notice
    /// must not say one is. The converse: a signing-era stream beside them
    /// still makes the notice say so.
    func test_theReadingNamesNoDocumentAndCountsNoOldHistoryAsAMac() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        let ops = projectURL.appendingPathComponent(".maugham/ops")
        try Data("{\"opId\":\"01\"}\n".utf8).write(
            to: ops.appendingPathComponent("\(piece).jsonl"))
        let hostname = DeviceSlug.make(from: "Denvers-MacBook-Air.local").raw
        try Data("{\"opId\":\"02\"}\n".utf8).write(
            to: ops.appendingPathComponent("\(piece).\(hostname).jsonl"))

        let legacyOnly = await store.unsignedReading()

        XCTAssertNil(legacyOnly.refusal)
        XCTAssertEqual(Set(legacyOnly.streams),
                       [HeldLines.oldestHistoryStream, hostname],
                       "\(legacyOnly.streams)")
        XCTAssertFalse(legacyOnly.streams.contains { $0.contains(piece) },
                       "no document id is a stream name: \(legacyOnly.streams)")
        XCTAssertFalse(legacyOnly.holdsAnUnsignedStream,
                       "older history is no Mac writing in this book")

        try Data("{\"opId\":\"03\"}\n".utf8).write(
            to: ops.appendingPathComponent("\(piece).\(Self.signingEraGhost).jsonl"))
        let withAMac = await store.unsignedReading()
        XCTAssertTrue(withAMac.holdsAnUnsignedStream)
        XCTAssertTrue(withAMac.streams.contains(Self.signingEraGhost))
    }

    /// **The cost rule, in both directions** (P3b Task 10). History draws an
    /// unsigned entry only in a narrowed book, so its read asks
    /// `onlyIfNarrowed` and an UN-narrowed book pays for no walk at all — while
    /// the sheet's and the pane's own read, whose whole sentence is about the
    /// book *before* its first narrowing, passes nothing and still gets the
    /// streams.
    func test_theNarrowedOnlyReadingWalksNothingInAnUnNarrowedBook() async throws {
        beThisMac()
        let store = try await DocumentStore.open(url: projectURL)
        let piece = try await docId()
        let ghost = projectURL.appendingPathComponent(
            ".maugham/ops/\(piece).\(Self.signingEraGhost).jsonl")
        try Data("{\"opId\":\"01\"}\n".utf8).write(to: ghost)

        let forHistory = await store.unsignedReading(onlyIfNarrowed: true)

        XCTAssertNil(forHistory.refusal)
        XCTAssertFalse(forHistory.alreadyNarrowed)
        XCTAssertTrue(forHistory.streams.isEmpty,
                      "the walk is not paid for where nothing can be drawn")
        XCTAssertNil(forHistory.narrowedAt)

        let forTheSheet = await store.unsignedReading()
        XCTAssertTrue(forTheSheet.streams.contains(Self.signingEraGhost),
                      "premise: the same folder, read the other way, sees it")
    }
}
