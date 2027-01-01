import AppKit
import ImageIO
import MaughamCore
import os

/// Makes the pieces and notes a plan asks for: the only part of an import that
/// writes to disk. The sheet and the tests both call `land`.
///
/// **What fails costs as little as it can.** Every project is asked before
/// anything is written anywhere, and one that refuses stops the whole import. A
/// new project comes first and is made whole or not at all: it can go to the
/// Trash in one piece, and the rows for other projects do not depend on it. In
/// an open project each piece stands alone, so a failed one is taken back and
/// the rest go on.
@MainActor
enum ImportLanding {

    struct Report: Equatable {
        enum Outcome: Equatable {
            /// The piece's or the note's id. Its text is in the project's history.
            case made(id: String)
            case leftOut
            case failed(String)
            /// Not come to: the import was refused or cancelled first.
            case notMade
        }

        struct Row: Equatable, Identifiable {
            let id: ImportPlan.Row.ID
            /// As it was made, where the project had that title already.
            var title: String
            var outcome: Outcome
            /// The project it was made in, or is still in, as `ImportProject.id`.
            var project: String?
            /// What of it could not be brought, in sentences.
            var problems: [String] = []
            /// It failed and could not be taken back, so making it again would
            /// make a second. The outcome says what is there.
            var isStillThere = false

            var isMade: Bool { if case .made = outcome { true } else { false } }
        }

        /// What became of the files themselves, in one project.
        struct Originals: Equatable {
            /// The research group they are in.
            var group: String?
            /// The research item each is, by its place in `ImportPlan.files`.
            var filed: [Int: String] = [:]
            /// The files that are not in it, or not linked to their pieces.
            var unkept: [Int] = []
            /// Why the first is not. The rest were not tried: what stops one
            /// (a full disk, a locked project file) stops them all.
            var why: String?

            var problems: [String] {
                guard let why else { return [] }
                let others = unkept.count - 1
                return [others < 1 ? why : why + (others == 1 ? " Nor was that of 1 other file." : " Nor were those of \(others) other files.")]
            }
        }

        /// The plan's, in its order.
        var rows: [Row] = []
        /// Why nothing was written at all, or why the rest was not.
        var refusal: String?
        /// The project that was made, which stands also when the import was
        /// cancelled after its first piece.
        var newProject: URL?
        /// By `ImportProject.id`.
        var originals: [String: Originals] = [:]

        /// Whether calling `land` again with this has anything to do.
        var leavesSomething: Bool {
            originals.values.contains { !$0.problems.isEmpty } || rows.contains { row in
                switch row.outcome {
                case .failed: return !row.isStillThere
                case .notMade: return true
                case .made, .leftOut: return false
                }
            }
        }
    }

    struct Progress: Equatable {
        /// Rows gone through, of `total`.
        let done: Int
        let total: Int
        /// The one being made; nil at the end.
        let title: String?
    }

    /// What a test puts its own in place of.
    struct Doors {
        var admits: @MainActor (ProjectStore) async -> Bool = { await StartAPieceDoor.mayStart(store: $0) }
        var trash: @MainActor (URL) async throws -> Void = { _ = try await NSWorkspace.shared.recycle([$0]) }
        /// The name the writer signs notes with.
        var ownName: @MainActor () -> String = { UserPreferences().collaboratorDisplayName }
    }

    /// Lands `plan`. A new project is made in `folder`.
    ///
    /// `earlier` is what the last call answered, for a retry: what it made is
    /// not made again, nor what it could not take back; a project it left
    /// standing is gone on with, and the originals go into the group they were in.
    ///
    /// Cancelling stops between two rows, never inside one. Maugham quitting
    /// also leaves out what is still to be added to a piece whose words are in.
    /// A refusal is only in the report: the caller shows it.
    static func land(
        _ plan: ImportPlan, newProjectIn folder: URL, sessions: ProjectSessionRegistry, after earlier: Report? = nil,
        doors: Doors = Doors(), now: Date = Date(), progress: @escaping @MainActor (Progress) -> Void = { _ in }
    ) async -> Report {
        let isCancelled = OSAllocatedUnfairLock(initialState: false)
        let landing = Landing(plan: plan, folder: folder, sessions: sessions, earlier: earlier, doors: doors, now: now,
                              progress: progress, isCancelled: { isCancelled.withLock { $0 } || sessions.isQuitting() })
        // Its own task: a store's save that met a cancelled one would stop short.
        let work = Task { await landing.run() }
        return await withTaskCancellationHandler { await work.value } onCancel: { isCancelled.withLock { $0 = true } }
    }

