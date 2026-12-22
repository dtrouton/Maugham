import Foundation
import MaughamCore

/// What an import will do: the rows the sheet shows, where they go, and every
/// change the writer can make to that. A value, with no store and no disk in it.
///
/// What the writer chose and what is only a default are kept apart. Defaults are
/// worked out again after each edit; a choice stands, also where it cannot be
/// had for now.
///
/// **What an edit costs.** Only a row whose text changes is written again
/// (`textVersion`), and typing a title or a name goes over no text at all.
/// `add`, `split`, `joinWithAbove`, `setForm`, `setTarget`, `setKind` and `send`
/// may write one or more texts: for a long one, off the main actor.
struct ImportPlan: Sendable {

    enum Destination: Sendable, Equatable, CaseIterable { case manuscript, research, leaveOut }
    enum Form: Sendable, Equatable { case prose, script }

    struct Row: Sendable, Identifiable {
        struct ID: Hashable, Sendable { fileprivate let number: Int }

        /// Its own for as long as it stands: a split leaves it with the part
        /// above, and a join takes the one below away.
        fileprivate(set) var id: ID
        /// Into `files`.
        let file: Int
        /// Its share of the file, the title's paragraph included. The rows of a
        /// file cover it, in order.
        fileprivate(set) var paragraphs: Range<Int>

        /// What the writer typed, as typed; nil when nothing was.
        fileprivate(set) var chosenTitle: String?
        /// The text's own title, or one from the file's name.
        fileprivate(set) var defaultTitle = ""
        var title: String { ImportPlan.typed(chosenTitle) ?? defaultTitle }

        fileprivate(set) var chosenDestination: Destination?
        /// The last chosen that was not Leave Out, for a tick to give back.
        fileprivate var lastGoing: Destination?
        /// Set by `leaveOutByDefault`.
        fileprivate(set) var isLeftOutByDefault = false
        /// Where it goes: what was chosen, unless its project takes no pieces.
        fileprivate(set) var destination: Destination = .manuscript

        fileprivate(set) var chosenForm: Form?
        fileprivate(set) var suggestsScript: Bool
        var form: Form { piece.form }

        /// The open project it was sent to, apart from the others.
        fileprivate(set) var project: ImportProject?
        var writesSceneBreaks: Bool { piece.writesSceneBreaks }

        /// The text as it will be, but for the paths of images. Script text
        /// holds none.
        fileprivate(set) var written: WrittenText
        fileprivate(set) var words: Int
        /// New whenever the text was written again, and never used twice.
        fileprivate(set) var textVersion: Int
        fileprivate(set) var isEmpty: Bool
        /// The paragraph its own title was, which the text leaves out.
        var titleParagraph: Int? { piece.title }
        fileprivate var ownTitle: String?
        fileprivate var piece: ImportedFile.Piece
    }

    /// A file that could not be read. It has no row and goes nowhere.
    struct Unread: Sendable, Equatable {
        let name: String
        let reason: String
        /// The dropped item it came in.
        let topLevel: URL
    }

    /// Why Import cannot be pressed.
    enum Blocker: Sendable, Equatable {
        case nothing, needsAName
        /// More pieces than the one the new project's kind holds.
        case onePieceOnly(Int)

        var message: String {
            switch self {
            case .nothing: return "Nothing is set to be imported."
            case .needsAName: return "The new project needs a name."
            case .onePieceOnly(let count):
                return "A \(ProjectKindName.of(ProjectType.screenplay)) is one \(PieceNoun.script.singular), and "
                    + "\(count) are set to go in it. A \(ProjectKindName.of(ProjectType.collection)) holds as many as you like."
            }
        }
    }

    private(set) var files: [ImportedFile] = []
    /// In the order they will stand in the manuscript.
    private(set) var rows: [Row] = []
    private(set) var unread: [Unread] = []

    /// The open project it all goes into; nil for a new one.
    private(set) var target: ImportProject?
    private(set) var chosenKind: NewProjectChoice?
    /// As typed.
    private(set) var chosenName: String?
    private(set) var defaultKind: NewProjectChoice = .kind(.collection)
    private(set) var defaultName = ""
    var keepsOriginals = true

    private var lastRow = 0
    private var lastVersion = 0

    init(into project: ImportProject? = nil) { target = project }

    // MARK: - What it comes to

