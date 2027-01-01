import Foundation
import MaughamCore
import os

// Subsystem from the running bundle id so dev/stable logs separate without
// hardcoding "com.maugham" (tripwire 13 spirit).
private let inboxStoreLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "InboxStore")

/// Owns a project's capture inbox (`.maugham/inbox/`). One per project window,
/// created by `DocumentStore`. Reads every per-device manifest stream
/// (`inbox.<slug>.jsonl` + legacy `inbox.jsonl`, ADR 0012) and presents the
/// `.new` entries newest-first; mutations append a fresh row (same `id`,
/// updated fields) to *this* Mac's own stream and re-`refresh()`.
///
/// Two layered merge semantics, both needed:
///   1. Status transitions append rows with the same `id` (new → promoted →
///      trashed), so we must keep the **newest** row per id — the opposite of
///      the op log's immutable first-wins. Hence `load()` is called with no
///      `dedupKey` (every row) and the merge does last-wins by `createdAt`.
///   2. Across per-device files, the same last-wins-by-`createdAt` rule lets a
///      phone "create" and a Mac "promote" for one id both survive, newest
///      winning, with neither file's writes silently lost.
@MainActor
@Observable
final class InboxStore {
    /// `.new` entries only, newest first. promoted/trashed are filtered out
    /// (they don't belong in the triage pane).
    private(set) var entries: [InboxEntry] = []

    /// **What the pane draws**: `entries` grouped by `InboxPageSet` (the one
    /// grouping, tripwire 19), each set carrying how many of its photographs
    /// are on this Mac. Recomputed on `refresh`, never per draw (tripwire 4).
    private(set) var rows: [InboxRow] = []

    /// **The sets with an act in flight** (filing, Keep as Photographs,
    /// Separate Pages, a set-wide Send, Promote or Trash), by batch id. The
    /// row reads "Filing…" with its menu off while its id is here, and a
    /// second act on the same set is refused (`whileFiling`), so a double
    /// click can never copy a set's pages twice.
    private(set) var filingBatchIds: Set<String> = []

    /// Runs `body` with `batchId` marked in flight, cleared on every exit.
    /// Throws `alreadyFiling` — quiet, the pane does not alert — when an act
    /// on that set is already running.
    func whileFiling<T>(_ batchId: String, _ body: () async throws -> T) async throws -> T {
        guard filingBatchIds.insert(batchId).inserted else { throw InboxError.alreadyFiling(batchId) }
        defer { filingBatchIds.remove(batchId) }
        return try await body()
    }

    /// Test-only: thrown before the seal that follows a landed append.
    @ObservationIgnored var sealWillAppendForTesting: (() throws -> Void)?
    /// Test-only: awaited by `fileAsNotebook` between its group and its copies.
    @ObservationIgnored var filingWillCopyForTesting: (@MainActor () async -> Void)?

    /// `.trashed` entries, newest first — backs the inbox Trash view, where a
    /// capture can be restored. Trash only flips status (the asset stays in
    /// `inbox/`), so `restore` is a clean status flip back to `.new`.
    private(set) var trashedEntries: [InboxEntry] = []

    /// Every manifest row this refresh APPLIED, by id — whatever its status, so
    /// a promoted or trashed capture counts as one the writer has (signed op log
    /// P2 smoke, find 7).
    ///
    /// Read by the set-aside sentence alone, which must not go on calling a
    /// capture *set aside* once the writer has admitted the device that wrote it
    /// and the row has arrived. Not `entries`, which is `.new` only: promoting a
    /// capture is not the same as never having received it.
    private(set) var appliedManifestIDs: Set<String> = []

    /// Device manifests `refresh()` could not read, by filename (RULING-7,
    /// M8-IN-012: unreadable is never presented as empty — before this, an
    /// unreadable file silently vanished every capture from that device). The
    /// pane shows a notice when non-empty; the rows are intact on disk.
    private(set) var unreadableManifests: [String] = []

    /// The sentence for a REGISTRY record this Mac could not read, or nil.
    ///
    /// Separate from `unreadableManifests` because the two are different
    /// refusals and the writer's question about each is different. A manifest
    /// that will not open costs one device's captures and the honest thing to
    /// say is that they are still in the file. A registry record that will not
    /// open costs the answer to *who may write in this book*, and nothing was
    /// read at all — so the sentence is `ReadError`'s own for a `.registry`
    /// file, which already says that none of the writer's words are in it and
    /// what Maugham is refusing to do rather than half-read it.
    private(set) var unreadableRegistry: String?

    /// The manifest ROWS the verified read held back — runs of lines something
    /// other than Maugham wrote into an inbox stream, kept as forensics and
    /// never applied (signed op log P1).
    ///
    /// The records were being written and surfaced NOWHERE: `HistoryPane` only
    /// ever asks for a DOCUMENT's records, and the inbox files its own under
    /// `InboxManifest.chainDocId`. A refusal nobody is told about is the one
    /// shape constraint 7 forbids, so the pane says it.
    ///
    /// **The RECORDS rather than a count**, since P2a's D2: what the pane draws
    /// is a count of the lines in the records the writer has not yet
    /// acknowledged, and the acknowledgements are UI state the pane holds, not
    /// the store. Read once, on `refresh`.
    private(set) var setAsideRecords: [QuarantineRecord] = []

    /// **Who each capture is from**, by the `deviceId` its row carries (spec
    /// §6). Resolved ONCE per refresh, off the same verified registry the
    /// trust table was built from — a second read would be a second opinion
    /// about who wrote this book, and a per-row read would be one per capture.
    ///
    /// A device id with no entry has nothing worth saying about it: this Mac's
    /// own capture, or any capture in a book this device is on no chain of
    /// (B3, where P1's behaviour is the correct one).
    private(set) var bylines: [String: String] = [:]

    /// **How many manifest lines this book is HOLDING, by the device whose
    /// seal holds them** (spec §3, §6). Keyed on the device record's
    /// fingerprint, with a key no record names standing for itself — the
    /// chain's own keying, so an Admit… raised here is about the same device an
    /// admission would name.
    ///
    /// It is not a diagnostic and it is not `entries`: a held capture is
    /// neither applied nor refused, so without this the pane would present a
    /// stranger's captures as simply absent — the writer would see an inbox
    /// with nothing in it and no reason given, which is the one shape a refusal
    /// may not take.
    ///
    /// Counted over every manifest by the verified read itself
    /// (`JSONLAppendStore.loadVerifiedStrict`), so nothing here re-verifies a
    /// file to answer it.
    private(set) var pendingByDevice: [String: Int] = [:]

    /// **Which capture streams each held holder was held in**, by device slug
    /// (P3b Task 4) — the inbox's half of `DocumentStore.heldLines`.
    ///
    /// A capture stream is one manifest per device (`inbox.<slug>.jsonl`), so
    /// the slug is read off the file the held lines were counted in, exactly as
    /// the op log's `FileProvenance` records it. It exists for the one surface
    /// that offers to admit a holder: a key that is not a person's must not be
    /// offered as one, and what kind of key it is can only be read off the
    /// stream that carried it.
    ///
    /// Keyed the way `pendingByDevice` is and narrowed by the same rule, so a
    /// holder in one is a holder in the other.
    private(set) var pendingStreamsByDevice: [String: Set<String>] = [:]

    /// What to call each device in `pendingByDevice` — its own record's name,
    /// else its code. Resolved on the same refresh, off the same verified
    /// registry, for `bylines`' reason: a per-row read would be one read per
    /// capture, and a second read would be a second opinion about who wrote
    /// this book. A pending device's captures are held, so it appears in NO
    /// row and `bylines` cannot answer for it.
    private(set) var pendingDeviceNames: [String: String] = [:]

    /// **What is held here that no admission would release** (P3b Task 7) —
    /// already as sentences, because `HeldLines` decides both who a holder is
    /// and what to say about them, and a second wording in the pane would be a
    /// second opinion about a fact History states in the same words.
    ///
    /// Sorted by holder, so two refreshes over one folder say the same things
    /// in the same order. Empty for every book that has narrowed nobody.
    private(set) var heldNotices: [String] = []

    private let projectURL: URL
    private let inboxDir: URL
    /// This Mac's own device identifier — the same string the op-log `device`
    /// carries, so a single machine's inbox + op-log writes carry a consistent
    /// identity.
    private let deviceId: String
    /// This device as the CHAIN names it — the key that signs a capture's seal
    /// and the word against which a manifest's lines are verified. Injectable
    /// so a test can hold a signing key on a machine (or a CI runner) that has
    /// no enclave.
    private let identity: DeviceIdentity