    /// Adds `notes` to the document they were written with, and answers what
    /// could not be, in sentences. One that is refused costs no other, and no
    /// text changes. Told to the project's windows once, at the end. `stops` is
    /// asked before each.
    static func add(_ notes: ImportNotes, of written: WrittenText, to document: Document, names: ImportNames,
                    stops: @MainActor () -> Bool = { false }) async -> [String] {
        let ids = document.sequence
        /// Whether each paragraph asked about is in the document as it was written.
        var known: [Int: Bool] = [:]
        func isThere(_ n: Int) -> Bool {
            if let answer = known[n] { return answer }
            let answer = ids.count == written.paragraphs.count && document.paragraph(id: ids[n]) == written.paragraphs[n]
            known[n] = answer
            return answer
        }
        var problems: [String] = []
        var unplaced = 0, refused = 0, added = 0
        for note in notes.notes {
            await Task.yield()
            if stops() { break }
            let author = AnnotationAuthor(sourceKind: .human, displayName: names.name(for: note.author))
            do {
                if let n = note.paragraph, isThere(n) {
                    _ = try await document.addAnnotation(
                        kind: note.replacement == nil ? .comment : .suggestedChange, paragraphId: ids[n], body: note.body,
                        suggestedText: note.replacement, span: note.span, author: author, announcing: false)
                } else {
                    if note.replacement != nil { unplaced += 1 }
                    _ = try await document.addAnnotation(
                        kind: .craftNote, paragraphId: nil, body: note.unplacedBody(in: written), author: author, announcing: false)
                }
                added += 1
            } catch {
                refused += 1
                if refused <= 5 {
                    let what = "\(note.isChange ? "A change" : "A comment") by \(author.displayName) could not be added"
                    problems.append("\(what): “\(ImportNotes.opening(note.replacement ?? note.body, 200))”")
                }
            }
        }
        if refused > 5 { problems.append("\(refused - 5) more comments and changes could not be added. The file has them.") }
        if unplaced > 0 { problems.append(ImportNotes.unplaced(unplaced)) }
        if added > 0 { document.announceAnnotationsChanged() }
        return problems
    }

    /// A name typed for a project, as the name of its folder: the one name here
    /// that is not minted. Empty when nothing of it can be used.
    nonisolated static func folderName(_ name: String) -> String {
        var name = String(name.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 })
        name.unicodeScalars.removeAll { $0.properties.generalCategory == .control }
        name = name.trimmingCharacters(in: .whitespaces)
        while name.first == "." || name.first?.isWhitespace == true { name.removeFirst() }
        while name.utf8.count > 200 { name.removeLast() }
        return name.trimmingCharacters(in: .whitespaces)
    }
}

/// One import on its way in.
@MainActor
private final class Landing {
    typealias Report = ImportLanding.Report
    typealias Row = ImportPlan.Row

    let plan: ImportPlan
    let folder: URL
    let sessions: ProjectSessionRegistry
    let doors: ImportLanding.Doors
    let now: Date
    let progress: @MainActor (ImportLanding.Progress) -> Void
    let isCancelled: @MainActor () -> Bool
    private var report: Report
    private var going: [Row] = []
    private var gone = 0
    private var told: ImportLanding.Progress?
    /// Holds the piece a new project is made with, until it has landed.
    private let firstPieceHold = UUID()
    /// By `ImportProject.id`, asked once each.
    private var names: [String: ImportNames] = [:]
    /// Projects, as `ImportProject.id`, where an original could not be kept.
    private var keepsNoMore: Set<String> = []
    private let began = Date()
    /// Maugham is quitting, and something was left out of the piece being made or
    /// its original was.
    private var isCutOff = false
    /// What is still to be done in each project, by `ImportProject.id`: on disk
    /// from before its first row until its last.
    private var records: [String: (record: ImportRecord, rows: Set<Row.ID>)] = [:]

