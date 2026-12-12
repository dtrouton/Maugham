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
/// `ProjectSession`; every registered `Document` reports to it
/// (`DocumentStore.register`). Read in Project Settings ▸ Advanced.
///
/// **Per device; no other device reads it** (tripwires 17, 24): the file is
/// `.maugham/identity-fallbacks.<deviceSlug>.json`, `{"counts": {reason: n}}`.
/// A reason this build does not know (a newer build's) is kept as it reads.
///
/// **Written in batches, not per keystroke**: a note schedules one atomic
/// write `writeDelay` later (later notes ride on it), and `flush()` writes at
/// once (the session's close and quit call it). A crash loses at most the
/// counts noted in the last `writeDelay`. A missing file reads as empty; an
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

    @ObservationIgnored private let projectRoot: URL
    @ObservationIgnored private let device: DeviceSlug
    @ObservationIgnored private var scheduledWrite: Task<Void, Never>?

    init(projectRoot: URL, device: DeviceSlug, writeDelay: Duration = .seconds(5)) {
        self.projectRoot = projectRoot
        self.device = device
        self.writeDelay = writeDelay
        counts = Self.read(Self.fileURL(projectRoot: projectRoot, device: device)).counts
    }

    /// `.maugham/identity-fallbacks.<slug>.json`. `.raw` is interpolated only
    /// here (tripwire 24).
    static func fileURL(projectRoot: URL, device: DeviceSlug) -> URL {
        projectRoot.appendingPathComponent(".maugham/identity-fallbacks.\(device.raw).json") // local-path: this device's own slug
    }

    /// Counts one fallback, and schedules the write if none is.
    func note(_ reason: IdentityFallback.Reason) {
        counts[reason.rawValue, default: 0] += 1
        guard scheduledWrite == nil else { return }
        let delay = writeDelay
        scheduledWrite = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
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
        let url = Self.fileURL(projectRoot: projectRoot, device: device)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(File(counts: counts)).write(to: url, options: .atomic)
        } catch {
            _identityFallbackLog.error(
                "identity-fallback counts not written: \(error.localizedDescription, privacy: .public)")
        }
    }
}
