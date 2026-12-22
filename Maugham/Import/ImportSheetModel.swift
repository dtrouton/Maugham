import Foundation
import MaughamCore
import Observation

/// What the import sheet does, with no view in it: reads the files, keeps the
/// plan, looks for copies, and lands it.
///
/// **One edit at a time.** An edit that may write a text again runs off the
/// main actor on a copy of the plan, in the order asked (`edit`). What is typed
/// meanwhile is put in the plan at once and done again on the copy that comes
/// back (`typed`), so neither undoes the other.
///
/// The model owns its tasks, not a view: closing a window while pieces are
/// being added loses none of them.
@MainActor @Observable
final class ImportSheetModel: Identifiable {

    typealias RowID = ImportPlan.Row.ID

    enum Phase: Equatable { case choosing, landing, done }

    struct Reading: Equatable {
        var done = 0
        /// Nil while folders and zips are still being gone through.
        var total: Int?
    }

    /// What a test puts its own in place of. The first three run off the main actor.
    struct Doors {
        var expand: @Sendable ([URL]) -> ImportSource.Expansion = { ImportSource.expand($0) }
        var read: @Sendable (ImportFile) throws -> ImportedFile = { try ImportedFile(reading: $0) }
        /// Awaited before an edit is made.
        var beforeEdit: @Sendable () async -> Void = {}
        /// Nil where the project can't be read.
        var pieces: @MainActor (ImportProject) async -> ImportPieces? = { _ in nil }
        var land: @MainActor (ImportPlan, URL, ImportLanding.Report?, @escaping @MainActor (ImportLanding.Progress) -> Void) async -> ImportLanding.Report
    }

    // MARK: - State

    private(set) var plan: ImportPlan
    private(set) var phase = Phase.choosing
    private(set) var reading: Reading?
    private(set) var found = ImportDuplicates()
    private(set) var isLookingForCopies = false
    /// Every open project, for the menus.
    private(set) var projects: [ImportProject]
    private(set) var pieces: [String: ImportPieces] = [:]
    private(set) var progress: ImportLanding.Progress?
    private(set) var isStopping = false
    private(set) var report: ImportLanding.Report?
    private(set) var summary: ImportSummary?
    /// Why the last press made nothing.
    private(set) var message: String?
    /// What the list and the headline show, worked out when something changes
    /// and never by a row (tripwire 4).
    private(set) var shown = ImportShown()
    /// Whether an edit is being made.
    var isEditing: Bool { pump != nil }

    var selection: Set<RowID> = []
    /// Where a new project goes.
    var folder: URL

    @ObservationIgnored let doors: Doors
    /// By `ImportProject.id`, while pieces are added to them.
    private(set) var landingIn: Set<String> = []
    /// Told after each landing: the project to open, or nil where nothing was
    /// made. A retry that makes no new project is not told.
    @ObservationIgnored var onFinished: @MainActor (URL?) -> Void = { _ in }

    @ObservationIgnored private var waiting: [Edit] = []
    @ObservationIgnored private var typed: [@Sendable (inout ImportPlan) -> Void] = []
    private var pump: Task<Void, Never>?
    @ObservationIgnored private var toRead: [(urls: [URL], project: ImportProject?)] = []
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var compareTask: Task<Void, Never>?
    @ObservationIgnored private var comparer = ImportComparer()
    @ObservationIgnored private var compared: [RowID: Compared]?
    @ObservationIgnored private(set) var landing: Task<Void, Never>?
    @ObservationIgnored private var problems = ImportShown.Problems()
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var refreshed = ContinuousClock.now
    @ObservationIgnored private var refreshCost = Duration.zero

    private struct Edit {
        let change: @Sendable (inout ImportPlan) -> RowID?
        let then: @MainActor (RowID?) -> Void
    }
    private struct Compared: Equatable { let text: Int, project: String? }

    init(into project: ImportProject? = nil, projects: [ImportProject] = [], folder: URL, doors: Doors) {
        plan = ImportPlan(into: project)
        self.projects = projects
        self.folder = folder
        self.doors = doors
    }

    /// The selected row, where it is one.
    var selected: ImportPlan.Row? { selection.count == 1 ? selection.first.flatMap(plan.row) : nil }

