// Maugham/OpLog/PendingBuffer.swift
import Foundation
import MaughamCore

/// In-memory buffer of paragraph changes since the last burst boundary,
/// mirrored to disk on the autosave cadence so a hard-crash mid-burst doesn't
/// lose editorial classification.
///
/// The on-disk path is `.maugham/pending/<docId>.<deviceSlug>.pending.jsonl`:
///   - **device-partitioned** (ADR 0012 / tripwire 17): the buffer is a JSONL
///     file under the iCloud-synced project; two Macs (or a crash mid-sync)
///     would otherwise write the same path and iCloud silently drops a
///     conflict-twin, folding the wrong device's uncommitted keystrokes into a
///     real burst op or losing the right device's. Each device writes only to
///     its own slug file.
///   - **outside `.maugham/ops/`**: the op-log glob matches
///     `<docId>.*.jsonl` under `ops/`, so a pending file living there parses as
///     an op-log file and is read by the op-log loader. Relocating it to its
///     own `pending/` subdir keeps it off the op-log glob entirely.
///
/// Old `.maugham/ops/<docId>.pending.jsonl` files from before this relocation
/// are abandoned by design — the buffer is ephemeral crash-recovery state (real
/// edits already hit the op log at each burst boundary), so no migration.
///
/// The on-disk payload is a single JSON object `{ basis?, changes, returned?, seen?, sequence, writtenAt? }`
/// (`writtenAt`, this device's wall-clock ms at the write, #152 I1 ruling)
/// (ADR 0019; `basis` added Issue 2b, 2026-07-01): the durable paragraph order
/// travels WITH the un-bursted changes, so a hard-crash mid-reorder recovers from
/// the op-log domain alone — the `.md` is no longer needed to reconstruct
/// ordering. Legacy line-delimited JSONL pending files (a bare
/// `Op.ParagraphChange` per line) fail to decode as the wrapper object and are
/// silently ignored = abandoned-by-design, per the contract above.
///
/// `sequence` is durable *independently* of `changes` (F1): an ordering-only
/// edit (paragraph delete / pure reorder) records NO change here but autosave
/// stamps the new order via `setSequence`, so a `{sequence, changes: []}`
/// pending file is the crash-recovery carrier for an un-bursted reorder.
///
/// `basis` (optional) is the opId of the newest op the Document had folded when
/// `sequence` was stamped (Issue 2b). It lets `Document.load` tell a CURRENT
/// pending order from a STALE one: if ops the pending file never saw have merged
/// in since (basis != the log's newest opId — e.g. a peer's while-closed delete),
/// the empty-changes fold is SKIPPED and a non-empty-changes fold recovers text
/// with `sequence: nil` rather than reasserting a superseded order. A CLEAN close
/// deletes the pending file it last wrote (Issue 2a; #146 `clearIfUnchanged`), so a stale `{seq, []}` mirror
/// only survives a crash; legacy files (no `basis`) decode to nil and are treated
/// conservatively — see `Document+Load`'s basis-aware fold. Whether the order
/// is CURRENT is asked of `sawEveryLine(of:)` (`seen`), never of `basis`
/// against a ULID maximum: a peer's line minted earlier and delivered later
/// sorts before the basis (recorded, not guessed, plan 1 Task 10 fix round 1).
@MainActor
public final class PendingBuffer {
    public let projectURL: URL
    public let docId: String
    /// Filename-safe, stable-per-device slug for partitioning (ADR 0012).
    private let deviceSlug: DeviceSlug

    private var buffer: [String: Op.ParagraphChange] = [:]

    /// The durable paragraph order as of the last autosave flush. Recovery
    /// (`Document+Load`) folds the un-bursted changes into a real op carrying
    /// THIS order — not the `.md`'s parsed anchor order (ADR 0019). Empty until
    /// `setSequence` is called (legacy pending files also load empty).
    private var seq: [String] = []

    /// The current durable paragraph order (op-log-domain). See `seq`.
    public var sequence: [String] { seq }

