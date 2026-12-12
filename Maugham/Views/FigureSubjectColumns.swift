import SwiftUI
import AppKit
import MaughamCore

// MARK: - Where a figure subject lands

extension ProjectWindow {

    /// **What the window does about a subject that names a figure** (report
    /// plan 8a Task 5) — `ResearchSubjectPlacement`'s three-way answer, read
    /// by BOTH columns for the same reason: one value, so the centre and the
    /// right column cannot disagree about whether the subject is in force.
    ///
    /// - `takesTheCentre` — the figure is the subject's `open`: the centre
    ///   column shows it.
    /// - `pulledUp` — the figure is the subject's `beside`: the right
    ///   column shows it, revealed by `revealResearchColumn`, and the centre
    ///   (the canvas's one mount included) is left alone.
    /// - `nothingMoves` — no figure in either place.
    enum FigureSubjectPlacement: Equatable {
        case takesTheCentre(String)
        case pulledUp(String)
        case nothingMoves

        /// The figure the CENTRE column shows, or `nil`.
        var centreFigureID: String? {
            if case .takesTheCentre(let id) = self { return id }
            return nil
        }

        /// The figure the RIGHT column shows (beside the canvas), or `nil`.
        var besideFigureID: String? {
            if case .pulledUp(let id) = self { return id }
            return nil
        }
    }

    /// Pure and exhaustive over its inputs, asked of the subject's two places
    /// as `researchSubjectPlacement` asks: a figure in `open` takes the centre
    /// (a figure is manuscript content), one in `beside` shows in the right
    /// column.
    static func figureSubjectPlacement(subject: WindowSubject) -> FigureSubjectPlacement {
        if let id = subject.open.figureID { return .takesTheCentre(id) }
        if let id = subject.beside?.figureID { return .pulledUp(id) }
        return .nothingMoves
    }
}

/// **What a figure subject shows** (report plan 8a Task 6), in the centre and
/// in the right column beside the canvas alike: a table's grid (`FigureCentreGrid`, one mount
/// per figure), read-only where one of the figure's pieces is in
/// read-through (`ReadThroughGate`); an image, its picture large (`FigureImageSubject`);
/// anything else — a kind from a later build, a window with no session —
/// its name and number.
struct FigureSubjectSurface: View {
    let figureID: String
    let store: ProjectStore
    let documentStore: DocumentStore
    let figureWindows: FigureWindows?
    let presence: FigureGridPresence
    let listing: FigureListingModel
    let control: EditorControl
    /// The window's read-through gate, asked of this figure.
    let readThrough: ReadThroughGate
    let window: NSWindow?

    /// The image figure's picture, resolved by a `.task` (the op log names it,
    /// `FigureImageFile`), never in a body pass (tripwire 4); tagged with the
    /// figure it was resolved for, so another figure never shows it.
    @State private var picture: ResolvedPicture?

    struct ResolvedPicture: Equatable {
        let figureID: String
        let url: URL?
    }

    /// One resolution per figure and per move of the figures' state.
    private struct PictureKey: Equatable {
        let figureID: String
        let revision: Int
        let isImage: Bool
    }

    /// What a figure subject shows: pure over the record, whether the window
    /// has figure windows and the resolved picture (nil until the task lands).
    enum Shows: Equatable {
        case grid
        case image(URL)
        case nameAndNumber
    }

    static func shows(_ record: FigureRecord?, hasFigureWindows: Bool, pictureURL: URL?) -> Shows {
        switch record?.kind {
        case .table?:
            return hasFigureWindows ? .grid : .nameAndNumber
        case .image?:
            guard let pictureURL else { return .nameAndNumber }
            return .image(pictureURL)
        case .unknown?, nil:
            return .nameAndNumber
        }
    }

    var body: some View {
        let record = store.manifest.figures?.first(where: { $0.id == figureID })
        let pictureURL = picture?.figureID == figureID ? picture?.url : nil
        let isImage = record?.kind == .image
        // Only a picture watches the figures' state; a grid never re-asks. The
        // key is the revision, not the image hash: the hash is in the folded
        // state, which only the async read holds, so a bump costs one cached read.
        let revision = isImage ? documentStore.figureRevision : 0
        Group {
            switch Self.shows(record, hasFigureWindows: figureWindows != nil, pictureURL: pictureURL) {
            case .grid:
                if let figureWindows {
                    FigureCentreGrid(
                        figureId: figureID, store: store, documentStore: documentStore,
                        figureWindows: figureWindows, presence: presence, listing: listing,
                        typography: control.typography,
                        // One of the figure's pieces in read-through: the gate's one rule.
                        readThrough: readThrough.refusal(.figure(figureID)),
                        shareIsReadOnly: control.shareIsReadOnly, window: window)
                        .id(figureID)
                }
            case .image(let url):
                if let record {
                    FigureImageSubject(record: record, fileURL: url, listing: listing)
                        .task(id: figureID) { figureWindows?.dropPendingCell(for: figureID) }
                }
            case .nameAndNumber:
                // No grid will mount: a travel's cell waits for nothing (final review I2).
                FigureSubjectPlaceholder(figureID: figureID, listing: listing)
                    .task(id: figureID) { figureWindows?.dropPendingCell(for: figureID) }
            }
        }
        .task(id: PictureKey(figureID: figureID, revision: revision, isImage: isImage)) {
            guard isImage else { return }
            let url = await documentStore.figureImageFile(figureID)
            if Task.isCancelled { return }
            picture = ResolvedPicture(figureID: figureID, url: url)
        }
    }
}

/// **An image figure, large** (read-only): the picture, then its number and
/// name. The file is the one its op log names (`FigureImageFile`).
struct FigureImageSubject: View {
    let record: FigureRecord
    let fileURL: URL
    let listing: FigureListingModel

    var body: some View {
        let number = listing.row(forFigureId: record.id)?.number ?? FigureListing.unusedNumber
        VStack(spacing: 8) {
            ImagePreview(fileURL: fileURL)
            Text("\(number) \u{00B7} \(record.name)")
                .foregroundStyle(.secondary)
                .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// **A figure's name and number** where nothing larger can be shown (a kind
/// from a later build, a path outside the book, no session): "—" when the
/// registry has no such row.
struct FigureSubjectPlaceholder: View {
    let figureID: String
    let listing: FigureListingModel

    var body: some View {
        let row = listing.row(forFigureId: figureID)
        VStack(spacing: 6) {
            Text(row?.name ?? "—").font(.title3)
            Text(row?.number ?? "—").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