    init(plan: ImportPlan, folder: URL, sessions: ProjectSessionRegistry, earlier: Report?, doors: ImportLanding.Doors, now: Date,
         progress: @escaping @MainActor (ImportLanding.Progress) -> Void, isCancelled: @escaping @MainActor () -> Bool) {
        self.plan = plan
        self.folder = folder
        self.sessions = sessions
        self.doors = doors
        self.now = now
        self.progress = progress
        self.isCancelled = isCancelled
        report = Report()
        report.newProject = earlier?.newProject
        report.originals = earlier?.originals ?? [:]
        report.rows = plan.rows.map { row in
            // What is still there counts where the row would make it again: the
            // sheet may have sent it elsewhere since.
            let place = (row.project ?? plan.target)?.id ?? earlier?.newProject.map { ProjectSessionRegistry.key(for: $0) }
            if let said = earlier?.rows.first(where: { $0.id == row.id }),
               said.isMade || (said.isStillThere && row.destination == .manuscript && said.project == place) { return said }
            return Report.Row(id: row.id, title: row.title, outcome: row.destination == .leaveOut ? .leftOut : .notMade)
        }
        let waiting = Set(report.rows.filter { $0.outcome == .notMade }.map(\.id))
        going = plan.rows.filter { waiting.contains($0.id) }
    }

    /// The project a row goes into, as `ImportProject.id`; nil for one to be made.
    private func project(of row: Row) -> String? {
        (row.project ?? plan.target)?.id ?? report.newProject.map { ProjectSessionRegistry.key(for: $0) }
    }

    // MARK: - The whole

    func run() async -> Report {
        let unkept = report.originals.filter { !$0.value.problems.isEmpty }.keys.sorted()
        if going.isEmpty, unkept.isEmpty { return report }
        if let blocker = plan.blocker { return refused(blocker.message) }
        let forNew = going.filter { project(of: $0) == nil }
        if !forNew.isEmpty, ImportLanding.folderName(plan.name).isEmpty { return refused(ImportPlan.Blocker.needsAName.message) }
        // Before anything is written: beside pieces that landed, it could never be made.
        let place = folder.appendingPathComponent(ImportLanding.folderName(plan.name), isDirectory: true) // local-path: `folderName`, as the factory makes it
        if !forNew.isEmpty, FileManager.default.fileExists(atPath: place.path) {
            return refused("There is a folder called “\(place.lastPathComponent)” in “\(folder.lastPathComponent)” already. "
                + "Give the new project another name, or choose another place for it.")
        }

        var projects: [String] = []
        for case let id? in going.map({ project(of: $0) }) + unkept where !projects.contains(id) { projects.append(id) }
        var leases: [(project: String, lease: ProjectSessionRegistry.Lease)] = []
        var refusal: String?
        for id in projects where refusal == nil {
            do {
                let lease = try await borrow(URL(fileURLWithPath: id, isDirectory: true))
                leases.append((id, lease))
                begin(going.filter { project(of: $0) == id }, in: lease.session.url)
                refusal = await self.refusal(of: lease.session, for: going.filter { project(of: $0) == id })
            } catch ProjectSessionRegistry.AcquireError.quitting {
                refusal = "Nothing was imported, because Maugham is quitting."
            } catch {
                refusal = "“\(URL(fileURLWithPath: id).lastPathComponent)” could not be opened. \(Self.reason(error))"
            }
        }
        if let refusal {
            for each in leases {
                end(in: each.lease.session.url)
                await sessions.release(each.lease)
            }
            return refused(refusal)
        }

        if !forNew.isEmpty, !isCancelled() { await makeProject(for: forNew) }
        for (id, lease) in leases {
            await tryOriginalsAgain(in: lease.session)
            for row in going where project(of: row) == id && !isCancelled() {
                // Asked again: what this Mac may write can change on another meanwhile.
                if row.destination == .manuscript, await !doors.admits(lease.session.projectStore) {
                    stopped(lease.session.projectStore, before: row)
                    break
                }
                _ = await land(row, in: lease.session, as: nil)
            }
            tellWhatHasGone(from: lease.session)
            end(in: lease.session.url)
            await sessions.release(lease)
        }
        tell(nil)
        return report
    }