    /// This device's four actors, as the trust table's `mine`. Injectable
    /// beside `identity` for the same reason and it must move with it: a store
    /// signing with a key the table does not call its own would file its own
    /// appends as somebody else's history.
    private let identities: LocalIdentities

    /// The registry memory this store reconciles against — `OpLogStore`'s own
    /// parameter, verbatim and for its reason. `nil` means the process-wide
    /// one; a test hands over a memory of its own so a temp project's registry
    /// is not read and written through machine-global state from a parallel
    /// worker (whole-branch review, I4).
    private let registryCache: RegistryCache?

    init(projectURL: URL,
         deviceId: String = InboxStore.currentDeviceId,
         identity: DeviceIdentity = .author,
         identities: LocalIdentities = .current,
         cache: RegistryCache? = nil) {
        self.projectURL = projectURL
        self.inboxDir = Self.inboxDir(projectURL: projectURL)
        self.deviceId = deviceId
        self.identity = identity
        self.identities = identities
        self.registryCache = cache
    }

    /// Who this device trusts in this project, and the shape of the registry
    /// folder it was resolved from — the op log's own arrangement, for the same
    /// two reasons: the inbox is read on every `refresh`, and admitting a
    /// device must apply what it was holding on the next read rather than on
    /// the next window.
    private var resolvedTrust: (signature: String, registry: Registry, table: TrustTable)?

    /// The table, re-resolved whenever the registry folder has changed, and
    /// **off the main actor** — this class is `@MainActor` and the resolution
    /// is a folder read plus a P256 verification per record.
    ///
    /// **It throws, and the caller says so out loud** (RULING-54). A registry
    /// record present and unreadable is not answered with *nobody is judged*:
    /// judging nobody would apply a stranger's captures as this project's own,
    /// which is the silent half of the failure that ruling exists to forbid.
    /// `refresh` names the record it could not read the way it names a manifest
    /// it could not read, and the write paths let it out through the throwing
    /// channel they already have.
    private func trust() async throws -> TrustTable {
        try await verifiedTrust().table
    }

    /// The table AND the registry it was resolved from — the byline names a
    /// device, and only the records can say what it is called.
    private func verifiedTrust() async throws -> (registry: Registry, table: TrustTable) {
        let signature = TrustResolution.signature(of: projectURL)
        if let resolvedTrust, resolvedTrust.signature == signature {
            return (resolvedTrust.registry, resolvedTrust.table)
        }
        let projectURL = self.projectURL
        let identities = self.identities
        let cache = self.registryCache
        let resolved = try await Task.detached(priority: .userInitiated) {
            try TrustResolution.resolveVerified(
                projectURL: projectURL, identities: identities, cache: cache)
        }.value
        resolvedTrust = (signature, resolved.registry, resolved.table)
        return resolved
    }

    /// Forget the resolved table, so the next read builds a fresh one — for the
    /// caller that just changed the registry itself.
    func invalidateTrust() { resolvedTrust = nil }

    /// The inbox's chain, for whichever manifest is being read or written: this
    /// device's key and memory, the project it belongs to, and the inbox's own
    /// stream name in place of a docId (the manifest is a project's captures,
    /// not a document's history).
    private func chainPolicy(trust table: TrustTable) -> ChainPolicy {
        ChainPolicy(identity: identity, state: .shared,
                    docId: InboxManifest.chainDocId, projectURL: projectURL,
                    trust: { table.verdict(forSealKey: $0) })
    }

    private func manifestStore(at url: URL, trust table: TrustTable) -> JSONLAppendStore<InboxEntry> {
        // No dedupKey: we need every status-transition row, then collapse
        // last-wins ourselves (JSONLAppendStore's dedup keeps *first*).
        JSONLAppendStore<InboxEntry>(fileURL: url, chain: chainPolicy(trust: table))
    }

    /// Mirrors `ProjectStore.projectOpDevice`: this device's key fingerprint, read once
    /// per process from `DeviceIdentity.author` (memoized, so nothing here
    /// touches the disk per call).
    nonisolated static var currentDeviceId: String { DeviceIdentity.author.deviceId }

    private var ownManifestURL: URL {
        InboxManifest.inboxManifestURL(forDeviceSlug: DeviceSlug.make(from: deviceId),
                                       in: projectURL)
    }

    // MARK: - Read

    /// **How many times this store has finished a refresh** — the id a pane
    /// keys a derived read on (whole-branch review, Minor 2).
    ///
    /// The set-aside sentence is computed from three things that a refresh can
    /// move: the `.lines` records on disk, `appliedManifestIDs`, and — the
    /// sharpest case — a capture that was HELD arriving once the writer admits
    /// the device that wrote it. Computing it in `body` would read the
    /// quarantine directory on every evaluation (tripwire 4), and computing it
    /// once beside the pane's own first `refresh()` left every LATER refresh
    /// (a promote, a trash, a sync, an admission) showing a count taken before
    /// it. So this moves on every refresh and the pane recounts when it does,
    /// without the pane having to know which refreshes can matter.
    ///
    /// Bumped in a `defer` so the refusal path — a registry record present and
    /// unreadable, which clears the entries and returns early — counts as the
    /// refresh it is. `&+` because a counter that traps a writer's app after
    /// two billion inbox refreshes would be a worse bug than the wrap.
    private(set) var refreshes: Int = 0