    /// The new project's.
    var kind: NewProjectChoice { chosenKind ?? defaultKind }
    var name: String { Self.typed(chosenName) ?? defaultName }

    /// Whether anything goes into a new project.
    var makesAProject: Bool { target == nil && rows.contains { $0.project == nil && $0.destination != .leaveOut } }

    var blocker: Blocker? {
        if rows.allSatisfy({ $0.destination == .leaveOut }) { return .nothing }
        guard makesAProject else { return nil }
        let pieces = rows.filter { $0.project == nil && $0.destination == .manuscript }.count
        if pieces > 1, !ImportHolding(kind).several { return .onePieceOnly(pieces) }
        return name.isEmpty ? .needsAName : nil
    }

    /// The files something is made of, into `files`.
    var originals: [Int] {
        let used = Set(rows.filter { $0.destination != .leaveOut }.map(\.file))
        return files.indices.filter(used.contains)
    }

    var originalsBytes: Int { originals.reduce(0) { $0 + files[$1].source.data.count } }

    func offersManuscript(_ id: Row.ID) -> Bool { row(id).map { project(for: $0)?.whyNoPieces == nil } ?? false }

    /// Whether the row may be prose or script: only a manuscript that holds both
    /// can be asked. A new project whose kind was not chosen follows the answer.
    func offersForm(_ id: Row.ID) -> Bool {
        guard let row = row(id), row.destination != .research else { return false }
        return holding(for: row).map { $0.prose && $0.scripts } ?? true
    }

    /// Whether the project it goes into has a piece called that.
    func titleIsTaken(_ id: Row.ID) -> Bool {
        row(id).map { $0.destination == .manuscript && project(for: $0)?.hasPiece(titled: $0.title) == true } ?? false
    }

    /// What the row is told it loses: what its own text cost, and, where it is
    /// the whole file, what the file did.
    func losses(of id: Row.ID) -> ImportLosses {
        guard let row = row(id) else { return .init() }
        var out = isWhole(row.file) ? files[row.file].document.losses : .init()
        out.add(row.written.losses)
        return out
    }

    /// What a file of several rows lost that belongs to none of them.
    func sharedLosses(of file: Int) -> ImportLosses { isWhole(file) ? .init() : files[file].document.losses }

    /// The row's text with its images at `imagePath` (`MarkdownWriter.Options`).
    func written(_ id: Row.ID, imagePath: @escaping @Sendable (String) -> String?) -> WrittenText {
        row(id).map { files[$0.file].write($0.piece, imagePath: imagePath) } ?? WrittenText()
    }

    func row(_ id: Row.ID) -> Row? { rows.first { $0.id == id } }

    // MARK: - Files

    mutating func add(_ file: ImportedFile) {
        files.append(file)
        for part in file.parts {
            rows.append(Row(
                id: newID(), file: files.count - 1, paragraphs: part.paragraphs, suggestsScript: part.suggestsScript, written: part.written,
                words: WordText.words(part.written.text), textVersion: newVersion(), isEmpty: false, piece: part.piece))
        }
        settleFile(files.count - 1)
        settle()
    }

    mutating func add(refused file: ImportFile, _ refusal: ImportRefusal) {
        unread.append(Unread(name: file.name, reason: refusal.message, topLevel: file.topLevel))
    }

    mutating func add(_ passed: ImportPassedOver) {
        unread.append(Unread(name: passed.name, reason: passed.reason.message, topLevel: passed.topLevel))
    }

    // MARK: - Where it goes

    /// Nil for a new project.
    mutating func setTarget(_ project: ImportProject?) { target = project; settle() }

    /// Nil for the kind that suits what is imported.
    mutating func setKind(_ kind: NewProjectChoice?) { chosenKind = kind; settle() }

    mutating func setName(_ name: String?) { chosenName = name }

    /// Sends one row to an open project of its own; nil for where the rest go.
    mutating func send(_ id: Row.ID, to project: ImportProject?) { edit([id]) { $0.project = project } }

    mutating func setDestination(_ destination: Destination, for ids: [Row.ID]) {
        edit(ids) {
            $0.chosenDestination = destination
            if destination != .leaveOut { $0.lastGoing = destination }
        }
    }

    /// The tick before a row: on, it goes where it last went.
    mutating func setTaken(_ taken: Bool, for ids: [Row.ID]) {
        edit(ids) { $0.chosenDestination = taken ? $0.lastGoing ?? .manuscript : .leaveOut }
    }

