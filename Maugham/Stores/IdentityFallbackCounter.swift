import Foundation
import Observation
import MaughamCore
import os

private let _identityFallbackLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "IdentityFallback")

/// **How often this Mac's paragraph identity was guessed from the words**
/// (recorded, not guessed, plan 1): a count per `IdentityFallback.Reason` of
/// the deliveries the identity door (`Document.chooseIdentities`) handed to
/// the word matcher. Counts only: never words, never a document. Held on
/// `ProjectSession`, which makes one at every open. **Every `Document` finds
/// it by its own project folder** (`counter(forProjectKey:)`), however it
/// was loaded — the editor, a Replace over a closed piece, the rename sweep,
/// a statement — so no load path can leave a fallback uncounted; a document
/// whose folder no open project holds says so once in the log. Read in
/// Project Settings ▸ Advanced.
///
/// **Per device; no other device reads it** (tripwires 17, 24): the file is
/// `.maugham/identity-fallbacks.<deviceSlug>.json`, `{"counts": {reason: n}}`.
/// A reason this build does not know (a newer build's) is kept as it reads.
///
/// **Written in batches, not per keystroke**: a note schedules one atomic
/// write `writeDelay` later (later notes ride on it), and `flush()` writes at
/// once (the session's close and quit call it). A scheduled write holds its
/// counter until it lands, so counts outlive a session that let go of them;
/// a counter made for a folder whose counter is still alive (a close, then
/// a reopen) flushes that one before it reads, and the old one hands its
/// later notes on. A crash loses at most the counts noted in the last
/// `writeDelay`. A missing file reads as empty; an
/// unreadable one reads as empty, is logged, and is overwritten at the next
/// write (tripwire 11). A failed write is logged only: a count is not worth
/// a notice. Observable: Project Settings redraws as counts change.
@MainActor @Observable
final class IdentityFallbackCounter {
    private(set) var counts: [String: Int] = [:]

    /// Every count, summed.
    var total: Int { counts.values.reduce(0, +) }

    /// How long a note waits for its batch to be written (production: 5 s).
    @ObservationIgnored let writeDelay: Duration

    @ObservationIgnored private var projectRoot: URL
    /// Finds the folder again if the project moves while open (same volume).
    @ObservationIgnored private let projectBookmark: Data?
    @ObservationIgnored private let device: DeviceSlug
    @ObservationIgnored private var scheduledWrite: Task<Void, Never>?
    /// The counter made for this folder after this one (a reopen): this
    /// one's later notes go there. Set by the successor's `init`; never
    /// cleared.
    @ObservationIgnored private weak var successor: IdentityFallbackCounter?

    init(projectRoot: URL, device: DeviceSlug, writeDelay: Duration = .seconds(5)) {
        self.projectRoot = projectRoot
        self.projectBookmark = try? projectRoot.bookmarkData()
        self.device = device
        self.writeDelay = writeDelay
        let key = Self.projectKey(for: projectRoot)
        // A close, then a reopen: the counter still alive for this folder
        // writes what it holds before this one reads, and hands on the rest.
        if let previous = Self.live[key]?.counter {
            previous.flush()
            previous.successor = self
        }
        counts = Self.read(Self.fileURL(projectRoot: projectRoot, device: device)).counts
        Self.live = Self.live.filter { $0.value.counter != nil }
        Self.live[key] = Live(counter: self)
    }

    // MARK: - Finding a project's counter

    /// The counter each open project made, by `projectKey`. Weak: the session
    /// owns its counter, and an entry whose counter has gone answers nil.
    /// Created by `init`, which also prunes the dead entries; a newer counter
    /// for the same folder replaces the entry. Nothing persisted.
    private struct Live { weak var counter: IdentityFallbackCounter? }
    private static var live: [String: Live] = [:]
    /// Test-observable: whether the registry holds an entry for `key`, dead
    /// or alive.
    static func registryHoldsEntryForTesting(_ key: String) -> Bool { live[key] != nil }

