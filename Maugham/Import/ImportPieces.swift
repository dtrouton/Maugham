import Foundation
import MaughamCore

/// The pieces already in an open project, as values, for `ImportDuplicates`.
struct ImportPieces: Sendable, Equatable {
    struct Piece: Sendable, Equatable {
        let id: String
        let title: String
        let text: String
        let format: DocumentFormat
    }

    var pieces: [Piece] = []
    /// The titles of pieces whose text could not be had. Nothing was compared
    /// with them.
    var unread: [String] = []

    /// Each piece's derived text (tripwire 20): the open document's, else the op
    /// log's. A piece with a file and no history yet is unread, not empty, and
    /// so is one that is a project of its own. Yields between pieces; a
    /// cancelled read says the rest were not read.
    @MainActor
    static func read(_ store: ProjectStore) async -> ImportPieces {
        var out = ImportPieces()
        for item in ProjectStore.collectDocuments(in: store.manifest.structure) {
            await Task.yield()
            guard !Task.isCancelled, let path = item.path else { out.unread.append(item.title); continue }
            let open = store.documentStore?.document(forDocId: item.id)?.displayText
            guard let text = open ?? (try? store.derivedCache.displayText(forDocId: item.id, in: store.url)) else {
                out.unread.append(item.title)
                continue
            }
            if text.isEmpty, open == nil, hasBytes(path, in: store.url) {
                out.unread.append(item.title)
                continue
            }
            out.pieces.append(Piece(id: item.id, title: item.title, text: text, format: .ofManuscript(path: path)))
        }
        return out
    }

    /// The file's size, never its content.
    private static func hasBytes(_ path: String, in project: URL) -> Bool {
        guard let url = try? SafeRelativePath.resolve(path, under: project) else { return true }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        return (size ?? 0) > 0
    }
}
