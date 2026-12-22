import SwiftUI
import MaughamCore
import AppKit

struct InspectorResearchPanel: View {
    @Bindable var store: ProjectStore
    let item: ResearchItem
    /// The window's tree: the Figures section a figure made here is revealed
    /// in, and its cached answer to which items bring a figure back. Nil
    /// offers no verb toward Figures.
    var figureTree: BinderTreeSectionsState? = nil
    /// The window refuses figure writes (a view-only share): no verb toward
    /// Figures. Read-through never refuses making a figure, only bringing one
    /// back over a figure whose piece is in read-through.
    var figureWritesRefused: Bool = false
    /// The window's store and share lock, and the item's piece in
    /// read-through, named (`ReadThroughGate.refusal(.research(id))`): its
    /// Title, Caption, Tags, URL and Citation read, and a Research table's or
    /// note's version list shows with Restore off (nil store shows no list).
    var documentStore: DocumentStore? = nil
    var shareIsReadOnly: Bool = false
    let readThrough: ReadThroughRefusal?

    /// What the verb toward Figures last said (a refusal, the cells kept as
    /// text); cleared when the item changes or the verb flips.
    @State private var figureMessage: FigureMessage?

    /// A line the verb toward Figures says: a refusal reads red, as the
    /// figure inspector's does; a notice reads as a note.
    struct FigureMessage: Equatable {
        let text: String
        let isRefusal: Bool
    }

    @State private var draftTitle: String = ""
    @State private var draftCaption: String = ""
    @State private var draftTags: String = ""
    @State private var draftURL: String = ""
    @State private var isLoaded: Bool = false

    /// **Pulled up beside the preview, the panel folds to one row**: a
    /// Details disclosure and the verb toward Figures, so the item's own text
    /// gets the column. The binding is the pulled-up view's, one per window,
    /// collapsed at first and kept across items; nil (no preview) shows the
    /// whole panel as it always has.
    var details: Binding<Bool>? = nil
    /// The open panel's ceiling, so the preview keeps the rest of the column.
    var detailsMaxHeight: CGFloat = .infinity

