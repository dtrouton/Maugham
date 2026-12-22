import SwiftUI
import MaughamCore

/// The import sheet: what was found, where each text goes, and what Import
/// will do, said at the top. `ImportSheetModel` decides; this draws.
struct ImportSheet: View {
    @Bindable var model: ImportSheetModel
    let close: () -> Void

    /// Two texts being compared, which takes the sheet for as long as it lasts.
    struct Comparison: Equatable {
        let left: ImportCompareView.Side
        let others: [ImportCompareView.Side]
    }
    @State private var comparison: Comparison?
    /// The field being typed in. Return ends the typing there, and is Import's
    /// only when there is none.
    enum Field: Hashable { case name, title }
    @FocusState private var typing: Field?

    @State private var asksToClose = false

    init(model: ImportSheetModel, comparison: Comparison? = nil, close: @escaping () -> Void) {
        self.model = model
        self.close = close
        _comparison = State(initialValue: comparison)
    }

    var body: some View {
        Group {
            switch model.phase {
            case .choosing:
                if let comparison {
                    ImportCompareView(left: comparison.left, others: comparison.others) { self.comparison = nil }
                } else {
                    choosing
                }
            case .landing:
                ImportProgressView(progress: model.progress, doing: model.doing, isStopping: model.isStopping, stop: model.stop)
            case .done:
                if let summary = model.summary { ImportSummaryView(summary: summary, again: model.tryAgain, done: close) }
            }
        }
        .frame(minWidth: 760, idealWidth: 960, maxWidth: .infinity, minHeight: 580, idealHeight: 680, maxHeight: .infinity)
        .interactiveDismissDisabled()
    }

    // MARK: - Choosing