    /// One file, read, that is one text: shown without a list.
    var isOneText: Bool { reading == nil && plan.rows.count == 1 && plan.unread.isEmpty }

    /// One text in a project of its own: there is one name to give, not two.
    var nameIsTheTexts: Bool { isOneText && plan.makesAProject && plan.rows.first?.destination == .manuscript }

    // MARK: - Files

    /// Reads what was dropped or chosen, after what is being read already.
    /// `project` is where these go when the rest goes elsewhere.
    func read(_ urls: [URL], into project: ImportProject? = nil) {
        guard phase == .choosing, !isClosed, !urls.isEmpty else { return }
        toRead.append((urls, project))
        if reading == nil { reading = Reading() }
        guard readTask == nil else { return }
        readTask = Task { await readAll() }
    }

    private func readAll() async {
        while !toRead.isEmpty, !Task.isCancelled {
            let (urls, project) = toRead.removeFirst()
            let expanded = await Self.offMain { [doors] in doors.expand(urls) }
            guard !Task.isCancelled else { break }
            reading = Reading(done: reading?.done ?? 0, total: (reading?.total ?? 0) + expanded.files.count)
            if !expanded.passedOver.isEmpty {
                edit { plan in
                    for passed in expanded.passedOver { plan.add(passed) }
                    return nil
                }
            }
            for file in expanded.files {
                let result = await Self.offMain { [doors] in Result { try doors.read(file) } }
                guard !Task.isCancelled else { break }
                reading?.done += 1
                edit { plan in
                    switch result {
                    case .success(let read):
                        let first = plan.rows.count
                        plan.add(read)
                        if let project, project.id != plan.target?.id {
                            for row in plan.rows[first...] { plan.send(row.id, to: project) }
                        }
                    case .failure(let error): plan.add(refused: file, error as? ImportRefusal ?? .damaged)
                    }
                    return nil
                }
            }
        }
        guard !Task.isCancelled else { return }
        readTask = nil
        reading = nil
        isLookingForCopies = true
        refresh()
        lookForCopies()
    }

    /// Work off the main actor that stops when the caller is cancelled.
    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let task = Task.detached(priority: .userInitiated) { work() }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Stops the reading and the looking. A landing goes on.
    func close() {
        isClosed = true
        readTask?.cancel()
        compareTask?.cancel()
        waiting = []
        toRead = []
    }

    // MARK: - Edits

    private func edit(_ change: @escaping @Sendable (inout ImportPlan) -> RowID?, then: @escaping @MainActor (RowID?) -> Void = { _ in }) {
        guard phase == .choosing, !isClosed else { return }
        waiting.append(Edit(change: change, then: then))
        if pump == nil { pump = Task { await makeEdits() } }
    }

    private func makeEdits() async {
        while !waiting.isEmpty {
            let edit = waiting.removeFirst()
            typed = []
            let (made, row) = await Task.detached(priority: .userInitiated) { [plan, doors] in
                await doors.beforeEdit()
                var plan = plan
                let row = edit.change(&plan)
                return (plan, row)
            }.value
            var after = made
            for change in typed { change(&after) }
            typed = []
            plan = after
            selection = selection.filter { after.row($0) != nil }
            edit.then(row)
            if selection.isEmpty, let first = after.rows.first { selection = [first.id] }
            // The list is worked out whole, so for hundreds of files being read
            // it is not done for each of them. What follows the reading always is.
            if reading == nil || refreshed.duration(to: .now) > refreshCost * 10 { refresh() }
        }
        pump = nil
        lookForCopies()
    }

    /// For what writes no text, so it can be seen as it is typed.
    private func now(_ change: @escaping @Sendable (inout ImportPlan) -> Void) {
        guard phase == .choosing else { return }
        change(&plan)
        if pump != nil { typed.append(change) }
        refresh()
    }

    func rename(_ id: RowID, _ title: String) { now { $0.rename(id, title) } }
    /// The new project's, and its one text's where `nameIsTheTexts`.
    func setName(_ name: String) {
        let text = nameIsTheTexts ? plan.rows.first?.id : nil
        now { plan in
            plan.setName(name)
            if let text { plan.rename(text, name) }
        }
    }
    func setKeepsOriginals(_ keeps: Bool) { now { $0.keepsOriginals = keeps } }

