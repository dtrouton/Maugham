import Foundation
import MaughamCore
import os
import SwiftUI

private let importRecordLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham", category: "Import")

/// What an import has still to do in a project, on disk until it is done. One
/// found at an open was cut off with Maugham, and the writer is told
/// (`unfinished`) until they have answered.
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
        /// All of it is in, so only its original can be missing.
        var isWhole = false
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
    /// The titles of those that failed and could not be taken back.
    var stillThere: [String] = []

    var isEmpty: Bool { making == nil && notImported.isEmpty && stillThere.isEmpty }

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

    /// Imports that were cut off, and what to say of them.
    struct Unfinished: Equatable {
        let records: Set<UUID>
        let sentence: String
    }

    /// Those the writer has answered, by project. A file that can't be changed
    /// would have them told again and again.
    @MainActor private static var answered: [String: Set<UUID>] = [:]

    /// Every import that was cut off in `store`'s project. Nil with none; one
    /// still going on is not among them. Their records stay until `dismiss`.
    @MainActor
    static func unfinished(in store: ProjectStore, run: UUID = thisRun) -> Unfinished? {
        let answered = answered[store.url.path] ?? []
        let cutOff = read(in: store.url).filter { $0.run != run && !answered.contains($0.id) }
        let said = cutOff.compactMap { $0.sentence(in: store.manifest) }
        let records = Set(cutOff.map(\.id))
        guard !said.isEmpty else {
            if !cutOff.isEmpty { dismiss(records, in: store.url) }
            return nil
        }
        return Unfinished(records: records, sentence: said.joined(separator: "\n\n"))
    }

    /// The writer has been told of `records`.
    @MainActor
    static func dismiss(_ records: Set<UUID>, in project: URL) {
        answered[project.path, default: []].formUnion(records)
        save(read(in: project).filter { !records.contains($0.id) }, in: project)
    }

    func sentence(in manifest: ProjectManifest) -> String? {
        let cut = making?.sentence(in: manifest)
        var said: [String] = []
        if !notImported.isEmpty { said.append("\(Self.list(notImported)) \(notImported.count == 1 ? "was" : "were") not imported.") }
        if !stillThere.isEmpty {
            said.append("\(Self.list(stillThere)) could not be imported whole. "
                + "What there is of \(stillThere.count == 1 ? "it" : "them") is still in the project.")
        }
        guard !said.isEmpty else { return cut }
        return ([cut ?? "The import stopped when Maugham quit."] + said).joined(separator: " ")
    }

    /// Three by title; of more, two and how many.
    private static func list(_ titles: [String]) -> String {
        let named = titles.prefix(titles.count > 3 ? 2 : 3).map { "“\($0)”" }, others = titles.count - named.count
        return ImportWords.list(named + (others > 0 ? ["\(others.formatted()) more"] : []))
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
        if isWhole {
            guard let original, !isThere(original, in: manifest) else { return nil }
            return "“\(title)” was imported when Maugham quit, but the original, “\(original.name)”, is not in Research."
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

/// Tells of an import that was cut off, in one window of its project. It waits
/// for a sheet or another alert to go, and stays to be told until the writer has
/// pressed OK.
struct UnfinishedImportModifier: ViewModifier {
    let store: ProjectStore?
    let window: NSWindow?
    @State private var told: ImportRecord.Unfinished?

    private struct Place: Equatable { let project: URL?, window: ObjectIdentifier? }

    /// By project, which window tells it.
    @MainActor private static var telling: [URL: ObjectIdentifier] = [:]

    func body(content: Content) -> some View {
        content
            .task(id: Place(project: store?.url, window: window.map(ObjectIdentifier.init))) {
                if let store, let window { await tell(of: store, on: window) }
            }
            // Only OK answers it: a presentation that gave way has not been read.
            .alert("An Import Was Not Finished", isPresented: Binding(get: { told != nil }, set: { _ in })) {
                Button("OK", role: .cancel) {
                    if let store, let told { ImportRecord.dismiss(told.records, in: store.url) }
                    told = nil
                }
            } message: {
                Text(told?.sentence ?? "")
            }
    }

    private func tell(of store: ProjectStore, on window: NSWindow) async {
        let me = ObjectIdentifier(window)
        defer { if Self.telling[store.url] == me { Self.telling[store.url] = nil } }
        var unseen = 0
        while !Task.isCancelled, let unfinished = ImportRecord.unfinished(in: store) {
            if Self.telling[store.url] == nil { Self.telling[store.url] = me }
            if Self.telling[store.url] == me {
                if window.attachedSheet != nil {
                    unseen = 0
                } else if told == nil {
                    told = unfinished
                } else {
                    // Asked for and not there: something else came first.
                    unseen += 1
                    if unseen > 4 { (told, unseen) = (nil, 0) }
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}