    private func tell(_ title: String?) {
        let step = ImportLanding.Progress(done: gone, total: going.count, title: title)
        if step != told { progress(step) }
        told = step
    }

    private func refused(_ reason: String) -> Report {
        report.refusal = reason
        return report
    }

    /// `row` and the rest for `store`'s project are left as not made; what landed
    /// there stays, and the summary counts it.
    private func stopped(_ store: ProjectStore, before row: Row) {
        let hasSome = report.rows.contains { $0.isMade && $0.project == ProjectSessionRegistry.key(for: store.url) }
        let said = "\(hasSome ? "The rest was not" : "Nothing was") imported into “\(store.manifest.title)”. \(StartAPieceDoor.refusal)"
        report.refusal = [report.refusal, said].compactMap { $0 }.joined(separator: " ")
    }

    private func borrow(_ url: URL) async throws -> ProjectSessionRegistry.Lease {
        try await sessions.acquire(url, as: .reader) { try await ProjectSession.open(url: url) }
    }

    /// The session of a project just made. Another window may have it as soon as
    /// it is open, so the first piece is held before it is handed out (#175 I3).
    private func borrowNew(_ url: URL) async throws -> ProjectSessionRegistry.Lease {
        let lease = try await sessions.acquire(url, as: .reader) { [firstPieceHold] in
            let session = try await ProjectSession.open(url: url)
            Self.holdFirstPiece(of: session, by: firstPieceHold)
            return session
        }
        // Another window may have opened it first.
        Self.holdFirstPiece(of: lease.session, by: firstPieceHold)
        return lease
    }

    private static func holdFirstPiece(of session: ProjectSession, by hold: UUID) {
        guard let path = firstPiece(of: session)?.path else { return }
        session.documentStore.withdrawForLanding(path: path, by: hold)
    }

    private static func firstPiece(of session: ProjectSession) -> StructureItem? {
        ProjectStore.collectDocuments(in: session.projectStore.manifest.structure).first
    }

    /// Why `rows` may not go into an open project; asked before anything is written.
    private func refusal(of session: ProjectSession, for rows: [Row]) async -> String? {
        let store = session.projectStore
        if rows.contains(where: { $0.destination == .manuscript }), await !doors.admits(store) {
            return "Nothing was imported into “\(store.manifest.title)”. \(StartAPieceDoor.refusal)"
        }
        if rows.contains(where: { $0.destination == .research }),
           let refusal = await session.documentStore.settledResearchTextRefusal(forANewNoteIn: ResearchScope.shared, in: store) {
            return refusal.lockLine
        }
        return nil
    }

    private func set(_ row: Row, _ change: (inout Report.Row) -> Void) {
        if let i = report.rows.firstIndex(where: { $0.id == row.id }) { change(&report.rows[i]) }
    }

    // MARK: - A new project

    private func makeProject(for rows: [Row]) async {
        let pieces = rows.filter { $0.destination == .manuscript }
        let first = plan.kind.startsWithADocument ? pieces.first : nil
        let url: URL
        do {
            var document: ProjectFactory.FirstDocument?
            if let first { document = .init(title: first.title, bytes: Data(await written(first).text.utf8)) }
            url = try await plan.kind.create(
                named: ImportLanding.folderName(plan.name), in: folder,
                shape: pieces.count > 1 ? .sections : .singleDocument, first: document)
        } catch {
            // The factory leaves nothing of a project it could not make, and
            // what was there before it is not this import's to move.
            return fail(rows, "The new project could not be made. \(Self.reason(error))")
        }

        begin(rows, in: url)
        var lease: ProjectSessionRegistry.Lease?
        var failure: String?
        do {
            let session = first == nil ? try await borrow(url) : try await borrowNew(url)
            lease = session
            // Its first piece is in the file already, so it is opened first. One
            // is always landed, so cancelling never leaves a project with none.
            let inOrder = (first.map { [$0] } ?? []) + rows.filter { $0.id != first?.id }
            for (n, row) in inOrder.enumerated() where failure == nil && (n == 0 || !isCancelled()) {
                let made = row.id == first?.id ? Self.firstPiece(of: session.session) : nil
                if let reason = await land(row, in: session.session, as: made) { failure = "“\(row.title)”: \(reason)" }
            }
            if failure == nil { tellWhatHasGone(from: session.session) }
        } catch {
            failure = Self.reason(error)
        }
        end(in: url)
        if let lease {
            lease.session.documentStore.landingIsOver(firstPieceHold)
            await sessions.release(lease)
        }
        guard let failure else {
            report.newProject = url
            return
        }

        report.originals[ProjectSessionRegistry.key(for: url)] = nil
        var said = "The new project was not made, because one part of it failed. \(failure)"
        do {
            try await doors.trash(url)
            said += " What there was of the project is in the Trash."
        } catch {
            said += " What there is of the project could not be put in the Trash, and is at \(url.path)."
        }
        fail(rows, said)
    }