    func setTarget(_ project: ImportProject?) { edit { $0.setTarget(project); return nil } }
    func setKind(_ kind: NewProjectChoice?) { edit { $0.setKind(kind); return nil } }
    func send(_ ids: [RowID], to project: ImportProject?) {
        edit { plan in
            for id in ids { plan.send(id, to: project) }
            return nil
        }
    }
    func setDestination(_ destination: ImportPlan.Destination, for ids: [RowID]) { edit { $0.setDestination(destination, for: ids); return nil } }
    func setForm(_ form: ImportPlan.Form, for ids: [RowID]) { edit { $0.setForm(form, for: ids); return nil } }
    func setWritesSceneBreaks(_ writes: Bool, for id: RowID) { edit { $0.setWritesSceneBreaks(writes, for: id); return nil } }

    /// The tick before a row's title.
    func setTaken(_ taken: Bool, for ids: [RowID]) { setDestination(taken ? .manuscript : .leaveOut, for: ids) }

    /// Keeps the newest of the rows under one heading and unticks those like it.
    func keepNewest(_ ids: [RowID]) {
        edit { [found] plan in
            guard let (keep, others) = found.keepNewest(of: ids, in: plan) else { return nil }
            if plan.row(keep)?.destination == .leaveOut { plan.setDestination(.manuscript, for: [keep]) }
            plan.setDestination(.leaveOut, for: others)
            return nil
        }
    }

    /// Whether `split` would do anything.
    func canSplit(_ id: RowID, at offset: Int) -> Bool {
        guard let row = plan.row(id), let start = row.written.sourceParagraph(at: offset), let first = row.written.starts.first else { return false }
        return start > first.paragraph
    }

    /// Starts a new row at a UTF-16 position of the row's text as it is shown.
    func split(_ id: RowID, at offset: Int) {
        guard let row = plan.row(id), let start = row.written.sourceParagraph(at: offset) else { return }
        let file = row.file
        edit { $0.split(file: file, before: start) } then: { [weak self] new in
            if let new { self?.selection = [new] }
        }
    }

    func joinWithAbove(_ id: RowID) {
        edit { plan in
            let above = plan.rows.firstIndex { $0.id == id }.flatMap { $0 > 0 ? plan.rows[$0 - 1].id : nil }
            guard plan.canJoinWithAbove(id) else { return nil }
            plan.joinWithAbove(id)
            return above
        } then: { [weak self] above in
            if let above { self?.selection = [above] }
        }
    }

    // MARK: - Copies

    private func lookForCopies() {
        // Called again when what stands in the way is done.
        guard phase == .choosing, !isClosed, reading == nil, pump == nil else { return }
        let key = Dictionary(uniqueKeysWithValues: plan.rows.map { ($0.id, Compared(text: $0.textVersion, project: ($0.project ?? plan.target)?.id)) })
        guard !key.isEmpty, key != compared else {
            if compareTask == nil { isLookingForCopies = false }
            return
        }
        compared = key
        compareTask?.cancel()
        isLookingForCopies = true
        compareTask = Task {
            var projects: [ImportProject] = []
            for case let project? in plan.rows.map({ $0.project ?? plan.target }) where !projects.contains(where: { $0.id == project.id }) {
                projects.append(project)
            }
            for project in projects where pieces[project.id] == nil {
                let read = await doors.pieces(project)
                guard !Task.isCancelled else { return }
                if let read { pieces[project.id] = read }
            }
            let looked = await Self.offMain { [comparer, plan, pieces] in
                var comparer = comparer
                return (comparer.compare(plan, pieces: pieces), comparer)
            }
            guard !Task.isCancelled, let found = looked.0 else { return }
            comparer = looked.1
            let told = await problems.reading(plan)
            guard !Task.isCancelled else { return }
            problems = told
            compareTask = nil
            edit { plan in
                plan.leaveOutByDefault(found.leftOut)
                var groups: [RowID: [RowID]] = [:]
                for row in plan.rows { if let group = found[row.id].group { groups[group, default: []].append(row.id) } }
                plan.gather(plan.rows.compactMap { groups[$0.id] })
                return nil
            } then: { _ in
                self.found = found
                self.isLookingForCopies = false
            }
        }
    }

