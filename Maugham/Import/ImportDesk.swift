import AppKit
import MaughamCore
import Observation
import UniformTypeIdentifiers

/// The one import sheet the app has at a time, and the window it is on.
///
/// Every door asks here: File ▸ Import…, the welcome window and a drop on the
/// binder. While a sheet is open another press brings it forward. The desk, and
/// no view, holds the model, so pieces being added are finished whatever
/// becomes of the window.
@MainActor @Observable
final class ImportDesk {

    enum Host: Equatable {
        case welcome
        case window(UUID)
        /// The first window that opens on this project, by `ProjectSessionRegistry.key(for:)`.
        case project(String)
    }

    private(set) var model: ImportSheetModel?
    private(set) var host: Host?

    @ObservationIgnored private let sessions: ProjectSessionRegistry
    @ObservationIgnored private let record: (URL) -> Void
    /// The open panel; a test's answers without one.
    @ObservationIgnored let choose: @MainActor () -> [URL]
    @ObservationIgnored private let doors: ImportSheetModel.Doors

    /// Of the window the sheet is on, where it is a project's.
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var hostProject: String?
    @ObservationIgnored private var openProject: @MainActor (URL) -> Void = { _ in }
    @ObservationIgnored private var openWelcome: @MainActor () -> Void = {}
    /// Files on their way to a sheet.
    private struct Drop {
        let urls: [URL]
        let store: ProjectStore?
        let host: Host
        weak var window: NSWindow?
        let opening: Opening
    }
    /// Between a press and its sheet, what else was dropped.
    @ObservationIgnored private var isBeginning = false
    @ObservationIgnored private var late: [Drop] = []
    /// Dropped while the sheet was adding pieces or saying what it had made: for
    /// a sheet of their own when that one is put away.
    @ObservationIgnored private var next: [Drop] = []
    /// Windows that closed, so no sheet goes up on one.
    @ObservationIgnored private var gone: Set<UUID> = []

    init(sessions: ProjectSessionRegistry, record: @escaping (URL) -> Void,
         choose: @escaping @MainActor () -> [URL] = { ImportPanelConfiguration.forImport.run() },
         doors: ImportSheetModel.Doors? = nil) {
        self.sessions = sessions
        self.record = record
        self.choose = choose
        self.doors = doors ?? ImportSheetModel.Doors(
            pieces: { project in
                guard let store = sessions.projectsInWindows.first(where: { ProjectSessionRegistry.key(for: $0.url) == project.id }) else { return nil }
                return await ImportPieces.read(store)
            },
            land: { plan, folder, earlier, progress in
                await ImportLanding.land(plan, newProjectIn: folder, sessions: sessions, after: earlier, progress: progress)
            })
    }

    /// How a window opens things, kept while the sheet is on it.
    struct Opening {
        var project: @MainActor (URL) -> Void
        var welcome: @MainActor () -> Void
    }

    // MARK: - The doors

    /// File ▸ Import…. The key project window answers the event it posts; with
    /// none in front, the welcome window has the sheet.
    func pressed(projectInFront: Bool, _ opening: Opening) {
        if bringForward() { return }
        if projectInFront {
            MaughamEvent.post(.maughamImport, to: .keyWindow)
        } else {
            chooseOnWelcome(opening)
        }
    }

    /// The welcome window's own button.
    func chooseOnWelcome(_ opening: Opening) {
        if bringForward() { return }
        let urls = choose()
        guard !urls.isEmpty else { return }
        Task {
            await begin(urls, into: nil, on: .welcome, window: nil, opening)
            opening.welcome()
        }
    }

    /// Opens the sheet on `urls`. With one open already they are added to it,
    /// bound for `store`'s project, and it comes forward.
    func begin(_ urls: [URL], into store: ProjectStore?, on host: Host, window: NSWindow?, _ opening: Opening) async {
        guard !urls.isEmpty else { return }
        await begin(Drop(urls: urls, store: store, host: host, window: window, opening: opening))
    }