    private func fail(_ rows: [Row], _ reason: String) {
        for row in rows {
            set(row) { $0 = .init(id: row.id, title: row.title, outcome: .failed(reason)) }
        }
        gone = rows.count
    }

    /// As a whole sentence: the system's own words often have no full stop.
    private static func reason(_ error: Error) -> String {
        let said: String
        switch error {
        case ProjectFactoryError.projectAlreadyExists(let url): said = "There is a folder called “\(url.lastPathComponent)” there already"
        case ProjectFactoryError.ioError(let why): said = why
        default: said = error.localizedDescription
        }
        return said.hasSuffix(".") ? said : said + "."
    }

    // MARK: - One row

    /// Makes a row's piece or note, and answers why it could not be. `made` is
    /// the piece a new project was made with.
    private func land(_ row: Row, in session: ProjectSession, as made: StructureItem?) async -> String? {
        tell(row.title)
        await Task.yield()
        let project = ProjectSessionRegistry.key(for: session.url), name = plan.files[row.file].source.name
        isCutOff = false
        note(making: .init(
            title: made?.title ?? row.title, isNote: row.destination != .manuscript, id: made?.id,
            original: plan.keepsOriginals ? .init(name: name, since: began, filed: report.originals[project]?.filed[row.file]) : nil),
             row.id, in: session.url)
        defer {
            gone += 1
            // What quitting cut off stays the one being made.
            if !isCutOff { note(making: nil, in: session.url) }
        }
        do {
            let (id, title, problems) = row.destination == .manuscript
                ? try await piece(row, in: session, as: made) : try await note(row, in: session)
            set(row) {
                $0.title = title
                $0.outcome = .made(id: id)
                $0.project = ProjectSessionRegistry.key(for: session.url)
                $0.problems = problems
            }
            if plan.keepsOriginals {
                if !isCutOff {
                    records[project]?.record.making?.isWhole = true
                    records[project]?.record.write(in: session.url)
                }
                await keepOriginal(row.file, for: [id], in: session)
            }
            return nil
        } catch {
            let reason = Self.reason(error)
            isCutOff = false
            set(row) {
                $0.outcome = .failed(reason)
                $0.isStillThere = (error as? NewPieceNotLanded)?.isStillThere ?? false
                if $0.isStillThere { $0.project = project }
            }
            return reason
        }
    }

    /// A manifest from the writer's other Mac may arrive while pieces are added,
    /// and hold none of them. One that is not in the project now was not imported.
    private func tellWhatHasGone(from session: ProjectSession) {
        let store = session.projectStore, project = ProjectSessionRegistry.key(for: session.url)
        let there = Set(TreeWalk.collectIds(in: store.manifest.structure) + TreeWalk.collectIds(in: store.manifest.research))
        for (i, row) in report.rows.enumerated() where row.project == project {
            guard case .made(let id) = row.outcome, !there.contains(id) else { continue }
            report.rows[i] = .init(id: row.id, title: row.title, outcome: .failed(
                "It was added, but it is not in the project now. The project may have been changed on another Mac meanwhile."))
        }
        guard var kept = report.originals[project] else { return }
        for file in kept.filed.keys.sorted() {
            guard let id = kept.filed[file], !there.contains(id) else { continue }
            kept.filed[file] = nil
            kept.unkept.append(file)
            kept.why = kept.why ?? "The original of “\(plan.files[file].source.name)” was added, but it is not in Research now."
        }
        report.originals[project] = kept
    }