    /// The rows that start as Leave out and no others: copies of another. What
    /// the writer chose stands, and a row given a title of its own is not left
    /// out after that.
    mutating func leaveOutByDefault(_ ids: Set<Row.ID>) {
        for i in rows.indices {
            rows[i].isLeftOutByDefault = ids.contains(rows[i].id) && (rows[i].isLeftOutByDefault || Self.typed(rows[i].chosenTitle) == nil)
        }
        settle()
    }

    // MARK: - What a row is

    mutating func setForm(_ form: Form, for ids: [Row.ID]) { edit(ids) { $0.chosenForm = form } }

    /// Whether the row's possible scene breaks are written.
    mutating func setWritesSceneBreaks(_ writes: Bool, for id: Row.ID) {
        guard let i = index(id), rows[i].piece.writesSceneBreaks != writes else { return }
        rows[i].piece.writesSceneBreaks = writes
        write(id)
    }

    /// Blank gives back the title it had.
    mutating func rename(_ id: Row.ID, _ title: String) {
        guard let i = index(id) else { return }
        rows[i].chosenTitle = title
        // A new project of one text is called what that is.
        if rows.lazy.filter({ $0.project == nil && $0.destination != .leaveOut }).prefix(2).count == 1 { settleKindAndName() }
    }

    /// Starts a new row at the paragraph written at a UTF-16 position of the
    /// row's text, and answers it; nil where there is no text above. What was
    /// chosen for the row but its title is chosen for both.
    @discardableResult
    mutating func split(_ id: Row.ID, at offset: Int) -> Row.ID? {
        guard let row = row(id), let start = row.written.sourceParagraph(at: offset) else { return nil }
        return split(file: row.file, before: start)
    }

    /// The same, by the paragraph of the file: for a split asked of a text that
    /// another edit may have cut since.
    @discardableResult
    mutating func split(file: Int, before start: Int) -> Row.ID? {
        guard let i = rows.firstIndex(where: { $0.file == file && $0.paragraphs.contains(start) }),
              let first = rows[i].written.starts.first?.paragraph, start > first else { return nil }
        let id = rows[i].id, below = newID()
        var row = rows[i]
        row.id = below
        row.paragraphs = start..<rows[i].paragraphs.upperBound
        row.chosenTitle = nil
        rows[i].paragraphs = rows[i].paragraphs.lowerBound..<start
        rows.insert(row, at: i + 1)
        reshape([id, below])
        return below
    }

    func canJoinWithAbove(_ id: Row.ID) -> Bool { index(id).map { $0 > 0 && rows[$0 - 1].file == rows[$0].file } ?? false }

    /// The row above takes this one's text, and the title it was given goes
    /// back into it. What was chosen for the one above stands.
    mutating func joinWithAbove(_ id: Row.ID) {
        guard canJoinWithAbove(id), let i = index(id) else { return }
        rows[i - 1].paragraphs = rows[i - 1].paragraphs.lowerBound..<rows[i].paragraphs.upperBound
        rows.remove(at: i)
        reshape([rows[i - 1].id])
    }

    /// Puts the files of each group together, where the first of them stands. A
    /// file cut into several rows moves for none, so its parts keep their order.
    mutating func gather(_ groups: [[Row.ID]]) {
        var rowsOf: [Int: Int] = [:]
        for row in rows { rowsOf[row.file, default: 0] += 1 }
        for group in groups {
            let ids = Set(group)
            guard let first = rows.firstIndex(where: { ids.contains($0.id) }) else { continue }
            let file = rows[first].file
            let moving = rows.filter { ids.contains($0.id) && $0.file != file && rowsOf[$0.file] == 1 }
            guard !moving.isEmpty else { continue }
            let gone = Set(moving.map(\.id))
            rows.removeAll { gone.contains($0.id) }
            rows.insert(contentsOf: moving, at: rows.lastIndex { $0.file == file }! + 1)
        }
    }

    // MARK: - Settling

    private func index(_ id: Row.ID) -> Int? { rows.firstIndex { $0.id == id } }
    private func isWhole(_ file: Int) -> Bool { rows.lazy.filter { $0.file == file }.prefix(2).count < 2 }
    private func project(for row: Row) -> ImportProject? { row.project ?? target }

