import Foundation
import MaughamCore
import os
import SwiftUI

private let importRecordLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham", category: "Import")

/// The piece or note an import is making in a project, on disk until it is
/// whole. One found at an open was cut off with Maugham, and the writer is told
/// once (`takeUnfinished`).
///
/// **Per device; no other device reads it** (tripwires 17, 24): the file is
/// `.maugham/importing.<deviceSlug>.json`. A record that can't be written is
/// logged and costs the import nothing.
struct ImportRecord: Codable, Equatable {
    /// Maugham as it runs now. Its own record is of a piece still being made.
    static let thisRun = UUID()

    struct Original: Codable, Equatable {
        /// The file's own name.
        let name: String
        /// When the import began: what is filed under this name since then is it.
        let since: Date
        /// Where an earlier piece of the same file has filed it.
        let filed: String?
    }

    var run = thisRun
    let title: String
    let isNote: Bool
    /// Nil until it is in the project.
    var id: String?
    /// Nil where the writer keeps none.
    let original: Original?

    static func fileURL(in project: URL, device: DeviceSlug = DeviceIdentity.author.slug) -> URL {
        project.appendingPathComponent(".maugham/importing.\(device.raw).json") // local-path: this device's own slug
    }

    func write(in project: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do { try encoder.encode(self).write(to: Self.fileURL(in: project), options: .atomic) } catch {
            importRecordLog.error("the import record was not written: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func remove(in project: URL) {
        try? FileManager.default.removeItem(at: fileURL(in: project)) // raw-delete: this device's own record
    }

    private static func read(in project: URL) -> ImportRecord? {
        guard let data = try? Data(contentsOf: fileURL(in: project)) else { return nil } // adr-0018-ok: this device's import record, not manuscript
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ImportRecord.self, from: data)
    }

    /// What to say of a piece that was cut off in `store`'s project, once: the
    /// record goes with the answer. Nil with none, or for one still being made.
    @MainActor
    static func takeUnfinished(in store: ProjectStore, run: UUID = thisRun) -> String? {
        guard let record = read(in: store.url), record.run != run else { return nil }
        remove(in: store.url)
        return record.sentence(in: store.manifest)
    }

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

    private func isThere(_ original: Original, in manifest: ProjectManifest) -> Bool {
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