    private func begin(_ drop: Drop) async {
        if isBeginning { late.append(drop); return }
        if bringForward() { return await join(drop) }
        isBeginning = true
        let store = drop.store, opening = drop.opening
        var projects: [ImportProject] = []
        for store in sessions.projectsInWindows { if let project = await Self.project(store) { projects.append(project) } }
        let target = await Self.project(store)
        if let target, !projects.contains(where: { $0.id == target.id }) { projects.insert(target, at: 0) }

        let folder = NewProjectSheet.defaultParentURL() ?? FileManager.default.homeDirectoryForCurrentUser
        let model = ImportSheetModel(into: target, projects: projects, folder: folder, doors: doors)
        model.onFinished = { [weak self] in self?.finished(making: $0) }
        openProject = opening.project
        openWelcome = opening.welcome
        window = drop.window
        hostProject = target?.id
        self.model = model
        host = drop.host
        model.read(drop.urls)
        isBeginning = false
        if case .window(let id) = drop.host, gone.contains(id) { moveToWelcome() }
        let waiting = late
        late = []
        for each in waiting { await join(each) }
    }

    /// Adds files to the open sheet, or keeps them until it is put away.
    private func join(_ drop: Drop) async {
        let project = await Self.project(drop.store)
        // Asked after the wait: the sheet may have closed, or Import been pressed.
        guard let model else { return await begin(drop) }
        if model.phase == .choosing { model.read(drop.urls, into: project) } else { next.append(drop) }
    }

    /// The sheet for what was dropped meanwhile, once the last one is off the
    /// screen: a window drops a second sheet put up before that.
    func openNext() {
        guard model == nil, !isBeginning, !next.isEmpty, !sessions.isQuitting() else { return }
        let drops = next
        next = []
        Task { for drop in drops { await begin(drop) } }
    }

    static func project(_ store: ProjectStore?) async -> ImportProject? {
        guard let store else { return nil }
        let mayStart = await StartAPieceDoor.mayStart(store: store)
        return ImportProject(
            id: ProjectSessionRegistry.key(for: store.url), name: store.manifest.title, type: store.manifest.type,
            titles: ProjectStore.collectDocuments(in: store.manifest.structure).map(\.title),
            refusal: mayStart ? nil : StartAPieceDoor.refusal)
    }