    /// **One key per project folder**: the folder itself (its volume and
    /// inode, by `stat`, which follows symlinks), so every path that reaches
    /// it — through a symlink or `/private`, with a trailing slash, in
    /// another case on a case-insensitive volume — gives the same key, and
    /// a `Document` that computed it once still finds its counter after the
    /// project is moved or renamed on the same volume. A move to another
    /// volume is a copy with a new inode: its documents are reloaded with
    /// it, and a document that somehow outlives the move goes uncounted and
    /// says so (`counter(forProjectKey:)`). A folder `stat` cannot reach
    /// falls back to the codebase's path spelling of a project
    /// (`ProjectSessionRegistry.key(for:)`).
    static func projectKey(for root: URL) -> String {
        var info = stat()
        guard stat(root.path, &info) == 0 else { return "path:" + ProjectSessionRegistry.key(for: root) }
        return "file:\(info.st_dev):\(info.st_ino)"
    }

    /// The counter of the open project at `key`, or nil when none is open.
    /// **Never silent**: the first miss for a key writes one log line (no
    /// path, no words), so a fallback nothing counted still leaves a trace.
    static func counter(forProjectKey key: String) -> IdentityFallbackCounter? {
        if let counter = live[key]?.counter { return counter }
        if uncountedKeys.insert(key).inserted {
            uncountedLogLinesForTesting += 1
            _identityFallbackLog.notice(
                "identity fallback not counted: no open project holds this document's folder")
        }
        return nil
    }
    /// The keys a miss was logged for (once each, for the app's life).
    private static var uncountedKeys: Set<String> = []
    /// Test-observable: how many "not counted" lines were written.
    private(set) static var uncountedLogLinesForTesting = 0

    /// `.maugham/identity-fallbacks.<slug>.json`. `.raw` is interpolated only
    /// here (tripwire 24).
    static func fileURL(projectRoot: URL, device: DeviceSlug) -> URL {
        projectRoot.appendingPathComponent(".maugham/identity-fallbacks.\(device.raw).json") // local-path: this device's own slug
    }

    /// Counts one fallback, and schedules the write if none is.
    func note(_ reason: IdentityFallback.Reason) {
        if let successor {
            successor.note(reason)
            return
        }
        counts[reason.rawValue, default: 0] += 1
        guard scheduledWrite == nil else { return }
        let delay = writeDelay
        // Holds the counter until the write lands, so a session that let go
        // of it (a close) does not take the counts with it.
        scheduledWrite = Task { [self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    /// Writes the counts now, if a note is unwritten.
    func flush() {
        guard let pending = scheduledWrite else { return }
        pending.cancel()
        scheduledWrite = nil
        persist()
    }

    // MARK: - The file

    private struct File: Codable {
        let counts: [String: Int]
    }

    private static func read(_ url: URL) -> File {
        let empty = File(counts: [:])
        guard FileManager.default.fileExists(atPath: url.path) else { return empty }
        do {
            let data = try Data(contentsOf: url) // adr-0018-ok: this Mac's fallback counts, derived, not manuscript
            return try JSONDecoder().decode(File.self, from: data)
        } catch {
            _identityFallbackLog.error(
                "identity-fallback file unreadable, read as empty: \(error.localizedDescription, privacy: .public)")
            return empty
        }
    }

    private func persist() {
        // The project moved while open: follow it, and never re-create its
        // old folder.
        if !FileManager.default.fileExists(atPath: projectRoot.path) {
            var stale = false
            guard let bookmark = projectBookmark,
                  let moved = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale),
                  FileManager.default.fileExists(atPath: moved.path) else {
                _identityFallbackLog.error("identity-fallback counts not written: the project folder is gone")
                return
            }
            projectRoot = moved
        }
        let url = Self.fileURL(projectRoot: projectRoot, device: device)
        do {
            let folder = url.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(File(counts: counts)).write(to: url, options: .atomic)
        } catch {
            _identityFallbackLog.error(
                "identity-fallback counts not written: \(error.localizedDescription, privacy: .public)")
        }
    }
}
