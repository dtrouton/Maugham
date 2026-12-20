import SwiftUI
import UIKit
import VisionKit
import MaughamCore

/// Scan Pages: the system document scanner (edges found, page straightened,
/// shot after shot until Done), then a review list where the writer drops,
/// reorders or adds pages, then Save, which lands them as ONE set through
/// `InboxCaptureWriter.writeImageSet`. One page saves as an ordinary photo.
///
/// Offered only where `VNDocumentCameraViewController.isSupported`
/// (`CaptureView` asks). The rules live in `PageSetBuilder`/`PageStrip`; this
/// view and the scanner bridge below are build-verified.
struct ScanPagesSheet: View {
    let writer: InboxCaptureWriter
    let onCommit: () -> Void

    struct Page: Identifiable {
        let id = UUID()
        let jpeg: Data
        /// Made once, at scan time, so a row never re-renders the page.
        let thumbnail: UIImage?
    }

    @State private var strip = PageStrip<Page>()
    @State private var showScanner = false
    @State private var openedScanner = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var closeAfterAlert = false
    @State private var alertTitle = "Couldn't Save"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(strip.pages.enumerated()), id: \.element.id) { index, page in
                        row(page, number: index + 1)
                    }
                    .onMove { strip.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { strip.drop(atOffsets: $0) }
                } footer: {
                    if strip.canSave {
                        Text("Drag to reorder. Remove a page to retake it with Scan More.")
                    }
                }
                Section {
                    Button {
                        showScanner = true
                    } label: {
                        Label("Scan More", systemImage: "doc.viewfinder")
                    }
                    .disabled(isSaving)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(strip.canSave ? "\(strip.pages.count) Pages" : "Scan Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(!strip.canSave)
                    }
                }
            }
            .task {
                // Straight into the scanner on first open; the list is the review.
                guard !openedScanner else { return }
                openedScanner = true
                showScanner = true
            }
            .fullScreenCover(isPresented: $showScanner) {
                DocumentScanner { outcome in
                    showScanner = false
                    switch outcome {
                    case .scanned(let pages, let unreadable):
                        strip.add(pages)
                        if unreadable > 0 {
                            closeAfterAlert = !strip.canSave
                            alertTitle = "Pages Missing"
                            errorMessage = unreadable == 1
                                ? "One scanned page couldn't be kept. Scan it again with Scan More."
                                : "\(unreadable) scanned pages couldn't be kept. Scan them again with Scan More."
                        }
                    case .cancelled:
                        if !strip.canSave { dismiss() }
                    case .failed(let error):
                        closeAfterAlert = !strip.canSave
                        alertTitle = "Scanner Stopped"
                        errorMessage = (error as? LocalizedError)?.errorDescription
                            ?? error.localizedDescription
                    }
                }
                .ignoresSafeArea()
            }
            .alert(
                alertTitle,
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) {
                    if closeAfterAlert { dismiss() }
                }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func row(_ page: Page, number: Int) -> some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail = page.thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFit()
                } else {
                    Image(systemName: "doc").foregroundStyle(.secondary)
                }
            }
            .frame(width: 48, height: 64)
            Text("Page \(number)")
        }
    }

    private func save() async {
        let pages = strip.pages.map { (data: $0.jpeg, ext: "jpg") }
        isSaving = true
        defer { isSaving = false }
        do {
            switch PageSetBuilder.route(pageCount: pages.count) {
            case .nothing:
                return
            case .single:
                try await writer.writeImage(pages[0].data, ext: pages[0].ext)
            case .set:
                try await writer.writeImageSet(pages)
            }
            onCommit()
            dismiss()
        } catch {
            // Say what landed; take the pages that did off the list so Save
            // again never writes one twice; never claim success.
            let report = PageSetBuilder.report(error)
            strip.removeSaved(report.saved)
            if report.anyLanded { onCommit() }
            closeAfterAlert = !strip.canSave
            alertTitle = "Couldn't Save"
            errorMessage = report.message
        }
    }
}

/// Thin `VNDocumentCameraViewController` bridge: hands back each scanned page
/// as JPEG at `PageSetBuilder.jpegQuality` with a thumbnail, or a cancel, or
/// the scanner's error.
private struct DocumentScanner: UIViewControllerRepresentable {
    enum Outcome {
        /// `unreadable`: pages the scanner returned that would not encode.
        case scanned([ScanPagesSheet.Page], unreadable: Int)
        case cancelled
        case failed(Error)
    }

    let onFinish: (Outcome) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: (Outcome) -> Void
        init(onFinish: @escaping (Outcome) -> Void) { self.onFinish = onFinish }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            var pages: [ScanPagesSheet.Page] = []
            var unreadable = 0
            for index in 0..<scan.pageCount {
                // Each page's full-size image and its encoding are let go
                // before the next: a long sitting never holds every bitmap.
                autoreleasepool {
                    let image = scan.imageOfPage(at: index)
                    guard let jpeg = image.jpegData(compressionQuality: PageSetBuilder.jpegQuality)
                    else { unreadable += 1; return }
                    pages.append(ScanPagesSheet.Page(
                        jpeg: jpeg,
                        thumbnail: image.preparingThumbnail(of: CGSize(width: 96, height: 128))))
                }
            }
            onFinish(.scanned(pages, unreadable: unreadable))
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onFinish(.cancelled)
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: Error
        ) {
            onFinish(.failed(error))
        }
    }
}
