import Foundation
import MaughamCore

/// A file read, cut into its parts and written, ready for an `ImportPlan`. The
/// long work of an import is making one, which wants no actor.
struct ImportedFile: Sendable {
    /// What a piece's text depends on, and nothing else.
    struct Piece: Sendable, Equatable {
        /// The paragraphs written.
        var paragraphs: Range<Int>
        /// The paragraph left out of them because it is the title.
        var title: Int?
        var form: ImportPlan.Form = .prose
        var writesSceneBreaks = false
    }

    struct Part: Sendable {
        let paragraphs: Range<Int>
        let suggestsScript: Bool
        /// Written in the form it suggests.
        let piece: Piece
        let written: WrittenText
    }

    let source: ImportFile
    let document: ImportedDocument
    private(set) var parts: [Part] = []
    /// The paths images are written with until there are real ones, by id.
    private let placeholders: [String: String]
    /// The share each piece has of the document's limit, once for each writer.
    private let changeWork: (prose: Int, script: Int)

    /// Throws an `ImportRefusal`.
    init(reading file: ImportFile) throws { self.init(file, try ImportReaders.read(file)) }

    init(_ source: ImportFile, _ read: ImportedDocument) {
        self.source = source
        document = read.markingParts(fileName: source.name)
        placeholders = Dictionary(
            document.images.enumerated().map { ($1.id, "image-\($0 + 1).png") }, uniquingKeysWith: { first, _ in first })
        changeWork = (MarkdownWriter.changeWork(document), ScriptTextWriter.changeWork(document))
        // A file with nothing in it is still a row, which says so.
        let ranges = document.parts.isEmpty ? [0..<0] : document.parts.map(\.paragraphs)
        parts = ranges.map { range in
            let isScript = ScriptShape.suggests(document, range)
            var piece = piece(range).piece
            piece.form = isScript ? .script : .prose
            return Part(paragraphs: range, suggestsScript: isScript, piece: piece, written: write(piece))
        }
    }

    /// The piece `range` makes, in prose, with the title it gives itself.
    func piece(_ range: Range<Int>) -> (piece: Piece, title: String?) {
        guard let title = document.title(of: range, fileName: source.name) else { return (Piece(paragraphs: range), nil) }
        guard let n = title.paragraph else { return (Piece(paragraphs: range), title.text) }
        let rest = (n + 1)..<range.upperBound
        // A file that is one line has it for its text too.
        if range == document.paragraphs.indices, isEmpty(rest) { return (Piece(paragraphs: range), title.text) }
        return (Piece(paragraphs: rest, title: n), title.text)
    }

    func isEmpty(_ range: Range<Int>) -> Bool {
        document.paragraphs[range].allSatisfy { $0.isBlank || $0.role == .possibleSceneBreak }
    }

    /// `imagePath` is `MarkdownWriter.Options`'; without it images are written
    /// with a path that stands for the one they will have.
    func write(_ piece: Piece, imagePath: (@Sendable (String) -> String?)? = nil) -> WrittenText {
        var options = MarkdownWriter.Options()
        options.writesPossibleSceneBreaks = piece.writesSceneBreaks
        options.imagePath = imagePath ?? { [placeholders] in placeholders[$0] }
        var out: WrittenText
        switch piece.form {
        case .prose:
            options.documentChangeWork = changeWork.prose
            out = MarkdownWriter.write(document, paragraphs: piece.paragraphs, options: options)
        case .script:
            options.documentChangeWork = changeWork.script
            out = ScriptTextWriter.write(document, paragraphs: piece.paragraphs, options: options)
        }
        if let title = piece.title { addWhatIsOnTheTitle(title, of: piece, to: &out) }
        return out
    }

    /// A title is plain words. Its comments become the piece's own; its changes,
    /// links and notes have nowhere to go, and are told.
    private func addWhatIsOnTheTitle(_ title: Int, of piece: Piece, to out: inout WrittenText) {
        let runs = document.paragraphs[title].runs
        let notes = Set(document.footnotes(shownIn: title..<(title + 1))).subtracting(document.footnotes(shownIn: piece.paragraphs))
        let inNotes = notes.sorted().flatMap { document.footnotes[$0] ?? [] }
        var seen = Set(out.comments.map(\.comment))
        out.comments = (runs + inNotes).flatMap(\.comments).filter { seen.insert($0).inserted }
            .map { WrittenComment(comment: $0, paragraph: nil, range: nil) } + out.comments
        out.losses.add(.changes, count: TextPlacer.changes(in: runs).count, words: TextPlacer.insertedWords(in: runs))
        out.losses.add(.links, count: Set(runs.compactMap(\.link)).count)
        out.losses.add(.footnotes, count: notes.count, words: WordText.words(inNotes.map(\.text).joined()))
    }
}
