import Foundation
import MaughamCore
import os
import SwiftUI

private let importRecordLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham", category: "Import")

/// What an import has still to do in a project, on disk until it is done. One
/// found at an open was cut off with Maugham, and the writer is told once
/// (`takeUnfinished`).
///
/// **Per device; no other device reads it** (tripwires 17, 24): the file is
/// `.maugham/importing.<deviceSlug>.json`, a list, so that a second import never
/// takes the place of one not told yet. A record that can't be written is logged
/// and costs the import nothing.
struct ImportRecord: Codable, Equatable {
    /// Maugham as it runs now. Its own records are of imports still going on.
    static let thisRun = UUID()

    /// The piece or note being made.
    struct Making: Codable, Equatable {
        let title: String
        let isNote: Bool
        /// Nil until it is in the project.
        var id: String?
        /// Nil where the writer keeps none.
        let original: Original?
    }

    struct Original: Codable, Equatable {
        /// The file's own name.
        let name: String
        /// When the import began: what is filed under this name since then is it.
        let since: Date
        /// Where an earlier piece of the same file has filed it.
        let filed: String?
    }

    var id = UUID()
    var run = thisRun
    var making: Making?
    /// The titles still to come, and those that failed: only the summary has
    /// told of them, and nobody has seen it.
    var notImported: [String] = []

    // MARK: - The file

    static func fileURL(in project: URL, device: DeviceSlug = DeviceIdentity.author.slug) -> URL {
        project.appendingPathComponent(".maugham/importing.\(device.raw).json") // local-path: this device's own slug
    }

    /// Beside the other imports' records.
    func write(in project: URL) { Self.save(Self.read(in: project).filter { $0.id != id } + [self], in: project) }

    func remove(in project: URL) { Self.save(Self.read(in: project).filter { $0.id != id }, in: project) }

    private static func save(_ records: [ImportRecord], in project: URL) {
        let file = fileURL(in: project)
        guard !records.isEmpty else {
            try? FileManager.default.removeItem(at: file) // raw-delete: this device's own record
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do { try encoder.encode(records).write(to: file, options: .atomic) } catch {
            importRecordLog.error("the import record was not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func read(in project: URL) -> [ImportRecord] {
        guard let data = try? Data(contentsOf: fileURL(in: project)) else { return [] } // adr-0018-ok: this device's import record, not manuscript
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ImportRecord].self, from: data)) ?? []
    }

    // MARK: - What is said

    /// What to say of every import that was cut off in `store`'s project, once:
    /// the records go with the answer. Nil with none; one still going on stays.
    @MainActor
    static func takeUnfinished(in store: ProjectStore, run: UUID = thisRun) -> String? {
        let all = read(in: store.url), cutOff = all.filter { $0.run != run }
        guard !cutOff.isEmpty else { return nil }
        save(all.filter { $0.run == run }, in: store.url)
        let said = cutOff.compactMap { $0.sentence(in: store.manifest) }
        return said.isEmpty ? nil : said.joined(separator: "\n\n")
    }

    func sentence(in manifest: ProjectManifest) -> String? {
        let cut = making?.sentence(in: manifest)
        guard !notImported.isEmpty else { return cut }
        // Three by title; of more, two and how many.
        let named = notImported.prefix(notImported.count > 3 ? 2 : 3).map { "“\($0)”" }
        let others = notImported.count - named.count
        let list = ImportWords.list(named + (others > 0 ? ["\(others.formatted()) more"] : []))
        return "\(cut ?? "The import stopped when Maugham quit.") \(list) \(notImported.count == 1 ? "was" : "were") not imported."
    }
}

private extension ImportRecord.Making {
    func sentence(in manifest: ProjectManifest) -> String? {
        var title = title
        if let id {
            let now = isNote ? TreeWalk.find(id: id, in: manifest.research)?.title : TreeWalk.find(id: id, in: manifest.structure)?.title
            // Taken out since, perhaps on another Mac: nothing of it can be missing.
            guard let now else { return nil }
            title = now
        }
        var said = "“\(title)” was being imported when Maugham quit. "
        switch (id, isNote) {
        case (nil, _): said += "It may be missing or incomplete."
        case (_, true): said += "Its text, pictures or comments may be missing."
        case (_, false): said += "Its pictures, comments or suggestions may be missing."
        }
        if let original, !isThere(original, in: manifest) { said += " The original, “\(original.name)”, is not in Research." }
        return said
    }

    func isThere(_ original: ImportRecord.Original, in manifest: ProjectManifest) -> Bool {
        if let filed = original.filed, TreeWalk.find(id: filed, in: manifest.research) != nil { return true }
        let title = ImportTitle.tidied(original.name)
        // Dates are kept to the second.
        return TreeWalk.first(in: manifest.research) {
            $0.isKeptOriginal && $0.title == title && ($0.addedAt ?? .distantPast) >= original.since.addingTimeInterval(-1)
        } != nil
    }
}

/// Tells of an import that was cut off, on the first window its project opens in.
struct UnfinishedImportModifier: ViewModifier {
    let store: ProjectStore?
    @State private var said: String?

    func body(content: Content) -> some View {
        content
            .task(id: store?.url) { if let store, let sentence = ImportRecord.takeUnfinished(in: store) { said = sentence } }
            .alert("An Import Was Not Finished", isPresented: Binding(get: { said != nil }, set: { if !$0 { said = nil } })) {
                Button("OK", role: .cancel) { said = nil }
            } message: {
                Text(said ?? "")
            }
    }
}