    /// Whether there is a sheet, now in front.
    @discardableResult
    func bringForward() -> Bool {
        guard let model else { return false }
        guard let host else {
            // Its window went while it was adding pieces, which goes on.
            moveToWelcome()
            return true
        }
        switch host {
        case .welcome: openWelcome()
        case .project(let key): openProject(URL(fileURLWithPath: key, isDirectory: true))
        case .window:
            guard MaughamEvent.isLive(window) else {
                // Its window went without saying so.
                if model.phase == .landing { moveToWelcome(); return true }
                close()
                guard !next.isEmpty else { return false }
                openNext()
                return true
            }
            if window?.isMiniaturized == true { window?.deminiaturize(nil) }
            window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    // MARK: - The windows

    /// The sheet a window shows, which one window at most does.
    func sheet(on host: Host) -> ImportSheetModel? { self.host == host ? model : nil }

    /// A window on the project the sheet waits for takes it. The first to ask.
    func claim(for key: String, as id: UUID, window: NSWindow?, _ opening: Opening) {
        gone.remove(id)
        guard host == .project(key) else { return }
        host = .window(id)
        hostProject = key
        self.window = window
        openProject = opening.project
        openWelcome = opening.welcome
    }

    /// Learnt after the sheet was opened.
    func setWindow(_ window: NSWindow?, of id: UUID) { if host == .window(id), let window { self.window = window } }

    /// Whether pieces are being added to a project by a sheet that is not on
    /// this window, which then waits (`ImportSheetModifier`).
    func holds(_ key: String, _ id: UUID) -> Bool {
        guard let model, model.phase == .landing, host != .window(id) else { return false }
        return model.landingIn.contains(key)
    }

    func hostClosed(_ host: Host) {
        if case .window(let id) = host { gone.insert(id) }
        guard self.host == host, let model else { return }
        // Pieces being added are finished, and told of where they went.
        if model.phase == .landing { self.host = nil } else {
            close()
            openNext()
        }
    }

    func close() {
        guard model?.phase != .landing else { return }
        model?.close()
        model = nil
        host = nil
        window = nil
        hostProject = nil
    }

    private func moveToWelcome() {
        host = .welcome
        openWelcome()
    }

    /// The project opens, with the summary on it.
    private func finished(making url: URL?) {
        if let url { record(url) }
        // No window opens on the way out: the next open tells what is missing.
        guard !sessions.isQuitting() else { return }
        guard let url else {
            if host == nil { moveToWelcome() }
            return
        }
        let key = ProjectSessionRegistry.key(for: url)
        if case .window = host, hostProject == key, MaughamEvent.isLive(window) { return }
        host = .project(key)
        openProject(url)
    }

    // MARK: - Quit

    /// What quit waits for: what is typed in every open project, saved first,
    /// for quit waits only so long; then the piece being added, and `closers`.
    /// The rest is not begun, as `ImportLanding` asks between two pieces.
    func quitClosers(_ closers: @escaping @MainActor () -> [QuitCoordinator.Closer]) -> [QuitCoordinator.Closer] {
        guard let landing = model?.landing else { return closers() }
        return [{ [sessions] in
            await sessions.flushForQuit()
            await landing.value
            let closing = closers().map { close in Task { @MainActor in await close() } }
            for each in closing { await each.value }
        }]
    }
}

/// The open panel's configuration, as a value a test can read.
struct ImportPanelConfiguration: Equatable {
    let canChooseFiles: Bool
    let canChooseDirectories: Bool
    let allowsMultipleSelection: Bool
    /// None: every file can be chosen, so that one Maugham can't read is told
    /// of and not just grey.
    let allowedContentTypes: [UTType]
    let prompt: String
    let message: String

    static let forImport = ImportPanelConfiguration(
        canChooseFiles: true, canChooseDirectories: true, allowsMultipleSelection: true, allowedContentTypes: [],
        prompt: "Choose", message: "Choose documents, folders or zips. You see what is in them before anything is added.")

    func apply(to panel: NSOpenPanel) {
        panel.canChooseFiles = canChooseFiles
        panel.canChooseDirectories = canChooseDirectories
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.allowedContentTypes = allowedContentTypes
        panel.prompt = prompt
        panel.message = message
    }

    @MainActor
    func run() -> [URL] {
        let panel = NSOpenPanel()
        apply(to: panel)
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// Which files dropped on the manuscript are texts to import; the rest are
/// attached to the row as they always were.
enum ImportDrop {
    /// By name, but for a folder, which counts unless it is an app's own.
    static func isDocument(_ url: URL) -> Bool {
        let ext = ImportSource.pathExtension(url.lastPathComponent)
        if ImportSource.isDocumentExtension(ext) || ext == "gdoc" { return true }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return false }
        return isFolder.boolValue ? !ImportSource.isPackage(url.lastPathComponent) : ext.isEmpty
    }

    /// A folder with no document in it, such as one of pictures, is not one.
    static func split(_ urls: [URL]) async -> (documents: [URL], others: [URL]) {
        await Task.detached {
            var out: (documents: [URL], others: [URL]) = ([], [])
            for url in urls {
                if isDocument(url), !isFolderWithoutDocuments(url) { out.documents.append(url) } else { out.others.append(url) }
            }
            return out
        }.value
    }

    private static func isFolderWithoutDocuments(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants])
        else { return false }
        var seen = 0
        for case let file as URL in inside {
            let name = file.lastPathComponent, ext = ImportSource.pathExtension(name)
            let isFolder = (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            // As the sheet has it: a title may open with dots.
            if isFolder ? ImportSource.isHiddenFolder(name) : ImportSource.isClutter(name) { inside.skipDescendants(); continue }
            seen += 1
            // Too many to go through here: the sheet does.
            if seen > 5_000 { return false }
            if ImportSource.isDocumentExtension(ext) || ext == "gdoc" { return false }
            if ext.isEmpty, !isFolder { return false }
        }
        return true
    }

    static func hasDocuments(on pasteboard: NSPasteboard) -> Bool {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.contains(where: isDocument)
    }
}
