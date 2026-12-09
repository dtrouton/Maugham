import SwiftUI
import MaughamCore

/// Drill-down leaf: one chapter's notes. `Open` mode shows just the open notes;
/// `All` mode adds a dimmed RESOLVED section with status chips. Every row pushes
/// the unchanged `AnnotationDetailView`; resolved rows are read-only there (its
/// action buttons already hide for non-open annotations). Rows render only
/// pre-derived values (tripwire 4).
@MainActor
struct ChapterAnnotationsView: View {
    let chapter: ChapterAnnotations
    /// The shared store, so this leaf re-slices its chapter live on reload (a
    /// resolve elsewhere in the stack refreshes counts/sections in place instead
    /// of going stale until you pop to root). `@Observable`, so reading
    /// `store.projects` in the body re-renders on reload.
    let store: AnnotationsStore
    let projectId: ProjectId
    let projectURL: URL
    let recents: RecentsTracker
    let mode: AnnotationsMode
    var onResolved: () -> Void = {}

    /// Re-slice this chapter from the store (which holds all-status chapters) so
    /// a resolve elsewhere in the stack refreshes counts/sections in place; falls
    /// back to the pushed seed before the first observe / if absent.
    private var liveChapter: ChapterAnnotations {
        for project in store.projects {
            if let c = project.chapters.first(where: { $0.docId == chapter.docId }) { return c }
        }
        return chapter
    }

    var body: some View {
        List {
            if !liveChapter.maughamOpen.isEmpty {
                Section(header: Text("\(MaughamNotePresentation.groupHeading) (\(liveChapter.maughamOpen.count))")) {
                    ForEach(liveChapter.maughamOpen) { loaded in
                        maughamLink(loaded, resolved: false)
                    }
                }
            }
            if liveChapter.showsOpenSection {
            Section(header: Text("Open")) {
                if liveChapter.openSectionSaysNone {
                    Text("No open notes").foregroundStyle(.secondary)
                } else {
                    ForEach(liveChapter.open) { loaded in
                        noteLink(loaded, resolved: false)
                    }
                }
            }
            }
            if mode == .all && (!liveChapter.resolved.isEmpty || !liveChapter.maughamSettled.isEmpty) {
                Section(header: Text("Resolved")) {
                    ForEach(liveChapter.resolved) { loaded in
                        noteLink(loaded, resolved: true)
                    }
                    ForEach(liveChapter.maughamSettled) { loaded in
                        maughamLink(loaded, resolved: true)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(liveChapter.chapterTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func maughamLink(_ loaded: LoadedMaughamNote, resolved: Bool) -> some View {
        NavigationLink {
            MaughamNoteDetailView(
                note: loaded,
                projectURL: projectURL,
                postures: store.postures,
                onResolved: onResolved)
        } label: {
            MaughamNoteRow(loaded: loaded, dimmed: resolved)
        }
    }

    @ViewBuilder
    private func noteLink(_ loaded: LoadedAnnotation, resolved: Bool) -> some View {
        NavigationLink {
            AnnotationDetailView(
                annotation: loaded.annotation,
                projectId: projectId,
                projectURL: projectURL,
                docId: loaded.docId,
                recents: recents,
                postures: store.postures,
                figureTitle: DocumentClass.isFigureDocId(loaded.docId) ? liveChapter.chapterTitle : nil,
                figureReading: { [store, projectURL] in await store.figureReading(projectURL: projectURL) },
                onResolved: onResolved)
        } label: {
            NoteRow(annotation: loaded.annotation, dimmed: resolved)
        }
    }
}

/// One note row: kind icon + body preview + (for a resolved row) a status chip.
/// Drops the project name the old cross-project list carried — we're already
/// inside a project→chapter.
private struct NoteRow: View {
    let annotation: Annotation
    let dimmed: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: AnnotationsIcons.kindSymbol(annotation.kind))
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(annotation.body)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let label = AnnotationStatusChip.label(annotation.status),
                       let symbol = AnnotationStatusChip.symbol(annotation.status) {
                        Label(label, systemImage: symbol)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if annotation.isStale {
                        Text("stale")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.yellow.opacity(0.25), in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .opacity(dimmed ? 0.6 : 1)
    }
}

/// One of Maugham's notes in the list: title, then a one-line preview
/// (`MaughamNotePresentation.rowSubtitle`: the standing text, or the other
/// version once the paragraph has changed since), as `NoteRow` previews a
/// note. VoiceOver reads the title, then the same preview.
private struct MaughamNoteRow: View {
    let loaded: LoadedMaughamNote
    let dimmed: Bool

    var body: some View {
        let p = MaughamNotePresentation.make(loaded, disposeOffered: false)
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.triangle.merge")
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.rowTitle)
                Text(p.rowSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .opacity(dimmed ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.rowAccessibilityLabel)
    }
}