    var body: some View {
        Group {
            if let details {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Button {
                            details.wrappedValue.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: details.wrappedValue ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 10)
                                Text("Details")
                                    .font(.callout.weight(.medium))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Details")
                        .accessibilityValue(details.wrappedValue ? "expanded" : "collapsed")
                        Spacer(minLength: 8)
                        figureVerbButton
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    figureLines
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    if details.wrappedValue {
                        Divider()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                fieldsBlock
                                restBlock
                            }
                            .padding(16)
                        }
                        .frame(maxHeight: detailsMaxHeight)
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        fieldsBlock
                        figureLines
                        figureVerbButton
                        restBlock
                    }
                    .padding(16)
                }
            }
        }
        .task(id: item.id) {
            draftTitle = item.title
            draftCaption = item.caption ?? ""
            draftTags = (item.tags ?? []).joined(separator: ", ")
            draftURL = item.url ?? ""
            figureMessage = nil
            isLoaded = true
        }
    }

    /// The item's kind and its own fields: Title, Caption, Tags, URL.
    @ViewBuilder private var fieldsBlock: some View {
        Text(item.type == .group ? "Group" : item.isKeptOriginal ? "Original of an imported file" : kindLabel(item.kind))
            .font(.caption)
            .foregroundStyle(.secondary)

        // Its piece in read-through: the fields read (M2), as the item does.
        Group {
            LabeledContent("Title") {
                TextField("", text: $draftTitle, onCommit: commitTitle)
                    .textFieldStyle(.plain)
            }
            // A plain field like its neighbours, on the label's line, growing
            // to four lines as it is typed.
            LabeledContent("Caption") {
                TextField("", text: $draftCaption, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .onChange(of: draftCaption) { _, _ in commitCaption() }
            }
            LabeledContent("Tags") {
                TextField("comma-separated", text: $draftTags,
                          onCommit: commitTags)
                    .textFieldStyle(.plain)
            }
            if item.kind == .link {
                LabeledContent("URL") {
                    TextField("", text: $draftURL, onCommit: commitURL)
                        .textFieldStyle(.plain)
                }
            }
        }
        .disabled(Self.fieldsRead(readThrough: readThrough))
    }

    /// Why Bring Back is not offered, and what the verb last said.
    @ViewBuilder private var figureLines: some View {
        if let figureTree, let refusal = Self.bringBackRefusal(for: item, store: store, tree: figureTree) {
            Text(refusal)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let figureMessage {
            Text(figureMessage.text)
                .font(.caption)
                .foregroundStyle(figureMessage.isRefusal ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// *Use in Document* / *Bring Back to Figures*: an action, not metadata,
    /// so it stands in the folded row too.
    @ViewBuilder private var figureVerbButton: some View {
        if let figureTree, let verb = Self.figureVerb(for: item, store: store, tree: figureTree,
                                                     windowRefusesWrites: figureWritesRefused) {
            Button(verb.title) {
                figureMessage = nil
                Self.useInDocument(item, store: store, tree: figureTree,
                                   windowRefusesWrites: figureWritesRefused) { figureMessage = $0 }
            }
            // The verb flipping (a park, a return) retires what it said.
            .onChange(of: verb) { _, _ in figureMessage = nil }
        }
    }

    /// Versions, Citation, Added and Path.
    @ViewBuilder private var restBlock: some View {
        if let versionsKind = ResearchVersionsModel.kind(for: item, structure: store.manifest.structure), let documentStore {
            Divider()
            ResearchVersionsSection(store: documentStore, itemId: item.id, shareIsReadOnly: shareIsReadOnly,
                                    kind: versionsKind,
                                    noun: ResearchVersionsModel.noun(for: item, structure: store.manifest.structure,
                                                                     research: store.manifest.research),
                                    readThrough: readThrough,
                                    researchRefusal: documentStore.researchTextRefusal(itemId: item.id, in: store))
                .id(item.id)
        }
        if item.type != .group {
            Divider()
            // Keyed on the item: a selection change makes a fresh
            // section, so no commit of item A's draft can land on B.
            InspectorCitationSection(store: store, item: item)
                .id(item.id)
                .disabled(Self.fieldsRead(readThrough: readThrough))
            Divider()
        }
        if let added = item.addedAt {
            LabeledContent("Added") {
                Text(added, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        if let path = item.path {
            LabeledContent("Path") {
                HStack {
                    Text(path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                        .lineLimit(1)
                    Spacer()
                    Button("Show in Finder") {
                        guard let fullURL = try? store.resolvedProjectPath(path)
                        else { return }
                        NSWorkspace.shared.activateFileViewerSelecting(
                            [fullURL])
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }

    /// **Whether the panel's own fields read**: the item's piece is in
    /// read-through. One answer for Title, Caption, Tags, URL and Citation.
    static func fieldsRead(readThrough: ReadThroughRefusal?) -> Bool { readThrough != nil }

    /// Why *Bring Back to Figures* is not offered for `item`, named
    /// (`FigureActions.bringBackRefusal`); nil where it is, or isn't asked.
    static func bringBackRefusal(for item: ResearchItem, store: ProjectStore,
                                 tree: BinderTreeSectionsState) -> String? {
        FigureSectionVerbs(store: store, state: tree).bringBackRefusal(for: item)
    }

    // MARK: Toward Figures (report plan 8b Task 4)

    /// The row menu's verb (`FigureSectionVerbs.researchVerb`'s answer), as
    /// this panel asks it: the window's refusal as the right column observes it.
    static func figureVerb(for item: ResearchItem, store: ProjectStore, tree: BinderTreeSectionsState,
                           windowRefusesWrites: Bool) -> FigureActions.ResearchVerb? {
        FigureSectionVerbs(store: store, state: tree)
            .shared(report: { _ in }, windowRefusesWrites: windowRefusesWrites)
            .researchVerb(for: item, returning: tree.figureReturns[item.id])
    }

    /// *Use in Document* / *Bring Back to Figures* from the panel: the tree's
    /// helper, the figure revealed in the tree once drawn, what it says on
    /// this panel's line.
    @discardableResult
    static func useInDocument(_ item: ResearchItem, store: ProjectStore, tree: BinderTreeSectionsState,
                              windowRefusesWrites: Bool,
                              say: @escaping (FigureMessage) -> Void) -> Task<Void, Never> {
        FigureSectionVerbs(store: store, state: tree)
            .shared(report: { say(FigureMessage(text: $0, isRefusal: true)) },
                    notice: { say(FigureMessage(text: $0, isRefusal: false)) },
                    windowRefusesWrites: windowRefusesWrites)
            .useInDocument(item, definedLabels: tree.definedFigureLabels,
                           reveal: { tree.revealFigureWhenDrawn($0) })
    }

    private func kindLabel(_ kind: ResearchItem.AssetKind?) -> String {
        switch kind {
        case .image: return "Image"
        case .pdf:   return "PDF"
        case .document: return "Document"
        case .audio: return "Audio"
        case .link:  return "Link"
        case .table: return "Table"
        case .none:  return "Item"
        }
    }

    private func commitTitle() {
        Task {
            // The rename stands; what it left (a note's picture links, #148
            // D2) is said in the project's notice, as the tree says it; so is
            // a rename that failed (a save failure naming the stale links too).
            do {
                if let sentence = try await store.updateResearchItem(id: item.id, title: draftTitle).sentence {
                    MaughamEvent.postNotice(sentence, projectURL: store.url)
                }
            } catch {
                MaughamEvent.postNotice(error.localizedDescription, projectURL: store.url)
            }
        }
    }
    private func commitCaption() {
        Task {
            try? await store.updateResearchItem(id: item.id, caption: draftCaption)
        }
    }
    private func commitTags() {
        let tags = draftTags
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        Task {
            try? await store.updateResearchItem(id: item.id, tags: tags)
        }
    }
    private func commitURL() {
        Task {
            try? await store.updateResearchItem(id: item.id, url: draftURL)
        }
    }
}
