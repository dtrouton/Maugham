import Foundation
import MaughamCore

/// The pieces already in an open project, as values, for `ImportDuplicates`.
struct ImportPieces: Sendable, Equatable {
    struct Piece: Sendable, Equatable {
        let id: String
        let title: String
        let text: String
        let format: DocumentFormat
        /// Every one a person left on it, as it was made, whatever has become of
        /// it since. So a comment already dealt with is still known by it.
        var notes: [Note] = []
    }

    struct Note: Sendable, Equatable {
        let author: String
        let body: String
        /// The words it was left on.
        let words: String?
        /// A suggestion's.
        let replacement: String?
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
        let url = store.url, identities = Document.loadIdentities
        let trust = await Task.detached {
            (try? TrustResolution.resolve(projectURL: url, identities: identities))
                ?? TrustResolution.rememberedOrKeyless(projectURL: url, identities: identities)
        }.value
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
            guard let notes = await notes(on: item.id, in: store, trust) else { out.unread.append(item.title); continue }
            out.pieces.append(Piece(id: item.id, title: item.title, text: text, format: .ofManuscript(path: path), notes: notes))
        }
        return out
    }

    /// From the lines that made them, which nothing later changes.
    @MainActor
    private static func notes(on id: String, in store: ProjectStore, _ trust: TrustTable) async -> [Note]? {
        let open = try? await store.documentStore?.document(forDocId: id)?.opLog()
        let url = store.url, identities = Document.loadIdentities, facts = DocumentClass.Facts(store.manifest)
        return await Task.detached {
            guard let ops = open ?? (try? OpLogStore.loadSyncMerged(forDocId: id, in: url, identities: identities, trust: trust, facts: facts)) else { return nil }
            return ops.filter { AnnotationKind.fromOpKind($0.kind) != nil && $0.provenance?.authorSourceKind == AnnotationAuthor.SourceKind.human.rawValue }
                .map { op in
                    Note(author: op.provenance?.authorDisplayName ?? "", body: op.provenance?.annotationBody ?? "",
                         words: op.provenance?.spanQuote, replacement: op.kind == .claudeSuggestion ? op.changes.first?.next : nil)
                }
        }.value
    }

    /// The file's size, never its content.
    private static func hasBytes(_ path: String, in project: URL) -> Bool {
        guard let url = try? SafeRelativePath.resolve(path, under: project) else { return true }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        return (size ?? 0) > 0
    }
}
