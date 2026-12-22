import SwiftUI

extension ImportDesk.Opening {
    static func using(_ openWindow: OpenWindowAction) -> Self {
        .init(project: { openWindow(id: "project", value: $0) }, welcome: { openWindow(id: "welcome") })
    }
}

/// The import sheet on a project window: its menu command, documents dropped
/// on its binder, the sheet itself where the desk says it is this window's, and
/// the wait while a sheet elsewhere adds to its project.
struct ImportSheetModifier: ViewModifier {
    let url: URL
    let window: NSWindow?
    let store: ProjectStore?
    let treeState: BinderTreeSectionsState

    /// Absent in a window a test mounts by itself.
    @Environment(ImportDesk.self) private var desk: ImportDesk?
    @Environment(\.openWindow) private var openWindow
    @State private var id = UUID()

    private var key: String { ProjectSessionRegistry.key(for: url) }

    func body(content: Content) -> some View {
        content
            .onKeyWindowCommand(.maughamImport, window: window) { _ in
                if let desk { begin(desk.choose()) }
            }
            .onChange(of: treeState.pendingImport) { _, urls in
                guard !urls.isEmpty else { return }
                treeState.pendingImport = []
                begin(urls)
            }
            .onChange(of: desk?.host, initial: true) { _, _ in
                desk?.claim(for: key, as: id, window: window, .using(openWindow))
            }
            .onChange(of: window) { _, window in desk?.setWindow(window, of: id) }
            .onDisappear { desk?.hostClosed(.window(id)) }
            .sheet(item: .constant(desk?.sheet(on: .window(id))), onDismiss: { desk?.openNext() }) { model in
                ImportSheet(model: model) { desk?.close() }
            }
            .sheet(isPresented: .constant(desk?.holds(key, id) == true)) {
                ImportHoldSheet(name: store?.manifest.title ?? url.lastPathComponent)
            }
    }

    private func begin(_ urls: [URL]) {
        guard let desk, !urls.isEmpty else { return }
        Task { await desk.begin(urls, into: store, on: .window(id), window: window, .using(openWindow)) }
    }
}

/// The same on the welcome window, which first puts its own sheets away.
struct ImportOnWelcomeModifier: ViewModifier {
    let desk: ImportDesk
    let clear: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: desk.host == .welcome, initial: true) { _, isHere in if isHere { clear() } }
            .onDisappear { desk.hostClosed(.welcome) }
            .sheet(item: .constant(desk.sheet(on: .welcome)), onDismiss: { desk.openNext() }) { model in
                ImportSheet(model: model) { desk.close() }
            }
    }
}

/// On the other windows of a project while pieces are added to it: a window
/// that opened a new piece before it was finished would find it half made.
private struct ImportHoldSheet: View {
    let name: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView().accessibilityHidden(true)
            Text("Importing into “\(name)”").font(.headline)
            Text("You can go on here when it is done.").foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(minWidth: 320)
        .interactiveDismissDisabled()
        .accessibilityElement(children: .combine)
    }
}