    /// The opId of the newest op the writer had folded when `seq` was stamped
    /// (Issue 2b, 2026-07-01). It lets `Document.load` tell a CURRENT pending
    /// order from a STALE one: if ops the pending file never saw have merged in
    /// since (e.g. a peer's while-closed delete), `basis` no longer matches the
    /// log's newest opId, and the recovery fold must NOT reassert this order.
    /// Optional so legacy pending files (which predate the field) decode to nil
    /// — `Document.load` treats missing-basis conservatively for the
    /// empty-changes fold. `PendingBuffer` stays dumb: it only stores + round-
    /// trips the value the Document supplies.
    private var basisOpId: String? = nil

    /// The basis opId (see `basisOpId`). Nil until `setSequence(_:basis:)` is
    /// called with one, or after a legacy pending file loads.
    public var basis: String? { basisOpId }

    /// Record the live paragraph order (and, optionally, the basis opId — the
    /// newest folded op at stamp time — and which lines were folded, `seen`)
    /// so the next `flushToDisk` persists them.
    public func setSequence(_ s: [String], basis: String? = nil, seen: SeenLines? = nil) {
        seq = s
        basisOpId = basis
        seenLines = seen
    }

    /// **Which lines the Document had folded when `seq` was stamped**
    /// (recorded, not guessed, plan 1 Task 10 fix round 1): the set of their
    /// opIds, as a count and two order-free 64-bit folds of each id's FNV-1a
    /// hash. It answers the one question the load asks of this file,
    /// `sawEveryLine(of:)`: a ULID maximum could not, because a peer's line
    /// minted earlier and delivered later sorts before the basis, and a count
    /// alone is fooled by one line set aside and another arriving.
    ///
    /// - Written by `setSequence`, from `Document.pendingSeen` (the Document's
    ///   folded lines, `_opLogMirror`): autosave, the re-stamp after a burst
    ///   that left the buffer unsettled, and the re-persist after a failed
    ///   burst. Persisted by `flushToDisk` (`DiskState.seen`).
    /// - Read by `loadFromDisk`, then asked only through `sawEveryLine(of:)`,
    ///   by `Document.load`'s crash recovery, against the lines it is about to
    ///   fold.
    /// - A merge folds new lines without touching it: the file says what it
    ///   saw until the next autosave re-stamps it, so a crash after a merge
    ///   finds it stale, the safe answer. A flush that settles the buffer
    ///   resets it with the order (`forgetEmitted`); a crash leaves the file
    ///   as written. A rename of a re-minted copy and `applyExternalText` do
    ///   not reach it (it names lines, not paragraphs). `clear` and
    ///   `clearInMemoryOnly` drop it.
    /// - A file from before the field reads nil: not provably current.
    private var seenLines: SeenLines?

    /// The set of folded opIds, order-free (see `seenLines`).
    public struct SeenLines: Codable, Equatable, Sendable {
        let count: Int
        let xor: UInt64
        let sum: UInt64