    // MARK: - What is told if Maugham goes

    private func begin(_ rows: [Row], in url: URL) {
        guard !rows.isEmpty else { return }
        records[ProjectSessionRegistry.key(for: url)] = (ImportRecord(), Set(rows.map(\.id)))
        note(making: nil, in: url)
    }

    /// Puts on disk what is being made, and what is not imported beside it.
    private func note(making: ImportRecord.Making?, _ id: Row.ID? = nil, in url: URL) {
        let project = ProjectSessionRegistry.key(for: url)
        guard var entry = records[project] else { return }
        entry.record.making = making
        say(entry.rows.subtracting([id].compactMap { $0 }), in: &entry.record)
        records[project] = entry
        entry.record.write(in: url)
    }

    /// What of `rows` is not imported. One still in the project is told apart: to
    /// import it again would make a second.
    private func say(_ rows: Set<Row.ID>, in record: inout ImportRecord) {
        let missing = report.rows.filter { row in
            guard rows.contains(row.id) else { return false }
            switch row.outcome {
            case .notMade, .failed: return true
            case .made, .leftOut: return false
            }
        }
        record.notImported = missing.filter { !$0.isStillThere }.map(\.title)
        record.stillThere = missing.filter(\.isStillThere).map(\.title)
    }

    /// The summary tells the rest, but for one Maugham's quitting leaves unseen.
    private func end(in url: URL) {
        guard let entry = records.removeValue(forKey: ProjectSessionRegistry.key(for: url)) else { return }
        var record = entry.record
        say(entry.rows, in: &record)
        if sessions.isQuitting(), !record.isEmpty { record.write(in: url) } else { record.remove(in: url) }
    }

    /// The piece or note is in the project now.
    private func isThere(_ id: String, in session: ProjectSession) {
        let project = ProjectSessionRegistry.key(for: session.url)
        records[project]?.record.making?.id = id
        records[project]?.record.write(in: session.url)
    }

    private typealias Made = (id: String, title: String, problems: [String])

    /// Off the main actor: a long text takes a while to write.
    private func written(_ row: Row, _ paths: [String: String] = [:]) async -> WrittenText {
        await Task.detached { [plan] in plan.written(row.id) { paths[$0] } }.value
    }

    private func notes(of row: Row, in written: WrittenText) async -> ImportNotes {
        await Task.detached { [document = plan.files[row.file].document] in
            ImportNotes(written, of: document, in: row.paragraphs)
        }.value
    }

    private func names(in store: ProjectStore) async -> ImportNames {
        let url = store.url, key = ProjectSessionRegistry.key(for: url)
        if let known = names[key] { return known }
        let admitted = await Task.detached {
            try? TrustResolution.verifiedRegistry(projectURL: url).people.flatMap { [$0.label, $0.ownName] }
        }.value
        let names = ImportNames(own: doors.ownName(), cast: store.manifest, admitted: admitted)
        self.names[key] = names
        return names
    }

    private func piece(_ row: Row, in session: ProjectSession, as made: StructureItem?) async throws -> Made {
        let store = session.projectStore
        var written = await written(row)
        var problems: [String] = []
        let images = images(of: row)
        let landing = NewPieceLanding(hold: made == nil ? UUID() : firstPieceHold, text: { item in
            if made == nil { self.isThere(item.id, in: session) }
            guard !images.isEmpty else { return written.text }
            let paths = await self.save(images, &problems) { url, _ in
                try await FigureIngest.importImage(url, documentId: item.id, documentPath: item.path ?? "", taken: [], store: store)
            }
            written = await self.written(row, paths)
            return written.text
        }, whileOpen: { document in
            let notes = await self.notes(of: row, in: written)
            problems += notes.problems
            guard !notes.notes.isEmpty else { return }
            problems += await ImportLanding.add(notes, of: written, to: document, names: await self.names(in: store),
                                                stops: { self.isCutOff = self.isCutOff || self.sessions.isQuitting(); return self.isCutOff })
        })

        let id = made?.id ?? ProjectStore.newId(prefix: "doc")
        do {
            let item: StructureItem
            if let made {
                try await store.openFirstPiece(made, holding: written.text, landing)
                item = made
            } else {
                item = try await store.addPieceHolding(
                    written.text, title: row.title, format: row.form == .script ? .fountain : .markdown, linkedTo: nil, id: id, landing: landing)
            }
            return (item.id, item.title, problems)
        } catch {
            // Its pictures go with it, and no other figure: one of the whole book,
            // or another piece's, may have been made or have synced in meanwhile.
            // Those of a piece that is still there stay.
            if TreeWalk.find(id: id, in: store.manifest.structure) == nil {
                for figure in store.manifest.figures ?? [] where figure.piece == id { _ = try? await store.removeFigure(id: figure.id) }
            }
            throw error
        }
    }

