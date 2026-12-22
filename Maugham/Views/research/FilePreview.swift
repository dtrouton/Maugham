import AppKit
import MaughamCore
import QuickLookUI
import SwiftUI

/// A file Maugham keeps and does not write, as Quick Look shows it: an import's
/// kept original, or a document that is not text. Read-only. Changing one is
/// for the app it opens in.
struct FilePreview: View {
    let fileURL: URL

    var body: some View {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(fileURL.lastPathComponent)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Open") { NSWorkspace.shared.open(fileURL) }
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
