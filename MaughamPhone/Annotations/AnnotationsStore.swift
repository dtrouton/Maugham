import Foundation
import MaughamCore

/// Owns the Annotations tab's load + the grouped project→chapter tree, so the
/// three drill-down levels (root/chapters/notes) share one source of truth and a
/// resolve deep in the stack recomputes every level's counts on reload. Mirrors
/// `ProjectsBrowser`'s shape: plain `@Observable`, injected deps, `@MainActor`
/// (the UI observes on main). Heavy work stays off the render path — `reload` is
/// invoked from `.task`, the unlock button, pull-to-refresh, and the resolve
/// tick only (tripwire 4).
@MainActor
@Observable
final class AnnotationsStore {
    private let projectsBrowser: ProjectsBrowser
    private let downloads: DownloadCoordinator
    private let recents: RecentsTracker

    /// Every project with ≥1 note (open or resolved), each broken down by
    /// chapter. The view filters to Open/All via `AnnotationLoading.visibleProjects`.
    private(set) var projects: [ProjectAnnotations] = []
    private(set) var banner: AnnotationsBanner.Banner = .none
    private(set) var isLoading = false
    private(set) var didLoad = false
    /// **This load's posture cache** (P3c plan 2, Task 6) — what each piece's
    /// detail may offer. Replaced on every reload, so a permit changed on the
    /// Mac shows on the next pull (the phone has no file presenter, iOS
    /// tripwire 5).
    private(set) var postures = PhonePosture.forANewLoad()

    /// **One figure book per project, reused by every figure-suggestion
    /// detail** (final review M7): its `FigureCache` hits on unchanged files,
    /// and the reading it answers is kept until the next `reload` — so a tap
    /// on a suggestion does not download and fold the whole book again.
    private let makeFigureBook: @MainActor (DownloadCoordinator) -> PhoneFigureBook
    private var figureBooks: [URL: PhoneFigureBook] = [:]
    private var figureReadings: [URL: PhoneFigureBook.SuggestionReading] = [:]

    init(projectsBrowser: ProjectsBrowser, downloads: DownloadCoordinator, recents: RecentsTracker,
         makeFigureBook: @escaping @MainActor (DownloadCoordinator) -> PhoneFigureBook = {
             PhoneFigureBook(downloads: $0)
         }) {
        self.projectsBrowser = projectsBrowser
        self.downloads = downloads
        self.recents = recents
        self.makeFigureBook = makeFigureBook
    }

    /// Drop every posture this load asked, and every table behind them, so
    /// the next ask resolves the register afresh — when the app returns to
    /// the front (C5: the permit changes on the Mac, and the phone has no file
    /// presenter). The SAME cache is refreshed rather than replaced, so a
    /// detail view already holding it sees the refresh too.
    func forgetPostures() {
        postures.refresh()
    }

    /// **What a figure suggestion in `projectURL` is read under** (report plan
    /// 9c-1 Task 7): the book's formula names and locale, through the figure
    /// cards' own reader (`PhoneFigureBook`, downloads first), so the detail
    /// reads `=other!A1` as the Mac does. Nil for a project not browsed.
    /// Read once per load: the project's one book answers it, and the
    /// answer stands until the next `reload` (a pull, a resolve's tick).
    func figureReading(projectURL: URL) async -> PhoneFigureBook.SuggestionReading? {
        if let kept = figureReadings[projectURL] { return kept }
        guard let project = projectsBrowser.projects.first(where: { $0.url == projectURL }) else { return nil }
        let book = figureBooks[projectURL] ?? makeFigureBook(downloads)
        figureBooks[projectURL] = book
        let reading = await book.suggestionReading(projectURL: projectURL, opened: project.manifest)
        figureReadings[projectURL] = reading
        return reading
    }

    func loadIfNeeded() async {
        guard !didLoad, !isLoading else { return }
        await reload()
    }