    private var choosing: some View {
        VStack(alignment: .leading, spacing: 0) {
            ImportHeader(model: model, typing: $typing)
            Divider()
            if model.plan.rows.isEmpty {
                empty
            } else if model.isOneText {
                ImportDetail(model: model, typing: $typing, compare: compare)
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        ImportList(model: model, compare: compare)
                        ImportUnreadBox(unread: model.plan.unread)
                    }
                    .frame(width: 330)
                    Divider()
                    ImportDetail(model: model, typing: $typing, compare: compare).frame(minWidth: 0, maxWidth: .infinity)
                }
            }
            Divider()
            ImportFooter(model: model, isTyping: typing != nil) { if model.isChanged { asksToClose = true } else { close() } }
        }
        .defaultFocus($typing, nil)
        .confirmationDialog("Close without importing?", isPresented: $asksToClose) {
            Button("Close Without Importing", role: .destructive, action: close)
            Button("Go Back", role: .cancel) {}
        } message: {
            Text("Nothing is imported, and what you changed here is not kept. Your files stay as they are.")
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            model.read(files)
            return !files.isEmpty
        }
    }

    /// Nothing read yet, or nothing that could be.
    private var empty: some View {
        VStack(spacing: 0) {
            if model.reading != nil {
                ProgressView(model.whyNot ?? "").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("There is nothing here that can be imported.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ImportUnreadBox(unread: model.plan.unread, tallest: 260)
        }
    }

    /// A row beside the rest of its group, or the piece it is like.
    private func compare(_ id: ImportPlan.Row.ID) {
        comparison = Self.comparison(of: id, in: model)
    }

    static func comparison(of id: ImportPlan.Row.ID, in model: ImportSheetModel) -> Comparison? {
        guard let left = side(.row(id), in: model) else { return nil }
        var others: [ImportDuplicates.Other] = []
        switch model.found[id].relation {
        case .copy(let other)?, .sameWords(let other, _, _)?, .draft(let other, _, _)?: others.append(other)
        case .original?, nil: break
        }
        for other in model.shown.groups[id] ?? [] where other != id && !others.contains(.row(other)) { others.append(.row(other)) }
        let sides = others.compactMap { side($0, in: model) }
        return sides.isEmpty ? nil : Comparison(left: left, others: sides)
    }

    private static func side(_ other: ImportDuplicates.Other, in model: ImportSheetModel) -> ImportCompareView.Side? {
        switch other {
        case .row(let id):
            guard let row = model.plan.row(id) else { return nil }
            return .init(other: other, title: row.title, detail: model.shown.rows[id]?.detail ?? "", paragraphs: row.written.paragraphs,
                         isScript: row.form == .script, key: "row \(row.textVersion)")
        case .piece(let project, let id):
            guard let piece = model.pieces[project]?.pieces.first(where: { $0.id == id }) else { return nil }
            let name = model.projects.first { $0.id == project }?.name ?? ""
            return .init(other: other, title: piece.title, detail: "in “\(name)”", paragraphs: piece.text.components(separatedBy: "\n\n"),
                         isScript: piece.format.isScreenplay, key: "piece \(id)")
        }
    }
}

// MARK: - The top: what will be made, and where

private struct ImportHeader: View {
    @Bindable var model: ImportSheetModel
    let typing: FocusState<ImportSheet.Field?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.plan.rows.isEmpty {
                Text("Import").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            } else {
                Text(model.shown.intent)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if let message = model.message { ImportNotice(text: message, isAlarm: true) }
            if let leftOut = model.shown.leftOut {
                ImportNotice(text: leftOut, isAlarm: model.shown.rows.values.contains(where: \.isStranded))
            }
            if let unchecked = model.shown.unchecked { ImportNotice(text: unchecked) }
            if !model.plan.rows.isEmpty { ImportPlace(model: model, typing: typing) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A field for a name. It alone reads what is being typed, so a key draws
/// nothing else of the sheet.
private struct ImportField: View {
    let model: ImportSheetModel
    let field: ImportSheetModel.Field
    let label: String
    let name: String
    let prompt: String
    let focus: ImportSheet.Field
    let typing: FocusState<ImportSheet.Field?>.Binding

    var body: some View {
        TextField(name, text: Binding(get: { model.text(in: field) }, set: { model.type($0, in: field) }), prompt: Text(prompt))
            .textFieldStyle(.roundedBorder)
            .focused(typing, equals: focus)
            .onSubmit { typing.wrappedValue = nil }
            // Esc, like Return, ends the typing and closes nothing.
            .onExitCommand { typing.wrappedValue = nil }
            .accessibilityLabel(label)
    }
}

/// Into: a project of its own, with its kind, name and folder, or an open one.
private struct ImportPlace: View {
    @Bindable var model: ImportSheetModel
    let typing: FocusState<ImportSheet.Field?>.Binding

    private var target: Binding<String?> {
        Binding(get: { model.plan.target?.id }, set: { id in model.setTarget(model.projects.first { $0.id == id }) })
    }

    var body: some View {
        HStack(spacing: 12) {
            if !model.projects.isEmpty {
                Picker("Into", selection: target) {
                    Text("A New Project").tag(String?.none)
                    Divider()
                    ForEach(model.projects) { Text($0.name).tag(Optional($0.id)) }
                }
                .fixedSize()
            }
            if model.plan.target == nil {
                Picker(model.projects.isEmpty ? "New" : "Kind", selection: Binding(get: { model.plan.kind }, set: { model.setKind($0) })) {
                    ForEach(NewProjectChoice.all, id: \.self) { Text($0.name).tag($0) }
                }
                .fixedSize()
                .help(model.plan.kind.help)
                ImportField(model: model, field: .name, label: "Name of the new project", name: "Name",
                            prompt: model.plan.defaultName.isEmpty ? "Name of the project" : model.plan.defaultName, focus: .name, typing: typing)
                    .frame(minWidth: 140, maxWidth: 260)
                Button {
                    chooseFolder()
                } label: {
                    Label("In \(model.folder.lastPathComponent)", systemImage: "folder").lineLimit(1)
                }
                .help("Where the project goes: \(model.folder.path)")
            }
            Spacer(minLength: 0)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        AddFilePanelConfiguration(canChooseFiles: false, canChooseDirectories: true, allowsMultipleSelection: false).apply(to: panel)
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { model.folder = url }
    }
}

// MARK: - The list

private struct ImportList: View {
    @Bindable var model: ImportSheetModel
    let compare: (ImportPlan.Row.ID) -> Void

    var body: some View {
        List(selection: $model.selection) {
            ForEach(model.shown.lines) { line in
                switch line {
                case .row(let row):
                    ImportRowView(row: row) { model.setTaken($0, for: [row.id]) }
                        .padding(.leading, row.isInside ? 14 : 0)
                        .tag(row.id)
                        .contextMenu { ImportRowMenu(model: model, id: row.id, compare: compare) }
                case .group(let ids, let title):
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        HStack(spacing: 8) {
                            Button("Keep Newest") { model.keepNewest(ids) }
                                .help("Keeps the newest of these and leaves out the others that are like it.")
                            Button("Compare") { if let first = ids.first { compare(first) } }
                                .help("Shows two of them side by side.")
                        }
                        .controlSize(.small)
                    }
                    .padding(.top, 6)
                    .selectionDisabled()
                case .file(_, let title, let alarms, let losses):
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        ForEach(alarms, id: \.self) { ImportNotice(text: $0, isAlarm: true).font(.caption) }
                        ForEach(losses, id: \.self) {
                            Text($0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 6)
                    .selectionDisabled()
                }
            }
        }
        .listStyle(.inset)
        .onKeyPress(.space) {
            let ids = Array(model.selection)
            guard !ids.isEmpty else { return .ignored }
            model.setTaken(!ids.contains { model.shown.rows[$0]?.isTaken == true }, for: ids)
            return .handled
        }
        .accessibilityLabel("What was found")
    }
}

private struct ImportRowView: View {
    let row: ImportShown.Row
    let take: (Bool) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("", isOn: Binding(get: { row.isTaken }, set: take)).labelsHidden().toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.title).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(row.isTaken ? .primary : .secondary)
                    Spacer(minLength: 0)
                    ForEach(row.marks, id: \.self) {
                        Text($0).font(.caption).lineLimit(1).padding(.horizontal, 5).padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.tertiary))
                    }
                }
                Text(row.isTaken ? row.detail : "Left out · \(row.detail)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let relation = row.relation {
                    ImportNotice(text: relation, isAlarm: row.isStranded, symbol: row.isStranded ? nil : "doc.on.doc").font(.caption)
                }
                if row.isTaken {
                    if let alarm = row.alarms.first {
                        ImportNotice(text: alarm + (row.alarms.count > 1 ? " And \(row.alarms.count - 1) more." : ""), isAlarm: true).font(.caption)
                    }
                    if !row.losses.isEmpty {
                        Text(row.losses.joined(separator: " ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                } else if row.detail.hasPrefix("0 ") {
                    Text(row.losses.first ?? "").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
        .accessibilityAction(named: row.isTaken ? "Leave Out" : "Import This") { take(!row.isTaken) }
    }
}

private struct ImportRowMenu: View {
    let model: ImportSheetModel
    let id: ImportPlan.Row.ID
    let compare: (ImportPlan.Row.ID) -> Void

    /// The whole selection where the row is in it, as elsewhere on the Mac.
    private var ids: [ImportPlan.Row.ID] { model.selection.contains(id) ? Array(model.selection) : [id] }

    var body: some View {
        ForEach(ImportGoes.allCases, id: \.self) { goes in
            Button(goes.title) { model.setDestination(goes.destination, for: ids) }
        }
        if !model.projects.isEmpty {
            Menu("Send To") {
                Button(model.plan.target.map { "With the Rest, to “\($0.name)”" } ?? "With the Rest, to the New Project") { model.send(ids, to: nil) }
                ForEach(model.projects) { project in Button(project.name) { model.send(ids, to: project) } }
            }
        }
        Divider()
        Button("Join with Above") { model.joinWithAbove(id) }.disabled(!model.plan.canJoinWithAbove(id))
        Button("Compare") { compare(id) }.disabled(ImportSheet.comparison(of: id, in: model) == nil)
    }
}

/// Where a row can go, as the menus name it.
enum ImportGoes: CaseIterable {
    case manuscript, research, leaveOut

    var destination: ImportPlan.Destination {
        switch self {
        case .manuscript: return .manuscript
        case .research: return .research
        case .leaveOut: return .leaveOut
        }
    }
    var title: String {
        switch self {
        case .manuscript: return "Manuscript"
        case .research: return "Research"
        case .leaveOut: return "Leave Out"
        }
    }
}

/// The files that can't be read, together and always in sight.
private struct ImportUnreadBox: View {
    let unread: [ImportPlan.Unread]
    var tallest: CGFloat = 176

    var body: some View {
        if !unread.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Label("Can’t be read (\(unread.count.formatted()))", systemImage: "doc.questionmark")
                    .font(.callout.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .vertical) {
                    list
                    ScrollView { list }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: tallest, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(.quaternary.opacity(0.4))
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(unread.enumerated()), id: \.offset) { _, file in
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    Text(file.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - One row, and its text

private struct ImportDetail: View {
    @Bindable var model: ImportSheetModel
    let typing: FocusState<ImportSheet.Field?>.Binding
    let compare: (ImportPlan.Row.ID) -> Void

    @State private var preview: ImportPreview?
    /// In UTF-16, into the preview's text.
    @State private var pointed = 0
    @State private var showsAll = false

    private var ids: [ImportPlan.Row.ID] { model.plan.rows.map(\.id).filter(model.selection.contains) }

    var body: some View {
        if let row = model.selected {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    // One text in a project of its own has that one's name.
                    if !model.nameIsTheTexts {
                        ImportField(model: model, field: .title(row.id), label: "Title", name: "Title",
                                    prompt: row.defaultTitle, focus: .title, typing: typing)
                            .font(.title3)
                    }
                    choices([row])
                    if let shown = model.shown.rows[row.id] { told(shown, row) }
                }
                .padding(14)
                Divider()
                textBar(row)
                Divider()
                if row.isEmpty {
                    Text("There is no text in it.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let preview {
                    ImportTextView(preview: preview, label: "The text as it will be imported") { pointed = $0 }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: row.textVersion) {
                pointed = 0
                let made = await Task.detached(priority: .userInitiated) { ImportPreview(row) }.value
                if !Task.isCancelled { preview = made }
            }
            .onChange(of: row.id) { showsAll = false }
        } else {
            VStack(spacing: 14) {
                Text(ids.isEmpty ? "Choose a text to see it." : "\(ids.count.formatted()) selected").foregroundStyle(.secondary)
                if !ids.isEmpty { choices(model.plan.rows.filter { model.selection.contains($0.id) }).fixedSize() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Where it goes and what it is; for several rows, one choice for all.
    private func choices(_ rows: [ImportPlan.Row]) -> some View {
        let ids = rows.map(\.id)
        let goes = Set(rows.map(\.destination)), forms = Set(rows.map(\.form)), place = model.place(of: rows)
        let others = model.projects.filter { $0.id != model.plan.target?.id }
        let first = HStack(spacing: 12) {
            Picker("Goes to", selection: Binding<ImportPlan.Destination?>(
                get: { goes.count == 1 ? goes.first : nil }, set: { if let to = $0 { model.setDestination(to, for: ids) } })) {
                if goes.count != 1 { Text("Several").tag(ImportPlan.Destination?.none) }
                ForEach(ImportGoes.allCases, id: \.self) { Text($0.title).tag(Optional($0.destination)) }
            }
            .fixedSize()
            if ids.allSatisfy(model.plan.offersForm) {
                Picker("Written as", selection: Binding<ImportPlan.Form?>(
                    get: { forms.count == 1 ? forms.first : nil }, set: { if let form = $0 { model.setForm(form, for: ids) } })) {
                    if forms.count != 1 { Text("Several").tag(ImportPlan.Form?.none) }
                    Text("Prose").tag(Optional(ImportPlan.Form.prose))
                    Text("Script").tag(Optional(ImportPlan.Form.script))
                }
                .fixedSize()
                .help("A script is kept line by line, and read as a screenplay.")
            }
        }
        let second = Group {
            // Only where there is a second place it could go.
            if !others.isEmpty {
                Picker("Project", selection: Binding(get: { place }, set: { model.send(ids, to: $0) })) {
                    if place == .several { Text("Several").tag(ImportSheetModel.Place.several) }
                    Text(model.plan.target?.name ?? "The New Project").tag(ImportSheetModel.Place.rest)
                    ForEach(others) { Text($0.name).tag(ImportSheetModel.Place.project($0.id)) }
                }
                .fixedSize()
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { first; second }
            VStack(alignment: .leading, spacing: 8) { first; second }
        }
    }

    /// What it is like, and what it loses, the most important first.
    @ViewBuilder
    private func told(_ shown: ImportShown.Row, _ row: ImportPlan.Row) -> some View {
        if let relation = shown.relation {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                ImportNotice(text: relation, isAlarm: shown.isStranded, symbol: shown.isStranded ? nil : "doc.on.doc")
                if shown.isStranded { Button("Import This One") { model.setTaken(true, for: [row.id]) } }
                Button("Compare") { compare(row.id) }
            }
            .controlSize(.small)
        }
        let lines = shown.alarms.map { (true, $0) } + (shown.losses + shown.quiet).map { (false, $0) }
        // All of them scroll, so that the text and the foot keep their place.
        let some = VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.prefix(showsAll ? lines.count : 3).enumerated()), id: \.offset) { _, line in
                ImportNotice(text: line.1, isAlarm: line.0).font(.callout)
            }
        }
        if showsAll, lines.count > 3 {
            ViewThatFits(in: .vertical) {
                some
                ScrollView { some.frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(maxHeight: 142, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        } else if !lines.isEmpty {
            some
        }
        if lines.count > 3 {
            Button(showsAll ? "Show Less" : "Show \(lines.count - 3) More") { showsAll.toggle() }.buttonStyle(.link)
        }
    }

    /// Over the text: what can be done at the paragraph pointed at.
    private func textBar(_ row: ImportPlan.Row) -> some View {
        HStack(spacing: 12) {
            Button("Split Here") { model.split(row.id, at: pointed) }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(!model.canSplit(row.id, at: pointed))
                .help("Starts a new text at the paragraph with the bar beside it. Click a paragraph, or use the arrow keys. (⇧⌘J)")
            if model.plan.canJoinWithAbove(row.id) {
                Button("Join with Above") { model.joinWithAbove(row.id) }
                    .keyboardShortcut("j", modifiers: .command)
                    .help("Makes this and the one above it one text again. (⌘J)")
            }
            if !row.isEmpty, !model.canSplit(row.id, at: pointed) {
                Text("Click a paragraph to split the text there.").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            let breaks = row.written.possibleSceneBreaks.count
            if breaks > 0 {
                Toggle("\(ImportWords.counted(breaks, "wide gap is a scene break", "wide gaps are scene breaks"))",
                       isOn: Binding(get: { row.writesSceneBreaks }, set: { model.setWritesSceneBreaks($0, for: row.id) }))
                    .help("The dashed lines show where. Ticked, a line of three dashes is written there.")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}

// MARK: - The foot

private struct ImportFooter: View {
    @Bindable var model: ImportSheetModel
    let isTyping: Bool
    let close: () -> Void
    @Environment(ImportDesk.self) private var desk: ImportDesk?
    @State private var why: String?

    var body: some View {
        HStack(spacing: 12) {
            Button("Add Files…") { if let desk { model.read(desk.choose()) } }
            if !model.plan.rows.isEmpty {
                Toggle("Keep the original files in Research (\(ImportWords.size(model.plan.originalsBytes)))",
                       isOn: Binding(get: { model.plan.keepsOriginals }, set: { model.setKeepsOriginals($0) }))
                    .help("They go in a group there called “Imported files”. Each is linked to the pieces made from it.")
            }
            Spacer(minLength: 0)
            if let why, !model.plan.rows.isEmpty {
                Text(why).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Import is not ready. \(why)")
            }
            // In a field Esc, like Return, only ends the typing.
            Button("Cancel", action: close).keyboardShortcut(isTyping ? nil : .cancelAction)
            Button("Import", action: model.startImport)
                .keyboardShortcut(isTyping ? nil : .defaultAction)
                .disabled(!model.canImport)
        }
        .padding(14)
        .task(id: model.whyNot) {
            // Most edits are over at once, and need no word.
            if model.whyNot == ImportSheetModel.editing { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { why = model.whyNot }
        }
    }
}