    private func note(_ row: Row, in session: ProjectSession) async throws -> Made {
        let store = session.projectStore
        let before = Set(TreeWalk.collectIds(in: store.manifest.research))
        let created: ResearchItem
        do { created = try await store.createResearchNote(scope: .shared, title: row.title) } catch {
            // In Research already where only the manifest could not be saved.
            guard let row = store.manifest.research.first(where: { !before.contains($0.id) && $0.title.hasPrefix(row.title) })
            else { throw error }
            throw await store.takeBackUnsavedNewNote(row, refusal: error)
        }
        isThere(created.id, in: session)
        var problems: [String] = []
        var saved: [URL] = []
        let path = created.path ?? ""
        let folder = store.url.appendingPathComponent((path as NSString).deletingLastPathComponent) // local-path: the folder the store just made the note in
        let paths = await save(images(of: row), &problems) { url, data in
            let line = try ImagePasteHandler.saveAndReferenceData(data, ext: url.pathExtension, forNoteAt: path, in: store.url)
            let name = String(line.dropFirst("![](".count).dropLast())
            saved.append(folder.appendingPathComponent(name)) // local-path: minted by ImagePasteHandler a line above
            return name
        }
        let written = await written(row, paths)
        let notes = await notes(of: row, in: written)
        problems += notes.problems
        var text = written.text
        if !notes.notes.isEmpty {
            let names = await names(in: store)
            let list = await Task.detached { notes.listed(names) }.value
            text += (text.isEmpty ? "" : "\n\n") + list
        }
        let outcome = await session.documentStore.saveResearchNote(itemId: created.id, text: text, by: .writer, mustLand: true, from: store)
        guard case .saved = outcome else {
            for url in saved { try? FileManager.default.removeItem(at: url) } // the copies this call made
            if let well = saved.first?.deletingLastPathComponent(), (try? FileManager.default.contentsOfDirectory(atPath: well.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: well)
            }
            throw await store.takeBackUnsavedNewNote(created, refusal: ProjectStoreError.researchTextNotSaved(title: created.title))
        }
        return (created.id, created.title, problems)
    }

    // MARK: - Pictures

    /// The pictures in a row's text, each once.
    private func images(of row: Row) -> [ImportedImage] {
        guard row.form == .prose else { return [] }
        let document = plan.files[row.file].document
        var seen: Set<String> = []
        return document.paragraphs[row.paragraphs].compactMap { paragraph in
            guard case .image(let id) = paragraph.role, seen.insert(id).inserted else { return nil }
            return document.images.first { $0.id == id }
        }
    }

    /// Hands each picture that can be shown to `keep`, as a file with a name of
    /// its own and as its bytes, and answers the paths by the picture's id. One
    /// that fails is told, and is left out of the text.
    private func save(
        _ images: [ImportedImage], _ problems: inout [String], _ keep: (URL, Data) async throws -> String
    ) async -> [String: String] {
        var paths: [String: String] = [:]
        for (n, image) in images.enumerated() {
            do {
                let url = try await Task.detached { try ImportImage.file(image, number: n + 1) }.value
                defer { FigureIngest.removeTemporary(url) }
                paths[image.id] = try await keep(url, image.data)
            } catch {
                problems.append("Picture \(n + 1) was left out. \(Self.reason(error))")
            }
            await Task.yield()
        }
        return paths
    }

