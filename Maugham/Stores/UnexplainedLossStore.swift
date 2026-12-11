import Foundation
import Observation
import MaughamCore
import os

private let _unexplainedLossLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "UnexplainedLoss")

/// **Words that left an open page on this Mac with nothing to explain them**
/// (the safety net, told-not-silent design Part 5, RULING-69): each
/// `UnexplainedLoss.Lost` a merge's net caught, with its words, so the writer
/// can be shown them and restore them. Held on `ProjectSession`; every
/// registered `Document` reports to it (`DocumentStore.register`).
///
/// **Per device; no other device reads it** (tripwires 17, 24): the file is
/// `.maugham/unexplained.<deviceSlug>.json`. It cannot be worked out from the
/// history, because it exists to catch faults in that working-out, so it is
/// this Mac's own record of what this Mac showed.
///
/// **Every change is written at once**, atomic. A failed write says so once,
/// as a notice. A missing file reads as empty; an unreadable one reads as
/// empty, is logged, and is left as it is until the next change rewrites it
/// (tripwire 11). Observable: a view reading `entries(for:)` redraws when an
/// entry is recorded or removed.
@MainActor @Observable
final class UnexplainedLossStore {
    private(set) var entries: [UnexplainedLoss.Lost] = []

    @ObservationIgnored private let projectRoot: URL
    @ObservationIgnored private let device: DeviceSlug

    init(projectRoot: URL, device: DeviceSlug) {
        self.projectRoot = projectRoot
        self.device = device
        entries = Self.read(Self.fileURL(projectRoot: projectRoot, device: device)).entries
    }

    /// `.maugham/unexplained.<slug>.json`. `.raw` is interpolated only here
    /// (tripwire 24).
    static func fileURL(projectRoot: URL, device: DeviceSlug) -> URL {
        projectRoot.appendingPathComponent(".maugham/unexplained.\(device.raw).json") // local-path: this device's own slug
    }

    /// The losses recorded for `docId`, oldest first.
    func entries(for docId: String) -> [UnexplainedLoss.Lost] {
        entries.filter { $0.docId == docId }
    }

    /// Records `losses`. One already held (the same paragraph, document and
    /// words) is not recorded twice.
    func record(_ losses: [UnexplainedLoss.Lost]) {
        let fresh = losses.filter { loss in
            !entries.contains {
                $0.docId == loss.docId && $0.paragraphId == loss.paragraphId && $0.text == loss.text
            }
        }
        guard !fresh.isEmpty else { return }
        entries += fresh
        persist()
    }

    /// Forgets the entry `id` (shown, restored or dismissed). An unknown id
    /// writes nothing.
    func remove(id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries.remove(at: i)
        persist()
    }

    /// Forgets every entry whose document is not in `docIds`: one for a
    /// document the book no longer holds can never be shown or dismissed.
    func prune(keeping docIds: Set<String>) {
        let kept = entries.filter { docIds.contains($0.docId) }
        guard kept.count != entries.count else { return }
        entries = kept
        persist()
    }

    /// **What `prune` keeps at the session's open, or nil to prune nothing**
    /// (Task 7/8 fix round): the book's documents and the Trash's, since a
    /// chapter in the Trash can come back with its entry. Nil — prune
    /// nothing — when the manifest came from its shadow copy (it can lag the
    /// latest save), when the Trash could not be listed, or when any entry in
    /// it cannot be read: an entry is forgotten only for a document gone for
    /// good.
    static func keptDocumentIds(structure: [StructureItem], statements: [String], trash: [TrashEntry]?,
                                manifestCameFromShadow: Bool) -> Set<String>? {
        guard !manifestCameFromShadow, let trash else { return nil }
        var trashed: [StructureItem] = []
        for entry in trash {
            guard !entry.isUnreadable,
                  let item = try? JSONDecoder().decode(StructureItem.self, from: entry.itemMetadata)
            else { return nil }
            trashed.append(item)
        }
        return documentIds(structure: structure + trashed, statements: statements)
    }

    /// The documents a book holds: every structure item at any depth and
    /// every statement id — what `prune` keeps.
    static func documentIds(structure: [StructureItem], statements: [String]) -> Set<String> {
        var ids = Set(statements)
        func walk(_ items: [StructureItem]) {
            for item in items {
                ids.insert(item.id)
                walk(item.children ?? [])
            }
        }
        walk(structure)
        return ids
    }

    // MARK: - The file

    private struct File: Codable {
        let entries: [UnexplainedLoss.Lost]
    }

    private static func read(_ url: URL) -> File {
        let empty = File(entries: [])
        guard FileManager.default.fileExists(atPath: url.path) else { return empty }
        do {
            let data = try Data(contentsOf: url) // adr-0018-ok: the safety net's per-device record, derived, not manuscript
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(File.self, from: data)
        } catch {
            _unexplainedLossLog.error(
                "unexplained-loss file unreadable, read as empty: \(error.localizedDescription, privacy: .public)")
            return empty
        }
    }

    private func persist() {
        let url = Self.fileURL(projectRoot: projectRoot, device: device)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(File(entries: entries)).write(to: url, options: .atomic)
        } catch {
            MaughamEvent.postNotice(
                "Couldn’t keep this Mac’s record of words that left the page — \(error.localizedDescription)",
                projectURL: projectRoot)
        }
    }
}
