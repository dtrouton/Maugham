import SwiftUI
import PhotosUI
import UIKit
import MaughamCore

/// Photo capture: pick from the library (`PhotosPicker`) or take a new shot
/// (`UIImagePickerController`, camera source). Either path yields image `Data`
/// plus a sensible extension, which lands as a `.image` inbox entry. Several
/// library photographs land as ONE set of pages, in the order they were taken
/// (`PageSetBuilder.libraryOrder`); one is today's single capture.
///
/// The camera option only appears when a camera is actually available
/// (`isSourceTypeAvailable(.camera)` is false on the simulator), so the sheet
/// still RUNS in the simulator with library-only.
struct PhotoCaptureSheet: View {
    let writer: InboxCaptureWriter
    let onCommit: () -> Void

    @State private var libraryItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    private var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if cameraAvailable {
                    Button {
                        showCamera = true
                    } label: {
                        Label("Take Photo", systemImage: "camera")
                            .font(.title3)
                            .frame(maxWidth: .infinity)
                            .padding()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving)
                }

                PhotosPicker(
                    selection: $libraryItems, selectionBehavior: .ordered, matching: .images
                ) {
                    Label("Choose from Library", systemImage: "photo.on.rectangle")
                        .font(.title3)
                        .frame(maxWidth: .infinity)
                        .padding()
                }
                .buttonStyle(.bordered)
                .disabled(isSaving)

                Text("Choose several photos of notebook pages to send them as one set.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if isSaving {
                    ProgressView("Saving…")
                }

                Spacer()
            }
            .padding()
            // Top-anchored so the buttons sit under the nav bar rather than
            // floating centre (mirrors tripwire-15's framing intent).
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle("Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onChange(of: libraryItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await saveLibraryItems(items) }
            }
            .fullScreenCover(isPresented: $showCamera) {
                // Camera picker returns JPEG-encoded data; ext is fixed "jpg".
                CameraPicker { data in
                    showCamera = false
                    guard let data else { return }
                    Task { await save(data: data, ext: "jpg") }
                }
                .ignoresSafeArea()
            }
            .alert(
                "Couldn't Save",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    /// Load each picked library asset's bytes and pick an extension from its
    /// declared content type (png stays png; everything else → jpg). One is a
    /// single capture; several are one set, ordered by when each was taken.
    private func saveLibraryItems(_ items: [PhotosPickerItem]) async {
        isSaving = true
        defer { libraryItems = [] }
        var picks: [(data: Data, ext: String)] = []
        do {
            for item in items {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    errorMessage = items.count == 1
                        ? "That photo couldn't be loaded."
                        : "One of those photos couldn't be loaded, so none were saved."
                    isSaving = false
                    return
                }
                picks.append((data: data, ext: item.supportedContentTypes.contains(.png) ? "png" : "jpg"))
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            isSaving = false
            return
        }
        switch PageSetBuilder.route(pageCount: picks.count) {
        case .nothing:
            isSaving = false
        case .single:
            await save(data: picks[0].data, ext: picks[0].ext)
        case .set:
            let ordered = PageSetBuilder.libraryOrder(picks) { PageSetBuilder.takenAt(imageData: $0.data) }
            await saveSet(ordered)
        }
    }

    private func saveSet(_ pages: [(data: Data, ext: String)]) async {
        do {
            try await writer.writeImageSet(pages)
            onCommit()
            dismiss()
        } catch {
            // Say what landed, never claim success.
            let report = PageSetBuilder.report(error)
            if report.anyLanded { onCommit() }
            errorMessage = report.message
            isSaving = false
        }
    }

    private func save(data: Data, ext: String) async {
        isSaving = true
        do {
            try await writer.writeImage(data, ext: ext)
            onCommit()
            dismiss()
        } catch {
            // A photograph saved but not yet signed is saved: say so, and
            // let the inbox show it.
            let report = PageSetBuilder.report(error)
            if report.anyLanded { onCommit() }
            errorMessage = report.message
            isSaving = false
        }
    }
}

/// Minimal `UIImagePickerController` bridge for the camera source. Library
/// picking uses SwiftUI's `PhotosPicker` instead; this exists only because
/// `PhotosPicker` can't open the live camera.
private struct CameraPicker: UIViewControllerRepresentable {
    /// Called with JPEG data on capture, or nil on cancel.
    let onPicked: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onPicked: (Data?) -> Void
        init(onPicked: @escaping (Data?) -> Void) { self.onPicked = onPicked }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let image = info[.originalImage] as? UIImage
            onPicked(image?.jpegData(compressionQuality: PageSetBuilder.jpegQuality))
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onPicked(nil)
        }
    }
}