    func refresh() async {
        defer { refreshes &+= 1 }
        let urls = manifestURLs()
        var rows: [InboxEntry] = []
        var unreadable: [String] = []
        let registry: Registry
        let table: TrustTable
        do { (registry, table) = try await verifiedTrust() }
        catch {
            // RULING-54, and the strictest place it bites: a registry record
            // that is present and cannot be read is NAMED, and nothing is
            // applied under it. Reading on regardless would judge nobody, which
            // means applying a stranger's captures as this project's own — the
            // silent failure, and the worse of the two. The rows are intact on
            // disk; the pane says which record stopped the read.
            unreadableRegistry = error.localizedDescription
            unreadableManifests = []
            entries = []
            self.rows = []
            trashedEntries = []
            appliedManifestIDs = []
            bylines = [:]
            pendingByDevice = [:]
            pendingStreamsByDevice = [:]
            pendingDeviceNames = [:]
            heldNotices = []
            setAsideRecords = setAsideLineRecords()
            inboxStoreLog.error(
                "inbox read refused: \(OpLogStore.unreadableName(error), privacy: .public) is present and unreadable: \(error.localizedDescription, privacy: .public)")
            return
        }
        var held: [String: Int] = [:]
        // Which stream each held holder was held in (P3b Task 4), read off the
        // file it was counted in — `PermitMark.stream(of:)` is the one parse,
        // and a manifest this build does not recognise as a stream contributes
        // nothing rather than a guess.
        var heldStreams: [String: Set<String>] = [:]
        for url in urls {
            // The verified read (spec §4.2): seal lines never reach the entry
            // decoder, and a run of lines this device cannot vouch for is set
            // aside under the inbox's own stream name before the rest is
            // parsed — the same three steps the op log's tails take, in the
            // same implementation.
            let store = manifestStore(at: url, trust: table)
            do {
                // **And the permit, line by line** (P3a Task 6). A capture is a
                // signed line another person's device wrote and this one
                // applies, so it answers to the same ladder an op does — and
                // the inbox is the one class whose whole content is the
                // reviewer row, so every rung's rows are applied and only a
                // narrowed actor's could ever be refused. The table is the one
                // this refresh already resolved; nothing extra is read.
                let read = try await store.loadVerifiedStrict(
                    permit: .inbox(trust: table))
                rows.append(contentsOf: read.elements)
                let slug = PermitMark.stream(of: url)?.deviceSlug
                for (device, count) in read.pendingByDevice {
                    held[device, default: 0] += count
                    if let slug { heldStreams[device, default: []].insert(slug) }
                }
            }
            catch {
                // Unreadable is RECORDED, never presented as empty (RULING-7):
                // the device's captures are intact in the file; the pane says
                // so instead of showing nothing.
                unreadable.append(url.lastPathComponent)
                inboxStoreLog.error(
                    "inbox manifest unreadable: \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        unreadableRegistry = nil
        unreadableManifests = unreadable.sorted()
        setAsideRecords = setAsideLineRecords()
        // Last-wins by row-write time (writtenAt), across all files and all
        // rows for an id. createdAt is immutable across transition rows, so it
        // can't order them; writtenAt is stamped fresh on every append.
        func writeTime(_ e: InboxEntry) -> Date { e.writtenAt ?? e.createdAt }
        rows.sort { writeTime($0) < writeTime($1) }
        var byId: [String: InboxEntry] = [:]
        for row in rows { byId[row.id] = row }
        let collapsed = Array(byId.values)
        appliedManifestIDs = Set(byId.keys)
        entries = collapsed
            .filter { $0.status == .new }
            .sorted { $0.createdAt > $1.createdAt }
        let inboxDir = self.inboxDir
        self.rows = Self.rows(for: entries, inboxDir: inboxDir) { url in
            FileManager.default.fileExists(atPath: url.path)
        }
        // RULING-53: the inbox trash keeps the project trash's retention — a
        // trashed capture ages out at 30 days on RULING-39's quiet clock. The
        // sweep disposes the ASSET and hides the row; the manifest row itself
        // stays `.trashed`, because a new status value would decode as `.new`
        // on an older phone build (ADR 0015's unknown-case tolerance) and
        // resurrect the capture there. Age is `resolvedAt` (stamped at trash
        // time, cleared by restore), falling back to the row's write time for
        // legacy rows.
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        let trashed = collapsed.filter { $0.status == .trashed }
        for expired in trashed where (expired.resolvedAt ?? writeTime(expired)) < cutoff {
            if let asset = assetURL(for: expired),
               FileManager.default.fileExists(atPath: asset.path) {
                try? FileManager.default.removeItem(at: asset)
            }
        }
        trashedEntries = trashed
            .filter { ($0.resolvedAt ?? writeTime($0)) >= cutoff }
            .sorted { writeTime($0) > writeTime($1) }
        bylines = Self.bylines(
            for: entries + trashedEntries, registry: registry, table: table)
        // **Strangers only** (P3a Task 5's D5): this map's one reader puts
        // *waiting for admission* after its number, and a line held because
        // its signer's permit is one this build cannot judge belongs to a
        // device already in the book. Narrowed here because this is where the
        // verified registry is in hand; the rule is `Registry`'s, asked once.
        let strangers = registry.strangersAwaitingAdmission(among: held)
        pendingByDevice = strangers
        // Narrowed by the SAME set, so a holder in one map is a holder in the
        // other and nothing carries a stream for a device nobody is waiting on.
        pendingStreamsByDevice = heldStreams.filter { strangers[$0.key] != nil }
        pendingDeviceNames = strangers.keys.reduce(into: [:]) { names, device in
            names[device] = InboxByline.name(forDevice: device, registry: registry)
        }
        // **And the captures nobody can be admitted for** (P3b Task 7, closing
        // Task 2's review I1). The narrowing above is right and stays — the
        // banner it feeds says *waiting for admission* — but until now the
        // other held captures were simply DROPPED here, so a phone whose
        // permit this build cannot read, or one that signs nothing it writes,
        // sent captures into an inbox that showed none of them and said
        // nothing at all. Classified once, with the registry in hand, by the
        // one classifier; the pane draws the sentences and offers no control,
        // because there is nothing to press.
        heldNotices = Self.heldNotices(from: held, registry: registry)
    }

    /// **What is held here that no admission would release**, as sentences
    /// (P3b Task 7; extracted in fix round 1's I5 so the copy pins with no
    /// folder and no window).
    ///
    /// `HeldLines` decides both who each holder is and what to say about them,
    /// so the Inbox and History cannot word one fact differently. A STRANGER
    /// is left out: their captures have the banner above, with its own control,
    /// and saying it twice would put two counts about one device on one screen.
    ///
    /// Sorted by holder, so two refreshes over one folder say the same things
    /// in the same order.
    nonisolated static func heldNotices(
        from held: [String: Int], registry: Registry
    ) -> [String] {
        held.keys.sorted().compactMap { holder in
            let who = HeldLines.holder(of: holder, registry: registry)
            guard case .stranger = who else {
                // **`.historysHeldRows`, because this pane IS the Inbox** (P3b
                // Task 10). The shared sentence's way-back clause names the
                // Inbox everywhere else, which here would send the writer to
                // the pane they are reading — and about captures that can
                // never carry the door in any case: an inbox row decodes to
                // `OpKind.unknown`, so §7.4's verb offers it nothing and there
                // is no control to draw beside this line. The door is on
                // History's held rows, and that is what it now says.
                return HeldLines.sentence(
                    who, notes: held[holder] ?? 0,
                    named: InboxByline.name(forDevice: holder, registry: registry),
                    wayBackIn: .historysHeldRows)
            }
            return nil
        }
    }

    /// One byline per DEVICE, not per row: a phone that sent forty captures is
    /// one lookup and one answer.
    nonisolated private static func bylines(
        for entries: [InboxEntry], registry: Registry, table: TrustTable
    ) -> [String: String] {
        var answers: [String: String] = [:]
        for deviceId in Set(entries.map(\.deviceId)) {
            answers[deviceId] = InboxByline.text(
                forDeviceId: deviceId, registry: registry, table: table)
        }
        return answers
    }

    /// The `.lines` records filed under the inbox's own stream name.
    private func setAsideLineRecords() -> [QuarantineRecord] {
        OpLogQuarantine
            .records(forDocId: InboxManifest.chainDocId, in: projectURL)
            .filter { $0.kind == .lines }
    }

    private func manifestURLs() -> [URL] {
        Self.manifestURLs(in: inboxDir)
    }

    private nonisolated static func manifestURLs(in inboxDir: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(
            at: inboxDir, includingPropertiesForKeys: nil)) ?? []
        return all.filter { url in
            let n = url.lastPathComponent
            return n == "inbox.jsonl"
                || (n.hasPrefix("inbox.") && n.hasSuffix(".jsonl"))
        }
    }

    /// **Whether this project has an inbox** — a capture manifest from any
    /// device under `.maugham/inbox/` (shell p1 Task 3: the tree's Inbox row
    /// shows only then). A directory listing, so the tree caches it.
    nonisolated static func projectHasInbox(projectURL: URL) -> Bool {
        !manifestURLs(in: inboxDir(projectURL: projectURL)).isEmpty
    }

    private nonisolated static func inboxDir(projectURL: URL) -> URL {
        projectURL.appendingPathComponent(".maugham/inbox")
    }

    // MARK: - Mutations (append a new row to this Mac's own stream)

    /// Append `entry` verbatim to this device's manifest. The caller supplies a
    /// fully-formed row (used by promote/trash/transcript transitions, which
    /// build the next row from the current one).
    /// Fire-and-forget append: persists `entry` and LOGS (can't cleanly
    /// propagate) if the write fails. Its callers are UI transitions
    /// (trash/restore/transcript) with no throwing channel; the manifest is the
    /// inbox's source of truth, so a swallowed `try?` would lose a status
    /// transition silently — hence surface the failure to the log at least.
    /// Paths that CAN propagate (the promote flows) use `appendThrowing`.
    private func append(_ entry: InboxEntry) async {
        do { try await appendThrowing(entry) }
        catch {
            inboxStoreLog.error(
                "inbox manifest append failed for entry \(entry.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// **Set-aside words, back in the writer's hands** (P3b Task 8, spec
    /// §7.4) — the one creation verb this store has, and the one route from a
    /// refused line into a book that is not the op log.
    ///
    /// Each paragraph becomes one ordinary capture: minted here, written to
    /// THIS Mac's own manifest, signed by this Mac's own AUTHOR actor and
    /// sealed like any other (`appendThrowing`, whose monotonic `writtenAt` and
    /// per-capture seal this inherits rather than restates — tripwire 17). The
    /// refused lines are not touched, not re-admitted, not applied: the op log
    /// never hears about this at all, and what reaches the draft reaches it
    /// because a person moved it, one paragraph at a time.
    ///
    /// `attribution` is the line naming whoever wrote the paragraph — the
    /// entry's `title`, which is the one field `InboxEntry` already has for a
    /// label and which needs no new wire field. The WORDS stay alone in
    /// `inlineText`, so promoting a recovered paragraph writes exactly the
    /// paragraph and nothing the writer has to delete.
    ///
    /// **`onLanded` fires per capture, before anything can throw** (fix round
    /// 2, M2). A manifest that stops being writable halfway through leaves
    /// some captures in the Inbox and some not; if the caller could only
    /// record a send that COMPLETED, the writer's one way to get the rest
    /// would be a press that files the ones they already have a second time.
    /// Both doors record through it, so both survive a partial landing.
    ///
    /// Answers how many captures landed, and refreshes once at the end rather
    /// than per row.
    @discardableResult
    func captureRecoveredWords(
        _ captures: [SetAsideDoor.Capture],
        onLanded: (SetAsideDoor.Capture) -> Void = { _ in }
    ) async throws -> Int {
        guard !captures.isEmpty else { return 0 }
        var landed = 0
        for capture in captures {
            let createdAt = Date()
            try await appendThrowing(InboxEntry(
                id: ULID.generate(),
                createdAt: createdAt,
                writtenAt: createdAt,
                deviceId: deviceId,
                kind: .text,
                inlineText: capture.text,
                title: capture.attribution,
                status: .new))
            landed += 1
            onLanded(capture)
        }
        await refresh()
        return landed
    }

    /// Throwing core of `append`, used by callers with a throwing channel (the
    /// promote flows) so a failed terminal status write surfaces instead of
    /// being swallowed (S8).
    private func appendThrowing(_ entry: InboxEntry) async throws {
        try await appendThrowing([entry])
    }

    /// Every row in `entries` in ONE chained write and one seal — a set of
    /// pages flips whole or not at all, so no retry ever meets a set half
    /// filed (`fileAsNotebook`, a set's Trash).
    private func appendThrowing(_ entries: [InboxEntry]) async throws {
        guard !entries.isEmpty else { return }
        try? FileManager.default.createDirectory(
            at: inboxDir, withIntermediateDirectories: true)
        // Monotonic per-entry writtenAt: strictly newer than the row this
        // transition supersedes, so the new state always wins the last-wins
        // merge even when the prior row's writtenAt is in the future relative to
        // this Mac's clock (cross-device skew — e.g. the phone's clock ahead).
        // `entry` is built from the current winning row, so `entry.writtenAt` is
        // the max seen for this id; +1ms guarantees we out-rank it. Without this,
        // a future-dated draft out-ranks the Mac's transcript forever and the
        // worker re-transcribes in an infinite loop. (Smoke caught this.)
        let stamped = entries.map { entry -> InboxEntry in
            var next = entry
            let basis = entry.writtenAt ?? entry.createdAt
            next.writtenAt = max(Date(), basis.addingTimeInterval(0.001))
            return next
        }
        let store = manifestStore(at: ownManifestURL, trust: try await trust())
        try await store.appendBatch(stamped)
        // A seal per capture. Captures are rare — a photograph, a voice note, a
        // status flip — so one signature each is a cost the writer never feels,
        // and it means no capture ever sits in the tail merely chained. A
        // device with no key writes no seal and reports nothing wrong.
        //
        // **The rows have landed: a seal that fails now is not a failed
        // write.** Throwing would tell the caller its flip failed when it
        // did not, and a retry would file or promote again. It is logged; the
        // next append's seal covers these rows (a seal signs the head).
        do {
            try sealWillAppendForTesting?()
            try await store.appendSeal()
        } catch {
            inboxStoreLog.error("inbox rows landed but their seal failed; the next append seals them: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Replace an entry's transcript + transcription state (Whisper result, or a
    /// manual correction). Preserves every other field except `transcriptionError`,
    /// which is set to `error` (pass `nil` to clear it — e.g. on success or a manual
    /// edit). No-op if `id` is unknown.
    func updateTranscript(id: String, text: String,
                          state: InboxEntry.TranscriptionState,
                          error: String? = nil) async {
        guard var next = currentEntry(id: id) else { return }
        next.transcript = text
        next.transcriptionState = state
        next.transcriptionError = error
        await append(next)
        await refresh()
    }

    /// Re-arm a finished (`.whisperFinal`) or `.failed` audio entry for the
    /// transcription worker: reset its state to `.onDeviceDraft` (the worker's
    /// eligible set is `.none`/`.onDeviceDraft`), keep the current transcript as
    /// the draft (so a second failure still has something to preserve), and clear
    /// any stored error. Pairs with `DocumentStore.retranscribe`, which pokes the
    /// worker after this. No-op if `id` is unknown.
    func requestRetranscription(id: String) async {
        guard let cur = currentEntry(id: id) else { return }
        await updateTranscript(id: id, text: cur.transcript ?? "",
                               state: .onDeviceDraft, error: nil)
    }

    /// Move an entry to a terminal status (`.promoted` / `.trashed`), stamping
    /// `resolvedAt`. Asset relocation (into `research/` or the project's `.trash/`) is
    /// the caller's responsibility and must be coordinated separately.
    func updateStatus(id: String, to status: InboxEntry.Status,
                      resolvedAt: Date? = Date()) async {
        guard var next = currentEntry(id: id) else { return }
        next.status = status
        next.resolvedAt = resolvedAt
        await append(next)
        await refresh()
    }

    /// Throwing sibling of `updateStatus` for the promote flows, which are
    /// `async throws` and MUST learn if the terminal `.promoted` flip fails to
    /// persist. Otherwise the entry stays `.new` while its content is already on
    /// the card, and a retry would double-append (S8). Non-promote transitions
    /// (restore, transcript) stay on the non-throwing `updateStatus`. Throws
    /// `entryNotFound` rather than silently no-op'ing on an unknown id.
    func updateStatusThrowing(id: String, to status: InboxEntry.Status,
                              resolvedAt: Date? = Date()) async throws {
        guard var next = currentEntry(id: id) else {
            throw InboxError.entryNotFound(id)
        }
        next.status = status
        next.resolvedAt = resolvedAt
        try await appendThrowing(next)
        await refresh()
    }

    /// The current (newest) row for `id` from the in-memory `entries`. Since
    /// `entries` is `.new`-only, this finds entries eligible for transition.
    private func currentEntry(id: String) -> InboxEntry? {
        entries.first { $0.id == id } ?? trashedEntries.first { $0.id == id }
    }

    /// Restore a trashed capture to the triage pane. Flips status back to `.new`
    /// and clears `resolvedAt`; the asset never left `inbox/`, so nothing to move.
    func restore(id: String) async {
        await updateStatus(id: id, to: .new, resolvedAt: nil)
    }

    // MARK: - Throwing transition siblings (RULING-22, M8-IN-006)
    //
    // The pane's transitions used to ride the non-throwing channel: a trash
    // click whose append failed completed silently, the row sprang back on
    // refresh, and the only witness was an os_log line. The PANE now calls
    // these and shows the failure; the worker's transcript write keeps the
    // non-throwing channel deliberately (its retry loop is the next drain).

    func trashThrowing(id: String) async throws {
        try await updateStatusThrowing(id: id, to: .trashed)
    }

    /// **Separate Pages**: the set dissolves and each page draws as an
    /// ordinary photograph — the way out when a photograph never arrives.
    /// The set's pages in the inbox's Trash leave it too, staying there: one
    /// restored afterwards would draw as a set of one page (#176 S3).
    /// One write of transition rows with the batch fields cleared (each
    /// `writtenAt` past the row it supersedes, so they win the merge), one
    /// seal; nothing leaves the inbox.
    func separatePages(_ set: InboxPageSet.PageSet) async throws {
        try await whileFiling(set.batchId) { try await separate(set) }
    }

    private func separate(_ set: InboxPageSet.PageSet) async throws {
        var next: [InboxEntry] = []
        for page in set.pages {
            guard let row = currentEntry(id: page.id) else { throw InboxError.entryNotFound(page.id) }
            next.append(row)
        }
        next += trashedEntries.filter { $0.batchId == set.batchId }
        for index in next.indices {
            next[index].batchId = nil
            next[index].pageIndex = nil
            next[index].pageCount = nil
        }
        try await appendThrowing(next)
        await refresh()
    }

    /// A set's Trash: every page in one write.
    func trashThrowing(ids: [String]) async throws {
        try await updateStatusesThrowing(ids: ids, to: .trashed)
    }

    /// `updateStatusThrowing` for several entries, in ONE write: every row
    /// lands or none does. Throws `entryNotFound` for the first unknown id
    /// before anything is written.
    func updateStatusesThrowing(ids: [String], to status: InboxEntry.Status,
                                resolvedAt: Date? = Date()) async throws {
        var next: [InboxEntry] = []
        for id in ids {
            guard var row = currentEntry(id: id) else { throw InboxError.entryNotFound(id) }
            row.status = status
            row.resolvedAt = resolvedAt
            next.append(row)
        }
        try await appendThrowing(next)
        await refresh()
    }

    func restoreThrowing(id: String) async throws {
        try await updateStatusThrowing(id: id, to: .new, resolvedAt: nil)
    }

    /// Throwing sibling of `updateTranscript`, for the edit sheet.
    func updateTranscriptThrowing(id: String, text: String,
                                  state: InboxEntry.TranscriptionState,
                                  error: String? = nil) async throws {
        guard var next = currentEntry(id: id) else {
            throw InboxError.entryNotFound(id)
        }
        next.transcript = text
        next.transcriptionState = state
        next.transcriptionError = error
        try await appendThrowing(next)
        await refresh()
    }

    enum InboxError: Error, LocalizedError {
        case assetMissing(String)
        case entryNotFound(String)
        case nothingToPromote(String)
        /// A set not whole or not all here, in the row's own sentence.
        case setNotReady(String)
        /// Another act on this set is in flight (`whileFiling`); quiet.
        case alreadyFiling(String)
        /// Transcribe… on a capture that is not a photograph.
        case notAPhotograph
        var errorDescription: String? {
            switch self {
            case .notAPhotograph: return "Only a photograph can be transcribed as a notebook page."
            case .setNotReady(let reason): return reason
            case .alreadyFiling: return "This set is already being filed."
            case .assetMissing(let n): return "Inbox asset file is missing: \(n)"
            case .entryNotFound(let id): return "Inbox entry not found or already resolved: \(id)"
            case .nothingToPromote:
                return "This capture has nothing to promote yet — record or add a transcript first."
            }
        }
    }

    /// Move a capture into `research/` and mark the manifest row `.promoted`.
    /// Shared by the InboxPane menu and the MCP `promote_inbox_entry` tool so
    /// both surfaces produce identical results. Text entries become a research
    /// `.md`; image/audio entries copy into `research/` (via the existing
    /// `addResearchAsset` flow) and the inbox original is removed to complete
    /// the move. Non-destructive in the failure sense: if the original removal
    /// fails, a duplicate asset is left (harmless) rather than data lost.
    /// A `scope` routes the created item — shared research, a collection
    /// piece's folder, or a chapter link (spec 2026-07-07). `writer` is whose
    /// promotion this is (`promote_inbox_entry` passes the assistant): a text
    /// capture's body goes through the note door as theirs when the project
    /// has a `DocumentStore` (#141 N5).
    @discardableResult
    func promoteToResearch(
        _ entry: InboxEntry, projectStore: ProjectStore,
        scope: ResearchScope = .shared, by writer: ResearchWriter = .writer
    ) async throws -> ResearchItem {
        // The ordering is the palette sibling's, adopted here under RULING-7
        // (M8-IN-001/002, fixed 2026-08-09): every fallible write BEFORE the
        // throwing flip, the original's retirement AFTER it. This was the one
        // sibling whose terminal flip could not throw and whose original was
        // trashed first — so a failed flip reported success on both surfaces
        // while the entry sat `.new` with its asset gone, and every retry hit
        // `assetMissing` permanently.
        let created: ResearchItem
        var originalToRetire: URL?
        switch entry.kind {
        case .text:
            // Another chapter's research this Mac may not change (RULING-65):
            // refused before a note exists, said once.
            if let ds = projectStore.documentStore,
               let refusal = await ds.settledResearchTextRefusal(forANewNoteIn: scope, in: projectStore) {
                throw ProjectStoreError.researchNotThisMacs(lockLine: refusal.lockLine)
            }
            created = try await projectStore.createResearchNote(
                scope: scope, title: promotionTitle(for: entry))
            // A failed body write throws, before the flip: it used to leave
            // an EMPTY note reported as a successful promotion, the capture's
            // words surviving only in the promoted-hidden manifest history.
            if let documentStore = projectStore.documentStore {
                // Through the note door, so the writer's first edit keeps
                // this text marked as `writer`'s (#141 N5).
                let saved = await documentStore.saveResearchNote(
                    itemId: created.id, text: entry.inlineText ?? "", by: writer, from: projectStore)
                guard case .saved = saved else {
                    // The empty note it made is taken back first, so a retry
                    // makes one note, not a second (#148 D1). A refusal the
                    // door said is not said again.
                    throw await projectStore.takeBackUnsavedNewNote(
                        created, refusal: saved == .notSaved
                            ? ResearchTextRefusedAndSaid(title: created.title)
                            : ProjectStoreError.researchTextNotSaved(title: created.title))
                }
            } else {
                // Never given a store: the raw write. Lost it (teardown):
                // refused before the flip, never raw (#141 N6).
                if let path = created.path {
                    try projectStore.writeResearchTextWithoutDoor(
                        entry.inlineText ?? "", toPath: path, kind: .noteText)
                }
            }
        case .image, .audio:
            guard let asset = assetURL(for: entry),
                  FileManager.default.fileExists(atPath: asset.path) else {
                throw InboxError.assetMissing(entry.sourceFilename ?? entry.id)
            }
            // createResearchAsset copies; the inbox original goes to the trash
            // AFTER the flip commits (RULING-15 for the trash, RULING-7 for
            // the order — a failed flip leaves the original in place and the
            // retry re-copies: a recoverable duplicate, never a stuck `.new`).
            created = try await projectStore.createResearchAsset(
                scope: scope, fromURL: asset)
            originalToRetire = asset
        }
        try await updateStatusThrowing(id: entry.id, to: .promoted)
        if let originalToRetire {
            await trashPromotedAsset(originalToRetire, entry: entry, projectStore: projectStore)
        }
        return created
    }

    /// **File a set of handwritten pages into Research as one group**
    /// (handwritten pages plan 1, D5–D7): a notebook (`role: .notebook`), or a
    /// plain group for Keep as Photographs (`role: nil`) — one verb, the
    /// copying half shared. Routed as `promoteToResearch` is (`scope`).
    ///
    /// **RULING-7's order**: every present page's photograph must be here
    /// (the row's own sentence when not; a page taken out of the set is simply
    /// not filed); research this Mac may not change is refused (RULING-65);
    /// then the group; then every page present copied in, titled `Page 1` …
    /// `Page K` by its place among them; then ONE throwing write flips every
    /// page `.promoted`, so no set is ever half filed; only then are the
    /// originals retired to the Trash. A throw anywhere before the flip leaves
    /// every page in the inbox with its original in place.
    ///
    /// **RULING-8's convergence, with no recorded batch id**: a group at the
    /// destination with this role and the filing's title (or `title (N)`),
    /// empty or holding this set's pages as `Page k`, known by their bytes
    /// (`pagesHeld`), is the earlier attempt's and is reused, and a page
    /// already in it is not copied again. One act per set at a time
    /// (`whileFiling`), but a page may still be promoted on its own meanwhile
    /// (`promote_inbox_entry`): it is passed over and the rest are filed.
    @discardableResult
    func fileAsNotebook(
        _ set: InboxPageSet.PageSet, projectStore: ProjectStore,
        scope: ResearchScope = .shared, role: ResearchRole? = .notebook
    ) async throws -> ResearchItem {
        try await whileFiling(set.batchId) {
            try await file(set, projectStore: projectStore, scope: scope, role: role)
        }
    }

    /// **One photograph filed as a notebook of one page** (Transcribe… on a
    /// single photo row, plan 2 D12): the set verb above over the set of one
    /// (`PageSet.ofOne`), so its order, refusals and convergence are the
    /// set's. Anything but a photograph is refused before anything moves.
    @discardableResult
    func fileAsNotebook(
        photo entry: InboxEntry, projectStore: ProjectStore, scope: ResearchScope = .shared
    ) async throws -> ResearchItem {
        guard entry.kind == .image else { throw InboxError.notAPhotograph }
        return try await fileAsNotebook(.ofOne(entry), projectStore: projectStore, scope: scope)
    }

    private func file(
        _ set: InboxPageSet.PageSet, projectStore: ProjectStore,
        scope: ResearchScope, role: ResearchRole?
    ) async throws -> ResearchItem {
        // A page promoted or trashed since the row was drawn is no longer the set's.
        let pages = set.pages.compactMap { page in entries.first { $0.id == page.id } }
        guard let first = pages.first else {
            throw InboxError.entryNotFound(set.pages.first?.id ?? set.batchId)
        }
        let gone = set.missing.count + set.pages.count - pages.count
        let assets = pages.compactMap { page in
            assetURL(for: page).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
        if let refusal = InboxPagesRow.filingRefusal(waiting: pages.count - assets.count) {
            throw InboxError.setNotReady(refusal)
        }
        // Another chapter's research this Mac may not change (RULING-65): the
        // notebook will hold that chapter's transcription, so it is refused
        // before a group exists, said once.
        if let ds = projectStore.documentStore,
           let refusal = await ds.settledResearchTextRefusal(forANewNoteIn: scope, in: projectStore) {
            throw ProjectStoreError.researchNotThisMacs(lockLine: refusal.lockLine)
        }
        let title = Self.filingTitle(for: first.createdAt, role: role)
        let group = try await projectStore.findOrCreateResearchGroup(
            scope: scope, title: title, role: role
        ) { candidate in
            guard candidate.role == role, Self.isFilingTitle(candidate.title, of: title) else { return false }
            let children = candidate.children ?? []
            return children.isEmpty
                || Self.pagesHeld(by: children, of: assets, gone: gone, projectStore: projectStore) != nil
        }
        let children = TreeWalk.find(id: group.id, in: projectStore.manifest.research)?.children ?? []
        var filed = Self.pagesHeld(by: children, of: assets, gone: gone, projectStore: projectStore) ?? []
        var numbers = Set(children.compactMap(Self.pageNumber))
        if let hook = filingWillCopyForTesting { await hook() }
        for (index, asset) in assets.enumerated() where !filed.contains(index) {
            // Promoted on its own while the others were copied: not this filing's.
            if hasLeftTheInbox(pages[index].id) { continue }
            // Its place among the pages in the group, or past every title there
            // when a page that has since gone elsewhere holds that one.
            var number = filed.filter { $0 < index }.count + 1
            if numbers.contains(number) { number = (numbers.max() ?? 0) + 1 }
            _ = try await projectStore.addResearchAsset(
                parentId: group.id, fromURL: asset, title: "Page \(number)")
            filed.insert(index)
            numbers.insert(number)
        }
        guard !filed.isEmpty else { throw InboxError.entryNotFound(first.id) }
        // What is still in the inbox of what was filed; a page that left it
        // meanwhile keeps the state, and the original, it was given.
        let flipping = filed.sorted().filter { !hasLeftTheInbox(pages[$0].id) }
        try await updateStatusesThrowing(ids: flipping.map { pages[$0].id }, to: .promoted)
        for index in flipping {
            await trashPromotedAsset(assets[index], entry: pages[index], projectStore: projectStore)
        }
        return TreeWalk.find(id: group.id, in: projectStore.manifest.research) ?? group
    }

    /// Whether `id` was read from the inbox and is no longer in it: promoted,
    /// or trashed. False for one the last read knows nothing of (a refused
    /// read), so nothing is passed over on its account.
    private func hasLeftTheInbox(_ id: String) -> Bool {
        appliedManifestIDs.contains(id) && !entries.contains { $0.id == id }
    }

    /// `k` for a child titled `Page k`, a number some set's page could have:
    /// the writer can type any other.
    private static func pageNumber(_ child: ResearchItem) -> Int? {
        guard child.title.hasPrefix("Page "), let number = Int(child.title.dropFirst(5)),
              (1...100_000).contains(number) else { return nil }
        return number
    }

    /// **The pages a group already holds**, by index, known by their bytes: a
    /// page's place moves when another of its set leaves the inbox (#176 S2).
    /// So each is looked for at its own place or earlier, by no more than `gone`
    /// and never past the page before it.
    /// Nil when the group is not an earlier attempt at THIS set (one of the
    /// same photographs the writer made, or filed before): a child that is not
    /// a photograph titled `Page k`, no page of this set at all, or more
    /// photographs that are not its pages than `gone`, the pages the set has
    /// lost since.
    private static func pagesHeld(
        by children: [ResearchItem], of pages: [URL], gone: Int, projectStore: ProjectStore
    ) -> Set<Int>? {
        var filed: [(number: Int, url: URL)] = []
        for child in children {
            guard child.type == .asset, let path = child.path, let number = pageNumber(child),
                  let url = try? projectStore.resolvedProjectPath(path) else { return nil }
            filed.append((number, url))
        }
        var held: Set<Int> = []
        var others = 0, next = 0
        for (number, url) in filed.sorted(by: { $0.number < $1.number }) {
            // Its own place first: the usual answer, and two alike stay apart.
            let earliest = max(next, number - 1 - gone)
            let places = (earliest..<max(earliest, min(number, pages.count))).reversed()
            if let index = places.first(where: {
                FileManager.default.contentsEqual(atPath: url.path, andPath: pages[$0].path)
            }) {
                held.insert(index)
                next = index + 1
            } else {
                others += 1
            }
        }
        return held.isEmpty || others > gone ? nil : held
    }

    /// `Notebook, 20 December 2026` (or `Photographs, …` for a plain group),
    /// in the writer's locale's long date, from the first page's capture.
    nonisolated static func filingTitle(
        for date: Date, role: ResearchRole?,
        locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        let noun = role == .notebook ? "Notebook" : "Photographs"
        return "\(noun), \(formatter.string(from: date))"
    }

    /// `title`, or the de-duplicated `title (N)` the group maker gives a second.
    private static func isFilingTitle(_ candidate: String, of title: String) -> Bool {
        guard candidate != title else { return true }
        guard candidate.hasPrefix(title + " ("), candidate.hasSuffix(")") else { return false }
        let n = candidate.dropFirst(title.count + 2).dropLast()
        return !n.isEmpty && n.allSatisfy(\.isNumber)
    }

    /// Promote a capture INTO an existing palette card (sibling of
    /// `promoteToResearch`, same status handling). `.text`/`.audio` append a
    /// `SensoryNote` — tagged with `entry.sense` when it maps to a known `Sense`,
    /// untagged otherwise — carrying the inline text / transcript. `.image` copies
    /// the asset into the card's image well and removes the inbox original to
    /// complete the move (mirroring `promoteToResearch`'s copy-then-delete).
    ///
    /// The manifest row flips `.promoted` only after every mutating step
    /// succeeds, so a failure never leaves a half-promoted entry: an audio
    /// capture with no transcript throws and stays `.new` (the writer can
    /// transcribe and retry); an unknown `cardId` propagates the palette seam's
    /// throw. An asset removal that fails post-copy is non-fatal (a harmless
    /// duplicate is left rather than the note/image lost).
    ///
    /// `by` is whose promotion it is: the inbox pane's is the writer's,
    /// `promote_inbox_entry`'s the assistant's. The card's earlier text is
    /// kept as a version either way, marked as replaced by that writer.
    @discardableResult
    func promoteToPaletteCard(
        _ entry: InboxEntry, projectStore: ProjectStore, cardId: String,
        by writer: ResearchWriter = .writer
    ) async throws -> PaletteCard {
        let sense = entry.sense.flatMap { PaletteCard.Sense(rawValue: $0) }
        let result: PaletteCard
        // Deferred until AFTER the status flip commits: removing the inbox
        // original before the throwing flip would strand the entry `.new` with
        // the asset gone, so a retry hits `assetMissing` permanently. Removing it
        // after means a failed flip leaves the original in place and a retry
        // re-copies (a recoverable duplicate, never a stuck `.new`) — the same
        // non-destructive contract the text/audio paths get from idempotent
        // append (S8 whole-branch-review follow-up).
        var originalToRemove: URL?
        switch entry.kind {
        case .text:
            let text = Self.flattenToNote(entry.inlineText ?? "")
            // Reject an empty/whitespace-only capture the same way `.audio` does:
            // otherwise a `SensoryNote(sense: nil, text: "")` is appended, the
            // renderer emits a bare `"- "` line, and the next reparse silently
            // DROPS it (`"- "` trims to `"-"`, failing the `- ` item guard) (S5).
            guard !text.isEmpty else { throw InboxError.nothingToPromote(entry.id) }
            result = try await appendSensoryNote(
                .init(sense: sense, text: text), toCard: cardId, projectStore: projectStore, by: writer)
        case .audio:
            let text = Self.flattenToNote(entry.transcript ?? "")
            guard !text.isEmpty else { throw InboxError.nothingToPromote(entry.id) }
            result = try await appendSensoryNote(
                .init(sense: sense, text: text), toCard: cardId, projectStore: projectStore, by: writer)
        case .image:
            guard let asset = assetURL(for: entry),
                  FileManager.default.fileExists(atPath: asset.path) else {
                throw InboxError.assetMissing(entry.sourceFilename ?? entry.id)
            }
            // Retry convergence, the note arm's dedup one kind over (RULING-8,
            // M8-IN-003): if the well's most recent image is byte-identical to
            // this asset, the previous attempt's copy landed even though its
            // status flip failed — skip re-adding and retry only the flip.
            if let card = projectStore.loadPaletteCards()
                .first(where: { $0.researchItemId == cardId }),
               let lastPath = card.imagePaths.last,
               let lastURL = try? projectStore.resolvedProjectPath(lastPath),
               let existing = try? Data(contentsOf: lastURL), // adr-0018-ok: palette image bytes for retry dedup, not manuscript
               let incoming = try? Data(contentsOf: asset), // adr-0018-ok: inbox asset bytes for retry dedup, not manuscript
               existing == incoming {
                result = card
            } else {
                // addImage copies into the card's `<slug>_assets/` folder; the
                // inbox original is removed only after the status flip commits
                // (see above).
                result = try await projectStore.addImage(toPaletteCard: cardId, fileURL: asset, by: writer)
            }
            originalToRemove = asset
        }
        // Throwing flip (S8): the note/image is already on the card, so a
        // swallowed status-write failure would leave the entry `.new` and a
        // retry would double-append. Surface it — the append step above is now
        // idempotent, so a caught-and-retried promote converges to one note.
        try await updateStatusThrowing(id: entry.id, to: .promoted)
        // Only now that the entry is durably `.promoted` do we drop the inbox
        // original — into the trash rather than off the disk (RULING-15). A
        // failed move still leaves a recoverable duplicate.
        if let originalToRemove {
            await trashPromotedAsset(originalToRemove, entry: entry, projectStore: projectStore)
        }
        return result
    }

    /// Send a capture straight to the planning canvas (spec §8A.4) — the **third
    /// sibling** of `promoteToResearch` and `promoteToPaletteCard`, and
    /// deliberately not a new spelling of them.
    ///
    /// **The pipeline is `inbox → canvas → research`, and this is the first
    /// arrow.** Promotion (§6) has been the second one since 1C-c2. Requiring a
    /// capture be promoted to research *before* it can be thought about builds the
    /// durable artifact first and does the thinking afterwards, which inverts what
    /// the canvas is for. Inbox → research stays exactly as it is and stays
    /// appropriate; it simply stops being the only road onto the canvas.
    ///
    /// **All three kinds, or it does not ship** (§8A.4's own ruling). `.text` and
    /// `.audio` become a **scrap** carrying the inline text or the transcript —
    /// words into `canvas.md`, keyed by the new node's id, exactly as a typed
    /// scrap's are. `.image` becomes an **owned** item node: the picture is
    /// ingested into `canvas_assets/` through the one ingestion pair, because the
    /// inbox is a queue the writer *clears* and a node pointing into one dangles
    /// the day they tidy up.
    ///
    /// **A capture with nothing in it is refused and stays `.new`**, exactly as
    /// `promoteToPaletteCard` refuses one: a blank card plus a `.promoted` entry is
    /// the capture lost, and the writer can transcribe and retry.
    ///
    /// **The ordering is `promoteToPaletteCard`'s, and it is chosen rather than
    /// inherited by coincidence.** The two existing siblings order it differently
    /// — `promoteToResearch` removes the source asset *before* its flip, while the
    /// palette one copies, flips, and only then removes — and §8A.4's sentence
    /// ("flip to `.promoted` only after every mutating step has succeeded") is the
    /// palette one's. So: ingest (a copy, never a move), write the canvas, flip,
    /// and remove the inbox original last. A flip that fails then leaves the
    /// original in place, never a capture stranded `.new` with its asset already
    /// gone — which is a permanent `assetMissing` on every retry.
    ///
    /// **And the retry converges** (S7, issue #29): the image arm asks the canvas
    /// whether this capture is already on it *before* copying, so the second
    /// attempt repeats only the flip and the removal. Ordering alone left the
    /// duplicate recoverable in principle and invisible in practice — a copy in
    /// `canvas_assets/` that no node references is reachable from no surface at
    /// all. The card's half of this is `CanvasCapture`'s derived node id
    /// (RULING-8, M8-IN-004); this is its file half.
    ///
    /// **An audio capture's recording is NOT removed**, which the palette sibling
    /// also does and for the same reason: what went to the canvas is the
    /// transcript, and the recording in `inbox/audio/` is the only copy of the
    /// writer's voice. Removing it would delete something nothing else holds.
    @discardableResult
    func sendToCanvas(
        _ entry: InboxEntry, projectStore: ProjectStore,
        placement: CanvasCapture.Placement
    ) async throws -> CanvasNodeID {
        try await landOnCanvas(entry, projectStore: projectStore, placement: placement).node
    }

    /// `sendToCanvas`, reporting the region a wrapped drop made as well as the
    /// card (`CanvasCapture.Sent`), so the canvas opens that region's title.
    private func landOnCanvas(
        _ entry: InboxEntry, projectStore: ProjectStore,
        placement: CanvasCapture.Placement
    ) async throws -> CanvasCapture.Sent {
        // **Before every mutating step, including the copy** (issues #33, #44 —
        // with the canvas open or not). A layout file this build cannot read
        // holds somebody's whole arrangement, and `CanvasCapture.send` would
        // refuse it too — but by then the picture is
        // already in `canvas_assets/`, referenced by no node and enumerated by
        // nothing, which is a stranded file on every attempt.
        try CanvasCapture.refuseUnlessWritable(
            store: projectStore, projectRoot: projectStore.url)
        let content: CanvasCapture.Content
        // Set only for `.image`: see the ordering note above.
        var originalToRemove: URL?
        switch entry.kind {
        case .text:
            let text = (entry.inlineText ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw InboxError.nothingToPromote(entry.id) }
            // Trimmed at the ends and NOT flattened, unlike the palette sibling: a
            // `SensoryNote` is one line of prose and a scrap is not — paragraph
            // structure is exactly what a captured note has and what the canvas
            // can hold.
            content = .words(text)
        case .audio:
            let text = (entry.transcript ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw InboxError.nothingToPromote(entry.id) }
            content = .words(text)
        case .image:
            guard let asset = assetURL(for: entry),
                  FileManager.default.fileExists(atPath: asset.path) else {
                throw InboxError.assetMissing(entry.sourceFilename ?? entry.id)
            }
            // **The already-on-canvas question, asked before the copy** (S7, issue
            // #29). The only reachable second send is the retry after a failed
            // flip, and on that path the previous attempt's copy AND its card both
            // landed — only the flip failed. `CanvasCapture.send` would skip the
            // card, but the ingest below has already run by then, stranding a
            // second copy in the well that no node will ever reference and nothing
            // enumerates. So: retry the flip and the removal alone.
            //
            // The `.text`/`.audio` arms need no twin — they read the entry's words
            // and nothing else, so `send`'s own short-circuit is early enough.
            if let existing = CanvasCapture.existingNode(
                forCapture: entry.id, store: projectStore, projectRoot: projectStore.url) {
                try await updateStatusThrowing(id: entry.id, to: .promoted)
                await trashPromotedAsset(asset, entry: entry, projectStore: projectStore)
                return CanvasCapture.Sent(node: existing, wrappedIn: nil)
            }
            // A COPY into the canvas's own well; the inbox original goes below,
            // after the flip commits.
            // The shape from the original's header, so the card is born at its
            // real height (the well holds a byte copy).
            content = .picture(path: try await projectStore.ingestCanvasAsset(fileURL: asset),
                               aspect: CanvasThumbnails.headerAspect(of: asset))
            originalToRemove = asset
        }
        let sent = try CanvasCapture.send(content, placement, captureID: entry.id,
                                          store: projectStore, projectRoot: projectStore.url)
        // Throwing flip (S8's lesson, one sibling over): the card is already on the
        // canvas, so a swallowed status-write failure would leave the entry `.new`
        // and a retry would land a second card.
        try await updateStatusThrowing(id: entry.id, to: .promoted)
        if let originalToRemove {
            await trashPromotedAsset(originalToRemove, entry: entry, projectStore: projectStore)
        }
        return sent
    }

    /// Retire a promoted capture's original: to the project trash, never off
    /// the disk (RULING-15 — its three named defects were the three
    /// `FileManager.removeItem` calls this replaces). Best-effort in the same
    /// sense the removals were: the content is already durably at its
    /// destination, and a failure here leaves a duplicate rather than a loss,
    /// so it is logged rather than thrown over a promotion that succeeded.
    private func trashPromotedAsset(
        _ asset: URL, entry: InboxEntry, projectStore: ProjectStore
    ) async {
        guard let relative = TrashStore.relativePath(of: asset, under: projectURL) else {
            inboxStoreLog.error(
                "inbox asset for entry \(entry.id, privacy: .public) is not inside the project; left in place")
            return
        }
        do {
            _ = try await projectStore.trashCaptureAsset(
                at: relative,
                displayTitle: entry.sourceFilename ?? entry.title ?? entry.id)
        } catch {
            inboxStoreLog.error(
                "trashing the promoted inbox asset for entry \(entry.id, privacy: .public) failed; the original is left in place: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Id-taking twin, for the caller that has only an id: the canvas drop, whose
    /// payload is `inbox:<id>` (`CanvasDrop`) and never a whole entry. It reports
    /// the wrap region too (`CanvasCapture.Sent`): the drop opens its title.
    ///
    /// Throws `entryNotFound` rather than silently doing nothing, so a drag of a
    /// row that has been resolved on another device since the pane last refreshed
    /// tells the writer instead of springing back with nothing said.
    @discardableResult
    func sendToCanvas(
        entryID: String, projectStore: ProjectStore,
        placement: CanvasCapture.Placement
    ) async throws -> CanvasCapture.Sent {
        guard let entry = entries.first(where: { $0.id == entryID }) else {
            throw InboxError.entryNotFound(entryID)
        }
        return try await landOnCanvas(entry, projectStore: projectStore, placement: placement)
    }

    /// Load the card, append `note`, and persist via the palette seam. Throws
    /// `ProjectStoreError.structureMissing` for an unknown `cardId` (the same
    /// failure the seam's `updatePaletteCard` raises), so a bad target can't
    /// silently drop a promoted note.
    private func appendSensoryNote(
        _ note: PaletteCard.SensoryNote, toCard cardId: String, projectStore: ProjectStore,
        by writer: ResearchWriter
    ) async throws -> PaletteCard {
        // Read and written back whole: an edit pending or in flight in the
        // door for this card (the card editor's) lands first, so it is read.
        await projectStore.documentStore?.settleResearchNoteEdits(itemId: cardId)
        guard case let (card, read)? = projectStore.readPaletteCard(cardId) else {
            throw ProjectStoreError.structureMissing
        }
        // Idempotency guard against a double-promote retry (S8): if the most-
        // recent note is already identical (same sense + text), the previous
        // attempt's append landed even though its `.promoted` status flip may
        // have failed — so skip re-adding it and return the card unchanged,
        // letting the caller retry only the status flip. Dedup is scoped to the
        // immediately-preceding note (the retry signature), so a legitimately-
        // repeated note typed later still appends.
        func appended(_ card: PaletteCard) -> PaletteCard? {
            if card.notes.last == note { return nil }
            return PaletteCard(
                researchItemId: card.researchItemId, title: card.title, kind: card.kind,
                swatches: card.swatches, notes: card.notes + [note],
                imagePaths: card.imagePaths, body: card.body)
        }
        guard let updated = appended(card) else { return card }
        // Only over the bytes read: a card changed since is read again and
        // the note appended to it (#154 R5).
        return try await projectStore.updatePaletteCard(
            updated, by: writer, reading: PaletteCardReading(read: read, remake: appended))
    }

    /// Collapse a capture's multi-line text into a single sensory-note line:
    /// trim each line, drop blanks, join with a space. A `SensoryNote` is one
    /// line of prose, so paragraph structure doesn't survive — the writer edits
    /// the card afterward if they want more.
    private static func flattenToNote(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func promotionTitle(for entry: InboxEntry) -> String {
        if let t = entry.title, !t.isEmpty { return t }
        let body = entry.inlineText ?? entry.transcript ?? ""
        let firstLine = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return String(trimmed.prefix(60)) }
        switch entry.kind {
        case .image: return "Photo capture"
        case .audio: return "Voice capture"
        case .text:  return "Text capture"
        }
    }

    /// **Which captures show a thumbnail in the pane**: a photo, by its asset's
    /// name under the image folder — the same name and folder `assetURL(for:)`
    /// resolves, left for the thumbnail cache to resolve through
    /// `SafeRelativePath` off the main actor. Text and voice keep their glyph.
    /// Pure: touches no disk.
    nonisolated static func thumbnailSource(for entry: InboxEntry,
                                            inboxDir: URL) -> RowThumbnails.Source? {
        guard entry.kind == .image, let name = entry.sourceFilename, !name.isEmpty,
              let dir = InboxConvention.assetDir(for: entry.kind, inboxDir: inboxDir)
        else { return nil }
        return RowThumbnails.Source(path: name, root: dir)
    }

    func thumbnailSource(for entry: InboxEntry) -> RowThumbnails.Source? {
        Self.thumbnailSource(for: entry, inboxDir: inboxDir)
    }

    /// Absolute URL of an entry's asset file (image/audio), or nil for inline
    /// text. Used by the pane for playback and by promote/trash for relocation.
    /// Resolves via `InboxConvention` (MaughamCore) — the single source of
    /// truth shared with the phone writer's asset placement (E5a).
    ///
    /// `sourceFilename` is sidecar-supplied (a manifest row read off disk) —
    /// validated to stay inside the kind's asset subdir before being handed
    /// back as a URL (A5). An escaping filename resolves to nil, the same as
    /// a `.text` entry with no asset — every existing caller already treats
    /// nil as "nothing to relocate/play" and fails loudly downstream (e.g.
    /// `InboxError.assetMissing`).
    func assetURL(for entry: InboxEntry) -> URL? {
        Self.assetURL(for: entry, inboxDir: inboxDir)
    }

    nonisolated static func assetURL(for entry: InboxEntry, inboxDir: URL) -> URL? {
        guard let name = entry.sourceFilename,
              let dir = InboxConvention.assetDir(for: entry.kind, inboxDir: inboxDir) else {
            return nil
        }
        return try? SafeRelativePath.resolve(name, under: dir)
    }

    /// **The pane's rows** over `entries` (`.new`, newest first): the grouping
    /// is `InboxPageSet`'s, and the one thing added is the Mac's own question,
    /// whether each page's photograph is on disk (`exists`). Pure but for
    /// `exists`.
    nonisolated static func rows(for entries: [InboxEntry], inboxDir: URL,
                                 exists: (URL) -> Bool) -> [InboxRow] {
        InboxPageSet.rows(from: entries).map { row in
            switch row {
            case .single(let entry):
                return .single(entry)
            case .set(let set):
                let arrived = set.pages.filter { page in
                    assetURL(for: page, inboxDir: inboxDir).map(exists) ?? false
                }.count
                let strip = set.pages.prefix(InboxPagesRow.stripLength).compactMap {
                    thumbnailSource(for: $0, inboxDir: inboxDir)
                }
                return .pages(InboxPagesRow(pageSet: set, arrived: arrived, thumbnails: strip))
            }
        }
    }
}

/// **One row of the inbox pane**: a capture, or a set of handwritten pages
/// (`InboxPageSet`). A plain value the pane draws from; its id is
/// `InboxPageSet.Row.id`'s spelling.
enum InboxRow: Identifiable, Equatable {
    case single(InboxEntry)
    case pages(InboxPagesRow)

    var id: String {
        switch self {
        case .single(let entry): return "single:\(entry.id)"
        case .pages(let row): return "set:\(row.pageSet.batchId)"
        }
    }
}

/// **A set of pages as the pane draws it**: "Pages · N" for the N pages
/// present, a strip of the first photographs, "K of N arrived" while any is
/// still on its way, a plain sentence for pages taken out of the set, and the
/// one reason the every-page acts may not run yet (nil when they may).
struct InboxPagesRow: Identifiable, Equatable {
    static let stripLength = 4

    let pageSet: InboxPageSet.PageSet
    /// How many of the present pages' photographs are on this Mac.
    let arrived: Int
    let thumbnails: [RowThumbnails.Source]

    var id: String { pageSet.batchId }
    /// The pages present, in index order: what every act works on.
    var pages: [InboxEntry] { pageSet.pages }
    var title: String { "Pages \u{00B7} \(pages.count)" }

    var arrivalLine: String? {
        arrived == pages.count ? nil : "\(arrived) of \(pages.count) arrived"
    }

    /// Pages whose rows left the inbox (filed, trashed or sent elsewhere one
    /// at a time): said, never a block.
    var takenOutLine: String? {
        let gone = pageSet.missing
        switch gone.count {
        case 0: return nil
        case 1: return "Page \(gone[0] + 1) was taken out of the set"
        default: return "\(gone.count) pages were taken out of the set"
        }
    }

    /// The row's status: "Filing…" while an act on the set is in flight,
    /// else what is late and what was taken out; nil when there is nothing.
    func statusLine(filing: Bool) -> String? {
        if filing { return "Filing\u{2026}" }
        let parts = [arrivalLine, takenOutLine].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// Why every-page acts (File as Notebook, Keep as Photographs, Send to
    /// Canvas, Promote to Palette) are not offered yet; nil when they are. A
    /// photograph not yet here blocks (its bytes are not here to copy); a
    /// page taken out of the set does not.
    var filingRefusal: String? { Self.filingRefusal(waiting: pages.count - arrived) }

    static func filingRefusal(waiting: Int) -> String? {
        guard waiting > 0 else { return nil }
        return waiting == 1
            ? "1 page hasn\u{2019}t arrived from iCloud yet."
            : "\(waiting) pages haven\u{2019}t arrived from iCloud yet."
    }
}