    private func refresh() {
        let start = ContinuousClock.now
        shown = ImportShown(plan, found, problems, failures: failures)
        refreshed = .now
        refreshCost = start.duration(to: refreshed)
    }

    // MARK: - Import

    /// Why Import can't be pressed now; nil when it can.
    var whyNot: String? {
        if let reading {
            guard let total = reading.total else { return "Looking through what you chose…" }
            return "Reading \(min(reading.done + 1, total)) of \(total)…"
        }
        if isLookingForCopies { return "Looking for copies…" }
        return plan.blocker?.message
    }

    var canImport: Bool { phase == .choosing && !isClosed && !plan.rows.isEmpty && whyNot == nil }

    /// By row, why the last press did not make it.
    @ObservationIgnored private var failures: [RowID: String] = [:]

    func startImport() {
        guard canImport else { return }
        land(after: nil)
    }

    /// Only what the last import did not make.
    func tryAgain() {
        guard phase == .done, let report, report.leavesSomething else { return }
        land(after: report)
    }

    /// Stops when the piece being made is done.
    func stop() {
        guard phase == .landing, !isStopping else { return }
        isStopping = true
        landing?.cancel()
    }

    private func land(after earlier: ImportLanding.Report?) {
        // Before anything waits, so that a second press finds it.
        phase = .landing
        isStopping = false
        progress = nil
        message = nil
        failures = [:]
        landingIn = goingTo
        compareTask?.cancel()
        landing = Task {
            // An edit asked for before the press is part of what was pressed.
            await pump?.value
            // It may have sent a text elsewhere, or left nothing to import: then
            // the sheet is as before the press, and says why beside the button.
            landingIn = goingTo
            guard plan.blocker == nil else { return stay(nil) }
            let report = await doors.land(plan, folder, earlier) { self.progress = $0 }
            finish(report, after: earlier)
        }
    }

    /// The projects something goes into, but for a new one.
    private var goingTo: Set<String> {
        Set(plan.rows.filter { $0.destination != .leaveOut }.compactMap { ($0.project ?? plan.target)?.id })
    }

    private func finish(_ report: ImportLanding.Report, after earlier: ImportLanding.Report?) {
        for case (let id, .failed(let why)) in report.rows.map({ ($0.id, $0.outcome) }) { failures[id] = why }
        if report.rows.contains(where: \.isMade) {
            endLanding()
            self.report = report
            phase = .done
            // Why a row failed is told by the summary, not as a loss of a made one.
            refresh()
            summary = ImportSummary(report, plan, shown)
            let made = report.newProject.map { ProjectSessionRegistry.key(for: $0) } ?? plan.target?.id
                ?? report.rows.lazy.compactMap(\.project).first
            if earlier == nil || earlier?.newProject != report.newProject, let made { onFinished(URL(fileURLWithPath: made, isDirectory: true)) }
            return
        }
        let reasons = Set(failures.values)
        stay(report.refusal ?? (isStopping ? "You stopped the import before anything was made."
            : reasons.count == 1 ? reasons.first : "Nothing was imported. Each text in the list says why."))
    }

    private func endLanding() {
        landing = nil
        landingIn = []
        progress = nil
    }

    /// Nothing was made: the sheet stays, with everything the writer set.
    private func stay(_ why: String?) {
        endLanding()
        phase = .choosing
        message = why
        isStopping = false
        refresh()
        compared = nil
        lookForCopies()
        onFinished(nil)
    }

    // MARK: - While landing

    /// What is being done now, in words.
    var doing: String {
        guard let progress else { return "Getting ready…" }
        guard let title = progress.title else { return "Keeping the original files…" }
        let going = plan.rows.filter { $0.destination != .leaveOut && $0.title == title }
        return ImportWords.writing(title, notes: going.map { $0.written.comments.count + $0.written.changes.count }.max() ?? 0)
    }
}