    /// Nil for a new project that will be of whatever kind suits.
    private func holding(for row: Row) -> ImportHolding? { project(for: row)?.holds ?? chosenKind.map(ImportHolding.init) }

    fileprivate static func typed(_ text: String?) -> String? {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private mutating func newID() -> Row.ID { lastRow += 1; return Row.ID(number: lastRow) }
    private mutating func newVersion() -> Int { lastVersion += 1; return lastVersion }

    private mutating func edit(_ ids: [Row.ID], _ change: (inout Row) -> Void) {
        let ids = Set(ids)
        for i in rows.indices where ids.contains(rows[i].id) { change(&rows[i]) }
        settle()
    }

    private mutating func write(_ id: Row.ID) {
        guard let i = index(id) else { return }
        rows[i].written = files[rows[i].file].write(rows[i].piece)
        rows[i].words = WordText.words(rows[i].written.text)
        rows[i].textVersion = newVersion()
    }

    /// After the paragraphs of some rows of one file changed.
    private mutating func reshape(_ ids: [Row.ID]) {
        for id in ids {
            guard let i = index(id) else { continue }
            var piece = files[rows[i].file].piece(rows[i].paragraphs).piece
            piece.form = rows[i].piece.form
            piece.writesSceneBreaks = rows[i].piece.writesSceneBreaks
            rows[i].piece = piece
            write(id)
        }
        if let first = ids.first, let row = row(first) { settleFile(row.file) }
        settle()
    }

    /// Titles for the rows of a file. One with none of its own has the file's
    /// name, numbered where another of them has that.
    private mutating func settleFile(_ file: Int) {
        let own = rows.indices.filter { rows[$0].file == file }
        for i in own {
            rows[i].ownTitle = files[file].piece(rows[i].paragraphs).title
            rows[i].isEmpty = files[file].isEmpty(rows[i].piece.paragraphs)
        }
        var used = Set(own.compactMap { rows[$0].ownTitle?.lowercased() })
        let name = ImportTitle.tidied(files[file].source.name)
        var number = 1
        for i in own {
            if let title = rows[i].ownTitle { rows[i].defaultTitle = title; continue }
            func numbered() -> String { number == 1 ? name : "\(name) \(number)" }
            while !used.insert(numbered().lowercased()).inserted { number += 1 }
            rows[i].defaultTitle = numbered()
        }
    }

    /// Everything that follows from a choice. Goes over the rows, and writes
    /// again only a text whose form changed.
    private mutating func settle() {
        for i in rows.indices {
            let row = rows[i]
            let wanted = row.chosenDestination ?? (row.isEmpty || row.isLeftOutByDefault ? .leaveOut : .manuscript)
            rows[i].destination = wanted == .manuscript && project(for: row)?.takesPieces == false ? .research : wanted

            var form = row.chosenForm ?? (row.suggestsScript ? .script : .prose)
            if let holds = holding(for: row) {
                if !holds.scripts { form = .prose } else if !holds.prose { form = .script }
            }
            if rows[i].destination == .research { form = .prose }
            if form != row.piece.form {
                rows[i].piece.form = form
                write(row.id)
            }
        }
        settleKindAndName()
    }

    private mutating func settleKindAndName() {
        let own = rows.filter { $0.project == nil && $0.destination != .leaveOut }
        let pieces = own.filter { $0.destination == .manuscript }
        let hasScript = pieces.contains { $0.form == .script }
        let isOneFile = Set(pieces.map(\.file)).count == 1
        if pieces.count == 1 {
            defaultKind = .kind(hasScript ? .screenplay : .shortStory)
        } else if !pieces.isEmpty, !hasScript, isOneFile || pieces.allSatisfy({ ChapterLabel($0.defaultTitle) != nil }) {
            defaultKind = .kind(.novel)
        } else {
            defaultKind = .kind(.collection)
        }

        let used = Set(own.map(\.file))
        if own.count == 1 {
            defaultName = own[0].title
        } else if used.count == 1, let file = used.first {
            defaultName = ImportTitle.tidied(files[file].source.name)
        } else if let top = own.first.map({ files[$0.file].source.topLevel }), used.allSatisfy({ files[$0].source.topLevel == top }) {
            defaultName = ImportTitle.ofFolder(top.lastPathComponent)
        } else {
            defaultName = ""
        }
    }
}
