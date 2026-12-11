import Foundation
import XCTest
@testable import MaughamCore

/// **The permit partition, through a real load** (P3a Task 5 part 2, spec
/// §4.3–§4.5 and the §5 table).
///
/// `PermitPartitionTests` pins the pure function; this pins what the two
/// READERS do with it — a real project directory, a real registry folder with
/// real signed events, real chained-and-sealed files, and both doors:
/// `OpLogStore.loadDiagnosed` (coordinated, the editor's) and
/// `loadSyncMerged` (synchronous, MCP's `read_document` and the Practice
/// walk). Every assertion below is made through both, because the one thing a
/// reader must never do is disagree with the other about what a document is
/// made of.
///
/// Every row of spec §5 appears twice, once per direction. P2's two wrong
/// rulings were each half of a two-sided rule.
@MainActor
final class PermitLoadTests: XCTestCase {

    private let docId = "doc-permit"
    private var projectURL: URL!

    /// This Mac: the root, and the one judging.
    private var root: LocalIdentities!
    private var rootState: OpLogDeviceState!
    /// Sam's Mac: admitted, and the subject of every event here.
    private var sam: LocalIdentities!
    private var samState: OpLogDeviceState!
    /// A registry memory of this suite's own, so nothing reaches the
    /// process-wide cache beside the machine's real keys.
    private var cache: RegistryCache!

    override func setUp() async throws {
        projectURL = TestTemp.root
            .appendingPathComponent("permit-load-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent(".maugham/ops"),
            withIntermediateDirectories: true)
        root = .softwareForTesting()
        sam = .softwareForTesting()
        rootState = state("root")
        samState = state("sam")
        cache = RegistryCache(
            fileURL: projectURL.appendingPathComponent("registry-cache.json"),
            identity: root.author.fingerprint)
    }

    override func tearDown() async throws {
        PermitPartition.judgeObserverForTesting = nil
        OpLogStore.manifestReadObserverForTesting = nil
        try? FileManager.default.removeItem(at: projectURL)
    }

    private func state(_ name: String) -> OpLogDeviceState {
        OpLogDeviceState(
            fileURL: projectURL.appendingPathComponent("state-\(name).json"))
    }

    // MARK: - Fixtures

    private var rootPerson: String { root.author.fingerprint }
    private var samPerson: String { sam.author.fingerprint }

    /// A second piece, for the tests that are about ONE piece being settled
    /// while another of hers is not (fix round 1, C1).
    private let otherDocId = "doc-permit-other"

    private func op(
        _ opId: String, by identity: DeviceIdentity, kind: OpKind = .typingBurst,
        docId: String? = nil
    ) -> Op {
        Op(opId: opId, docId: docId ?? self.docId, at: Date(timeIntervalSince1970: 0),
           device: identity.deviceId, session: "s", kind: kind,
           changes: [.init(paragraphId: "aaaa", prior: nil, next: opId)],
           sequence: ["aaaa"])
    }

    /// An op whose `kind` this build has never heard of — a later build's line.
    private func futureKindLine(_ opId: String, by identity: DeviceIdentity) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: [
                "op_id": opId, "doc_id": docId, "at": "1970-01-01T00:00:00Z",
                "device": identity.deviceId, "session": "s",
                "kind": "epigraph_moved", "changes": [],
            ],
            options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private func reader() -> OpLogStore {
        OpLogStore(projectURL: projectURL, identities: root,
                   state: rootState, cache: cache)
    }