        public init<S: Sequence>(opIds: S) where S.Element == String {
            var count = 0, xor: UInt64 = 0, sum: UInt64 = 0
            for id in opIds {
                var h: UInt64 = 0xcbf2_9ce4_8422_2325
                for byte in id.utf8 { h = (h ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
                count += 1
                xor ^= h
                sum = sum &+ h
            }
            self.count = count
            self.xor = xor
            self.sum = sum
        }
    }

    /// **The one answer to "did this file see every line now in the log?"**
    /// `lines` is what the load is about to fold (the handed lines, after the
    /// trust partition). True only when the file recorded what it saw and it
    /// is exactly that set. A set-aside file, a trust change that withholds
    /// lines, or a line arriving from a peer all change the set, and the file
    /// is stale: the safe answer. A segment seal adds no op and moves none
    /// out of the set, so it changes nothing. A file from before the field
    /// answers false.
    public func sawEveryLine(of lines: [Op]) -> Bool {
        guard let seenLines else { return false }
        return seenLines == SeenLines(opIds: lines.lazy.map(\.opId))
    }

    /// Whether the file recorded what it saw (a file from before the field,
    /// or a buffer never stamped, did not).
    public var recordsWhatItSaw: Bool { seenLines != nil }

    public init(projectURL: URL, docId: String, device: String) {
        self.projectURL = projectURL
        self.docId = docId
        self.deviceSlug = DeviceSlug.make(from: device)
    }

    public func recordChange(paragraphId: String, prior: String?, next: String) {
        let priorToKeep = buffer[paragraphId]?.prior ?? prior
        buffer[paragraphId] = .init(paragraphId: paragraphId, prior: priorToKeep, next: next)
    }

    /// The paragraph's text is in the log by another line (an accept's or a
    /// revert's, whose `next` is the whole paragraph), so no burst may emit it
    /// again, nor the older text it was made from. Typing after it records
    /// afresh, with that text as its `prior`.
    public func forget(paragraphId: String) {
        buffer[paragraphId] = nil
    }

    /// The text underneath moved (a merge): an entry the merged log already
    /// says is forgotten. Every other entry keeps its `prior`, the text the
    /// writer typed over (told-not-silent Part 2): rewriting it to the merged
    /// text hid the collision, and the fold records the version the writer
    /// never saw only when the line's `prior` says what they did see. A
    /// paragraph the merge took out keeps it too; the step-2 text change
    /// brings it back in play either way (RULING-68).
    public func rebase(onto merged: [String: String]) {
        for (id, change) in buffer where merged[id] == change.next {
            buffer[id] = nil
        }
    }

    /// A merge read re-minted copies as the originals they alias onto
    /// (`Document.copiesReadAsOriginals`, plan 5 Task 5): each entry under a
    /// copy's id becomes the original's, its `prior` (what the writer saw)
    /// and `next` kept, so the next burst writes it under the original and
    /// Part 2's rule judges it on what the writer had on screen.
    ///
    /// **Never over an entry already there** (fix round 1). An entry under
    /// the original's id, or one an earlier copy in `readAs` already moved
    /// there, is the writer's own typing and stays; a copy that would land
    /// on it keeps its own id and entry, so no unsaved word is dropped. The
    /// durable order is read the same way, each id once.
    public func rename(_ readAs: [String: String]) {
        guard !readAs.isEmpty else { return }
        for copy in readAs.keys.sorted() {
            guard let root = readAs[copy], buffer[root] == nil,
                  let change = buffer.removeValue(forKey: copy) else { continue }
            buffer[root] = .init(paragraphId: root, prior: change.prior, next: change.next)
        }
        var seen: Set<String> = []
        seq = seq.map { readAs[$0] ?? $0 }.filter { seen.insert($0).inserted }
        // A return follows its paragraph onto the original, as the order
        // does (fix round 1, M2): spent under the copy's id, the original's
        // words went out with no `restored`, and the removal its copy's
        // line made covered it everywhere but this page.
        for copy in readAs.keys.sorted() {
            guard let root = readAs[copy], let serial = returned.removeValue(forKey: copy) else { continue }
            returned[root] = max(returned[root] ?? 0, serial)
        }
    }

    public func snapshot() -> [Op.ParagraphChange] {
        // Sort by paragraphId for deterministic output.
        return buffer.values.sorted { $0.paragraphId < $1.paragraphId }
    }

    public func isEmpty() -> Bool { buffer.isEmpty }

    /// **Returned, not yet flushed** (recorded, not guessed, plan 1 Task 5):
    /// the paragraphs that came back as themselves since the last burst, each
    /// with the serial of the return that marked it.
    ///
    /// - Created by `Document.returnParagraph` (`markReturned`), for a return
    ///   through the identity door or a caller's restore.
    /// - Ended by the burst that writes it: `emitBurst` reads the marks with
    ///   the buffer's snapshot (`returnedMarks`), writes `restored` beside the
    ///   words of each whose id its order holds (the paragraph's standing
    ///   words when the buffer no longer has an entry for it), and after the
    ///   append lands spends exactly the marks it read (`forgetReturned`). A
    ///   mark on a paragraph that left the page again is spent unwritten: it
    ///   has nothing to bring back.
    /// - A return made while a burst's append is suspended carries a newer
    ///   serial, so that burst does not spend it and the next one writes it;
    ///   this holds whether or not flushes may overlap, since each spends only
    ///   the serials it read. A burst that throws before it finishes spends
    ///   nothing, and the next writes the mark again (a second `restored`
    ///   beside words already in the log brings nothing new).
    /// - A merge's `rebase` leaves the marks; its `rename` moves a copy's mark
    ///   onto the original the copy is read as (a burst that read the copy's
    ///   serial then spends nothing, and the next writes it again). A marked
    ///   paragraph still on the page is written with its standing words.
    ///   `applyExternalText` does not reach here.
    /// - A crash: `flushToDisk` writes them (`DiskState.returned`), so the
    ///   recovery burst marks them again (`Document.load`), bringing the
    ///   standing words of one whose change the file no longer holds; a file
    ///   holding only marks writes them against the page as it stands, and a
    ///   stale file places a returned paragraph after its predecessor in the
    ///   merged order (fix round 1, `sawEveryLine(of:)`). A file from before
    ///   the field loads none. `clear` and `clearInMemoryOnly` drop them with
    ///   the buffer.
    private var returned: [String: UInt64] = [:]
    private var returnSerial: UInt64 = 0

    /// `id` came back as itself; the next burst that writes its words says so.
    public func markReturned(_ id: String) {
        returnSerial += 1
        returned[id] = returnSerial
    }

    /// The paragraphs marked returned and not yet written.
    public var returnedIds: Set<String> { Set(returned.keys) }

    /// The marks as they stand, for a burst to read beside `snapshot()` and
    /// hand back to `forgetReturned` once its line has landed.
    public func returnedMarks() -> [String: UInt64] { returned }

    /// Spends the marks a landed burst read, and none made since.
    public func forgetReturned(_ read: [String: UInt64]) {
        for (id, serial) in read where returned[id] == serial {
            returned[id] = nil
        }
    }

    /// The durable on-disk shape: a single JSON object pairing the paragraph
    /// order with the un-bursted changes, plus the optional `basis` opId
    /// (Issue 2b) the order was stamped against. Replaces the legacy line-
    /// delimited JSONL so the order survives a crash without consulting the
    /// `.md`. `basis` is optional: `encodeIfPresent`/`decodeIfPresent` omit it
    /// for a nil basis, so a legacy pending file (no `basis` key) decodes to nil.
    private struct DiskState: Codable {
        let sequence: [String]
        let changes: [Op.ParagraphChange]
        let basis: String?
        /// When this file was written, in this device's wall-clock unix
        /// milliseconds (#152 I1 ruling). Every write stamps it; a file from
        /// before the field decodes it as nil.
        let writtenAt: UInt64?
        /// The paragraphs marked returned (`returned`, sorted); omitted when
        /// there are none, and nil in a file from before the field.
        let returned: [String]?
        /// The lines folded when `sequence` was stamped (`seenLines`); nil in
        /// a file from before the field.
        let seen: SeenLines?
    }

    /// When the file this instance last read was written (`DiskState
    /// .writtenAt`), nil for a legacy file or before any read. The load's
    /// stale-basis fold compares it with the ULID time of this device's own
    /// later ops to tell which copy of a paragraph is newer.
    public private(set) var writtenAtMillis: UInt64?

    /// The wall clock the stamp reads. A seam so a test can step it back.
    internal var wallClockForTesting: () -> Date = { Date() }

    private static func millis(_ date: Date) -> UInt64 {
        UInt64(max(0, (date.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    /// **Monotonic with the op ids** (#152 I1, re-review): `max(wall clock,
    /// ULID.lastIssuedMillis)`. `ULID.generate()` keeps its highest
    /// millisecond when the clock steps back, so a plain `Date()` stamp on a
    /// file written AFTER an op was minted could read as before it, and the
    /// load would skip the words that file alone holds. With the max, any
    /// write after a mint in this process reads at or after that mint; a file
    /// that truly predates the op can at worst tie, and a tie recovers (the
    /// op's newer text stays in the history).
    private func writtenAtNowMillis() -> UInt64 {
        max(Self.millis(wallClockForTesting()), ULID.lastIssuedMillis)
    }

    /// `writtenAt` is the stamp the file records. Nil — every production
    /// write — is `writtenAtNowMillis()`; tests pass an earlier date to build
    /// a file that predates an op.
    public func flushToDisk(writtenAt: Date? = nil) async throws {
        let url = try file()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let state = DiskState(
            sequence: seq, changes: snapshot(), basis: basisOpId,
            writtenAt: writtenAt.map(Self.millis) ?? writtenAtNowMillis(),
            returned: returned.isEmpty ? nil : returned.keys.sorted(),
            seen: seenLines)
        let bytes = try enc.encode(state)
        try bytes.write(to: url, options: .atomic)
        lastKnownBytes = bytes
    }

    /// The file's bytes as this instance last wrote them (`flushToDisk`) or
    /// read them (`loadFromDisk`), nil when it has done neither since its last
    /// clear. `clearIfUnchanged` removes the file only when it still holds
    /// these (#146): a same-path instance reopened meanwhile has written its
    /// own, and they are not this instance's to delete.
    private var lastKnownBytes: Data?

    /// What `loadFromDisk` found. RULING-54: a pending file that EXISTS but
    /// can't be read or decoded holds the writer's un-bursted keystrokes from
    /// a crashed session — collapsing that into the absent case (the old
    /// `guard … else return`) silently dropped them, and the next autosave's
    /// `flushToDisk` overwrote the only copy. The caller (`Document.load`)
    /// quarantines what can be salvaged and tells the writer.
    public enum LoadOutcome: Equatable, Sendable {
        /// No pending file — the clean-quit state.
        case absent
        /// Folded into the buffer.
        case loaded
        /// Present but unrecoverable. `raw` carries the file's bytes as text
        /// when they were readable (the undecodable case) so the caller can
        /// preserve them; nil when the read itself failed.
        case unrecoverable(name: String, reason: String, raw: String?)
    }

    /// **This device's pending file, named without being touched** (P3a Task 8).
    ///
    /// A device that may not write this piece must not fold the file — and must
    /// not READ it into the buffer either, because a buffer with something in
    /// it is a buffer `flushBurstNow` turns into an op at the next close. So
    /// the load asks only whether there IS one, and names it in the report the
    /// writer sees. Nothing is opened, nothing is decoded, nothing moves: the
    /// bytes stay exactly where the crashed session left them, for a later load
    /// under a permit that allows the fold.
    public func fileNameIfOnDisk() -> String? {
        guard let url = try? file(), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.lastPathComponent
    }

    @discardableResult
    public func loadFromDisk() async -> LoadOutcome {
        // A doc id that cannot name a file has no pending file to find.
        guard let url = try? file(), FileManager.default.fileExists(atPath: url.path) else { return .absent }
        let data: Data
        do { data = try Data(contentsOf: url) }  // adr-0018-ok: PendingBuffer's own pending file, not a manuscript
        catch {
            return .unrecoverable(
                name: url.lastPathComponent,
                reason: error.localizedDescription, raw: nil)
        }
        // Read, so this instance's to clear, decodable or not: an undecodable
        // file is quarantined by the load, and a close that left it would
        // report it again at the next load.
        lastKnownBytes = data
        let state: DiskState
        do { state = try JSONDecoder().decode(DiskState.self, from: data) }
        catch {
            return .unrecoverable(
                name: url.lastPathComponent,
                reason: error.localizedDescription,
                raw: String(data: data, encoding: .utf8))
        }
        seq = state.sequence
        basisOpId = state.basis
        seenLines = state.seen
        writtenAtMillis = state.writtenAt
        for change in state.changes { buffer[change.paragraphId] = change }
        for id in state.returned ?? [] { markReturned(id) }
        return .loaded
    }

    public func clear() async throws {
        clearInMemoryOnly()
        lastKnownBytes = nil
        let url = try file()
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// **Compare-and-clear** (#146): `clear()`, except the file is removed
    /// only while it still holds the bytes this instance last wrote or read.
    /// A close finishing late must not delete the recovery file of the same
    /// document reopened meanwhile; when the bytes differ (or this instance
    /// never touched the file) only memory is cleared.
    public func clearIfUnchanged() async throws {
        clearInMemoryOnly()
        try await removeFileIfUnchanged()
    }

    /// **Forget what a burst emitted, and nothing else** (H1, #152).
    ///
    /// A burst snapshots this buffer, then suspends on its op-log append; the
    /// writer's keystrokes, Returns and deletes land here meanwhile. So an entry
    /// is removed only while it still equals the change the burst carried. One
    /// that moved on keeps its newer `next`, and its `prior` becomes the text the
    /// burst just made real, so the next burst describes the step it takes.
    /// The order and basis are reset only when nothing is left and the caller
    /// says no ordering change happened after its snapshot (`orderingSettled`);
    /// otherwise they are the recovery order for what remains.
    ///
    /// Answers whether the buffer is now settled — the one case in which the
    /// pending file has nothing left to recover and may be removed.
    @discardableResult
    public func forgetEmitted(
        _ emitted: [Op.ParagraphChange], orderingSettled: Bool
    ) -> Bool {
        for change in emitted {
            guard let current = buffer[change.paragraphId] else { continue }
            // An entry left whose before equals its after (#167 T5) changes
            // nothing: written, it is a line with no change in it.
            if current == change || current.next == change.next {
                buffer.removeValue(forKey: change.paragraphId)
            } else {
                buffer[change.paragraphId] = .init(
                    paragraphId: change.paragraphId,
                    prior: change.next, next: current.next)
            }
        }
        let settled = buffer.isEmpty && orderingSettled
        if settled {
            seq = []
            basisOpId = nil
            seenLines = nil
        }
        return settled
    }

    /// The file half of `clearIfUnchanged`: removes the pending file only while
    /// it still holds the bytes this instance last wrote or read (#146), and
    /// leaves memory alone. The burst calls it only when `forgetEmitted` says
    /// the buffer is settled.
    public func removeFileIfUnchanged() async throws {
        let expected = lastKnownBytes
        lastKnownBytes = nil
        let url = try file()
        guard let expected,
              let current = try? Data(contentsOf: url),  // adr-0018-ok: PendingBuffer's own pending file, not a manuscript
              current == expected else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// **Drop what is held in memory and leave the file exactly where it is**
    /// (P3a Task 8, fix round 1's C1).
    ///
    /// `clear()` does two things that are usually one act: it forgets the
    /// buffer, and it removes the file because the buffer has just become real
    /// ops. On a device that may not write this piece those two come apart. The
    /// load declined to READ the file, so the buffer holds only what the writer
    /// has typed since — that much must still be forgotten when a burst carries
    /// it into the op log, or the next burst emits it a second time — while the
    /// file holds a crashed session's keystrokes that only a load under a wider
    /// permit may fold, and deleting them is the one thing this whole rule
    /// exists to prevent.
    ///
    /// The file is untouched on every path: `recordChange` is memory-only, and
    /// `flushToDisk` is the only writer, guarded by the same expression at every
    /// call site (`Document.mayWriteThePendingFile`).
    public func clearInMemoryOnly() {
        buffer.removeAll()
        returned.removeAll()
        seq = []
        basisOpId = nil
        seenLines = nil
    }

    /// This device's pending-buffer file. `flushToDisk`/`loadFromDisk`/`clear`
    /// all route through here, so they read/write only THIS device's slug file:
    /// crash-recovery folds back only the keystrokes the crashed (= recovering)
    /// device hadn't bursted yet — never a glob-merge of every device's pending
    /// buffer (another device's un-bursted edits are not this device's to commit).
    /// Throws for a doc id that could climb out of `.maugham/pending/`
    /// (`SafeRelativePath.requireDocId`; tripwire 58).
    private func file() throws -> URL {
        let fileId = try SafeRelativePath.requireDocId(docId)
        return projectURL
            .appendingPathComponent(".maugham/pending")
            .appendingPathComponent("\(fileId).\(deviceSlug.raw).pending.jsonl")
    }
}