    // MARK: - The files themselves

    /// Files the original of what was made, as `made`, in the project's one group
    /// for this import, once however many pieces it became, and links each piece
    /// to it. What fails is told and undoes nothing. None is filed when Maugham
    /// is quitting: the pieces come first.
    private func keepOriginal(_ file: Int, for made: [String], in session: ProjectSession) async {
        let store = session.projectStore, project = ProjectSessionRegistry.key(for: session.url)
        guard !sessions.isQuitting() || report.originals[project]?.filed[file] != nil else { isCutOff = true; return }
        let source = plan.files[file].source
        var kept = report.originals[project] ?? .init()
        defer { report.originals[project] = kept }
        guard !keepsNoMore.contains(project) else {
            if !kept.unkept.contains(file) { kept.unkept.append(file) }
            return
        }
        do {
            if kept.filed[file] == nil {
                if kept.group == nil || TreeWalk.find(id: kept.group ?? "", in: store.manifest.research) == nil {
                    let title = "Imported files, \(now.formatted(date: .long, time: .omitted))"
                    kept.group = try await store.addResearchGroup(parentId: nil, title: title, role: nil).id
                }
                let copy = try await Task.detached { try ImportImage.temporary(source.data, "original", ImportSource.pathExtension(source.name)) }.value
                defer { FigureIngest.removeTemporary(copy) }
                kept.filed[file] = try await store.addResearchAsset(
                    parentId: kept.group, fromURL: copy, title: ImportTitle.tidied(source.name), isOriginal: true).id
            }
            guard let item = kept.filed[file], TreeWalk.find(id: item, in: store.manifest.research) != nil else { return }
            for id in made where TreeWalk.find(id: id, in: store.manifest.structure) != nil {
                try await store.linkResearch(researchId: item, toDocumentId: id)
            }
        } catch {
            keepsNoMore.insert(project)
            kept.unkept.append(file)
            let what = kept.filed[file] == nil ? "was not kept in Research" : "is in Research, but not linked to its piece"
            kept.why = "The original of “\(source.name)” \(what). \(Self.reason(error))"
        }
    }

    /// The originals an earlier call could not keep.
    private func tryOriginalsAgain(in session: ProjectSession) async {
        let project = ProjectSessionRegistry.key(for: session.url)
        guard let files = report.originals[project]?.unkept, !files.isEmpty, !isCancelled() else { return }
        report.originals[project]?.unkept = []
        report.originals[project]?.why = nil
        tell(nil)
        for file in files {
            let made = zip(plan.rows, report.rows).compactMap { row, said -> String? in
                guard row.file == file, said.project == project, case .made(let id) = said.outcome else { return nil }
                return id
            }
            if !made.isEmpty { await keepOriginal(file, for: made, in: session) }
        }
    }
}

/// A picture from a file, on its way to being one of the project's.
private enum ImportImage {
    /// In pixels: more than any camera makes, and as much as can be gone through
    /// without gigabytes of memory.
    static let largest = 200_000_000

    enum Refusal: LocalizedError {
        case unreadable, tooLarge(Int, Int)
        var errorDescription: String? {
            switch self {
            case .unreadable: return "It is damaged, or no picture."
            case .tooLarge(let width, let height): return "It is too large, at \(width) by \(height) pixels."
            }
        }
    }

    /// Checked by reading it through once, and written under a name of our own.
    static func file(_ image: ImportedImage, number: Int) throws -> URL {
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw Refusal.unreadable }
        guard width <= largest / height else { throw Refusal.tooLarge(width, height) }
        let small: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 32]
        guard CGImageSourceCreateThumbnailAtIndex(source, 0, small as CFDictionary) != nil else { throw Refusal.unreadable }
        return try temporary(image.data, "image-\(number)", image.fileExtension)
    }

    static func temporary(_ data: Data, _ name: String, _ ext: String) throws -> URL {
        let ext = ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let folder = try FigureIngest.makeTemporaryFolder()
        let url = folder.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)") // local-path: both parts are ours
        do { try data.write(to: url) } catch {
            FigureIngest.removeTemporary(url)
            throw error
        }
        return url
    }
}