    /// Walk every project, load its annotations (all statuses), group by chapter,
    /// then recompute the recents' download banner.
    func reload() async {
        isLoading = true
        defer { isLoading = false; didLoad = true }
        // A reload is a new load: new stores, nothing remembered.
        postures = PhonePosture.forANewLoad()
        figureReadings = [:]

        var results: [ProjectAnnotations] = []
        for project in projectsBrowser.projects {
            let (anns, notes) = await loaded(for: project)
            guard !anns.isEmpty || !notes.isEmpty else { continue }
            let chapters = AnnotationLoading.groupByChapter(
                anns, notes: notes, structure: project.manifest.structure, research: project.manifest.research,
                figures: project.manifest.figures ?? [])
            results.append(ProjectAnnotations(
                id: project.id,
                projectName: project.manifest.title,
                projectURL: project.url,
                chapters: chapters))
        }
        projects = results
        await refreshBanner()
    }

    /// All annotations (open + resolved) for one project: enumerate `.maugham/ops/`,
    /// resolve distinct doc ids, fault each doc's op-log files in (best-effort —
    /// an evicted iCloud file reads as empty with NO error), load + derive.
    /// Maugham's own notes ride the same read: one judged load and one derived
    /// state per document feed both lists (`AnnotationLoading.read`).
    private func loaded(
        for project: BrowsedProject
    ) async -> ([LoadedAnnotation], [LoadedMaughamNote]) {
        let opsDir = project.url.appendingPathComponent(".maugham/ops", isDirectory: true)
        let filenames = (try? FileManager.default.contentsOfDirectory(atPath: opsDir.path)) ?? []
        let docIds = AnnotationLoading.docIds(inOpsDirectoryFilenames: filenames)
        guard !docIds.isEmpty else { return ([], []) }

        let store = OpLogStore(projectURL: project.url)
        var all: [LoadedAnnotation] = []
        var allNotes: [LoadedMaughamNote] = []
        for docId in docIds {
            for url in OpLogStore.opLogFileURLs(forDocId: docId, in: project.url) {
                try? await downloads.ensureDownloaded(url)
            }
            // Judged as the Mac judges it (P3c plan 2, Task 5): whose note an
            // amendment is about is decided by the same Core rule, off the
            // same load, so a note a Mac shows is the note this list shows.
            guard let judged = try? await AnnotationLoading.loadJudged(
                docId: docId, from: store) else { continue }
            let read = AnnotationLoading.read(judged, docId: docId)
            all.append(contentsOf: read.annotations
                .map { LoadedAnnotation(annotation: $0, docId: docId) })
            let title = AnnotationLoading.chapterTitle(
                forDocId: docId, structure: project.manifest.structure,
                research: project.manifest.research, figures: project.manifest.figures ?? [])
            allNotes.append(contentsOf: read.notes.map {
                LoadedMaughamNote(note: $0, docId: docId, chapterTitle: title) })
        }
        return (all, allNotes)
    }

    // MARK: - Banner (moved verbatim from AnnotationsListView)

    private func refreshBanner() async {
        let recentIds = recents.recents
        let recentProjects = projectsBrowser.projects.filter { recentIds.contains($0.id) }
        var states: [DownloadStateLite] = []
        for project in recentProjects {
            states.append(await projectDownloadState(project))
        }
        banner = AnnotationsBanner.banner(forRecentStates: states)
    }

    private func projectDownloadState(_ project: BrowsedProject) async -> DownloadStateLite {
        let opsDir = project.url.appendingPathComponent(".maugham/ops", isDirectory: true)
        let filenames = (try? FileManager.default.contentsOfDirectory(atPath: opsDir.path)) ?? []
        let docIds = AnnotationLoading.docIds(inOpsDirectoryFilenames: filenames)

        var urls: [URL] = []
        for docId in docIds {
            urls.append(contentsOf: OpLogStore.opLogFileURLs(forDocId: docId, in: project.url))
        }
        guard !urls.isEmpty else { return .downloaded }

        var lites: [DownloadStateLite] = []
        for url in urls {
            for await state in await downloads.observe(url) {
                lites.append(Self.lite(state))
                break
            }
        }
        if lites.contains(.downloading) { return .downloading }
        if lites.allSatisfy({ $0 == .failed }) && !lites.isEmpty { return .failed }
        if lites.contains(.notDownloaded) { return .notDownloaded }
        return .downloaded
    }

    private static func lite(_ state: DownloadCoordinator.DownloadState) -> DownloadStateLite {
        switch state {
        case .notDownloaded: return .notDownloaded
        case .downloading: return .downloading
        case .downloaded: return .downloaded
        case .failed: return .failed
        }
    }
}
