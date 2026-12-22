import AppKit
import MaughamCore
import QuickLookUI
import SwiftUI

/// A file Maugham keeps and does not write, as Quick Look shows it: an import's
/// kept original, or a document that is not text. Read-only. Changing one is
/// for the app it opens in.
struct FilePreview: View {
    /// Inside the project, by `SafeRelativePath.resolve` (`ResearchPreview`).
    let fileURL: URL

    /// Whether Open is offered. The path is a synced manifest's, so opening
    /// whatever it names could run a program: only a document import reads, or a
    /// PDF, and only a plain file. Show in Finder is there for the rest.
    static func offersOpen(name: String, type: FileAttributeType?, permissions: Int?) -> Bool {
        let ext = ImportSource.pathExtension(name)
        guard ImportSource.documentExtensions.contains(ext) || ext == "pdf" else { return false }
        guard type == .typeRegular, let permissions else { return false }
        return permissions & 0o111 == 0
    }

    /// The attributes are the item's own: a link is a link, not what it leads to.
    static func mayOpen(_ url: URL) -> Bool {
        let facts = try? FileManager.default.attributesOfItem(atPath: url.path)
        return offersOpen(name: url.lastPathComponent, type: facts?[.type] as? FileAttributeType, permissions: facts?[.posixPermissions] as? Int)
    }

    var body: some View {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(fileURL.lastPathComponent)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if Self.mayOpen(fileURL) {
                        // Asked again: the file may be another by now.
                        Button("Open") { if Self.mayOpen(fileURL) { NSWorkspace.shared.open(fileURL) } }
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
                }
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                QuickLookFile(fileURL: fileURL)
            }
        } else {
            ContentUnavailableView(
                "File missing",
                systemImage: "doc",
                description: Text(fileURL.lastPathComponent))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct QuickLookFile: NSViewRepresentable {
    let fileURL: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view: QLPreviewView = QLPreviewView(frame: .zero, style: .normal)
        // Closed in `dismantleNSView`: a pane's preview goes before its window.
        view.shouldCloseWithWindow = false
        view.previewItem = fileURL as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        guard (view.previewItem as? NSURL) as URL? != fileURL else { return }
        view.previewItem = fileURL as NSURL
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
