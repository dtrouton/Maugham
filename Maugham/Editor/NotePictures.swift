import AppKit
import ImageIO
import MaughamCore

// The pictures drawn under a research note's picture lines while it is edited.
//
// The figure thumbnail's mechanism (`FigureThumbnailOverlay.swift`), with a
// note's own two answers:
//
// - WHICH LINES: `MarkdownBlockParser.soloImageLines`, the lines ⌘⇧P draws,
//   carried as `.notePicture` tokens so both paints and the overlay read one
//   list. A manuscript's `ProseMode` never makes them.
// - HOW MUCH ROOM: `FigureThumbnailLayout.reservedHeight` for a picture that
//   opens and none for one that does not (a chapter keeps the room and says
//   "Image not found"; a note's line just stays text). Whether it opens is
//   asked off the main thread, once per path, and remembered here, so a paint
//   reads memory only.
//
// So that nothing jumps: a path first met by a whole-document paint (the note
// opened, or was rewritten behind the editor) is given its room at once and
// loses it only if the picture will not open; a path the writer typed or
// pasted gets room only once it is known to open. Answers never move a line
// mid-burst: they wait for the settle, as a figure card does.

enum NotePictures {
    /// The path of a `.notePicture` token, or nil for any other.
    static func path(of token: Token, in text: NSString) -> String? {
        guard case .notePicture(let path) = token.kind,
              NSMaxRange(token.range) <= text.length else { return nil }
        return path
    }

    static func marks(in tokens: [Token], text: NSString) -> [FigureThumbnailLayout.Mark] {
        tokens.compactMap { token in
            path(of: token, in: text).map { .init(lineRange: token.range, path: $0) }
        }
    }

    /// Where the picture written `path` in the note at `notePath` is, by the
    /// rule the preview loads it with: under the note's own folder, and
    /// nowhere else (tripwire 58; both paths are synced text). Stats the file,
    /// so call it off the main thread.
    static func resolve(_ path: String, notePath: String,
                        projectURL: URL) -> FigureImageResolver.Outcome {
        let written = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        guard let note = try? SafeRelativePath.resolve(notePath, under: projectURL),
              let url = try? SafeRelativePath.resolve(written, under: note.deletingLastPathComponent())
        else { return .notLocal }
        // The file a link leads to: a pipe or a folder is never opened.
        let file = url.resolvingSymlinksInPath()
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { return .unreadable("there is no picture at \(path)") }
        return .file(file)
    }
}

/// Which of one note's pictures open, and so have room.
@MainActor
final class NotePictureAnswers {
    enum Answer { case expected, asked, opens, doesNot }

    /// More paths than this and the ones the note no longer names are dropped.
    nonisolated static let limit = 256

    /// Told once per batch of answers that moved any line's room.
    var onChange: (() -> Void)?
    private(set) var answers: [String: Answer] = [:]
    private(set) var running: Task<Void, Never>?
    private let resolve: FigureThumbnailStore.Resolve

    init(resolve: @escaping FigureThumbnailStore.Resolve) { self.resolve = resolve }

    func room(for path: String) -> CGFloat {
        switch answers[path] {
        case .expected, .opens: return FigureThumbnailLayout.reservedHeight
        case .asked, .doesNot, nil: return 0
        }
    }

    /// The note's paths now. One not met before is asked about, and until it
    /// is answered has room only when `expected`.
    func note(_ paths: [String], expected: Bool) {
        if answers.count > Self.limit {
            let named = Set(paths)
            answers = answers.filter { named.contains($0.key) }
        }
        for path in paths where answers[path] == nil { answers[path] = expected ? .expected : .asked }
        askTheRest()
    }

    /// The drawing's own look at a picture in view, which goes on noticing one
    /// that has gone or arrived (`FigureThumbnailStore.recheckInterval`).
    func heard(_ path: String, opens: Bool) {
        if set(path, opens: opens) { onChange?() }
    }

    func cancel() {
        onChange = nil
        running?.cancel()
        running = nil
    }