    private func writeRootRecord() throws {
        try RegistryWriter.write(
            PersonRecord(
                person: rootPerson, label: "Denver", ownName: "Denver’s MacBook",
                admittedAt: Date(timeIntervalSince1970: 10), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            DeviceRecord(
                device: rootPerson, name: "Denver’s MacBook", kind: .mac,
                actors: [
                    DeviceActor.author.rawValue: rootPerson,
                    DeviceActor.assistant.rawValue: root.assistant.fingerprint,
                ],
                madeAt: Date(timeIntervalSince1970: 1)),
            signedBy: root.author, in: projectURL)
    }

    private func admitSam() throws {
        try RegistryWriter.write(
            PersonRecord(
                person: samPerson, label: "Sam", ownName: "Sam’s Mac",
                admittedAt: Date(timeIntervalSince1970: 20), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            DeviceRecord(
                device: samPerson, name: "Sam’s Mac", kind: .mac,
                actors: [
                    DeviceActor.author.rawValue: samPerson,
                    DeviceActor.assistant.rawValue: sam.assistant.fingerprint,
                ],
                madeAt: Date(timeIntervalSince1970: 5)),
            signedBy: sam.author, in: projectURL)
    }

    private func writeEvent(
        _ id: String, kind: PermitEvent.Kind,
        role: String = Permit.authorRole,
        scope: String = Permit.bookScope,
        pieces: [String] = [],
        mark: [String: PermitMark.StreamMark] = [:]
    ) throws {
        try RegistryWriter.write(
            PermitEvent(
                event: "\(samPerson).\(id)", kind: kind, subject: samPerson,
                role: role, scope: scope, pieces: pieces, mark: mark,
                at: Date(timeIntervalSince1970: 40), by: rootPerson),
            signedBy: root.author, in: projectURL)
    }

    /// One device's own file: chained and sealed under the key that wrote it.
    ///
    /// Built by hand rather than through `OpLogStore.append`, because two of
    /// the tests below need a line whose `kind` this build cannot decode and
    /// there is no production door for writing one. Same bytes either way: the
    /// chain is `OpLogChain`'s own, and the seal is the real signature.
    @discardableResult
    private func writeFile(
        by identity: DeviceIdentity, ops: [Op], extraLines: [Data] = [],
        docId: String? = nil
    ) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        var elements = try ops.map { try encoder.encode($0) }
        elements.append(contentsOf: extraLines)

        var bytes = Data()
        var head: String?
        for element in elements {
            let line = OpLogChain.chainedLine(
                elementJSON: element, prev: head ?? OpLogChain.genesis)
            bytes.append(line)
            bytes.append(0x0A)
            head = OpLogChain.lineHash(line)
        }
        let seal = try OpLogChain.Seal.line(
            head: try XCTUnwrap(head), identity: identity,
            at: Date(timeIntervalSince1970: 50))
        bytes.append(seal)
        bytes.append(0x0A)

        let url = try OpLogStore.opLogFileURL(
            forDocId: docId ?? self.docId, deviceSlug: identity.slug,
            in: projectURL)
        try bytes.write(to: url, options: .atomic)
        return url
    }

    /// The same file with **nothing sealing it** — a stream mid-burst, and the
    /// shape every fixture above seals past (Task 11, audit PR #65's F1).
    ///
    /// A file with no seal at all has no key the partition can read a verdict
    /// off, so before Task 11 its lines were applied unjudged: *never seal
    /// once* was the bypass the trailing-span rule already closes one word
    /// along. The file's own NAME is what answers it now.
    @discardableResult
    private func writeFileUnsealed(by identity: DeviceIdentity, ops: [Op]) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        var bytes = Data()
        var head: String?
        for element in try ops.map({ try encoder.encode($0) }) {
            let line = OpLogChain.chainedLine(
                elementJSON: element, prev: head ?? OpLogChain.genesis)
            bytes.append(line)
            bytes.append(0x0A)
            head = OpLogChain.lineHash(line)
        }
        let url = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: identity.slug, in: projectURL)
        try bytes.write(to: url, options: .atomic)
        return url
    }

    /// **A tail whose chain BREAKS after the first op** — what a verdict sets
    /// aside, which no permit and no answer to §4.5 may bring back.
    @discardableResult
    private func writeFileWithABrokenChain(
        by identity: DeviceIdentity, ops: [Op]
    ) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        var bytes = Data()
        var head: String?
        for (index, element) in try ops.map({ try encoder.encode($0) }).enumerated() {
            // The second line names a `prev` no line in this file hashes to.
            let prev = index == 1
                ? String(repeating: "0", count: 64)
                : (head ?? OpLogChain.genesis)
            let line = OpLogChain.chainedLine(elementJSON: element, prev: prev)
            bytes.append(line)
            bytes.append(0x0A)
            head = OpLogChain.lineHash(line)
        }
        let url = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: identity.slug, in: projectURL)
        try bytes.write(to: url, options: .atomic)
        return url
    }

    /// The same bytes, unwritten — for the one test that puts a file where its
    /// own name does not belong.
    private func fileBytes(by identity: DeviceIdentity, ops: [Op]) throws -> Data {
        let url = try writeFile(by: identity, ops: ops)
        let bytes = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        return bytes
    }

    @discardableResult
    private func samsFile(_ ops: [Op], extraLines: [Data] = []) throws -> URL {
        try writeFile(by: sam.author, ops: ops, extraLines: extraLines)
    }

    /// A counter a `@Sendable` observer can safely increment.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func tick() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    /// A manifest on disk, so the partition has somewhere to read a stream's
    /// placement from. `statements` is all this decision uses.
    private func writeManifest(statements: [Statement]) throws {
        let manifest = ProjectManifest(
            type: .novel, title: "A book", author: "Denver",
            created: Date(timeIntervalSince1970: 0),
            modified: Date(timeIntervalSince1970: 0),
            structure: [], research: [], statements: statements)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(
            to: projectURL.appendingPathComponent(ProjectManifest.fileName),
            options: .atomic)
    }

    /// Everything in the `.lines` archive, as text — what the writer keeps.
    private func archivedLines() throws -> String {
        let dir = projectURL
            .appendingPathComponent(".maugham/conflicts/quarantined-ops")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return try names.filter { $0.hasSuffix(".lines") }.sorted().map {
            try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)
        }.joined()
    }

    /// **The mark a PERMIT event records** — through the production door, as
    /// `RegistryAdmission.changePermit` will (fix round 2).
    private func seenMark() async throws -> [String: PermitMark.StreamMark] {
        try OpLogStore.seenPositions(
            ofDeviceIds: Set(sam.all.map(\.deviceId)), in: projectURL,
            trust: try await reader().trust()).streams
    }

    /// **The photograph a NARROWING event carries** (P3b Task 1) — through the
    /// same production door `DocumentStore` uses, so these fixtures state
    /// where their own unsigned streams stood rather than asserting there are
    /// none. Every stream here is named by a device record, so it answers
    /// empty; the point is that it is swept and not assumed.
    private func unsignedSnapshotMark() async throws -> PermitMark {
        try OpLogStore.unattributablePositions(
            in: projectURL, trust: try await reader().trust())
    }

    /// Its revocation-side sibling, for the tests that are about the
    /// difference between the two.
    private func appliedMark() async throws -> [String: PermitMark.StreamMark] {
        try OpLogStore.appliedPositions(
            ofDeviceIds: Set(sam.all.map(\.deviceId)), in: projectURL,
            trust: try await reader().trust()).streams
    }

    /// The chain hash of the line at `index` of a file — what a mark records.
    private func mark(of url: URL, cuttingAfterLineAt index: Int) throws
        -> [String: PermitMark.StreamMark]
    {
        let bytes = try Data(contentsOf: url)
        let lines = bytes.split(separator: 0x0A, omittingEmptySubsequences: true)
            .map(Data.init)
        let key = try XCTUnwrap(PermitMark.streamKey(of: url))
        return [key: .init(line: OpLogChain.lineHash(lines[index]))]
    }

    // MARK: - Reading a load, through BOTH doors

    /// The op ids each reader applies. They must agree; the helper asserts it,
    /// so every test below is a test of both.
    private func appliedOpIds(
        _ message: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async throws -> [String] {
        let coordinated = try await reader().loadDiagnosed(docId: docId)
        let sync = try OpLogStore.loadSyncMerged(
            forDocId: docId, in: projectURL, identities: root,
            state: rootState, trust: try await reader().trust())
        XCTAssertEqual(
            sync.map(\.opId), coordinated.ops.map(\.opId),
            "both readers see the same document\(message.isEmpty ? "" : " — \(message)")",
            file: file, line: line)
        return coordinated.ops.map(\.opId)
    }

    private func loadedProvenance() async throws -> OpLogProvenance {
        try await reader().loadDiagnosed(docId: docId).provenance
    }

    private func linesRecords() -> [QuarantineRecord] {
        OpLogQuarantine.records(forDocId: docId, in: projectURL)
            .filter { $0.kind == .lines }
    }

    // MARK: - Neutrality (the gate)

    /// **A P2-era book — a registry with devices and people and no events —
    /// loads exactly as it did.** Byte-identical `Verification`, every op
    /// applied, nothing held, nothing refused, and **nothing hashed**: with no
    /// events every timeline is one entry, that entry has no mark, and
    /// `PermitMark.judge` is never called at all.
    func test_aBookWithNoEventsLoadsExactlyAsItDid() async throws {
        try writeRootRecord()
        try admitSam()
        try writeFile(by: root.author, ops: [op("01", by: root.author)])
        try samsFile([op("02", by: sam.author), op("03", by: sam.author)])

        let judged = Counter()
        PermitPartition.judgeObserverForTesting = { judged.tick() }
        let applied = try await appliedOpIds()
        let provenance = try await loadedProvenance()

        XCTAssertEqual(applied, ["01", "02", "03"])
        XCTAssertEqual(provenance.quarantinedLines, 0)
        XCTAssertEqual(provenance.pendingLines, 0)
        XCTAssertEqual(provenance.unsignedHistoryLines, 0)
        XCTAssertTrue(linesRecords().isEmpty)
        XCTAssertEqual(judged.count, 0, "a book with no events hashes nothing")
    }

    /// And the partition really is the identity function there: the walk the
    /// classifier hands back is the same VALUE it was given.
    func test_withNoEventsThePartitionIsTheIdentity() async throws {
        try writeRootRecord()
        try admitSam()
        let url = try samsFile([op("02", by: sam.author)])
        let table = try await reader().trust()
        let bytes = try Data(contentsOf: url)
        let walked = OpLogChain.verify(
            bytes: bytes, trust: { table.verdict(forSealKey: $0) },
            rememberedHead: nil)

        let stream = try XCTUnwrap(PermitMark.stream(of: url))
        let partitioned = PermitPartition.partition(
            of: walked, class: { .piece(self.docId) },
            streamKey: stream.key, deviceSlug: stream.deviceSlug,
            fileSegmentDigest: nil, trust: table,
            unowned: { .aBookAuthorHasWrittenItsText })

        XCTAssertEqual(partitioned, walked)
    }

    /// **A book with no permit events reads no manifest at all** (fix round 1,
    /// I1). The class is asked for only where a line's own (permit, actor)
    /// pair makes the answer turn on it, and in such a book no line's does —
    /// so a load costs neither the file read nor the decode.
    func test_aBookWithNoEventsReadsNoManifest() async throws {
        try writeRootRecord()
        try admitSam()
        try writeManifest(statements: [])
        try writeFile(by: root.author, ops: [op("01", by: root.author)])
        try samsFile([op("02", by: sam.author)])

        let manifestReads = Counter()
        OpLogStore.manifestReadObserverForTesting = { manifestReads.tick() }
        let applied = try await appliedOpIds()

        XCTAssertEqual(applied, ["01", "02"])
        XCTAssertEqual(manifestReads.count, 0,
                       "nothing turned on where the streams sit")
    }

    // MARK: - Where the stream sits (minor (c))

    /// A project statement is the book author's, and an author of some pieces
    /// is refused on it — which is a decision the CLASS makes, so it is also
    /// the case that proves the manifest is read when it matters.
    func test_aScopedAuthorIsRefusedOnAProjectStatementAndTheBookAuthorIsNot() async throws {
        try writeRootRecord()
        try admitSam()
        try writeManifest(statements: [
            Statement(id: docId, kind: .intent, scope: .project, path: "intent.md"),
        ])
        try samsFile([op("hers", by: sam.author)])
        try writeFile(by: root.author, ops: [op("theRoots", by: root.author)])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-some-piece"])

        let manifestReads = Counter()
        OpLogStore.manifestReadObserverForTesting = { manifestReads.tick() }
        let applied = try await appliedOpIds()

        XCTAssertEqual(applied, ["theRoots"])
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into this book's own statements by a device that may not write it here"])
        XCTAssertGreaterThan(manifestReads.count, 0,
                             "and here it did turn on the class")
    }

    /// **A manifest that will not read never makes a load refuse, and it
    /// widens** (fix round 1, minor (a)/(c) and R2's other half): no
    /// statements places every stream as a manuscript PIECE, which is the
    /// class an author of some pieces can actually hold.
    func test_anUnreadableManifestWidensAndDoesNotRefuseTheLoad() async throws {
        try writeRootRecord()
        try admitSam()
        try Data("{ this is not a manifest".utf8).write(
            to: projectURL.appendingPathComponent(ProjectManifest.fileName))
        try samsFile([op("hers", by: sam.author)])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: [docId])

        // The stream is a project STATEMENT on disk in the previous test's
        // shape; with no readable manifest it is a piece, and `docId` is one
        // of hers, so her line applies rather than being refused.
        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["hers"])
        XCTAssertTrue(linesRecords().isEmpty)
    }

    // MARK: - §5 row 1 — demotion, both directions

    func test_aDemotionLeavesWhatCameBeforeItAndTakesWhatCameAfter() async throws {
        try writeRootRecord()
        try admitSam()
        let url = try samsFile([
            op("before1", by: sam.author), op("before2", by: sam.author),
            op("after1", by: sam.author), op("after2", by: sam.author),
        ])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole)
        try writeEvent("b", kind: .roleChanged, role: Permit.reviewerRole,
                       mark: try mark(of: url, cuttingAfterLineAt: 1))

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["before1", "before2"],
                       "what she wrote before then stays in the book")
        let provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.quarantinedLines, 3,
                       "two ops after the mark, and the seal that travels with the last")
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device after its permission here changed"])
    }

    /// The same demotion applies what a reviewer MAY write. **Line by line.**
    func test_aDemotedAuthorsNotesAfterTheMarkAreStillApplied() async throws {
        try writeRootRecord()
        try admitSam()
        let url = try samsFile([
            op("before", by: sam.author),
            op("note", by: sam.author, kind: .claudeComment),
            op("text", by: sam.author),
        ])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole)
        try writeEvent("b", kind: .roleChanged, role: Permit.reviewerRole,
                       mark: try mark(of: url, cuttingAfterLineAt: 0))

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["before", "note"],
                       "a note is something a reviewer may write")
    }

    // MARK: - §5 row 2 — promotion, both directions

    func test_aPromotionAppliesWhatComesAfterItAndPardonsNothingBefore() async throws {
        try writeRootRecord()
        try admitSam()
        let url = try samsFile([
            op("asReviewer", by: sam.author), op("asAuthor", by: sam.author),
        ])
        try writeEvent("a", kind: .admitted, role: Permit.reviewerRole)
        try writeEvent("b", kind: .roleChanged, role: Permit.authorRole,
                       mark: try mark(of: url, cuttingAfterLineAt: 0))

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["asAuthor"],
                       "a promotion is not a pardon")
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device that may not write it here"],
            "written under the permit she was admitted with — nothing changed first")
    }

    // MARK: - A file with no seal at all is still judged (Task 11, F1)

    /// **A reviewer's UNSEALED manuscript text is refused by permit**, and her
    /// note beside it applies — the same line-by-line answer a sealed file
    /// gets, in a file nothing has signed yet.
    ///
    /// `attributableKeys` reads a line's key off the seal that covers it, so a
    /// file holding no seal had no key for any of its lines and the partition
    /// returned before it judged one. The filename's slug names her key
    /// instead, matched against her signed device record — a claim checked, not
    /// believed — and everything downstream is unchanged.
    ///
    /// Both readers, through `appliedOpIds`.
    func test_aReviewersUnsealedManuscriptTextIsRefusedInAFileWithNoSeal()
    async throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("a", kind: .admitted, role: Permit.reviewerRole)
        try writeFileUnsealed(by: sam.author, ops: [
            op("text", by: sam.author),
            op("note", by: sam.author, kind: .claudeComment),
        ])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["note"],
                       "a reviewer's note applies; her manuscript text does "
                           + "not, sealed or not")
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device that may not write it here"])
    }

    /// The neutrality pair: **a book author's unsealed file applies whole**, so
    /// nothing about an ordinary book moved.
    func test_aBookAuthorsUnsealedFileAppliesWhole() async throws {
        try writeRootRecord()
        try admitSam()
        try writeFileUnsealed(by: sam.author, ops: [
            op("text", by: sam.author),
            op("note", by: sam.author, kind: .claudeComment),
        ])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["note", "text"].sorted())
        XCTAssertEqual(linesRecords(), [])
    }

    // MARK: - §5 row 1's scope half, both directions

    func test_aPieceLeavingHerScopeKeepsWhatCameBeforeTheMark() async throws {
        try writeRootRecord()
        try admitSam()
        let url = try samsFile([
            op("hers", by: sam.author), op("notHersAnyMore", by: sam.author),
        ])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: [docId])
        try writeEvent("b", kind: .scopeChanged, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-other"],
                       mark: try mark(of: url, cuttingAfterLineAt: 0))

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["hers"])
    }

    func test_aPieceJoiningHerScopeAppliesWhatComesAfterTheMark() async throws {
        try writeRootRecord()
        try admitSam()
        let url = try samsFile([
            op("tooEarly", by: sam.author), op("hersNow", by: sam.author),
        ])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-other"])
        try writeEvent("b", kind: .scopeChanged, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-other", docId],
                       mark: try mark(of: url, cuttingAfterLineAt: 0))

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["hersNow"])
    }

    // MARK: - §5 row 6 — the root on her piece

    func test_theRootWritingInHerPieceIsApplied() async throws {
        try writeRootRecord()
        try admitSam()
        try writeFile(by: root.author, ops: [op("rootsEdit", by: root.author)])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: [docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["rootsEdit"])
        XCTAssertTrue(linesRecords().isEmpty)
    }

    // MARK: - The actor rows, on this device's own hand

    /// **`.mine` lines are partitioned too**, and the words are KEPT: the line
    /// leaves the document and lands in a `.lines` record with the sentence
    /// that says why (spec §5 — *set aside in her name*).
    func test_theAssistantsManuscriptLineIsRefusedInThisDevicesOwnFile() async throws {
        try writeRootRecord()
        try writeFile(
            by: root.assistant,
            ops: [
                op("aNote", by: root.assistant, kind: .claudeComment),
                op("aParagraph", by: root.assistant),
            ])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["aNote"],
                       "a note is the assistant's row; a paragraph is not")
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written by the assistant, which never changes the manuscript"])
        // **The words are in the backup**, which is what makes this a set-aside
        // rather than a loss (item 5 of the wiring brief).
        XCTAssertTrue(try archivedLines().contains("aParagraph"),
                      "the refused line is kept in backup")
    }

    // MARK: - What the LOAD wrote, whoever an older build had sign it

    /// **A released build's assistant-signed bootstrap is APPLIED** (final fix
    /// wave, W3(a); whole-branch review F3).
    ///
    /// v0.37 through v0.40 signed the load path's own emissions with whichever
    /// actor opened the document. An MCP tool opening a never-opened piece
    /// therefore left an `assistant-…` file whose FIRST LINE is that document's
    /// `bootstrap` — and a refused bootstrap is a document with no opening op:
    /// it derives empty, and the first autosave writes that empty render over
    /// the manuscript. So the rule is permanent rather than time-boxed, and it
    /// waives the ACTOR narrowing, never the permit.
    func test_aReleasedBuildsAssistantSignedBootstrapIsApplied() async throws {
        try writeRootRecord()
        try writeFile(
            by: root.assistant,
            ops: [
                op("theOpeningOp", by: root.assistant, kind: .bootstrap),
                op("anAnchorBreadcrumb", by: root.assistant, kind: .taskCreate),
            ])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied.sorted(), ["anAnchorBreadcrumb", "theOpeningOp"])
        XCTAssertTrue(linesRecords().isEmpty, "nothing set aside")
    }

    /// **It survives the first reviewer P3b creates**, which is why it is not
    /// gated on `hasNarrowingPermits`: a grandfather that switched off the day
    /// somebody was demoted would un-apply every such bootstrap in the book,
    /// which is the same defect arriving later.
    func test_theGrandfatherIsNotSwitchedOffByABookGainingAReviewer() async throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("01", kind: .roleChanged, role: Permit.reviewerRole)
        try writeFile(
            by: root.assistant,
            ops: [op("theOpeningOp", by: root.assistant, kind: .bootstrap)])

        let narrowed = try await reader().trust().hasNarrowingPermits
        XCTAssertTrue(narrowed)
        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["theOpeningOp"])
        XCTAssertTrue(linesRecords().isEmpty)
    }

    /// **And a REVIEWER's device gets no pardon from it**, because the person's
    /// permit still judges the line: hers refuses manuscript text whoever on
    /// her machine signed it, which is the answer her own hand gets too.
    func test_aReviewersAssistantSignedBootstrapIsStillRefused() async throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("01", kind: .admitted, role: Permit.reviewerRole)
        try writeFile(
            by: sam.assistant,
            ops: [op("herOpeningOp", by: sam.assistant, kind: .bootstrap)])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, [])
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device that may not write it here"],
            "the sentence her own hand's line gets — because the actor row was "
                + "waived and it is her permit that refused it")
        XCTAssertTrue(try archivedLines().contains("herOpeningOp"),
                      "refused, and the words are kept")
    }

    /// **The STOP, through a real load.** None of the load's three
    /// `typingBurst` emissions writes a `synthesisSource`, so on disk they are
    /// indistinguishable from a person typing — there is no discriminator to
    /// write a rule against, and widening to every burst would say that MCP
    /// may move the manuscript after all. An assistant-signed burst is
    /// therefore still refused, and its words still kept.
    func test_anAssistantSignedTypingBurstIsStillRefusedBesideAnAppliedBootstrap()
        async throws
    {
        try writeRootRecord()
        try writeFile(
            by: root.assistant,
            ops: [
                op("theOpeningOp", by: root.assistant, kind: .bootstrap),
                op("aParagraph", by: root.assistant),
            ])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["theOpeningOp"])
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written by the assistant, which never changes the manuscript"])
        XCTAssertTrue(try archivedLines().contains("aParagraph"))
    }

    // MARK: - Pending, never set aside

    func test_anUnknownOpKindIsHeldWhereTheLineIsJudged() async throws {
        try writeRootRecord()
        try admitSam()
        try writeFile(
            by: sam.assistant,
            ops: [op("today", by: sam.assistant, kind: .claudeComment)],
            extraLines: [try futureKindLine("fromTomorrow", by: sam.assistant)])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["today"])
        let provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.pendingLines, 1)
        XCTAssertEqual(provenance.quarantinedLines, 0, "nothing is wrong with it")
        XCTAssertTrue(linesRecords().isEmpty)
    }

    /// **A book author's own hand is not judged, so her unknown kind reaches
    /// the parser exactly as it did before P3** (fix round 1, I3's ruling) —
    /// through both readers, which is where a divergence would show.
    func test_aBookAuthorsUnknownKindIsLeftToTheParser() async throws {
        try writeRootRecord()
        try admitSam()
        try samsFile(
            [op("today", by: sam.author)],
            extraLines: [try futureKindLine("fromTomorrow", by: sam.author)])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied.sorted(), ["fromTomorrow", "today"])
        let provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.pendingLines, 0)
        XCTAssertEqual(provenance.quarantinedLines, 0)
    }

    /// **D5 — a permit-pending line does not speak the admission vocabulary.**
    /// Sam is ADMITTED; a line of hers this build cannot judge is held, and
    /// nothing counts it as waiting for somebody to be let in.
    func test_anAdmittedPersonsUnjudgeableLineIsNotWaitingForAdmission() async throws {
        try writeRootRecord()
        try admitSam()
        try writeFile(
            by: sam.assistant,
            ops: [op("today", by: sam.assistant, kind: .claudeComment)],
            extraLines: [try futureKindLine("fromTomorrow", by: sam.assistant)])

        let provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.pendingOpLines, 1, "it IS held")
        XCTAssertEqual(provenance.pendingStrangerOpLines, 0,
                       "and she is already in the book")
        XCTAssertFalse(provenance.hasPendingAdmission)
        XCTAssertTrue(provenance.pendingStrangersByDevice.isEmpty)
    }

    /// The converse, in the same shape: a device with NO person record IS
    /// waiting, and the narrowing has not made the P2 sentence disappear.
    func test_aStrangersHeldLinesAreStillWaitingForAdmission() async throws {
        try writeRootRecord()
        try samsFile([op("02", by: sam.author)])

        let provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.pendingStrangerOpLines, 1)
        XCTAssertTrue(provenance.hasPendingAdmission)
        XCTAssertEqual(
            Array(provenance.pendingStrangersByDevice.keys), [samPerson])
    }

    // MARK: - §4.5 — her new piece

    func test_herLinesInAPieceNobodyHasWrittenArePendingAndHardenOnce() async throws {
        try writeRootRecord()
        try admitSam()
        try samsFile([op("herOpening", by: sam.author)])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-hers"])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, [])
        var provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.pendingOpLines, 1, "a question, not a violation")
        // **And the load says what it IS** (P3b smoke find F2): her opening is
        // a paragraph of prose, not a note — the words History and the sheet
        // then put after the number.
        XCTAssertEqual(
            provenance.pendingWaitingByDevice.values.first?.phrase?.text, "1 paragraph")
        XCTAssertEqual(
            provenance.pendingWaitingByDevice.values.first?.peek, "herOpening")
        XCTAssertEqual(provenance.quarantinedLines, 0)
        XCTAssertTrue(linesRecords().isEmpty)
        XCTAssertEqual(provenance.pendingStrangerOpLines, 0,
                       "and not an admission question either")

        // The root writes the piece's text: it is theirs now, and her opening
        // hardens from held to set aside. **Only this direction.**
        try writeFile(by: root.author, ops: [op("rootsText", by: root.author)])

        let afterwards = try await appliedOpIds()
        XCTAssertEqual(afterwards, ["rootsText"])
        provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.quarantinedLines, 2,
                       "her opening and the seal that travels with it")
        XCTAssertEqual(provenance.pendingOpLines, 0)
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device that may not write it here"])
    }

    /// **The walk says WHICH held lines were somebody starting a piece**
    /// (P3b Task 7, finding B).
    ///
    /// `.cannotJudge` and §4.5 hold a line under the very same string —
    /// `trust.person(forSealKey:)` — so nothing downstream could tell them
    /// apart, and the two want opposite sentences: *a newer build will know*
    /// against *is this piece hers?*. Re-deriving it at a surface would need
    /// the permit, the actor, the class AND the op's `Written` — the whole
    /// partition again, which is a second classifier. So the partition that
    /// already decided it writes it down, in the carrier that already carries
    /// its other per-line product.
    func test_theWalkSaysWhichHeldLinesStartedAPieceNobodyHasClaimed() async throws {
        try writeRootRecord()
        try admitSam()
        try samsFile([op("herOpening", by: sam.author)])
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-hers"])

        let carrier = AmendmentPermits()
        let loaded = try await reader().loadDiagnosed(
            docId: docId, amendmentPermits: carrier)
        XCTAssertEqual(loaded.provenance.pendingOpLines, 1, "it IS held")
        XCTAssertEqual(carrier.whoStartedAPiece, [samPerson])
    }

    /// The other direction, and the one that makes the flag worth carrying: a
    /// line held because this BUILD cannot judge it is not a piece start, even
    /// though it is held under the same holder in a document no book author
    /// has written a word of.
    func test_aLineThisBuildCannotJudgeIsNotAPieceStart() async throws {
        try writeRootRecord()
        try admitSam()
        try writeFile(
            by: sam.assistant,
            ops: [op("today", by: sam.assistant, kind: .claudeComment)],
            extraLines: [try futureKindLine("fromTomorrow", by: sam.assistant)])

        let carrier = AmendmentPermits()
        let loaded = try await reader().loadDiagnosed(
            docId: docId, amendmentPermits: carrier)
        XCTAssertEqual(loaded.provenance.pendingOpLines, 1, "it IS held")
        XCTAssertTrue(
            carrier.whoStartedAPiece.isEmpty,
            "nobody started a piece — this build simply cannot read the line")
    }

    /// And a book nobody has narrowed records nothing at all, because §4.5
    /// cannot fire in one: every permit there is author-of-the-whole-book.
    func test_anUnNarrowedBookRecordsNoPieceStart() async throws {
        try writeRootRecord()
        try admitSam()
        try samsFile([op("02", by: sam.author)])

        let carrier = AmendmentPermits()
        let loaded = try await reader().loadDiagnosed(
            docId: docId, amendmentPermits: carrier)
        XCTAssertEqual(loaded.ops.map(\.opId), ["02"], "applied, as ever")
        XCTAssertTrue(carrier.whoStartedAPiece.isEmpty)
    }

    /// **One rule, two access points.** The TABLE answers the stranger
    /// question off the set `resolve` took from the same registry, so the load
    /// can stamp the split without keeping a registry and the sheet cannot
    /// disagree with the sentence (D5).
    func test_theTableAndTheRegistryAgreeAboutWhoIsAStranger() async throws {
        try writeRootRecord()
        try admitSam()
        let registry = try XCTUnwrap(
            try TrustResolution.verifiedRegistry(projectURL: projectURL, cache: cache))
        let table = try await reader().trust()
        let outsider = LocalIdentities.softwareForTesting().author.fingerprint

        for fingerprint in [rootPerson, samPerson, outsider] {
            XCTAssertEqual(
                table.isStrangerDevice(fingerprint),
                registry.isStrangerDevice(fingerprint),
                "one rule for \(DeviceCode.short(fingerprint))")
        }
        XCTAssertFalse(table.isStrangerDevice(samPerson))
        XCTAssertTrue(table.isStrangerDevice(outsider))
    }

    // MARK: - A rotated segment costs what its tail costs

    /// **A settled segment is partitioned too.** A container whose signature
    /// this device stands behind is normally applied WHOLE without being
    /// walked — so without this, a demoted device could escape the permit by
    /// ROTATING, which is maintenance it performs on itself. That is P2b Task
    /// 10's live-tail-versus-segment asymmetry one rule along.
    func test_aDemotedDevicesRotatedSegmentIsRefusedAsItsTailWouldBe() async throws {
        try writeRootRecord()
        try admitSam()
        let tail = try samsFile([
            op("before", by: sam.author), op("after", by: sam.author),
        ])
        let cut = try mark(of: tail, cuttingAfterLineAt: 0)

        // Rotate Sam's whole tail into a signed `.mzseg` — the file the
        // partition must still reach. `threshold: 1` makes any tail oversized.
        let samsStore = OpLogStore(
            projectURL: projectURL, identities: sam, state: samState)
        let segment = try await samsStore.sealTailIfNeeded(
            docId: docId, deviceSlug: sam.author.slug, threshold: 1)
        XCTAssertNotNil(segment, "the fixture really rotated")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: tail.path),
            "rotation deletes the tail it sealed")

        // Before the demotion, the settled segment applies whole.
        let whole = try await appliedOpIds("a settled segment")
        XCTAssertEqual(whole, ["after", "before"].sorted())

        try writeEvent("a", kind: .admitted, role: Permit.authorRole)
        try writeEvent("b", kind: .roleChanged, role: Permit.reviewerRole, mark: cut)

        let partitioned = try await appliedOpIds("after the demotion")
        XCTAssertEqual(partitioned, ["before"],
                       "the mark cuts inside the segment, exactly as in the tail")
    }

    /// **A contested actor key stays nobody's** (fix round 3, minor 2).
    ///
    /// Two device records claim one key, so `Registry.actorKeyOwners` awards
    /// it to neither — and the filename must not step in and decide the one
    /// thing the dispute rule refuses to decide. A person record naming that
    /// key makes its lines APPLIED at the verdict, so they really do reach the
    /// partition; they are held there, never narrowed by a name.
    func test_aContestedActorKeyIsNarrowedByNothing() async throws {
        try writeRootRecord()
        // Two verified device records, both claiming Sam's assistant key.
        for (owner, name) in [(sam.author, "Sam’s Mac"), (sam.translator, "A liar")] {
            try RegistryWriter.write(
                DeviceRecord(
                    device: owner.fingerprint, name: name, kind: .mac,
                    actors: [
                        DeviceActor.author.rawValue: owner.fingerprint,
                        DeviceActor.assistant.rawValue: sam.assistant.fingerprint,
                    ],
                    madeAt: Date(timeIntervalSince1970: 5)),
                signedBy: owner, in: projectURL)
        }
        // And a person record for the contested key itself, which is what the
        // admission sheet offers when a held span has no owner to name.
        try RegistryWriter.write(
            PersonRecord(
                person: sam.assistant.fingerprint, label: "Sam", ownName: "Sam’s Mac",
                admittedAt: Date(timeIntervalSince1970: 20), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try writeFile(
            by: sam.assistant,
            ops: [op("aNote", by: sam.assistant, kind: .claudeComment)])

        let table = try await reader().trust()
        XCTAssertNil(table.actor(forSealKey: sam.assistant.fingerprint),
                     "the dispute rule awards it to nobody")
        XCTAssertTrue(table.aDeviceRecordNames(sam.assistant.fingerprint),
                      "and the registry HAS an opinion about it, so no filename may")

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, [], "held, not narrowed by a name")
        let provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.pendingOpLines, 1)
        XCTAssertEqual(provenance.quarantinedLines, 0)
    }

    // MARK: - Which of the four writers a key is (fix round 1, I5)

    /// **A person record written for somebody's ASSISTANT key does not make
    /// that key an author.**
    ///
    /// The window is real: a stranger's held span is keyed on the sealing key
    /// where no device record names it, so before Sam's device record syncs
    /// the writer can be asked about — and admit — her assistant fingerprint.
    /// Reading `.author` off the person record there would apply
    /// assistant-signed manuscript text into the book. The actor comes off the
    /// file's own name instead, which can only ever narrow.
    func test_aPersonRecordOnAnAssistantKeyStillGetsTheAssistantsRow() async throws {
        try writeRootRecord()
        // Sam's ASSISTANT admitted as a person, with NO device record at all.
        try RegistryWriter.write(
            PersonRecord(
                person: sam.assistant.fingerprint, label: "Sam", ownName: "Sam’s Mac",
                admittedAt: Date(timeIntervalSince1970: 20), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try writeFile(
            by: sam.assistant,
            ops: [
                op("aNote", by: sam.assistant, kind: .claudeComment),
                op("aParagraph", by: sam.assistant),
            ])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["aNote"], "her note is the assistant's row")
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written by the assistant, which never changes the manuscript"])
    }

    /// The P2 case, unchanged: a person record on an AUTHOR key, no device
    /// record, everything applies as it always did.
    func test_aPersonRecordOnAnAuthorKeyIsAnAuthorAsItAlwaysWas() async throws {
        try writeRootRecord()
        try RegistryWriter.write(
            PersonRecord(
                person: samPerson, label: "Sam", ownName: "Sam’s Mac",
                admittedAt: Date(timeIntervalSince1970: 20), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try samsFile([op("hers", by: sam.author)])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["hers"])
        XCTAssertTrue(linesRecords().isEmpty)
    }

    /// And a filename that does not describe its own contents narrows nothing:
    /// the line is HELD, because nothing here can say which row it is on.
    func test_aDeviceIdWhoseFingerprintIsNotTheSealsHoldsTheLine() async throws {
        try writeRootRecord()
        try RegistryWriter.write(
            PersonRecord(
                person: samPerson, label: "Sam", ownName: "Sam’s Mac",
                admittedAt: Date(timeIntervalSince1970: 20), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        // Sam's key, sealed by Sam — in a file named for somebody else's slug.
        let bytes = try fileBytes(by: sam.author, ops: [op("hers", by: sam.author)])
        try bytes.write(
            to: try OpLogStore.opLogFileURL(
                forDocId: docId, deviceSlug: root.assistant.slug, in: projectURL),
            options: .atomic)

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, [])
        let provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.pendingOpLines, 1, "held, never refused")
        XCTAssertEqual(provenance.quarantinedLines, 0)
    }

    // MARK: - What governs a stranger's lines once she is let in (fix round 3)

    /// **A stranger admitted as a REVIEWER is a reviewer for what she wrote
    /// while she was a stranger.**
    ///
    /// Her held lines are SEEN, so the admission's mark names them and they
    /// judge OLD — and if the opening entry were the book author's, admitting
    /// her would apply her manuscript text. Her notes are hers on any rung and
    /// are applied; her text is not and is set aside.
    func test_aStrangerAdmittedAsAReviewerHasHerTextRefusedAndHerNotesKept() async throws {
        try writeRootRecord()
        try samsFile([
            op("herNote", by: sam.author, kind: .claudeComment),
            op("herText", by: sam.author),
        ])
        let held = try await loadedProvenance().pendingOpLines
        XCTAssertEqual(held, 2, "a stranger's span is held before she is let in")

        let seen = try await seenMark()
        try admitSam()
        try writeEvent("a", kind: .admitted, role: Permit.reviewerRole, mark: seen)

        let applied = try await appliedOpIds("once she is a reviewer")
        XCTAssertEqual(applied, ["herNote"])
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device that may not write it here"])
    }

    /// The other direction: admitted as an author of the whole book, the same
    /// held span applies whole.
    func test_aStrangerAdmittedAsABookAuthorHasEverythingApplied() async throws {
        try writeRootRecord()
        try samsFile([
            op("herNote", by: sam.author, kind: .claudeComment),
            op("herText", by: sam.author),
        ])
        let seen = try await seenMark()
        try admitSam()
        try writeEvent("a", kind: .admitted, role: Permit.authorRole, mark: seen)

        let applied = try await appliedOpIds("once she is a book author")
        XCTAssertEqual(applied, ["herNote", "herText"])
        XCTAssertTrue(linesRecords().isEmpty)
    }

    /// **And a P2-admitted author's demotion still does not reach back.** She
    /// has a person record and no `admitted` event, which is what every P2
    /// admission looks like, so her opening permit is the whole book.
    func test_aP2AdmittedAuthorsDemotionDoesNotReachBack() async throws {
        try writeRootRecord()
        try admitSam()
        try samsFile([op("before", by: sam.author), op("after", by: sam.author)])
        let url = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: sam.author.slug, in: projectURL)
        try writeEvent("a", kind: .roleChanged, role: Permit.reviewerRole,
                       mark: try mark(of: url, cuttingAfterLineAt: 0))

        let applied = try await appliedOpIds("her first event is a demotion")
        XCTAssertEqual(applied, ["before"])
    }

    /// A first event of a kind this build cannot read holds her lines and sets
    /// nothing aside.
    func test_aFirstEventOfAnUnknownKindHoldsHerLinesAndRefusesNothing() async throws {
        try writeRootRecord()
        try admitSam()
        try samsFile([op("hers", by: sam.author)])
        try writeEvent("a", kind: .unknown("enrolled"), role: Permit.authorRole)

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, [])
        let provenance = try await loadedProvenance()
        XCTAssertEqual(provenance.pendingOpLines, 1)
        XCTAssertEqual(provenance.quarantinedLines, 0)
        XCTAssertTrue(linesRecords().isEmpty)
    }

    // MARK: - A `.sig` that is gone only costs a walk where one is due

    /// **A no-events book keeps the fast path** (fix round 3, minor 1). With
    /// no permit history and the AUTHOR's own name on the file, the partition
    /// could refuse nothing in it, so a missing signature buys a walk that
    /// could only ever reach answers the fast path never would.
    func test_aNoEventsBookKeepsTheFastPathWhenTheSignatureIsGone() async throws {
        try writeRootRecord()
        try admitSam()
        try samsFile([op("t0", by: sam.author), op("t1", by: sam.author)])
        let samsStore = OpLogStore(
            projectURL: projectURL, identities: sam, state: samState)
        let segment = try await samsStore.sealTailIfNeeded(
            docId: docId, deviceSlug: sam.author.slug, threshold: 1)
        let first = try await appliedOpIds("before the signature goes")
        XCTAssertEqual(first, ["t0", "t1"])
        try FileManager.default.removeItem(
            at: OpLogStore.segmentSignatureURL(for: try XCTUnwrap(segment)))

        let applied = try await appliedOpIds("and after")
        XCTAssertEqual(applied, ["t0", "t1"])
        let provenance = try await loadedProvenance()
        let file = try XCTUnwrap(provenance.files.first)
        XCTAssertEqual(file.segmentVerified, true,
                       "the settled fast path, not the walk")
    }

    // MARK: - A mark selects a PERMIT; it blesses nothing (fix round 2)

    /// **A promotion is not a pardon, even when the refused text is the LAST
    /// thing in the file.**
    ///
    /// This is the case that shows why a permit event's position cannot be
    /// *the last line the root APPLIED*. Sam is a reviewer and her file ends
    /// in manuscript text this Mac refused; the last applied line is the note
    /// BEFORE it, so under that rule her text would judge NEW, land under the
    /// author permit she was just given, and be applied. Spec §5 forbids
    /// exactly that. The position is the last line the root SAW and judged —
    /// the seal that closes her refused text — so the text stays old, stays
    /// hers-as-a-reviewer, and stays refused.
    func test_aPromotionIsNotAPardonWhenTheRefusedTextIsLastInTheFile() async throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("a", kind: .admitted, role: Permit.reviewerRole)
        try samsFile([
            op("herNote", by: sam.author, kind: .claudeComment),
            op("herText", by: sam.author),
        ])

        let before = try await appliedOpIds("while she is a reviewer")
        XCTAssertEqual(before, ["herNote"], "the fixture really refuses her text")

        // The two positions differ here, and that is the whole point: the
        // applied one stops before her refused text, the seen one takes it in.
        let seen = try await seenMark()
        let applied = try await appliedMark()
        XCTAssertNotEqual(
            seen.values.first?.line, applied.values.first?.line,
            "a refused trailing line is seen and is not applied")

        try writeEvent("b", kind: .roleChanged, role: Permit.authorRole, mark: seen)

        let after = try await appliedOpIds("and after the promotion")
        XCTAssertEqual(after, ["herNote"], "a promotion is not a pardon")
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device that may not write it here"])
    }

    /// **A demotion does not reach back into a segment that had one refused
    /// line in it.**
    ///
    /// A segment holding honestly applied lines AND something held back is not
    /// *wholly applied* — and if that were the test for listing its digest, it
    /// would go unlisted, every line in it would judge NEW, and the demotion
    /// would refuse work the writer has been reading for months. The digest
    /// says *the root read this whole file*, which is true, and the lines
    /// inside keep the permits they were written under.
    func test_aDemotionDoesNotReachBackIntoASegmentWithSomethingHeldInIt() async throws {
        try writeRootRecord()
        try admitSam()
        // Narrowed from the start, so an unknown KIND inside her file is
        // genuinely held rather than skipped as a book author's own hand.
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: [docId])
        try samsFile(
            [op("t0", by: sam.author), op("t1", by: sam.author)],
            extraLines: [try futureKindLine("fromTomorrow", by: sam.author)])
        let samsStore = OpLogStore(
            projectURL: projectURL, identities: sam, state: samState)
        let rotated = try await samsStore.sealTailIfNeeded(
            docId: docId, deviceSlug: sam.author.slug, threshold: 1)
        XCTAssertNotNil(rotated, "the fixture really rotated")

        let before = try await appliedOpIds("inside her own piece")
        XCTAssertEqual(before, ["t0", "t1"])
        let held = try await loadedProvenance().pendingOpLines
        XCTAssertEqual(held, 1, "and one line of it is held")

        let seen = try await seenMark()
        XCTAssertEqual(
            seen.values.first?.segments.count, 1,
            "the root read the whole segment, refusals and all")
        try writeEvent("b", kind: .roleChanged, role: Permit.reviewerRole, mark: seen)

        let after = try await appliedOpIds("and after the demotion")
        XCTAssertEqual(after, ["t0", "t1"], "what she wrote before then stays")
        XCTAssertTrue(linesRecords().isEmpty)
    }

    /// **A line held because this build cannot judge it was still SEEN.** The
    /// trailing unsealed span is where the two positions can differ over a
    /// held line, so that is where this is asked.
    func test_aPermitPendingTrailingLineWasSeen() async throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: [docId])
        // [text, seal, unknown-kind] — the held line is AFTER the seal, so the
        // seal cannot stand in for it as the file's last line.
        let url = try samsFile([op("t0", by: sam.author)])
        var bytes = try Data(contentsOf: url)
        let lines = bytes.split(separator: 0x0A, omittingEmptySubsequences: true)
            .map(Data.init)
        let held = OpLogChain.chainedLine(
            elementJSON: try futureKindLine("fromTomorrow", by: sam.author),
            prev: OpLogChain.lineHash(lines[lines.count - 1]))
        bytes.append(held)
        bytes.append(0x0A)
        try bytes.write(to: url, options: .atomic)

        let pending = try await loadedProvenance().pendingOpLines
        XCTAssertEqual(pending, 1)
        let seen = try await seenMark()
        let applied = try await appliedMark()
        XCTAssertEqual(
            seen.values.first?.line, OpLogChain.lineHash(held),
            "the held line is the last one the root saw")
        XCTAssertEqual(
            applied.values.first?.line, OpLogChain.lineHash(lines[lines.count - 1]),
            "and it is not the last one it applied")
    }

    /// **A torn tail line was not seen.** Bytes that do not close as an object,
    /// with nothing after them, are a write that stopped mid-line — nobody
    /// finished them, so nobody judged them.
    func test_aTornTailLineWasNotSeen() async throws {
        try writeRootRecord()
        try admitSam()
        let url = try samsFile([op("t0", by: sam.author)])
        var bytes = try Data(contentsOf: url)
        let whole = bytes.split(separator: 0x0A, omittingEmptySubsequences: true)
            .map(Data.init)
        bytes.append(Data(#"{"op_id":"torn","doc_i"#.utf8))
        try bytes.write(to: url, options: .atomic)

        let seen = try await seenMark()
        XCTAssertEqual(
            seen.values.first?.line, OpLogChain.lineHash(whole[whole.count - 1]),
            "the position stops at the last line that closed")
    }

    /// **And the revocation's own question is unchanged**: a segment the root
    /// read whole is still listed for it, so `Revoke, keeping what this Mac
    /// already had` gives back the lines it had applied rather than refusing
    /// them for sitting beside one it did not (fix round 2's analysis).
    func test_appliedPositionsStillListsASegmentItReadWhole() async throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: [docId])
        try samsFile(
            [op("t0", by: sam.author)],
            extraLines: [try futureKindLine("fromTomorrow", by: sam.author)])
        let samsStore = OpLogStore(
            projectURL: projectURL, identities: sam, state: samState)
        let rotated = try await samsStore.sealTailIfNeeded(
            docId: docId, deviceSlug: sam.author.slug, threshold: 1)
        XCTAssertNotNil(rotated)

        let applied = try await appliedMark()
        XCTAssertEqual(
            applied.values.first?.segments.count, 1,
            "a partially applied segment is still a segment this Mac read")
    }

    /// **A segment the reader could not get to the end of is listed nowhere.**
    ///
    /// The digest says *the root read this whole file*. Where the chain broke
    /// inside it the root never trusted the bytes after the break, so it did
    /// not read the file whole and must not say it did — and the lines inside
    /// judge NEW later, which is the strict side.
    func test_aSegmentWhoseChainBrokeIsListedNowhere() async throws {
        try writeRootRecord()
        try admitSam()
        let url = try samsFile([op("t0", by: sam.author)])
        // A correctly-shaped line naming a `prev` that is nobody's head.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        var bytes = try Data(contentsOf: url)
        bytes.append(OpLogChain.chainedLine(
            elementJSON: try encoder.encode(op("spliced", by: sam.author)),
            prev: String(repeating: "b", count: 64)))
        bytes.append(0x0A)
        try bytes.write(to: url, options: .atomic)

        let samsStore = OpLogStore(
            projectURL: projectURL, identities: sam, state: samState)
        let segment = try await samsStore.sealTailIfNeeded(
            docId: docId, deviceSlug: sam.author.slug, threshold: 1)
        // Without its signature the container is WALKED, which is the only way
        // an inner break is ever seen at all.
        try FileManager.default.removeItem(
            at: OpLogStore.segmentSignatureURL(for: try XCTUnwrap(segment)))

        let seen = try await seenMark()
        XCTAssertEqual(
            seen.values.first?.segments ?? [], [],
            "the root did not reach the end of it")
        let applied = try await appliedMark()
        XCTAssertEqual(applied.values.first?.segments ?? [], [])
    }

    // MARK: - The revocation runs first, and its answer survives

    /// The two are never folded: a revocation cuts on its own mark, and the
    /// permit judges what it left applied.
    func test_aRevocationAndAPermitBothApplyInOrder() async throws {
        try writeRootRecord()
        try samsFile([
            op("01kept", by: sam.author), op("02after", by: sam.author),
        ])
        try RegistryWriter.write(
            PersonRecord(
                person: samPerson, label: "Sam", ownName: "Sam’s Mac",
                admittedAt: Date(timeIntervalSince1970: 20), admittedBy: rootPerson,
                revokedAt: Date(timeIntervalSince1970: 30), revokedBy: rootPerson,
                highestOpIdSeen: "01kept"),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            DeviceRecord(
                device: samPerson, name: "Sam’s Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: samPerson],
                madeAt: Date(timeIntervalSince1970: 5)),
            signedBy: sam.author, in: projectURL)

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["01kept"])
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written after this device's access was withdrawn"],
            "the revocation's own sentence, not the permit's")
    }

    // MARK: - The verbs, through a real load (P3a Task 7)

    /// Sam's device record and nothing else: a stranger, whose lines are held.
    private func declareSam() throws {
        try RegistryWriter.write(
            DeviceRecord(
                device: samPerson, name: "Sam’s Mac", kind: .mac,
                actors: [
                    DeviceActor.author.rawValue: samPerson,
                    DeviceActor.assistant.rawValue: sam.assistant.fingerprint,
                ],
                madeAt: Date(timeIntervalSince1970: 5)),
            signedBy: sam.author, in: projectURL)
    }

    /// **Appends to Sam's file, keeping every byte already in it.**
    ///
    /// `samsFile` rewrites the whole file from genesis, which mints a fresh
    /// seal — and a mark computed before that names a line hash the rewritten
    /// file no longer holds, so every line judges NEW and the test measures the
    /// fixture rather than the rule. A device that goes on writing APPENDS, and
    /// so does this: it chains from the last line's hash, seal included
    /// (`OpLogChain.verify` advances the head over every line), and adds a seal
    /// of its own at the end.
    @discardableResult
    private func appendToSamsFile(_ ops: [Op]) throws -> URL {
        let url = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: sam.author.slug, in: projectURL)
        var bytes = try Data(contentsOf: url)
        let existing = bytes
            .split(separator: 0x0A, omittingEmptySubsequences: true).map(Data.init)
        var head = OpLogChain.lineHash(try XCTUnwrap(existing.last))

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        for op in ops {
            let line = OpLogChain.chainedLine(
                elementJSON: try encoder.encode(op), prev: head)
            bytes.append(line)
            bytes.append(0x0A)
            head = OpLogChain.lineHash(line)
        }
        let seal = try OpLogChain.Seal.line(
            head: head, identity: sam.author, at: Date(timeIntervalSince1970: 80))
        bytes.append(seal)
        bytes.append(0x0A)
        try bytes.write(to: url, options: .atomic)
        return url
    }

    private func memory() -> AdmissionMemory {
        AdmissionMemory(
            fileURL: projectURL.appendingPathComponent("admission-memory.json"),
            identity: rootPerson)
    }

    /// The root lets Sam in at `permit`, computing the mark through exactly the
    /// production door `DocumentStore.admit` uses.
    @discardableResult
    private func admit(_ permit: Permit) async throws -> PersonRecord {
        let mark = PermitMark(try await seenMark())
        return try RegistryAdmission.admit(
            device: samPerson, label: "Sam", ownName: "Sam’s Mac",
            role: permit.wireRole, scope: permit.wireScope,
            pieces: permit.wirePieces, mark: mark,
            unsigned: try await unsignedSnapshotMark(),
            in: projectURL, by: root.author, cache: cache, memory: memory(),
            now: { Date(timeIntervalSince1970: 60) })
    }

    /// **A stranger admitted as a REVIEWER is a reviewer for everything she
    /// wrote while she was held** (Task 7's first ruling, the *admitted* half).
    ///
    /// Her held lines were SEEN, so the admission's mark names them and they
    /// judge OLD — and *old* means the entry that opens the timeline. If that
    /// entry were the book-author default, admitting her as a reviewer would
    /// apply every manuscript line she had written while waiting at the door.
    /// `PermitTimeline.opening(before:)` is why it is not; this is that rule
    /// through the verb and a real load.
    func test_aStrangerAdmittedAsAReviewerIsAReviewerForWhatSheWroteWhileHeld() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([
            op("01text", by: sam.author),
            op("02note", by: sam.author, kind: .claudeComment),
        ])
        var applied = try await appliedOpIds()
        XCTAssertEqual(applied, [], "a stranger's lines are held")

        try await admit(.reviewer)

        applied = try await appliedOpIds()
        XCTAssertEqual(
            applied, ["02note"],
            "a reviewer's note applies; her manuscript text does not")
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device that may not write it here"])
    }

    /// The converse, and it is what makes the test above bite: admitted as an
    /// author of the whole book, the very same bytes apply.
    func test_theSameStrangerAdmittedAsAnAuthorHasEveryLineApplied() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([
            op("01text", by: sam.author),
            op("02note", by: sam.author, kind: .claudeComment),
        ])

        try await admit(.bookAuthor)

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["01text", "02note"])
        XCTAssertTrue(linesRecords().isEmpty)
    }

    /// **A re-admission does not judge what came before it under the new
    /// permit** (Task 7's first ruling, the *readmitted* half).
    ///
    /// Sam is an author, writes two chapters, is revoked, and is let back in as
    /// a reviewer. `RegistryAdmission.admit` mints `readmitted` — and because
    /// `readmitted` is a change like any other rather than an arrival, the
    /// lines before its mark stay under the permit that held when they were
    /// written. Had it minted `admitted`, its permit would have governed
    /// everything she ever wrote and both chapters would leave the book.
    func test_aReadmissionAsAReviewerDoesNotReachBackThroughHerChapters() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("01text", by: sam.author), op("02text", by: sam.author)])
        try await admit(.bookAuthor)
        let first = try await appliedOpIds()
        XCTAssertEqual(first, ["01text", "02text"])

        try RegistryAdmission.revoke(
            person: samPerson, in: projectURL, by: root.author,
            highestOpIdSeen: "02text", mark: PermitMark(try await appliedMark()),
            cache: cache, now: { Date(timeIntervalSince1970: 70) })
        try await admit(.reviewer)

        let applied = try await appliedOpIds()
        XCTAssertEqual(
            applied, ["01text", "02text"],
            "what she wrote as an author stays in the book")
        XCTAssertTrue(linesRecords().isEmpty)
        XCTAssertEqual(
            try RegistryReader.load(projectURL: projectURL).events
                .filter { $0.subject == samPerson }
                .sorted { $0.event < $1.event }
                .map(\.kind),
            [.admitted, .revoked, .readmitted])
    }

    /// **The case the ruling is actually about: a P2 author, let back in as a
    /// reviewer.** She has no `admitted` event — P2 admitted her with a record
    /// and nothing else — so the first event in her history is whatever the
    /// re-admission writes. Written as `admitted`, `PermitTimeline.opening`
    /// would read her whole history as a reviewer's and both chapters would
    /// leave the book. Written as `readmitted`, the opening is the
    /// book-author default P2 meant and they stay.
    func test_aP2AuthorLetBackInAsAReviewerKeepsTheChaptersSheWrote() async throws {
        try writeRootRecord()
        try admitSam()
        try samsFile([op("01text", by: sam.author), op("02text", by: sam.author)])
        // The P2-era revocation: a record, no event.
        try RegistryWriter.write(
            PersonRecord(
                person: samPerson, label: "Sam", ownName: "Sam’s Mac",
                admittedAt: Date(timeIntervalSince1970: 20), admittedBy: rootPerson,
                revokedAt: Date(timeIntervalSince1970: 50), revokedBy: rootPerson,
                highestOpIdSeen: "02text"),
            signedBy: root.author, in: projectURL)

        try await admit(.reviewer)

        let applied = try await appliedOpIds()
        XCTAssertEqual(
            applied, ["01text", "02text"],
            "what she wrote while P2 called her an author stays in the book")
        XCTAssertTrue(linesRecords().isEmpty)
    }

    /// And the other half of the same act: what she writes AFTER being let back
    /// in as a reviewer is refused, so the re-admission is a real demotion and
    /// not a way of keeping everything.
    func test_whatSheWritesAfterTheReadmissionIsJudgedByTheNewPermit() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("01text", by: sam.author)])
        try await admit(.bookAuthor)
        try RegistryAdmission.revoke(
            person: samPerson, in: projectURL, by: root.author,
            highestOpIdSeen: "01text", mark: PermitMark(try await appliedMark()),
            cache: cache, now: { Date(timeIntervalSince1970: 70) })
        try await admit(.reviewer)

        try appendToSamsFile([op("03after", by: sam.author)])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["01text"])
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device after its permission here changed"],
            "after a re-admission is after something changed, which is its own clause")
    }

    /// **A marked revocation resists a BACKDATED opId** (Task 7's sixth
    /// ruling). The revocation event carries chain positions; an opId carries a
    /// timestamp its own writer chose, and a device shut out can stamp fresh
    /// text with an old id. Here `00backdated` sorts below the recorded mark
    /// and is written after it, and the position refuses it anyway.
    func test_aMarkedRevocationResistsABackdatedOpId() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("05kept", by: sam.author)])
        try await admit(.bookAuthor)
        try RegistryAdmission.revoke(
            person: samPerson, in: projectURL, by: root.author,
            highestOpIdSeen: "05kept", mark: PermitMark(try await appliedMark()),
            cache: cache, now: { Date(timeIntervalSince1970: 70) })

        try appendToSamsFile([op("00backdated", by: sam.author)])

        let applied = try await appliedOpIds()
        XCTAssertEqual(
            applied, ["05kept"],
            "position decides, and the backdated line is after the cut")
    }

    /// The control for it, and the reason the ruling exists: with the event
    /// removed, the same bytes fall to the opId path and the backdated line is
    /// KEPT — which is exactly the hole P2's mark had.
    func test_withoutTheEventTheSameBackdatedLineIsKept() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("05kept", by: sam.author)])
        try await admit(.bookAuthor)
        try RegistryAdmission.revoke(
            person: samPerson, in: projectURL, by: root.author,
            highestOpIdSeen: "05kept", mark: PermitMark(try await appliedMark()),
            cache: cache, now: { Date(timeIntervalSince1970: 70) })
        try appendToSamsFile([op("00backdated", by: sam.author)])
        // Every event this book holds, removed — a P2-era revocation exactly.
        // This device's MEMORY of them has to go too, or `RegistryCache
        // .reconcile` puts them straight back, which is what it is for: an
        // event deleted out from under a device is restored and reported
        // (P2's spec §2.4). That it does so is worth knowing here — deleting
        // the folder is not a way to escape a permit.
        try FileManager.default.removeItem(
            at: RegistryWriter.directoryURL(.events, in: projectURL))
        cache.forget(projectURL)

        let applied = try await appliedOpIds()
        XCTAssertEqual(
            applied, ["00backdated", "05kept"],
            "the opId path is unchanged, and it is what the positions replace")
    }

    /// *Set aside everything it wrote* keeps nothing under the event either —
    /// an empty mark judges every line NEW, which is what a nil
    /// `highestOpIdSeen` has always meant.
    func test_aRevocationSettingAsideEverythingKeepsNothingUnderTheEvent() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("01text", by: sam.author), op("02text", by: sam.author)])
        try await admit(.bookAuthor)

        try RegistryAdmission.revoke(
            person: samPerson, in: projectURL, by: root.author,
            highestOpIdSeen: nil, mark: .nothingApplied,
            cache: cache, now: { Date(timeIntervalSince1970: 70) })

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, [])
    }

    /// **The carry-forward, at the production door** (fix round 1, minor 7;
    /// this test used to assert that two sweeps of an unchanged-then-appended
    /// file gave non-decreasing positions, which is true of any sweep and bit
    /// nothing).
    ///
    /// The invariant with teeth is the one a lost file exercises: mark Sam's
    /// stream, then let the sweep run with her file no longer there — it
    /// cannot name a position for a stream it cannot see, and a stream a mark
    /// does not name is judged wholly NEW. `writeEvent` carries the earlier
    /// position forward, so the later event still cuts where the root had
    /// actually got to instead of at the beginning of everything.
    func test_aLaterEventKeepsThePositionOfAStreamTheSweepCanNoLongerSee() async throws {
        try writeRootRecord()
        try declareSam()
        let url = try samsFile([op("01", by: sam.author), op("02", by: sam.author)])
        let key = try XCTUnwrap(PermitMark.streamKey(of: url))
        try await admit(.bookAuthor)
        let first = try await seenMark()
        XCTAssertNotNil(first[key]?.line, "the sweep saw her stream")

        // Gone — evicted, moved, mid-sync. Absent is not unreadable, so the
        // sweep answers without it rather than refusing.
        try FileManager.default.removeItem(at: url)
        let second = try await seenMark()
        XCTAssertNil(second[key], "and a sweep cannot name what it cannot see")

        try RegistryAdmission.changePermit(
            person: samPerson, role: Permit.reviewerRole, scope: Permit.bookScope,
            pieces: [], mark: PermitMark(second),
            unsigned: try await unsignedSnapshotMark(),
            in: projectURL, by: root.author, cache: cache,
            now: { Date(timeIntervalSince1970: 90) })

        let latest = try XCTUnwrap(
            RegistryReader.load(projectURL: projectURL).events
                .filter { $0.subject == samPerson }
                .max(by: { $0.event < $1.event }))
        XCTAssertEqual(
            latest.mark[key]?.line, first[key]?.line,
            "the demotion cuts where the root had got to, not at the beginning")
    }

    // MARK: - A short sweep is a refusal, never a shorter mark (fix round 1, I2)

    /// **A directory that exists and will not list THROWS.** It used to answer
    /// empty, and an empty answer omits every stream in the folder — which a
    /// mark judges wholly NEW. For a revocation *keeping what was applied*
    /// that sets aside words this Mac had already applied, which is strictly
    /// more destructive than the opId path the positions replaced.
    func test_aStreamDirectoryThatWillNotListRefusesTheSweep() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("01", by: sam.author)])
        let translations = TranslationStore.directoryURL(in: projectURL)
        try FileManager.default.createDirectory(
            at: translations, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: translations.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: translations.path)
        }

        do {
            _ = try await seenMark()
            XCTFail("a folder that exists and will not list is a short reading")
        } catch let error as OpLogStore.ReadError {
            guard case .unlistableStreamDirectory(let name, _) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(name, ".maugham/translations")
            XCTAssertEqual(OpLogStore.unreadableName(error), ".maugham/translations")
        }
    }

    /// The converse, and the distinction the fix turns on: a directory that is
    /// simply NOT THERE is a book with no translations, and there is nothing
    /// to mark.
    func test_aStreamDirectoryThatIsNotThereIsNotAFailure() async throws {
        try writeRootRecord()
        try declareSam()
        let url = try samsFile([op("01", by: sam.author)])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: TranslationStore.directoryURL(in: projectURL).path))

        let mark = try await seenMark()

        XCTAssertNotNil(mark[try XCTUnwrap(PermitMark.streamKey(of: url))]?.line)
    }

    /// **Task 9's hook.** A file that is simply absent looks exactly like a
    /// stream that never existed; a caller that REMEMBERS what it has applied
    /// from a stream says so, and gets a refusal naming the first one short.
    ///
    /// The memory travels rather than the name since the final fix wave's W2;
    /// this fixture remembers a head the present file holds, so the *present*
    /// half is unchanged.
    func test_expectedStreamsNamesTheOneTheSweepCouldNotFind() async throws {
        try writeRootRecord()
        try declareSam()
        let url = try samsFile([op("01", by: sam.author)])
        let key = try XCTUnwrap(PermitMark.streamKey(of: url))
        let table = try await reader().trust()
        let ids = Set(sam.all.map(\.deviceId))
        let remembered = [key: OpLogDeviceState.ForeignStreamMemory(
            deviceSlug: sam.author.slug.raw, head: nil, segmentDigests: [])]

        // Present: no refusal.
        _ = try OpLogStore.seenPositions(
            ofDeviceIds: ids, in: projectURL, trust: table, expecting: remembered)

        try FileManager.default.removeItem(at: url)
        do {
            _ = try OpLogStore.seenPositions(
                ofDeviceIds: ids, in: projectURL, trust: table, expecting: remembered)
            XCTFail("a stream this device had read before is gone")
        } catch let error as OpLogStore.ReadError {
            guard case .streamMissingFromSweep(let missing) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(missing, key)
            XCTAssertEqual(OpLogStore.unreadableName(error), key)
        }
    }

    /// And the FOLD the opId mark needs has no counterpart here, because there
    /// is nothing to fold: a position is the hash of a LINE, and an op reaches
    /// an open document's mirror only after `opStore.append` has put it in the
    /// file. This pins the premise rather than the prose — a freshly appended
    /// op is inside a mark swept straight afterwards.
    func test_anOpAppendedAMomentAgoIsAlreadyInsideTheMark() async throws {
        try writeRootRecord()
        try declareSam()
        let samsStore = OpLogStore(
            projectURL: projectURL, identities: sam, state: samState)
        try await samsStore.append(op("01", by: sam.author))
        try await samsStore.append(op("02", by: sam.author))

        let mark = PermitMark(try await seenMark())
        let url = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: sam.author.slug, in: projectURL)
        let lines = try Data(contentsOf: url)
            .split(separator: 0x0A, omittingEmptySubsequences: true).map(Data.init)
        let judged = mark.judge(
            streamKey: try XCTUnwrap(PermitMark.streamKey(of: url)),
            fileIsSegmentWithDigest: nil, lines: lines)
        XCTAssertTrue(
            judged.isAllOld,
            "every line this device has written is already in the file the sweep reads")
    }

    // MARK: - An evicted stream is present, not absent (fix round 2, minor B)

    /// **An old-style iCloud placeholder refuses the sweep.**
    ///
    /// macOS evicts a file's contents and leaves `.<name>.icloud` beside it.
    /// The sweep's suffix filters drop that name, so the stream reads as
    /// ABSENT — unnamed by the mark, and therefore judged wholly NEW. It is
    /// I2's hole with no unreadable folder needed: one evicted chapter is
    /// enough, and iCloud evicts chapters for a living.
    func test_anEvictedStreamsPlaceholderRefusesTheSweep() async throws {
        try writeRootRecord()
        try declareSam()
        let url = try samsFile([op("01", by: sam.author), op("02", by: sam.author)])
        let real = url.lastPathComponent
        // What eviction leaves behind: the bytes gone, a placeholder in their
        // place, under a name nothing in the sweep's filters recognises.
        try FileManager.default.removeItem(at: url)
        try Data().write(
            to: url.deletingLastPathComponent()
                .appendingPathComponent(".\(real).icloud"))

        do {
            _ = try await seenMark()
            XCTFail("an evicted stream is present-but-unreadable, not absent")
        } catch let error as OpLogStore.ReadError {
            guard case .unreadableFile(let name, _, let kind) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(name, real, "named by the REAL file, not the placeholder")
            XCTAssertEqual(kind, .history)
            XCTAssertEqual(OpLogStore.unreadableName(error), real)
        }
    }

    /// And it refuses only for a stream of the DEVICE being marked: somebody
    /// else's evicted chapter is not this mark's business, and refusing over
    /// one would make every sweep hostage to every file in the project.
    func test_anotherDevicesPlaceholderDoesNotRefuseThisSweep() async throws {
        try writeRootRecord()
        try declareSam()
        let url = try samsFile([op("01", by: sam.author)])
        let elsewhere = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: root.author.slug, in: projectURL)
        try Data().write(
            to: elsewhere.deletingLastPathComponent()
                .appendingPathComponent(".\(elsewhere.lastPathComponent).icloud"))

        let mark = try await seenMark()

        XCTAssertNotNil(mark[try XCTUnwrap(PermitMark.streamKey(of: url))]?.line)
    }

    /// The name rule itself, both directions — an ordinary file is not a
    /// placeholder, and a placeholder names the file it stands in for.
    func test_thePlaceholderNameRuleReadsBothWays() {
        XCTAssertEqual(
            OpLogStore.nameBehindICloudPlaceholder(".d-one.mac-a.jsonl.icloud"),
            "d-one.mac-a.jsonl")
        XCTAssertNil(OpLogStore.nameBehindICloudPlaceholder("d-one.mac-a.jsonl"))
        XCTAssertNil(OpLogStore.nameBehindICloudPlaceholder(".DS_Store"))
        XCTAssertNil(
            OpLogStore.nameBehindICloudPlaceholder("d-one.jsonl.icloud"),
            "a placeholder is dot-prefixed; this is somebody's oddly named file")
        XCTAssertNil(OpLogStore.nameBehindICloudPlaceholder(".icloud"))
    }
    // MARK: - §4.5 answered — *Theirs* re-judges BY REASON (F9, ruled 2026-09-23)
    //
    // Denver's ruling: a line of hers in the settled piece that was refused
    // ONLY because the piece was not in her permit is re-judged under the
    // granted permit wherever it sits — before her held span, after it, in a
    // segment that arrives later. A line refused for any other reason stays
    // set aside wherever it sits, and a line held for a reason that is not
    // §4.5's stays held. Every test below is one direction of that sentence.

    /// The root answers *Theirs* through the production write: the ordinary
    /// seen mark, and the settled piece named on the event.
    private func answerTheirs(
        _ pieces: Set<String>, settling: Set<String>? = nil,
        at seconds: TimeInterval = 70
    ) async throws {
        let widened = Permit.author(.pieces(pieces))
        _ = try RegistryAdmission.changePermit(
            person: samPerson, role: widened.wireRole, scope: widened.wireScope,
            pieces: widened.wirePieces, mark: PermitMark(try await seenMark()),
            unsigned: try await unsignedSnapshotMark(),
            settling: settling ?? [docId],
            in: projectURL, by: root.author, cache: cache,
            now: { Date(timeIntervalSince1970: seconds) })
    }

    /// Rotate Sam's live tail into a segment and answer its URL.
    @discardableResult
    private func rotateSamsTail() async throws -> URL {
        let samsStore = OpLogStore(
            projectURL: projectURL, identities: sam, state: samState)
        let rotated = try await samsStore.sealTailIfNeeded(
            docId: docId, deviceSlug: sam.author.slug, threshold: 1)
        return try XCTUnwrap(rotated, "the fixture really rotated")
    }

    // MARK: The smoke's own route — a stranger's piece

    /// **F9: a stranger starts a piece, is let in as an author of a DIFFERENT
    /// one, and *Theirs* brings her words in.** Her line was written while she
    /// was held, so the admission's mark names it and it judges OLD — under
    /// the admission's permit. The answer reads that permit as having held the
    /// piece, so the line comes in whatever the mark says.
    func test_theirsBringsInWhatAStrangerWroteInAPieceSheStarted() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("herOpening", by: sam.author)])
        try await admit(.author(.pieces(["doc-hers"])))

        let carrier = AmendmentPermits()
        let before = try await reader().loadDiagnosed(
            docId: docId, amendmentPermits: carrier)
        XCTAssertEqual(before.ops.map(\.opId), [], "held, as §4.5 says")
        XCTAssertEqual(before.provenance.pendingOpLines, 1)
        XCTAssertEqual(carrier.whoStartedAPiece, [samPerson], "the question is put")

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herOpening"], "her words come in")
        let after = try await loadedProvenance()
        XCTAssertEqual(after.pendingOpLines, 0)
        XCTAssertTrue(linesRecords().isEmpty, "nothing was ever set aside")

        // And History says so, off the signed event alone.
        let answer = try XCTUnwrap(
            TrustEvents.derive(
                registry: try RegistryReader.load(projectURL: projectURL),
                cache: cache, mine: root, for: projectURL)
                .first { $0.kind == .scopeChanged && $0.subject == samPerson })
        XCTAssertEqual(answer.settledPieces, [docId])
        XCTAssertTrue(
            TrustEventSentence.sentence(for: answer, labels: [:])
                .contains("already written in the piece they started counts as theirs"))
    }

    /// **The event is the ORDINARY mark plus the piece it settles.** Nothing
    /// positional is written: the mark names her stream exactly where the
    /// root had read to, and the answer is the `settled` field.
    func test_theAnswersEventCarriesTheOrdinaryMarkAndThePiece() async throws {
        try writeRootRecord()
        try declareSam()
        let url = try samsFile([op("herOpening", by: sam.author)])
        let key = try XCTUnwrap(PermitMark.streamKey(of: url))
        try await admit(.author(.pieces(["doc-hers"])))
        let ordinary = try await seenMark()

        try await answerTheirs(["doc-hers", docId])

        let latest = try XCTUnwrap(
            RegistryReader.load(projectURL: projectURL).events
                .filter { $0.subject == samPerson }
                .max(by: { $0.event < $1.event }))
        XCTAssertEqual(latest.kind, .scopeChanged)
        XCTAssertEqual(latest.settled, [docId])
        XCTAssertEqual(latest.mark[key], ordinary[key])
    }

    // MARK: The spec's own route — an admitted author's piece

    /// **The spec's route, plain**: already an author of some pieces, THEN she
    /// opens a piece nobody has claimed.
    func test_theirsBringsInWhatAnAdmittedAuthorWroteInAPieceSheStartedLater()
        async throws
    {
        try writeRootRecord()
        try declareSam()
        try await admit(.author(.pieces(["doc-hers"])))
        try samsFile([op("herOpening", by: sam.author)])
        let held = try await appliedOpIds()
        XCTAssertEqual(held, [], "held, as §4.5 says")

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herOpening"])
        let pending = try await loadedProvenance().pendingOpLines
        XCTAssertEqual(pending, 0)
    }

    /// **The spec's route with an event in between.** A later change of hers
    /// is taken AFTER she wrote in the unclaimed piece, so its mark names that
    /// stream at its last line — which a positional cut could not get behind.
    func test_theirsReachesPastAnEventTakenAfterSheStartedThePiece() async throws {
        try writeRootRecord()
        try declareSam()
        try await admit(.author(.pieces(["doc-hers"])))
        try samsFile([op("herOpening", by: sam.author)])
        let unrelated = Permit.author(.pieces(["doc-hers", "doc-third"]))
        _ = try RegistryAdmission.changePermit(
            person: samPerson, role: unrelated.wireRole,
            scope: unrelated.wireScope, pieces: unrelated.wirePieces,
            mark: PermitMark(try await seenMark()),
            unsigned: try await unsignedSnapshotMark(),
            in: projectURL, by: root.author, cache: cache,
            now: { Date(timeIntervalSince1970: 65) })
        let held = try await appliedOpIds()
        XCTAssertEqual(held, [], "still held: doc-third is not this piece")

        try await answerTheirs(["doc-hers", "doc-third", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herOpening"])
    }

    /// **A widening that does not SAY it settles the piece is a promotion,
    /// and a promotion is not a pardon.** The same permit, installed without
    /// `settled`, leaves what was held before its mark held — which is what
    /// makes the field the whole of the answer.
    func test_theSameWideningWithoutSettlingLeavesHerSpanHeld() async throws {
        try writeRootRecord()
        try declareSam()
        try await admit(.author(.pieces(["doc-hers"])))
        try samsFile([op("herOpening", by: sam.author)])

        try await answerTheirs(["doc-hers", docId], settling: [])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, [])
        let held = try await loadedProvenance().pendingOpLines
        XCTAssertEqual(held, 1)
    }

    // MARK: Scope-only refusals come in, wherever they sit

    /// **A checkpoint refused only because the piece was not hers is
    /// re-judged, BEFORE her held span.** The positional rule left it set
    /// aside; the ruling says the reason decides, and this was the reason.
    func test_aScopeOnlyRefusalBeforeHerSpanComesIn() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([
            op("herCheckpoint", by: sam.author, kind: .checkpoint),
            op("herOpening", by: sam.author),
        ])
        try await admit(.author(.pieces(["doc-hers"])))
        let refusedBefore = try await loadedProvenance().quarantinedLines
        XCTAssertTrue(refusedBefore > 0, "the checkpoint is refused before the answer")

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herCheckpoint", "herOpening"].sorted())
        let refused = try await loadedProvenance().quarantinedLines
        XCTAssertEqual(refused, 0)
    }

    /// And AFTER it, which the positional rule already did.
    func test_aScopeOnlyRefusalAfterHerSpanComesIn() async throws {
        try writeRootRecord()
        try declareSam()
        try await admit(.author(.pieces(["doc-hers"])))
        try samsFile([
            op("herOpening", by: sam.author),
            op("herCheckpoint", by: sam.author, kind: .checkpoint),
        ])

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herCheckpoint", "herOpening"].sorted())
    }

    /// Inside a rotated segment the admission listed WHOLE — the file a
    /// positional cut had to be taught to split.
    func test_aScopeOnlyRefusalInsideASegmentTheAdmissionListedWholeComesIn()
        async throws
    {
        try writeRootRecord()
        try declareSam()
        try samsFile([
            op("herCheckpoint", by: sam.author, kind: .checkpoint),
            op("herOpening", by: sam.author),
        ])
        let rotated = try await rotateSamsTail()
        let key = try XCTUnwrap(PermitMark.streamKey(of: rotated))
        try await admit(.author(.pieces(["doc-hers"])))
        let admission = try XCTUnwrap(
            RegistryReader.load(projectURL: projectURL).events
                .first { $0.subject == samPerson })
        XCTAssertFalse(
            admission.mark[key]?.segments.isEmpty ?? true,
            "the admission read her segment whole, which is the premise")

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herCheckpoint", "herOpening"].sorted())
    }

    /// **In a segment that arrives LATE** (review finding 1). Two segments;
    /// the earlier is away when the answer is given and comes back after it.
    /// Its checkpoint was refused only for scope, so it comes in too — and
    /// because this Mac never applied that segment, nothing expected it and
    /// the answer did not refuse.
    func test_aScopeOnlyRefusalInASegmentThatArrivesLateComesIn() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("herCheckpoint", by: sam.author, kind: .checkpoint)])
        let early = try await rotateSamsTail()
        try samsFile([op("herOpening", by: sam.author)])
        try await rotateSamsTail()
        try await admit(.author(.pieces(["doc-hers"])))

        let away = projectURL.appendingPathComponent("away.mzseg")
        let earlySig = OpLogStore.segmentSignatureURL(for: early)
        let awaySig = projectURL.appendingPathComponent("away.mzseg.sig")
        try FileManager.default.moveItem(at: early, to: away)
        try? FileManager.default.moveItem(at: earlySig, to: awaySig)

        try await answerTheirs(["doc-hers", docId])

        try FileManager.default.moveItem(at: away, to: early)
        try? FileManager.default.moveItem(at: awaySig, to: earlySig)
        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herCheckpoint", "herOpening"].sorted())
    }

    // MARK: Every other reason stays set aside, wherever it sits

    /// **The assistant never writes the manuscript** — an actor refusal, not
    /// a scope one, so it stays set aside in the piece that is now hers.
    func test_theAssistantsManuscriptLineInTheSettledPieceStaysSetAside()
        async throws
    {
        try writeRootRecord()
        try declareSam()
        try writeFile(by: sam.assistant, ops: [op("assistantText", by: sam.assistant)])
        try samsFile([op("herOpening", by: sam.author)])
        try await admit(.author(.pieces(["doc-hers"])))

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herOpening"])
        let refused = try await loadedProvenance().quarantinedLines
        XCTAssertTrue(refused > 0, "the assistant's line is refused on both sides")
    }

    /// **A line a broken chain set aside stays set aside** — a verdict, not a
    /// permit — even in a file that arrives after the answer. (A live tail
    /// rather than a segment: a segment her own key signed settles whole and
    /// is never walked, so a break inside one is not a refusal at all.)
    func test_aBrokenChainsLineInALateFileStaysSetAside() async throws {
        try writeRootRecord()
        try declareSam()
        let early = try writeFileWithABrokenChain(by: sam.author, ops: [
            op("herOpening", by: sam.author),
            op("afterTheBreak", by: sam.author),
        ])
        try await admit(.author(.pieces(["doc-hers"])))

        let away = projectURL.appendingPathComponent("away.jsonl")
        try FileManager.default.moveItem(at: early, to: away)
        try await answerTheirs(["doc-hers", docId])
        try FileManager.default.moveItem(at: away, to: early)

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herOpening"], "her scope-only line comes in")
        XCTAssertFalse(
            applied.contains("afterTheBreak"), "and what the chain refused does not")
    }

    /// **What she wrote as a REVIEWER stays refused** — a rung refusal, not a
    /// scope one. Promoted to an author of some pieces later and then told
    /// the piece is hers, only what she wrote as an author comes in.
    func test_whatSheWroteAsAReviewerInThePieceStaysSetAside() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("asReviewer", by: sam.author)])
        try await admit(.reviewer)
        let promoted = Permit.author(.pieces(["doc-hers"]))
        _ = try RegistryAdmission.changePermit(
            person: samPerson, role: promoted.wireRole,
            scope: promoted.wireScope, pieces: promoted.wirePieces,
            mark: PermitMark(try await seenMark()),
            unsigned: try await unsignedSnapshotMark(),
            in: projectURL, by: root.author, cache: cache,
            now: { Date(timeIntervalSince1970: 65) })
        try appendToSamsFile([op("asAuthor", by: sam.author)])

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["asAuthor"])
    }

    /// **A line this build cannot read stays held** (review finding 2): it is
    /// not §4.5's to settle, and a kind no permit can judge is held under
    /// every permit. The scope-only lines on either side of it come in.
    func test_aLineThisBuildCannotReadStaysHeldBesideLinesThatComeIn() async throws {
        try writeRootRecord()
        try declareSam()
        try writeFile(
            by: sam.author,
            ops: [],
            extraLines: [
                try futureKindLine("fromTomorrow", by: sam.author),
                try JSONEncoder.sortedForTests.encode(
                    op("herCheckpoint", by: sam.author, kind: .checkpoint)),
                try JSONEncoder.sortedForTests.encode(op("herOpening", by: sam.author)),
            ])
        try await admit(.author(.pieces(["doc-hers"])))

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herCheckpoint", "herOpening"].sorted())
        let held = try await loadedProvenance().pendingOpLines
        XCTAssertEqual(held, 1, "the kind this build has never heard of")
    }

    /// **A piece taken away AGAIN is taken away from that mark on.** The
    /// answer reaches back through the permits before it and never forward
    /// past a later one.
    func test_aPieceTakenAwayAfterTheAnswerRefusesWhatComesAfter() async throws {
        try writeRootRecord()
        try declareSam()
        try await admit(.author(.pieces(["doc-hers"])))
        try samsFile([op("herOpening", by: sam.author)])
        try await answerTheirs(["doc-hers", docId])
        let narrowed = Permit.author(.pieces(["doc-hers"]))
        _ = try RegistryAdmission.changePermit(
            person: samPerson, role: narrowed.wireRole,
            scope: narrowed.wireScope, pieces: narrowed.wirePieces,
            mark: PermitMark(try await seenMark()),
            unsigned: try await unsignedSnapshotMark(),
            in: projectURL, by: root.author, cache: cache,
            now: { Date(timeIntervalSince1970: 90) })
        try appendToSamsFile([op("afterItWasTakenBack", by: sam.author)])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herOpening"], "what came before stays hers")
        XCTAssertFalse(applied.contains("afterItWasTakenBack"))
    }

    // MARK: Theirs widens nothing for anybody or anything else

    /// Another piece she started is a second question.
    func test_theirsLeavesAnotherPieceSheStartedHeld() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("here", by: sam.author)])
        try writeFile(
            by: sam.author,
            ops: [op("there", by: sam.author, docId: otherDocId)],
            docId: otherDocId)
        try await admit(.author(.pieces(["doc-hers"])))

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["here"])
        let other = try await reader().loadDiagnosed(docId: otherDocId)
        XCTAssertEqual(other.ops.map(\.opId), [], "the other piece is a second question")
        XCTAssertEqual(other.provenance.pendingOpLines, 1)
    }

    /// Another PERSON who also opened the piece is their own question: the
    /// answer is on Sam's timeline and nobody else's.
    func test_theirsForOnePersonLeavesAnothersSpanInTheSamePieceHeld()
        async throws
    {
        try writeRootRecord()
        try declareSam()
        let kit = LocalIdentities.softwareForTesting()
        try RegistryWriter.write(
            DeviceRecord(
                device: kit.author.fingerprint, name: "Kit’s Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: kit.author.fingerprint],
                madeAt: Date(timeIntervalSince1970: 6)),
            signedBy: kit.author, in: projectURL)
        try samsFile([op("samsOpening", by: sam.author)])
        try writeFile(by: kit.author, ops: [op("kitsOpening", by: kit.author)])
        let kitsMark = try OpLogStore.seenPositions(
            ofDeviceIds: Set(kit.all.map(\.deviceId)), in: projectURL,
            trust: try await reader().trust())
        try await admit(.author(.pieces(["doc-hers"])))
        let kitsPermit = Permit.author(.pieces(["doc-hers"]))
        _ = try RegistryAdmission.admit(
            device: kit.author.fingerprint, label: "Kit", ownName: "Kit’s Mac",
            role: kitsPermit.wireRole, scope: kitsPermit.wireScope,
            pieces: kitsPermit.wirePieces, mark: kitsMark,
            unsigned: try await unsignedSnapshotMark(),
            in: projectURL, by: root.author, cache: cache, memory: memory(),
            now: { Date(timeIntervalSince1970: 61) })

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["samsOpening"], "Sam's words, and only hers")
        let pending = try await loadedProvenance().pendingOpLines
        XCTAssertEqual(pending, 1, "Kit's line is his own question")
    }

    /// **An event that says *settled* over a permit that does not give her
    /// the piece settles nothing.** Reading side, so it holds whoever wrote
    /// the event.
    func test_aSettledFieldOverAPermitWithoutThePieceSettlesNothing() async throws {
        try writeRootRecord()
        try declareSam()
        try await admit(.author(.pieces(["doc-hers"])))
        try samsFile([op("herOpening", by: sam.author)])

        try await answerTheirs(["doc-hers", "doc-third"], settling: [docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, [])
        let latest = try XCTUnwrap(
            TrustEvents.derive(
                registry: try RegistryReader.load(projectURL: projectURL),
                cache: cache, mine: root, for: projectURL)
                .first { $0.kind == .scopeChanged && $0.subject == samPerson })
        XCTAssertEqual(latest.settledPieces, [], "and History does not say it did")
    }

    // MARK: The answer refuses exactly as every marking verb does

    /// **A stream missing a segment this Mac APPLIED refuses the answer**
    /// (review finding 1's second half). The answer's mark is the ordinary
    /// one, so it takes the ordinary loss check: a segment this Mac remembers
    /// and cannot see now refuses the act rather than writing a short mark.
    /// A segment this Mac never applied is honest late sync and the answer
    /// goes ahead — the late-segment tests above.
    func test_theirsOverAStreamMissingASegmentThisMacAppliedRefuses() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("herCheckpoint", by: sam.author, kind: .checkpoint)])
        let early = try await rotateSamsTail()
        try samsFile([op("herOpening", by: sam.author)])
        try await admit(.author(.pieces(["doc-hers"])))
        _ = try await appliedOpIds()  // this Mac now remembers both files
        try FileManager.default.moveItem(
            at: early, to: projectURL.appendingPathComponent("away.mzseg"))

        let expecting = rootState.expectedStreams(inRoot: projectURL, writtenBy: nil)
        let trust = try await reader().trust()
        XCTAssertThrowsError(try OpLogStore.seenPositions(
            ofDeviceIds: Set(sam.all.map(\.deviceId)), in: projectURL,
            trust: trust, expecting: expecting))
    }

    // MARK: The wire

    /// **`settled` is omitted while nil** (tripwire 42): every event that is
    /// not an answer is byte-for-byte what it was before the field existed.
    func test_anEventWithNothingSettledCarriesNoSettledKey() async throws {
        try writeRootRecord()
        try declareSam()
        try await admit(.author(.pieces(["doc-hers"])))
        let events = try RegistryReader.load(projectURL: projectURL).events
        let admission = try XCTUnwrap(events.first { $0.subject == samPerson })
        XCTAssertNil(admission.settled)
        let bytes = try Data(contentsOf: RegistryWriter.url(
            .events, fingerprint: admission.event, in: projectURL))
        XCTAssertFalse(
            String(decoding: bytes, as: UTF8.self).contains("\"settled\""),
            "no key at all, so the canonical bytes are the pre-F9 bytes")
    }

    // MARK: After a DELIBERATE removal (Q1, Denver's ruling of 2026-09-24)

    /// **She kept writing in a piece that was TAKEN from her.** The question
    /// is still put and *Theirs* still brings everything in — Denver's ruling
    /// keeps both — but the walk records that it was taken, so every surface
    /// can ask truthfully, and History says the piece went back to her.
    func test_aPieceTakenFromHerIsSaidSoAndTheirsBringsEverythingIn() async throws {
        try writeRootRecord()
        try declareSam()
        try await admit(.author(.pieces(["doc-hers", docId])))
        try samsFile([op("whileItWasHers", by: sam.author)])
        let narrowed = Permit.author(.pieces(["doc-hers"]))
        _ = try RegistryAdmission.changePermit(
            person: samPerson, role: narrowed.wireRole,
            scope: narrowed.wireScope, pieces: narrowed.wirePieces,
            mark: PermitMark(try await seenMark()),
            unsigned: try await unsignedSnapshotMark(),
            in: projectURL, by: root.author, cache: cache,
            now: { Date(timeIntervalSince1970: 65) })
        try appendToSamsFile([op("afterItWasTaken", by: sam.author)])

        let carrier = AmendmentPermits()
        let before = try await reader().loadDiagnosed(
            docId: docId, amendmentPermits: carrier)
        XCTAssertEqual(before.ops.map(\.opId), ["whileItWasHers"])
        XCTAssertEqual(carrier.whoStartedAPiece, [samPerson], "the question is put")
        XCTAssertEqual(
            carrier.whoKeptWritingInATakenPiece, [samPerson],
            "and it is not *she started it*")

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["afterItWasTaken", "whileItWasHers"])
        let answer = try XCTUnwrap(
            TrustEvents.derive(
                registry: try RegistryReader.load(projectURL: projectURL),
                cache: cache, mine: root, for: projectURL)
                .first { $0.kind == .scopeChanged && $0.subject == samPerson })
        XCTAssertEqual(answer.returnedPieces, [docId])
        XCTAssertTrue(
            TrustEventSentence.sentence(for: answer, labels: [:])
                .contains("after it was taken from them"))
    }

    /// The other direction: a piece she STARTED is never said to have been
    /// taken, by the walk or by History.
    func test_aPieceSheStartedIsNeverSaidToHaveBeenTaken() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("herOpening", by: sam.author)])
        try await admit(.author(.pieces(["doc-hers"])))

        let carrier = AmendmentPermits()
        _ = try await reader().loadDiagnosed(docId: docId, amendmentPermits: carrier)
        XCTAssertEqual(carrier.whoStartedAPiece, [samPerson])
        XCTAssertTrue(carrier.whoKeptWritingInATakenPiece.isEmpty)

        try await answerTheirs(["doc-hers", docId])
        let answer = try XCTUnwrap(
            TrustEvents.derive(
                registry: try RegistryReader.load(projectURL: projectURL),
                cache: cache, mine: root, for: projectURL)
                .first { $0.kind == .scopeChanged && $0.subject == samPerson })
        XCTAssertEqual(answer.returnedPieces, [])
        XCTAssertFalse(
            TrustEventSentence.sentence(for: answer, labels: [:])
                .contains("taken from them"))
    }

    /// **A writer narrowed from the WHOLE book who then starts a piece gets
    /// the *they started* row, not *taken from them*** (P3c plan 2, fix round
    /// 3; ruling J). The whole book authored every piece without naming one;
    /// the piece did not exist when she was narrowed, and nothing was given
    /// back by answering *Theirs*. History's dated row must agree with the
    /// question the root answered (*Sam started … — is it theirs?*).
    func test_aPieceStartedAfterAWholeBookNarrowingIsSaidToBeStartedInHistory()
        async throws
    {
        try writeRootRecord()
        try declareSam()
        try await admit(.bookAuthor)
        let narrowed = Permit.author(.pieces(["doc-hers"]))
        _ = try RegistryAdmission.changePermit(
            person: samPerson, role: narrowed.wireRole,
            scope: narrowed.wireScope, pieces: narrowed.wirePieces,
            mark: PermitMark(try await seenMark()),
            unsigned: try await unsignedSnapshotMark(),
            in: projectURL, by: root.author, cache: cache,
            now: { Date(timeIntervalSince1970: 65) })
        try samsFile([op("herOpening", by: sam.author)])

        let carrier = AmendmentPermits()
        _ = try await reader().loadDiagnosed(docId: docId, amendmentPermits: carrier)
        XCTAssertEqual(carrier.whoStartedAPiece, [samPerson], "the question is put")
        XCTAssertTrue(carrier.whoKeptWritingInATakenPiece.isEmpty)

        try await answerTheirs(["doc-hers", docId])
        let answer = try XCTUnwrap(
            TrustEvents.derive(
                registry: try RegistryReader.load(projectURL: projectURL),
                cache: cache, mine: root, for: projectURL)
                .last { $0.subject == samPerson && !$0.settledPieces.isEmpty })
        XCTAssertEqual(answer.settledPieces, [docId])
        XCTAssertEqual(answer.returnedPieces, [], "nothing was given back")
        let sentence = TrustEventSentence.sentence(for: answer, labels: [:])
        XCTAssertTrue(sentence.contains("the piece they started"), sentence)
        XCTAssertFalse(sentence.contains("taken from them"), sentence)
    }

    // MARK: Co-written, deliberately (Denver's case-2 ruling)

    /// **Theirs over a piece a book author has already written in brings her
    /// text in beside it.** The root's text made her line a refusal and the
    /// load stopped asking; answering from People & Devices anyway is the
    /// writer's deliberate act, and the piece is co-written. No guard.
    func test_theirsOverAPieceABookAuthorWroteInBringsHerTextInAlongside()
        async throws
    {
        try writeRootRecord()
        try declareSam()
        try samsFile([op("herOpening", by: sam.author)])
        try await admit(.author(.pieces(["doc-hers"])))
        try writeFile(by: root.author, ops: [op("rootsText", by: root.author)])
        let before = try await appliedOpIds()
        XCTAssertEqual(before, ["rootsText"], "hers is refused, not held")

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herOpening", "rootsText"])
    }

    // MARK: Her own acts on OTHER people's notes (Denver, 2026-09-24)

    /// **Her accept, reject and archive of somebody else's notes in the
    /// settled piece, refused only for scope, take effect.** They are her own
    /// acts; *another person's line stays set aside* is about lines another
    /// person SIGNED, not about notes another person wrote.
    func test_herDispositionsOfOthersNotesInTheSettledPieceTakeEffect() async throws {
        try writeRootRecord()
        try declareSam()
        try samsFile([
            op("herArchive", by: sam.author, kind: .claudeArchive),
            op("herReject", by: sam.author, kind: .claudeReject),
            op("herAccept", by: sam.author, kind: .claudeAccept),
        ])
        try await admit(.author(.pieces(["doc-hers"])))
        let before = try await appliedOpIds()
        XCTAssertEqual(before, [], "none of them is hers to make here yet")

        try await answerTheirs(["doc-hers", docId])

        let applied = try await appliedOpIds()
        XCTAssertEqual(applied, ["herAccept", "herArchive", "herReject"])
    }

    // MARK: - Option A (P3c plan 2): the piece records its starter

    /// A Mac this suite reads the book from: its keys, its head, its memory.
    private struct Mac {
        let ids: LocalIdentities
        let state: OpLogDeviceState
        let cache: RegistryCache
    }

    private func mac(_ ids: LocalIdentities, _ name: String) -> Mac {
        Mac(ids: ids, state: state(name),
            cache: RegistryCache(
                fileURL: projectURL.appendingPathComponent("registry-cache-\(name).json"),
                identity: ids.author.fingerprint))
    }

    private var rootsMac: Mac { Mac(ids: root, state: rootState, cache: cache) }

    private func store(on mac: Mac) -> OpLogStore {
        OpLogStore(projectURL: projectURL, identities: mac.ids,
                   state: mac.state, cache: mac.cache)
    }

    /// The op ids a Mac applies, through BOTH doors, which must agree.
    private func appliedOpIds(
        on mac: Mac, carrier: AmendmentPermits? = nil, docId: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> [String] {
        let docId = docId ?? self.docId
        let coordinated = try await store(on: mac).loadDiagnosed(
            docId: docId, amendmentPermits: carrier)
        let sync = try OpLogStore.loadSyncMerged(
            forDocId: docId, in: projectURL, identities: mac.ids,
            state: mac.state, trust: try await store(on: mac).trust())
        XCTAssertEqual(sync.map(\.opId), coordinated.ops.map(\.opId),
                       "both readers see the same document", file: file, line: line)
        return coordinated.ops.map(\.opId)
    }

    /// This document as a manifest item, starting where `startedBy` says —
    /// or, nil, a piece made before this build.
    private func writeManifest(
        startedBy: String?, figures: [FigureRecord]? = nil
    ) throws {
        let manifest = ProjectManifest(
            type: .collection, title: "A book", author: "Denver",
            created: Date(timeIntervalSince1970: 0),
            modified: Date(timeIntervalSince1970: 0),
            structure: [
                StructureItem(
                    id: docId, title: "Hers", type: .document,
                    path: "pieces/hers.md", startedBy: startedBy),
            ],
            research: [],
            figures: figures)
        try ProjectManifest.makeEncoder().encode(manifest).write(
            to: projectURL.appendingPathComponent(ProjectManifest.fileName),
            options: .atomic)
    }

    /// Sam, an author of one OTHER piece — so this document is outside her
    /// scope and §4.5 is the question.
    private func samIsAnAuthorOfSomePieces() throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-hers"])
    }

    /// Sam's OTHER Mac, admitted under the same label — the root's word that
    /// the two are one writer — and narrowed exactly as her first Mac is.
    private func admitSamsOtherMac(_ other: LocalIdentities) throws {
        let fingerprint = other.author.fingerprint
        try RegistryWriter.write(
            PersonRecord(
                person: fingerprint, label: "Sam", ownName: "Sam’s iMac",
                admittedAt: Date(timeIntervalSince1970: 21), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            DeviceRecord(
                device: fingerprint, name: "Sam’s iMac", kind: .mac,
                actors: [DeviceActor.author.rawValue: fingerprint],
                madeAt: Date(timeIntervalSince1970: 6)),
            signedBy: other.author, in: projectURL)
        try RegistryWriter.write(
            PermitEvent(
                event: "\(fingerprint).a", kind: .admitted, subject: fingerprint,
                role: Permit.authorRole, scope: Permit.piecesScope,
                pieces: ["doc-hers"], mark: [:],
                at: Date(timeIntervalSince1970: 41), by: rootPerson),
            signedBy: root.author, in: projectURL)
    }

    private func permit(on mac: Mac, docId: String? = nil) -> LocalWritePermit {
        let docId = docId ?? self.docId
        return store(on: mac).localWritePermit {
            OpLogStore.documentClass(forDocId: docId, in: self.projectURL)
        }
    }

    /// **Her own Mac applies her own lines in a piece she started; the ROOT's
    /// Mac holds them and asks** (ruling OA-3, both directions in one book).
    /// And her Mac lets her write there, mints the opening, and says it is
    /// waiting for the root — while the root's Mac, which did not start the
    /// piece, may not mint it (OA-2).
    func test_herOwnMacAppliesHerLinesInAPieceSheStartedAndTheRootsMacHoldsThem()
        async throws
    {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId)
        try samsFile([op("herOpening", by: sam.author)])
        let samsMac = mac(sam, "sam-mac")

        let herCarrier = AmendmentPermits()
        let onHers = try await appliedOpIds(on: samsMac, carrier: herCarrier)
        XCTAssertEqual(onHers, ["herOpening"], "her words, on her own Mac")
        XCTAssertTrue(herCarrier.whoStartedAPiece.isEmpty,
                      "nothing is held on her Mac, so nobody is asked about")

        let rootsCarrier = AmendmentPermits()
        let onRoots = try await appliedOpIds(on: rootsMac, carrier: rootsCarrier)
        XCTAssertEqual(onRoots, [], "held on the root's Mac until it answers")
        XCTAssertEqual(rootsCarrier.whoStartedAPiece, [samPerson], "and the root is asked")
        XCTAssertTrue(linesRecords().isEmpty, "held, never set aside")

        let hers = permit(on: samsMac)
        XCTAssertEqual(hers.allows(.op(.typingBurst)), .yes)
        XCTAssertTrue(hers.writesAsItsStarter)
        XCTAssertTrue(hers.isWaitingToBeClaimed)
        XCTAssertTrue(hers.mayMintOpening, "she mints the piece she started")
        XCTAssertEqual(hers.allows(.op(.checkpoint)), .no(.other),
                       "only her words — never what the read side would set aside")
        XCTAssertEqual(
            PostureDoor.posture(forDocId: docId, in: projectURL, using: store(on: samsMac))
                .reason, .waitingToBeClaimed)

        let roots = permit(on: rootsMac)
        XCTAssertFalse(roots.mayMintOpening, "OA-2: the root waits for her piece")
        XCTAssertFalse(roots.writesAsItsStarter)
        XCTAssertEqual(roots.allows(.op(.typingBurst)), .yes,
                       "the root may still write every piece — it just does not open hers")
    }

    /// **Her two Macs** (Review Focus 1). She started the piece on her first
    /// Mac; her second waits rather than minting an opening of its own, and
    /// applies her first Mac's lines once they arrive, because both keys are
    /// hers by the root's label.
    func test_herOtherMacAppliesHerLinesButDoesNotMintTheOpening() async throws {
        try samIsAnAuthorOfSomePieces()
        let other = LocalIdentities.softwareForTesting()
        try admitSamsOtherMac(other)
        try writeManifest(startedBy: sam.author.deviceId)
        let secondMac = mac(other, "sam-imac")

        let before = permit(on: secondMac)
        XCTAssertFalse(before.mayMintOpening, "her second Mac waits for the ops")
        XCTAssertTrue(before.writesAsItsStarter, "and may write there once they arrive")

        try samsFile([op("herOpening", by: sam.author)])
        let applied = try await appliedOpIds(on: secondMac)
        XCTAssertEqual(applied, ["herOpening"], "her first Mac's words, on her second")
        let onRoots = try await appliedOpIds(on: rootsMac)
        XCTAssertEqual(onRoots, [])
    }

    /// **A legacy piece** (Review Focus 3): no starter recorded. Whoever may
    /// write its text mints it — the root, exactly as today — and her lines
    /// there are held on her own Mac as on every other one.
    func test_aPieceWithNoStarterKeepsTodaysRuleOnEveryMac() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: nil)
        let samsMac = mac(sam, "sam-mac")

        let roots = permit(on: rootsMac)
        XCTAssertNil(roots.startedHere)
        XCTAssertTrue(roots.mayMintOpening, "whoever may write its text mints it")
        let hers = permit(on: samsMac)
        XCTAssertFalse(hers.mayMintOpening)
        XCTAssertFalse(hers.writesAsItsStarter)
        XCTAssertEqual(hers.allows(.op(.typingBurst)), .no(.manuscriptText))

        try samsFile([op("herOpening", by: sam.author)])
        let onHers = try await appliedOpIds(on: samsMac)
        XCTAssertEqual(onHers, [], "held on her Mac too — she started nothing here")
    }

    /// **Only HER lines apply on her Mac** — the line's key must be this
    /// writer's as well as the piece. Another author of some pieces writing
    /// in the piece Sam started is not applied on Sam's Mac — and since the
    /// P3 closing smoke's F1 (Denver's ruling, *refuse, don't ask*) it is not
    /// held either: the piece records SAM as its starter, so it is outside
    /// Ada's scope like any other, and her line is set aside, unasked.
    func test_somebodyElsesLinesInThePieceSheStartedAreSetAsideOnHerMac() async throws {
        try samIsAnAuthorOfSomePieces()
        let ada = LocalIdentities.softwareForTesting()
        let adaPerson = ada.author.fingerprint
        try RegistryWriter.write(
            PersonRecord(
                person: adaPerson, label: "Ada", ownName: "Ada’s Mac",
                admittedAt: Date(timeIntervalSince1970: 22), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            PermitEvent(
                event: "\(adaPerson).a", kind: .admitted, subject: adaPerson,
                role: Permit.authorRole, scope: Permit.piecesScope,
                pieces: ["doc-adas"], mark: [:],
                at: Date(timeIntervalSince1970: 42), by: rootPerson),
            signedBy: root.author, in: projectURL)
        try writeManifest(startedBy: sam.author.deviceId)
        try writeFile(by: ada.author, ops: [op("adasLine", by: ada.author)])

        let carrier = AmendmentPermits()
        let onSams = try await appliedOpIds(on: mac(sam, "sam-mac"), carrier: carrier)
        XCTAssertEqual(onSams, [], "Ada's words are not applied on Sam's Mac")
        XCTAssertTrue(carrier.whoStartedAPiece.isEmpty,
                      "Sam started this piece, not Ada — nobody is asked")
        XCTAssertFalse(linesRecords().isEmpty, "set aside, like any out-of-scope line")
    }

    /// **A starter that names somebody else** — another admitted person's
    /// device. This Mac may not mint it and she may not write it, and her
    /// lines are held on her own Mac as well.
    func test_aPieceSomebodyElseStartedIsNotHers() async throws {
        try samIsAnAuthorOfSomePieces()
        let ada = LocalIdentities.softwareForTesting()
        try RegistryWriter.write(
            PersonRecord(
                person: ada.author.fingerprint, label: "Ada", ownName: "Ada’s Mac",
                admittedAt: Date(timeIntervalSince1970: 22), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try writeManifest(startedBy: ada.author.deviceId)
        let samsMac = mac(sam, "sam-mac")

        let hers = permit(on: samsMac)
        XCTAssertEqual(hers.startedHere, false)
        XCTAssertFalse(hers.mayMintOpening)
        XCTAssertFalse(hers.writesAsItsStarter)
        XCTAssertEqual(permit(on: rootsMac).mayMintOpening, false,
                       "nor does the root: Ada's Mac opens Ada's piece")

        try samsFile([op("herOpening", by: sam.author)])
        let carrier = AmendmentPermits()
        let onHers = try await appliedOpIds(on: samsMac, carrier: carrier)
        XCTAssertEqual(onHers, [])
        // **F1**: set aside on her own Mac, and not a question.
        XCTAssertTrue(carrier.whoStartedAPiece.isEmpty)
        XCTAssertFalse(linesRecords().isEmpty)
    }

    /// **Once a book author writes the piece's text, it is theirs — on her
    /// Mac too** (OA-3's last clause). Her lines harden from applied to set
    /// aside on her own Mac, her Mac stops offering her words there, and her
    /// posture says *not your piece*.
    func test_onceABookAuthorWritesItsTextHerLinesAreSetAsideOnHerMacToo()
        async throws
    {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId)
        try samsFile([op("herOpening", by: sam.author)])
        let samsMac = mac(sam, "sam-mac")
        let first = try await appliedOpIds(on: samsMac)
        XCTAssertEqual(first, ["herOpening"])

        try writeFile(by: root.author, ops: [op("rootsText", by: root.author)])

        let afterwards = try await appliedOpIds(on: samsMac)
        XCTAssertEqual(afterwards, ["rootsText"])
        XCTAssertFalse(linesRecords().isEmpty, "set aside, in her own words")
        let hers = permit(on: samsMac)
        XCTAssertFalse(hers.writesAsItsStarter)
        XCTAssertEqual(hers.allows(.op(.typingBurst)), .no(.manuscriptText))
        XCTAssertEqual(
            PostureDoor.posture(forDocId: docId, in: projectURL, using: store(on: samsMac))
                .reason, .notYourPiece)
    }

    /// **A book author's opening alone does not claim the piece.** Before
    /// OA-2 a root opening her new piece ahead of its ops minted exactly
    /// this; counting it would set her words aside behind a root-signed
    /// `bootstrap`. Held on the root's Mac (and the root asked), applied on
    /// hers — and the same `bootstrap` is still APPLIED everywhere.
    func test_aBookAuthorsOpeningAloneDoesNotClaimThePiece() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId)
        try writeFile(by: root.author,
                      ops: [op("0rootsOpening", by: root.author, kind: .bootstrap)])
        try samsFile([op("herOpening", by: sam.author)])

        let rootsTable = try await store(on: rootsMac).trust()
        XCTAssertEqual(
            LocalWritePermitBuilder.unownedPiece(forDocId: docId, in: projectURL, trust: rootsTable),
            .nobodyHasWrittenItsText)
        let onRoots = try await appliedOpIds(on: rootsMac)
        XCTAssertEqual(onRoots, ["0rootsOpening"], "her line held, not set aside")
        XCTAssertTrue(linesRecords().isEmpty)
        let onHers = try await appliedOpIds(on: mac(sam, "sam-mac"))
        XCTAssertEqual(Set(onHers), ["0rootsOpening", "herOpening"])
    }

    /// **Ruling G, the other direction: a book author's opening DOES claim a
    /// piece that nobody else started** — a legacy piece (no starter recorded)
    /// and a piece the root itself started. An Add-File import or a seed is
    /// the root's own writing, and her lines there are set aside as before.
    func test_aBookAuthorsOpeningClaimsAPieceNobodyElseStarted() async throws {
        for starter in [nil, root.author.deviceId] as [String?] {
            try? FileManager.default.removeItem(
                at: projectURL.appendingPathComponent(".maugham/conflicts"))
            try samIsAnAuthorOfSomePieces()
            try writeManifest(startedBy: starter)
            let opening = try writeFile(
                by: root.author,
                ops: [op("0rootsOpening", by: root.author, kind: .bootstrap)])
            let hers = try samsFile([op("herOpening", by: sam.author)])

            let rootsTable = try await store(on: rootsMac).trust()
            XCTAssertEqual(
                LocalWritePermitBuilder.unownedPiece(forDocId: docId, in: projectURL, trust: rootsTable),
                .aBookAuthorHasWrittenItsText, "starter \(starter ?? "nil")")
            let onRoots = try await appliedOpIds(on: rootsMac)
            XCTAssertEqual(onRoots, ["0rootsOpening"])
            XCTAssertFalse(linesRecords().isEmpty,
                           "her line is set aside, today's rule (\(starter ?? "nil"))")
            try FileManager.default.removeItem(at: opening)
            try FileManager.default.removeItem(at: hers)
        }
    }

    /// **A manifest naming the ROOT's own device as the starter** — review
    /// M2's case, and the P3 closing smoke's F1: the root made the piece and
    /// never opened it, so it has no op log, and Sam (an author of other
    /// pieces) wrote in it. The root's Mac asked *Sam started "Chapter 1" — is
    /// it theirs?*, which was false. **Denver's ruling (2026-09-26): refuse,
    /// don't ask.** Her line is set aside like any out-of-scope line, on the
    /// root's Mac and on hers, and nothing records it as *she started a
    /// piece*, so no load question is raised. The root's Mac may still mint.
    func test_aStarterNamingTheRootSetsHerLinesAsideAndAsksNobody() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: root.author.deviceId)
        try samsFile([op("herOpening", by: sam.author)])

        let carrier = AmendmentPermits()
        let onRoots = try await appliedOpIds(on: rootsMac, carrier: carrier)
        XCTAssertEqual(onRoots, [])
        XCTAssertTrue(carrier.whoStartedAPiece.isEmpty, "the root is not asked")
        let provenance = try await store(on: rootsMac).loadDiagnosed(docId: docId).provenance
        XCTAssertEqual(provenance.pendingOpLines, 0, "not held")
        XCTAssertEqual(
            linesRecords().map(\.reason),
            ["written into the manuscript by a device that may not write it here"])
        XCTAssertTrue(permit(on: rootsMac).startedHere == true)

        let onHers = try await appliedOpIds(on: mac(sam, "sam-mac"))
        XCTAssertEqual(onHers, [], "and her own Mac does not show it either")
    }

    /// **Narrowed from the whole book, she can still start a piece** — every
    /// piece was hers under the whole book, but a piece started AFTER the
    /// narrowing was taken from nobody (`wasTakenFromThem`, named pieces only).
    func test_aWriterNarrowedFromTheWholeBookStillStartsAPiece() async throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("a", kind: .roleChanged, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-hers"])
        try writeManifest(startedBy: sam.author.deviceId)
        let samsMac = mac(sam, "sam-mac")
        XCTAssertTrue(permit(on: samsMac).writesAsItsStarter)
        try samsFile([op("herOpening", by: sam.author)])
        let onHers = try await appliedOpIds(on: samsMac)
        XCTAssertEqual(onHers, ["herOpening"])

        // **And the root's Mac says she STARTED it** (ruling J): the History
        // row's flag asks the same named-pieces predicate the arm asks.
        let carrier = AmendmentPermits()
        let onRoots = try await appliedOpIds(on: rootsMac, carrier: carrier)
        XCTAssertEqual(onRoots, [])
        XCTAssertEqual(carrier.whoStartedAPiece, [samPerson])
        XCTAssertTrue(carrier.whoKeptWritingInATakenPiece.isEmpty,
                      "nobody took this piece from her")
    }

    /// **A piece TAKEN from her is not one she started** — the root removed
    /// it from her scope, which says whose it is not. Her Mac keeps today's
    /// rule there: it holds her lines and does not let her write.
    func test_aPieceTakenFromHerIsNotWrittenAsItsStarter() async throws {
        try writeRootRecord()
        try admitSam()
        try writeEvent("a", kind: .admitted, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-hers", docId])
        try writeEvent("b", kind: .scopeChanged, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-hers"])
        try writeManifest(startedBy: sam.author.deviceId)
        let samsMac = mac(sam, "sam-mac")

        XCTAssertFalse(permit(on: samsMac).writesAsItsStarter)
        try samsFile([op("afterItWasTaken", by: sam.author)])
        let onHers = try await appliedOpIds(on: samsMac)
        XCTAssertEqual(onHers, [])
        // The root's Mac says it was TAKEN (ruling J, the other direction).
        let carrier = AmendmentPermits()
        _ = try await appliedOpIds(on: rootsMac, carrier: carrier)
        XCTAssertEqual(carrier.whoKeptWritingInATakenPiece, [samPerson])
    }

    // MARK: - Ruling U (fix wave): a book author's hand in her unclaimed piece

    /// **The root's permit over a piece Sam started and nobody has claimed
    /// carries the fact** — with her name, and whether or not any of her ops
    /// have reached this Mac (the manifest can sync before the `.md` and the
    /// op log: the permit is decided from `startedBy`, not from the files).
    /// It widens and refuses nothing — the root may still write every piece —
    /// and the posture it becomes yields to her only where the Mac hands the
    /// yield in, so *Edit Anyway* (no yield) offers every verb again. Her own
    /// Mac carries no such fact.
    func test_aBookAuthorsHandInAPieceSomebodyElseStartedIsUnsettled() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId)

        // No op of hers here yet: the manifest-before-`.md` entry.
        let early = permit(on: rootsMac)
        XCTAssertEqual(
            early.unsettledStarter,
            .init(deviceId: sam.author.deviceId, name: "Sam"),
            "decided from the piece's starter, not from its files")

        try samsFile([op("herOpening", by: sam.author)])
        let roots = permit(on: rootsMac)
        XCTAssertEqual(roots.unsettledStarter?.name, "Sam")
        XCTAssertEqual(roots.allows(.op(.typingBurst)), .yes, "it refuses nothing")

        let yielded = PostureDoor.posture(permit: roots, yieldingTo: "Sam")
        XCTAssertEqual(yielded.reason, .yieldingToItsStarter("Sam"))
        XCTAssertFalse(yielded.allows(.writeText), "a stray keystroke cannot claim it")
        XCTAssertFalse(yielded.allows(.acceptOrReject))
        XCTAssertTrue(yielded.allows(.annotate), "notes are everybody's")
        let anyway = PostureDoor.posture(permit: roots)
        XCTAssertNil(anyway.reason, "Edit Anyway: the book author's hand, unrestricted")
        XCTAssertTrue(anyway.allows(.writeText))

        XCTAssertNil(permit(on: mac(sam, "sam-mac")).unsettledStarter,
                     "never on the starter's own Mac")
    }

    /// **Claimed, the fact goes** — the first of the two ways a piece is
    /// claimed: the root answers *Theirs* (the piece joins her scope, so it is
    /// hers, and the root's ordinary yield to its owner is plan 1's, not this
    /// one). The second — a book author writes its text, and §4.5 sets her
    /// lines aside — is the next test.
    func test_answeringTheirsEndsTheFact() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId)
        try samsFile([op("herOpening", by: sam.author)])
        XCTAssertNotNil(permit(on: rootsMac).unsettledStarter, "premise")

        try writeEvent("b", kind: .scopeChanged, role: Permit.authorRole,
                       scope: Permit.piecesScope, pieces: ["doc-hers", docId])
        XCTAssertNil(permit(on: rootsMac).unsettledStarter, "Theirs: hers now")
    }

    func test_aBookAuthorWritingItsTextEndsTheFact() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId)
        try samsFile([op("herOpening", by: sam.author)])
        XCTAssertNotNil(permit(on: rootsMac).unsettledStarter, "premise")

        try writeFile(by: root.author, ops: [op("rootsText", by: root.author)])
        XCTAssertNil(permit(on: rootsMac).unsettledStarter,
                     "the root has claimed it: there is nothing left to protect")
    }

    /// **Nobody else started it, so there is nothing to yield to**: a legacy
    /// piece, a piece the root itself started, and a piece a co-writing
    /// whole-book author started (her words apply everywhere; plan 1 never
    /// yields to a whole-book author).
    func test_noFactWhereNobodyElsesWordsAreAtStake() async throws {
        try samIsAnAuthorOfSomePieces()
        for starter in [nil, root.author.deviceId] as [String?] {
            try writeManifest(startedBy: starter)
            XCTAssertNil(permit(on: rootsMac).unsettledStarter,
                         "started by \(starter ?? "nobody recorded")")
        }
        try writeEvent("b", kind: .scopeChanged)  // Sam: the whole book
        let ada = LocalIdentities.softwareForTesting()
        try RegistryWriter.write(
            PersonRecord(
                person: ada.author.fingerprint, label: "Ada", ownName: "Ada’s Mac",
                admittedAt: Date(timeIntervalSince1970: 22), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            PermitEvent(
                event: "\(ada.author.fingerprint).a", kind: .admitted,
                subject: ada.author.fingerprint, role: Permit.authorRole,
                scope: Permit.piecesScope, pieces: ["doc-adas"], mark: [:],
                at: Date(timeIntervalSince1970: 42), by: rootPerson),
            signedBy: root.author, in: projectURL)
        try writeManifest(startedBy: sam.author.deviceId)
        XCTAssertNil(permit(on: rootsMac).unsettledStarter,
                     "a whole-book author's piece is hers already")
    }

    /// **A starter nobody has admitted yet yields too** — a stranger's device
    /// record, never admitted. Its timeline would answer the whole-book
    /// default (no events), which says nothing about a writer nobody has let
    /// in: once she is admitted as an author of some pieces, a book author's
    /// text would set her held words aside. Named by her code, since no label
    /// has been given.
    func test_aStarterNobodyHasAdmittedStillYields() async throws {
        try samIsAnAuthorOfSomePieces()
        let passerBy = LocalIdentities.softwareForTesting()
        try RegistryWriter.write(
            DeviceRecord(
                device: passerBy.author.fingerprint, name: "A stranger’s Mac",
                kind: .mac,
                actors: [DeviceActor.author.rawValue: passerBy.author.fingerprint],
                madeAt: Date(timeIntervalSince1970: 7)),
            signedBy: passerBy.author, in: projectURL)
        try writeManifest(startedBy: passerBy.author.deviceId)
        XCTAssertEqual(
            permit(on: rootsMac).unsettledStarter,
            .init(deviceId: passerBy.author.deviceId,
                  name: DeviceCode.short(passerBy.author.fingerprint)))
    }

    /// **Only a book author's hand yields** — an author of some pieces
    /// writing nothing that could claim the piece carries no fact, and
    /// neither does the root's assistant key.
    func test_onlyABookAuthorsHandCarriesTheFact() async throws {
        try samIsAnAuthorOfSomePieces()
        let ada = LocalIdentities.softwareForTesting()
        try RegistryWriter.write(
            PersonRecord(
                person: ada.author.fingerprint, label: "Ada", ownName: "Ada’s Mac",
                admittedAt: Date(timeIntervalSince1970: 22), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            PermitEvent(
                event: "\(ada.author.fingerprint).a", kind: .admitted,
                subject: ada.author.fingerprint, role: Permit.authorRole,
                scope: Permit.piecesScope, pieces: ["doc-adas"], mark: [:],
                at: Date(timeIntervalSince1970: 42), by: rootPerson),
            signedBy: root.author, in: projectURL)
        try writeManifest(startedBy: sam.author.deviceId)
        XCTAssertNil(permit(on: mac(ada, "ada-mac")).unsettledStarter)
        let assistant = store(on: rootsMac).localWritePermit(as: .assistant) {
            OpLogStore.documentClass(forDocId: self.docId, in: self.projectURL)
        }
        XCTAssertNil(assistant.unsettledStarter)
        XCTAssertNotNil(permit(on: rootsMac).unsettledStarter, "control")
    }

    /// **Not the root's alone** (whole-branch re-review N3): a whole-book
    /// co-author who is NOT the root — and who is never asked the *Theirs*
    /// question — carries the fact on her own Mac, because her keystroke
    /// claims Sam's piece exactly as the root's would.
    func test_aWholeBookCoAuthorsMacCarriesTheFactToo() async throws {
        try samIsAnAuthorOfSomePieces()
        let ada = LocalIdentities.softwareForTesting()
        try RegistryWriter.write(
            PersonRecord(
                person: ada.author.fingerprint, label: "Ada", ownName: "Ada’s Mac",
                admittedAt: Date(timeIntervalSince1970: 22), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            DeviceRecord(
                device: ada.author.fingerprint, name: "Ada’s Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: ada.author.fingerprint],
                madeAt: Date(timeIntervalSince1970: 8)),
            signedBy: ada.author, in: projectURL)
        try RegistryWriter.write(
            PermitEvent(
                event: "\(ada.author.fingerprint).a", kind: .admitted,
                subject: ada.author.fingerprint, role: Permit.authorRole,
                scope: Permit.bookScope, pieces: [], mark: [:],
                at: Date(timeIntervalSince1970: 42), by: rootPerson),
            signedBy: root.author, in: projectURL)
        try writeManifest(startedBy: sam.author.deviceId)

        let adas = permit(on: mac(ada, "ada-mac"))
        XCTAssertEqual(adas.allows(.op(.typingBurst)), .yes, "premise: the whole book")
        XCTAssertEqual(adas.unsettledStarter,
                       .init(deviceId: sam.author.deviceId, name: "Sam"))
    }

    // MARK: - Ruling R-D4 (report plan 6b Task 10): a figure follows its piece

    /// A figure of this document's piece, and one of the whole book.
    private let figureId = "fig-0000000a"
    private let bookFigureId = "fig-0000000b"
    private var figures: [FigureRecord] {
        [FigureRecord(id: figureId, name: "cashflow", kind: .table,
                      piece: docId, path: "figures/cashflow.csv"),
         FigureRecord(id: bookFigureId, name: "map", kind: .table,
                      piece: nil, path: "figures/map.csv")]
    }

    /// Sam's figure edit, in her own figure stream.
    @discardableResult
    private func samsFigureEdit(_ opId: String, in figure: String? = nil) throws -> URL {
        let figure = figure ?? figureId
        return try writeFile(
            by: sam.author,
            ops: [op(opId, by: sam.author, kind: .figureCellSet, docId: figure)],
            docId: figure)
    }

    /// **Her figure in a piece she started follows the piece, on both Macs**
    /// — Denver's ruling R-D4, closing R-6a-10. On her own Mac she may edit
    /// it and is waiting for the claim, and her figure line is applied; on
    /// the root's Mac the line is held and the root asked, and the root's
    /// hand yields to her there exactly as on the piece's text. Write side
    /// and read side agree on both Macs.
    func test_herFigureInAPieceSheStartedFollowsThePieceOnBothMacs() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId, figures: figures)
        try samsFile([op("herOpening", by: sam.author)])
        try samsFigureEdit("herCell")
        let samsMac = mac(sam, "sam-mac")

        let herCarrier = AmendmentPermits()
        let onHers = try await appliedOpIds(on: samsMac, carrier: herCarrier, docId: figureId)
        XCTAssertEqual(onHers, ["herCell"], "her figure, on her own Mac")
        XCTAssertTrue(herCarrier.whoStartedAPiece.isEmpty)
        let rootsCarrier = AmendmentPermits()
        let onRoots = try await appliedOpIds(on: rootsMac, carrier: rootsCarrier, docId: figureId)
        XCTAssertEqual(onRoots, [], "held on the root's Mac until it answers")
        XCTAssertEqual(rootsCarrier.whoStartedAPiece, [samPerson], "and the root is asked")
        XCTAssertTrue(OpLogQuarantine.records(forDocId: figureId, in: projectURL)
            .filter { $0.kind == .lines }.isEmpty, "held, never set aside")

        let hers = permit(on: samsMac, docId: figureId)
        XCTAssertEqual(hers.allows(.op(.figureCellSet)), .yes)
        XCTAssertTrue(hers.writesAsItsStarter)
        XCTAssertTrue(hers.isWaitingToBeClaimed)
        XCTAssertNil(hers.startedHere, "a figure has no opening to mint")
        let herPosture = PostureDoor.posture(
            forDocId: figureId, in: projectURL, using: store(on: samsMac))
        XCTAssertEqual(herPosture.reason, .waitingToBeClaimed)
        XCTAssertTrue(herPosture.allows(.editFigure))

        let roots = permit(on: rootsMac, docId: figureId)
        XCTAssertEqual(roots.unsettledStarter,
                       .init(deviceId: sam.author.deviceId, name: "Sam"),
                       "the starter's yield reaches her figure")
        let yielded = PostureDoor.postureYieldingToItsStarter(
            forDocId: figureId, in: projectURL, using: store(on: rootsMac))
        XCTAssertEqual(yielded.reason, .yieldingToItsStarter("Sam"))
        XCTAssertFalse(yielded.allows(.editFigure), "a stray cell edit cannot claim it")
        XCTAssertTrue(PostureDoor.posture(permit: roots).allows(.editFigure),
                      "Edit Anyway: the book author's hand, unrestricted")
    }

    /// **The same posture as the piece, in every Option A fixture, for every
    /// actor** — her Mac in a piece she started, the root's Mac over it, a
    /// piece with no starter, a piece somebody else started — asked through
    /// both of Core's posture entries. And a figure of the whole book takes
    /// none of it: there is no piece, so no starter.
    func test_aFiguresPostureIsItsPiecesAcrossTheOptionAFixtures() throws {
        try samIsAnAuthorOfSomePieces()
        let ada = try admitAda()
        let samsMac = mac(sam, "sam-mac")
        let fixtures: [(String, String?, Mac)] = [
            ("her Mac, a piece she started", sam.author.deviceId, samsMac),
            ("the root's Mac, a piece she started", sam.author.deviceId, rootsMac),
            ("a piece with no starter", nil, samsMac),
            ("a piece somebody else started", ada.author.deviceId, samsMac),
        ]
        for (name, starter, onMac) in fixtures {
            try writeManifest(startedBy: starter, figures: figures)
            for actor in DeviceActor.allCases {
                let entries: [(String, (String) -> Posture)] = [
                    ("posture", { PostureDoor.posture(
                        forDocId: $0, in: self.projectURL, as: actor,
                        using: self.store(on: onMac)) }),
                    ("yielding", { PostureDoor.postureYieldingToItsStarter(
                        forDocId: $0, in: self.projectURL, as: actor,
                        using: self.store(on: onMac)) }),
                ]
                for (entry, ask) in entries {
                    let piece = ask(docId)
                    let figure = ask(figureId)
                    for verb in Posture.Verb.allCases {
                        XCTAssertEqual(figure.allows(verb), piece.allows(verb),
                                       "\(name), \(actor), \(entry): \(verb)")
                    }
                    XCTAssertEqual(figure.reason, piece.reason, "\(name), \(actor), \(entry)")
                }
            }
        }
        try writeManifest(startedBy: sam.author.deviceId, figures: figures)
        XCTAssertFalse(permit(on: samsMac, docId: bookFigureId).writesAsItsStarter)
        XCTAssertEqual(permit(on: samsMac, docId: bookFigureId).allows(.op(.figureCellSet)),
                       .no(.figure), "a figure of the whole book is no piece of hers")
        XCTAssertNil(permit(on: rootsMac, docId: bookFigureId).unsettledStarter,
                     "and nobody started it, so nobody is yielded to")
    }

    /// **A claim closes the figure's arms with the piece's** — a book author's
    /// text in the piece. Her figure door shuts and her figure line is set
    /// aside by the same read that sets her words aside; the root's yield on
    /// the figure lifts. Write side and read side agree after the claim too.
    func test_aClaimOnThePieceClosesItsFiguresArms() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId, figures: figures)
        try samsFile([op("herOpening", by: sam.author)])
        try samsFigureEdit("herCell")
        let samsMac = mac(sam, "sam-mac")
        XCTAssertTrue(permit(on: samsMac, docId: figureId).writesAsItsStarter, "premise")

        try writeFile(by: root.author, ops: [op("rootsText", by: root.author)])

        let hers = permit(on: samsMac, docId: figureId)
        XCTAssertFalse(hers.writesAsItsStarter)
        XCTAssertEqual(hers.allows(.op(.figureCellSet)), .no(.figure))
        let onHers = try await appliedOpIds(on: samsMac, docId: figureId)
        XCTAssertEqual(onHers, [], "the claim sets her figure line aside, as her words")
        XCTAssertNil(permit(on: rootsMac, docId: figureId).unsettledStarter,
                     "the root has claimed it: there is nothing left to protect")
    }

    /// **A book author's figure edit claims the piece as her text would**
    /// (Denver's revised ruling R-D4, final fix wave): the root, after *Edit
    /// Anyway*, edits only the piece's figure — no word of its text. The piece
    /// is claimed: the starter's held lines are set aside, her arms close on
    /// the piece and its figure, and the root's yield lifts. Read side and
    /// write side agree, both asking the same `unownedPiece`.
    func test_aBookAuthorsFigureEditClaimsThePieceAsATextEditWould() async throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId, figures: figures)
        try samsFile([op("herOpening", by: sam.author)])
        try samsFigureEdit("herCell")
        let samsMac = mac(sam, "sam-mac")
        XCTAssertTrue(permit(on: samsMac).writesAsItsStarter, "premise: unclaimed")
        XCTAssertNotNil(permit(on: rootsMac).unsettledStarter, "premise: the root yields")

        try writeFile(
            by: root.author,
            ops: [op("rootsCell", by: root.author, kind: .figureCellSet, docId: figureId)],
            docId: figureId)

        XCTAssertFalse(permit(on: samsMac).writesAsItsStarter, "the piece is claimed")
        XCTAssertFalse(permit(on: samsMac, docId: figureId).writesAsItsStarter)
        let onHers = try await appliedOpIds(on: samsMac)
        XCTAssertEqual(onHers, [], "her words are set aside, as a text claim would")
        let herFigure = try await appliedOpIds(on: samsMac, docId: figureId)
        XCTAssertEqual(herFigure, ["rootsCell"], "her figure line too; the root's stands")
        XCTAssertNil(permit(on: rootsMac).unsettledStarter, "nothing left to yield to")
        XCTAssertNil(permit(on: rootsMac, docId: figureId).unsettledStarter)
    }

    /// **Somebody else started the piece, so her figure line there is refused,
    /// unasked, on every Mac** — the closing smoke's F1 (*refuse, don't
    /// ask*), reached through the figure's piece's starter.
    func test_herFigureLineInAPieceSomebodyElseStartedIsRefusedOnEveryMac()
        async throws
    {
        try samIsAnAuthorOfSomePieces()
        let ada = try admitAda()
        try RegistryWriter.write(
            DeviceRecord(
                device: ada.author.fingerprint, name: "Ada’s Mac", kind: .mac,
                actors: [DeviceActor.author.rawValue: ada.author.fingerprint],
                madeAt: Date(timeIntervalSince1970: 8)),
            signedBy: ada.author, in: projectURL)
        try RegistryWriter.write(
            PermitEvent(
                event: "\(ada.author.fingerprint).a", kind: .admitted,
                subject: ada.author.fingerprint, role: Permit.authorRole,
                scope: Permit.bookScope, pieces: [], mark: [:],
                at: Date(timeIntervalSince1970: 42), by: rootPerson),
            signedBy: root.author, in: projectURL)
        try writeManifest(startedBy: ada.author.deviceId, figures: figures)
        try samsFigureEdit("herCell")

        for onMac in [mac(sam, "sam-mac"), rootsMac] {
            let carrier = AmendmentPermits()
            let applied = try await appliedOpIds(on: onMac, carrier: carrier, docId: figureId)
            XCTAssertEqual(applied, [])
            XCTAssertTrue(carrier.whoStartedAPiece.isEmpty, "nobody is asked")
        }
        XCTAssertFalse(permit(on: mac(sam, "sam-mac"), docId: figureId).writesAsItsStarter)
    }

    // MARK: - One manifest decode per ask (P3 plan 3 Task 6)

    /// Ada, an author of the whole book on a Mac of her own — the starter
    /// that is somebody else to both Sam and the root.
    private func admitAda() throws -> LocalIdentities {
        let ada = LocalIdentities.softwareForTesting()
        try RegistryWriter.write(
            PersonRecord(
                person: ada.author.fingerprint, label: "Ada", ownName: "Ada’s Mac",
                admittedAt: Date(timeIntervalSince1970: 22), admittedBy: rootPerson),
            signedBy: root.author, in: projectURL)
        return ada
    }

    /// How many manifest reads `body` makes.
    private func manifestReads(_ body: () -> Void) -> Int {
        let reads = Counter()
        OpLogStore.manifestReadObserverForTesting = { reads.tick() }
        defer { OpLogStore.manifestReadObserverForTesting = nil }
        body()
        return reads.count
    }

    /// **A narrowed book decodes the manifest ONCE per ask** — the class and
    /// the starter are two answers about one file, so every door that asks
    /// both reads it once: the builder handed a `ManifestPlacement`, and both
    /// of Core's posture entries. Before this each of them read it twice (the
    /// class, then the starter).
    func test_aNarrowedBookReadsTheManifestOncePerAsk() throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId)
        let rootStore = store(on: rootsMac)
        XCTAssertNotNil(permit(on: rootsMac).unsettledStarter,
                        "premise: the starter was read, so both questions were asked")

        XCTAssertEqual(manifestReads {
            _ = rootStore.localWritePermit(
                placement: ManifestPlacement(docId: docId, in: projectURL))
        }, 1, "the builder, handed one placement")
        XCTAssertEqual(manifestReads {
            _ = PostureDoor.posture(forDocId: docId, in: projectURL, using: rootStore)
        }, 1, "PostureDoor.posture(forDocId:)")
        XCTAssertEqual(manifestReads {
            _ = PostureDoor.postureYieldingToItsStarter(
                forDocId: docId, in: projectURL, using: rootStore)
        }, 1, "PostureDoor.postureYieldingToItsStarter")
    }

    /// **A chapter with a history costs no extra manifest read in a book
    /// that has narrowed nobody** (re-decided for RULING-71). The starter is
    /// read only when the chapter's OPENING is in question — the load asks
    /// `forItsOpening` only where the chapter has no history — so every
    /// posture, every re-stamp and the load of a chapter with a history ask
    /// what they did: none for the writer's own hand under the whole book,
    /// one where the actor's row needs the class. The opening's own ask reads
    /// the class and the starter through the one placement, once.
    func test_anUnNarrowedBookReadsNoExtraManifest() throws {
        try writeRootRecord()
        try admitSam()
        try writeManifest(startedBy: sam.author.deviceId)
        let rootStore = store(on: rootsMac)

        XCTAssertEqual(manifestReads {
            _ = rootStore.localWritePermit(
                placement: ManifestPlacement(docId: docId, in: projectURL))
            _ = PostureDoor.posture(forDocId: docId, in: projectURL, using: rootStore)
            _ = PostureDoor.postureYieldingToItsStarter(
                forDocId: docId, in: projectURL, using: rootStore)
        }, 0, "the author's hand under the whole book never asks the class")
        XCTAssertEqual(manifestReads {
            _ = rootStore.localWritePermit(
                as: .assistant, placement: ManifestPlacement(docId: docId, in: projectURL))
        }, 1, "the assistant's row asks the class, and nothing asks the starter")
        XCTAssertEqual(manifestReads {
            let opening = rootStore.localWritePermit(
                placement: ManifestPlacement(docId: docId, in: projectURL),
                forItsOpening: true)
            XCTAssertEqual(opening.startedHere, false, "premise: the starter was read")
        }, 1, "the opening reads the class and the starter through one placement")
    }

    // MARK: - RULING-71: the starter binds in every book with a register

    /// The root's OTHER Mac — the same writer by the root's label — admitted
    /// with nobody narrowed.
    private func admitRootsOtherMac(
        _ other: LocalIdentities, revoked: Bool = false, retired: Bool = false
    ) throws {
        let fingerprint = other.author.fingerprint
        try RegistryWriter.write(
            PersonRecord(
                person: fingerprint, label: "Denver", ownName: "Denver’s iMac",
                admittedAt: Date(timeIntervalSince1970: 21), admittedBy: rootPerson,
                revokedAt: revoked ? Date(timeIntervalSince1970: 60) : nil,
                revokedBy: revoked ? rootPerson : nil),
            signedBy: root.author, in: projectURL)
        try RegistryWriter.write(
            DeviceRecord(
                device: fingerprint, name: "Denver’s iMac", kind: .mac,
                actors: [DeviceActor.author.rawValue: fingerprint],
                madeAt: Date(timeIntervalSince1970: 6),
                retiredAt: retired ? Date(timeIntervalSince1970: 70) : nil),
            signedBy: other.author, in: projectURL)
    }

    /// The root's Mac asking about this chapter's opening, in a book with a
    /// register and nobody narrowed.
    private func openingPermit(on onMac: Mac? = nil) -> LocalWritePermit {
        store(on: onMac ?? rootsMac).localWritePermit(
            placement: ManifestPlacement(docId: docId, in: projectURL),
            forItsOpening: true)
    }

    /// **Every starter, in a book nobody is narrowed in** (RULING-71). This
    /// Mac mints what it started; a chapter this writer's other device
    /// started, somebody else's, and one whose starter cannot be placed all
    /// wait — and the starter is the one thing in their way, so *Edit
    /// Anyway* is offered there and mints.
    func test_inAnUnNarrowedBookOnlyTheStartersMacMintsTheOpening() throws {
        try writeRootRecord()
        try admitSam()
        let other = LocalIdentities.softwareForTesting()
        try admitRootsOtherMac(other)
        let stranger = LocalIdentities.softwareForTesting()

        let cases: [(String, String, LocalWritePermit.Starter)] = [
            ("this Mac", root.author.deviceId, .thisDevice),
            ("her other Mac", other.author.deviceId, .anotherOfThisWritersDevices),
            ("somebody else", sam.author.deviceId, .somebodyElse(name: "Sam")),
            ("a device nobody here names", stranger.author.deviceId, .cannotBePlaced),
            ("an id that is not a device", "author-not-a-device", .cannotBePlaced),
        ]
        for (name, starterId, expected) in cases {
            try writeManifest(startedBy: starterId)
            let permit = openingPermit()
            let here = expected == .thisDevice
            XCTAssertEqual(permit.starter, expected, name)
            XCTAssertEqual(permit.startedHere, here, name)
            XCTAssertEqual(permit.mayMintOpening, here, name)
            XCTAssertEqual(permit.waitsOnlyForItsStarter, !here, name)
            XCTAssertFalse(permit.somebodyIsNarrowed, name)
            XCTAssertTrue(permit.mintingAnyway().mayMintOpening, "\(name): Edit Anyway mints")
            XCTAssertFalse(permit.mintingAnyway().waitsOnlyForItsStarter, name)
            if here {
                XCTAssertEqual(permit.mintingAnyway(), permit, "nothing to drop")
            } else {
                XCTAssertNil(permit.mintingAnyway().startedHere, name)
            }
        }
    }

    /// **And it opens as today** where there is nothing to wait for: no
    /// starter recorded, a starter revoked, a starter retired.
    func test_inAnUnNarrowedBookAGoneOrMissingStarterMintsAsToday() throws {
        try writeRootRecord()
        try writeManifest(startedBy: nil)
        XCTAssertNil(openingPermit().startedHere, "no starter recorded")
        XCTAssertTrue(openingPermit().mayMintOpening, "no starter recorded")

        let revoked = LocalIdentities.softwareForTesting()
        try admitRootsOtherMac(revoked, revoked: true)
        try writeManifest(startedBy: revoked.author.deviceId)
        XCTAssertNil(openingPermit().starter, "a revoked starter binds nothing")
        XCTAssertTrue(openingPermit().mayMintOpening, "a revoked starter binds nothing")

        let retired = LocalIdentities.softwareForTesting()
        try admitRootsOtherMac(retired, retired: true)
        try writeManifest(startedBy: retired.author.deviceId)
        XCTAssertNil(openingPermit().starter, "a retired starter binds nothing")
        XCTAssertTrue(openingPermit().mayMintOpening, "a retired starter binds nothing")
    }

    /// **A book with no register keeps today's rule** — nothing to place a
    /// starter against, so even somebody's recorded starter mints here.
    func test_aBookWithNoRegisterMintsWhateverItsStarter() throws {
        try writeManifest(startedBy: sam.author.deviceId)
        let permit = openingPermit()
        XCTAssertNil(permit.startedHere)
        XCTAssertNil(permit.starter)
        XCTAssertTrue(permit.mayMintOpening)
        XCTAssertFalse(permit.waitsOnlyForItsStarter)
    }

    /// **Without the opening in question, nothing changes** — the posture a
    /// surface asks, and the load of a chapter with a history, carry no
    /// starter in a book nobody is narrowed in.
    func test_anUnNarrowedBookAsksTheStarterOnlyForTheOpening() throws {
        try writeRootRecord()
        try admitSam()
        try writeManifest(startedBy: sam.author.deviceId)
        let permit = store(on: rootsMac).localWritePermit(
            placement: ManifestPlacement(docId: docId, in: projectURL))
        XCTAssertNil(permit.startedHere)
        XCTAssertNil(permit.starter)
        XCTAssertTrue(permit.mayMintOpening)
    }

    /// **A narrowed book keeps Option A's wait with no way past it** (R-D):
    /// the root's Mac waits for a piece Sam started, and Edit Anyway is not
    /// the starter's one obstacle there.
    func test_aNarrowedBooksWaitIsNotOnlyForItsStarter() throws {
        try samIsAnAuthorOfSomePieces()
        try writeManifest(startedBy: sam.author.deviceId)
        for permit in [openingPermit(), permit(on: rootsMac)] {
            XCTAssertEqual(permit.startedHere, false)
            XCTAssertEqual(permit.starter, .somebodyElse(name: "Sam"))
            XCTAssertTrue(permit.somebodyIsNarrowed)
            XCTAssertFalse(permit.mayMintOpening)
            XCTAssertFalse(permit.waitsOnlyForItsStarter)
            XCTAssertEqual(permit.mintingAnyway(), permit, "Edit Anyway lifts nothing here")
        }
    }

    /// **The one read answers exactly as the two did**, across the Option A
    /// fixtures: her own Mac in a piece she started, the root's Mac over it
    /// (Ruling U's yield), a legacy piece with no starter, and a piece
    /// somebody else started — each asked both ways, for every actor.
    func test_theOneReadAnswersAsTheTwoReadsDidAcrossTheOptionAFixtures() throws {
        try samIsAnAuthorOfSomePieces()
        let ada = try admitAda()
        let samsMac = mac(sam, "sam-mac")
        let fixtures: [(String, String?, Mac)] = [
            ("her Mac, a piece she started", sam.author.deviceId, samsMac),
            ("the root's Mac, a piece she started", sam.author.deviceId, rootsMac),
            ("a piece with no starter", nil, samsMac),
            ("a piece somebody else started", ada.author.deviceId, samsMac),
        ]
        for (name, starter, onMac) in fixtures {
            try writeManifest(startedBy: starter)
            for actor in DeviceActor.allCases {
                let twoReads = store(on: onMac).localWritePermit(as: actor) {
                    OpLogStore.documentClass(forDocId: self.docId, in: self.projectURL)
                }
                let oneRead = store(on: onMac).localWritePermit(
                    as: actor, placement: ManifestPlacement(docId: docId, in: projectURL))
                XCTAssertEqual(oneRead, twoReads, "\(name), \(actor)")
            }
        }
    }

    /// **A held manifest is the ONLY manifest** — the Mac's door hands in its
    /// live copy, and both answers come from that one value, never the class
    /// from it and the starter from disk (ruling AD's reason). The disk here
    /// says the opposite on both counts, and is not read at all.
    func test_aHeldManifestAnswersBothQuestionsAndReadsNoDisk() throws {
        try writeManifest(startedBy: nil)
        let live = ProjectManifest(
            type: .collection, title: "A book", author: "Denver",
            created: Date(timeIntervalSince1970: 0),
            modified: Date(timeIntervalSince1970: 0),
            structure: [
                StructureItem(
                    id: "doc-other", title: "Other", type: .document,
                    path: "pieces/other.md", startedBy: sam.author.deviceId),
            ],
            research: [],
            statements: [
                Statement(id: docId, kind: .intent, scope: .document("doc-other"),
                          path: "intent.md"),
            ])
        var placement: ManifestPlacement!
        XCTAssertEqual(manifestReads {
            placement = ManifestPlacement(docId: docId, manifest: live)
            XCTAssertEqual(placement.documentClass, .pieceStatement(piece: "doc-other"),
                           "the class, from the held manifest")
            XCTAssertEqual(placement.startedBy(ofPiece: "doc-other"), sam.author.deviceId,
                           "the starter, from the same one")
        }, 0, "the disk is never read")
        XCTAssertEqual(ManifestPlacement(docId: docId, in: projectURL).documentClass,
                       .piece(docId), "premise: the disk says otherwise")
    }
}

private extension JSONEncoder {
    /// The fixtures' own encoding of an op line, for the one test that
    /// interleaves an op with a line this build cannot read.
    static var sortedForTests: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        return encoder
    }
}