    /// One task at a time, every waiting path in it, so a note of ten
    /// pictures is re-laid out once.
    private func askTheRest() {
        guard running == nil else { return }
        let waiting = answers.keys.filter(isWaiting)
        guard !waiting.isEmpty else { return }
        let resolve = self.resolve
        running = Task { [weak self] in
            let opens = await Task.detached(priority: .userInitiated) {
                waiting.map { path -> Bool in
                    guard case .file(let url) = resolve(path) else { return false }
                    return FigureThumbnailStore.opens(url)
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.running = nil
            var moved = false
            // Not one the drawing has answered meanwhile (`heard`, a picture just
            // arrived from iCloud), nor one the note stopped naming: this look
            // is older than either.
            for (path, opens) in zip(waiting, opens) where self.isWaiting(path) && self.set(path, opens: opens) {
                moved = true
            }
            if moved { self.onChange?() }
            self.askTheRest()
        }
    }

    private func isWaiting(_ path: String) -> Bool {
        answers[path] == .expected || answers[path] == .asked
    }

    /// True when the path's room moved.
    private func set(_ path: String, opens: Bool) -> Bool {
        let before = room(for: path)
        answers[path] = opens ? .opens : .doesNot
        return room(for: path) != before
    }
}

extension EditorCoordinator {
    /// Whether this surface draws a note's pictures: its mode does, and it can
    /// find them. Only `ResearchNoteEditor` sets both.
    var showsNotePictures: Bool {
        figureImageResolver != nil && (mode as? ProseMode)?.drawsNotePictures == true
    }

    /// Whether anything is drawn under a line here, a figure or a note's picture.
    var showsLinePictures: Bool { showsFigureThumbnails || showsNotePictures }

    /// The lines something is drawn under. `figureThumbnailMarks` stays the
    /// figure lines alone: a note has none, whatever its text looks like.
    var linePictureMarks: [FigureThumbnailLayout.Mark] {
        guard showsNotePictures else { return figureThumbnailMarks }
        if let cached = notePictureMarksCache { return cached }
        guard let textView else { return [] }
        let marks = NotePictures.marks(in: lastTokens, text: textView.string as NSString)
        notePictureMarksCache = marks
        return marks
    }

    var hasLinePictures: Bool { showsNotePictures ? !linePictureMarks.isEmpty : hasFigureLines }

    /// The path on the text's last line when it is a picture with no newline
    /// after it (`figureTrailingRoom`). The marks answer while they describe
    /// this text; mid-edit the text is read, and parsed only when its last
    /// line looks like a picture.
    func trailingLinePicturePath(_ text: NSString) -> String? {
        guard showsNotePictures else { return FigureThumbnailLayout.trailingFigurePath(text) }
        guard text.length > 0 else { return nil }
        if !tokensDescribeAnEarlierText {
            return linePictureMarks.last.flatMap { NSMaxRange($0.lineRange) == text.length ? $0.path : nil }
        }
        let last = text.lineRange(for: NSRange(location: text.length - 1, length: 0))
        guard MarkdownBlockParser.matchSoloImage(
            text.substring(with: last).trimmingCharacters(in: .whitespaces)) != nil,
              let image = MarkdownBlockParser.soloImageLines(in: text as String).last,
              NSMaxRange(image.range) == text.length else { return nil }
        return image.path
    }

    private var pictureAnswers: NotePictureAnswers? {
        if notePictureAnswers == nil, let resolve = figureImageResolver {
            let made = NotePictureAnswers(resolve: resolve)
            made.onChange = { [weak self] in self?.notePictureRoomsMoved() }
            notePictureAnswers = made
        }
        return notePictureAnswers
    }

    /// Before a whole-document paint: the pictures it meets are expected.
    func expectNotePictures() {
        guard showsNotePictures else { return }
        pictureAnswers?.note(linePictureMarks.map(\.path), expected: true)
    }

    /// After a burst's settle paint: ask about a path the writer typed, give
    /// each line the room it should have now, and take it off a line that
    /// stopped being a picture without being edited.
    func settleNotePictures() {
        guard showsNotePictures else { return }
        let paths = linePictureMarks.map(\.path)
        // Asked too when the last picture has just gone, to take its room off.
        guard !paths.isEmpty || notePictureAnswers?.answers.isEmpty == false else { return }
        pictureAnswers?.note(paths, expected: false)
        refreshFigureRooms()
    }

    private func notePictureRoomsMoved() {
        guard !isDetached else { return }
        if isInTypingBurst {
            figureRoomsWaitForTheSettle = true
        } else {
            refreshFigureRooms()
        }
    }
}
