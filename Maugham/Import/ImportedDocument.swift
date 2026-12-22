import Foundation
import MaughamCore

/// One file as its reader understood it: what every reader fills in and every
/// writer reads. A value with no paths and no stores in it. Readers record what
/// they find, and leave the writer's choices (a possible scene break, where a
/// piece starts) as facts here.
struct ImportedDocument: Sendable, Equatable {
    var paragraphs: [ImportedParagraph] = []
    /// By id. A break in the runs separates a note's own paragraphs.
    var footnotes: [String: [ImportedRun]] = [:]
    var images: [ImportedImage] = []
    var comments: [ImportedComment] = []
    var changes: [ImportedChange] = []
    var losses = ImportLosses()
    /// The format of a file that is a manuscript already, whose paragraphs are
    /// all `.verbatim`.
    var manuscriptFormat: DocumentFormat?

    /// The parts the reader marked, in order, covering every paragraph. A file
    /// with no marks is one part.
    var parts: [ImportedPart] {
        guard !paragraphs.isEmpty else { return [] }
        var starts = paragraphs.indices.filter { paragraphs[$0].startsPart != nil }
        if starts.first != 0 { starts.insert(0, at: 0) }
        return starts.enumerated().map { n, start in
            let end = n + 1 < starts.count ? starts[n + 1] : paragraphs.count
            let titled = paragraphs[start].role.isTitleOrHeading
            return ImportedPart(paragraphs: start..<end, mark: paragraphs[start].startsPart,
                                title: titled ? paragraphs[start].plainText : nil)
        }
    }

    /// The footnotes marked in the text `range` shows, once each, as they come.
    func footnotes(shownIn range: Range<Int>) -> [String] {
        var seen: Set<String> = []
        return paragraphs[range].flatMap(\.allRuns).filter { $0.isShown(accepting: []) }.compactMap(\.footnote)
            .filter { footnotes[$0] != nil && seen.insert($0).inserted }
    }

    /// `raw` without its blank paragraphs, and with a `.possibleSceneBreak`
    /// where a run of them is clearly longer than the file's usual spacing
    /// (the commonest run between two paragraphs): any at all in a file that
    /// uses none, otherwise at least two more than usual. Blanks beside a
    /// title, a heading, a break or a new part are layout and mark nothing.
    ///
    /// Two paragraphs with no blank between are kept as following on, for a
    /// script, where that is what makes a speech. Where fewer than one gap in
    /// ten is blank, blanks are not what sets the file's paragraphs apart (its
    /// layout is), and none follows on.
    static func settlingBlanks(_ raw: [ImportedParagraph]) -> [ImportedParagraph] {
        var kept: [(paragraph: ImportedParagraph, blanksBefore: Int)] = []
        var blanks = 0
        var mark: ImportedPart.Mark?
        for var paragraph in raw {
            if paragraph.isBlank {
                blanks += 1
                mark = mark ?? paragraph.startsPart
                continue
            }
            paragraph.startsPart = paragraph.startsPart ?? mark
            kept.append((paragraph, blanks))
            blanks = 0
            mark = nil
        }
        var tally: [Int: Int] = [:]
        for entry in kept.dropFirst() { tally[entry.blanksBefore, default: 0] += 1 }
        let usual = tally.min { ($1.value, $0.key) < ($0.value, $1.key) }?.key ?? 0
        let long = usual == 0 ? 1 : usual + 2
        let usesBlanks = (kept.count - 1 - tally[0, default: 0]) * 10 >= kept.count - 1

        var out: [ImportedParagraph] = []
        for (n, var entry) in kept.enumerated() {
            entry.paragraph.followsOn = n > 0 && usesBlanks && entry.blanksBefore == 0
            if n > 0, entry.blanksBefore >= long, entry.paragraph.startsPart == nil,
               !entry.paragraph.role.standsApart, !kept[n - 1].paragraph.role.standsApart {
                out.append(ImportedParagraph(role: .possibleSceneBreak))
            }
            out.append(entry.paragraph)
        }
        return out
    }
}

/// A stretch of paragraphs the file itself sets apart.
struct ImportedPart: Sendable, Equatable {
    /// How the file marked where it starts.
    enum Mark: Sendable, Equatable {
        case pageBreak, sectionBreak, heading
        /// A line that is only a chapter label (`ChapterLabel`).
        case label
    }

    let paragraphs: Range<Int>
    /// Nil for the start of a file that marks nothing there.
    let mark: Mark?
    /// Its first paragraph's text, when that is a title or a heading. That
    /// paragraph stays in `paragraphs`: whoever uses it as a piece's title
    /// starts the piece's text one later, and joining two parts loses nothing.
    let title: String?
}

struct ImportedParagraph: Sendable, Equatable {
    enum Role: Sendable, Equatable {
        case body
        /// A Title style: a heading of the first level when written.
        case title
        case heading(level: Int)
        /// `level` counts from 0; `number` is nil for a bullet.
        case listItem(level: Int, number: Int?)
        case quote
        case sceneBreak
        /// Blank space that may be a scene break. Written only if asked for.
        case possibleSceneBreak
        /// Rows of cells; the first row is the header. `runs` is unused.
        case table(rows: [[[ImportedRun]]])
        /// A picture on its own; `runs` are its caption. One inside a line of
        /// text is recorded as a paragraph after it.
        case image(id: String)
        /// A paragraph of a file that is a manuscript already
        /// (`manuscriptFormat`). It holds no blank line.
        case verbatim

        var isTitleOrHeading: Bool {
            switch self {
            case .title, .heading: return true
            case .body, .listItem, .quote, .sceneBreak, .possibleSceneBreak, .table, .image, .verbatim: return false
            }
        }

        /// Blanks around one of these are layout, never a scene break.
        var standsApart: Bool {
            switch self {
            case .title, .heading, .sceneBreak, .possibleSceneBreak, .table, .image: return true
            case .body, .listItem, .quote, .verbatim: return false
            }
        }
    }

    var role: Role = .body
    var runs: [ImportedRun] = []
    /// Set where the file starts a new part here.
    var startsPart: ImportedPart.Mark?
    /// Straight under the paragraph before it, with no blank line between.
    var followsOn = false

    /// Every run, a table's cells included.
    var allRuns: [ImportedRun] {
        if case .table(let rows) = role { return rows.flatMap { $0.flatMap { $0 } } }
        return runs
    }

    /// The text the original shows, without insertions not yet accepted.
    var plainText: String {
        allRuns.filter { $0.isShown(accepting: []) }.map(\.text).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nothing in it but space. Text inserted and not yet accepted counts as
    /// something, so its change is not lost with it.
    var isBlank: Bool {
        switch role {
        case .sceneBreak, .possibleSceneBreak, .image: return false
        case .body, .title, .heading, .listItem, .quote, .table, .verbatim:
            return allRuns.allSatisfy {
                $0.footnote == nil && $0.text.unicodeScalars.allSatisfy(MarkdownInline.isSpace)
            }
        }
    }
}

/// Text of one look. A run ends wherever any of these change.
struct ImportedRun: Sendable, Equatable {
    /// Whether the original shows this text, for a change not yet accepted.
    enum Revision: Sendable, Equatable {
        case inserted(change: String)
        case deleted(change: String)
    }

    /// Any line-break character in it is a break inside the paragraph; two
    /// together are a paragraph break.
    var text: String
    var traits: EmphasisTraits = []
    var underlined = false
    var link: String?
    /// A footnote's mark, by the note's id. `text` is then empty.
    var footnote: String?
    /// The comments whose words these are. One made at a point, on no words,
    /// goes on the word before it.
    var comments: [String] = []
    var revision: Revision?

    /// Whether the text shows once the changes in `accepting` are accepted.
    func isShown(accepting: Set<String>) -> Bool {
        switch revision {
        case nil: return true
        case .inserted(let change): return accepting.contains(change)
        case .deleted(let change): return !accepting.contains(change)
        }
    }
}

struct ImportedImage: Sendable, Equatable {
    let id: String
    let data: Data
    /// Lower case, without the dot.
    let fileExtension: String
}

struct ImportedComment: Sendable, Equatable {
    struct Reply: Sendable, Equatable {
        let author: String
        let date: Date?
        let text: String
    }
    let id: String
    let author: String
    let date: Date?
    let text: String
    var replies: [Reply] = []
    var isResolved = false
}

/// A tracked change not yet accepted. A replacement is one change: the deleted
/// runs and the inserted runs carry the same id.
struct ImportedChange: Sendable, Equatable {
    let id: String
    let author: String
    let date: Date?
}

/// Something the writer is told did not come across as it was.
struct ImportLoss: Sendable, Equatable {
    enum Kind: Sendable, Equatable, CaseIterable {
        // Found by a reader.
        case textBoxes, drawings, headersAndFooters, formatting, resolvedComments, tables
        case cutOff, joinedLines
        /// Text the original marks as not to be shown.
        case hiddenText
        /// Comments on text that was itself left out.
        case comments
        /// Tracked changes that cannot be offered as suggestions: a change of
        /// look, a table's row, two paragraphs of different kinds made one, or more
        /// than `MarkdownWriter` can place.
        case changes
        /// Characters of a picture font with no counterpart in ordinary text.
        case symbols
        /// Whole parts kept in another format, or in another file.
        case embedded
        // Found by `MarkdownWriter`.
        /// Underlined stretches written as italic.
        case underline
        /// Typed text that would read as Markdown or Fountain, where the grammar
        /// has no silent escape: a backslash, a space or, in a script, the `!`
        /// that makes a line plain action was added, and it shows.
        case typedMarks
        /// Typed list markers held as text by a non-breaking space. Nothing shows.
        case typedLists
        /// Two emphases touching with no space between, made one.
        case emphasis
        /// Breaks inside a heading, a table cell, a caption or a link.
        case lineBreaks
        /// Links written as their text alone.
        case links
        /// Footnote marks with no note, or in text not yet accepted; in a
        /// script, notes written as text at its end.
        case footnotes
        case images
        /// Told as: "Maugham couldn’t check this file for footnotes, comments or
        /// headers." An old Word file whose own tables could not be read.
        case unchecked
        /// List items below the first level, which publish as one level.
        case nestedLists
        /// Numbered lists that do not start at 1, which publish from 1.
        case listNumbers
    }
    let kind: Kind
    var count: Int
    /// The words lost with it; 0 when no word was.
    var words = 0
}

/// Losses by kind, in the order first met.
struct ImportLosses: Sendable, Equatable {
    private(set) var all: [ImportLoss] = []

    mutating func add(_ kind: ImportLoss.Kind, count: Int = 1, words: Int = 0) {
        guard count > 0 else { return }
        if let i = all.firstIndex(where: { $0.kind == kind }) {
            all[i].count += count
            all[i].words += words
        } else {
            all.append(ImportLoss(kind: kind, count: count, words: words))
        }
    }

    mutating func add(_ other: ImportLosses) {
        for loss in other.all { add(loss.kind, count: loss.count, words: loss.words) }
    }

    func count(_ kind: ImportLoss.Kind) -> Int {
        all.first { $0.kind == kind }?.count ?? 0
    }
}

/// Why a file has no document, in words the writer reads.
enum ImportRefusal: Error, Sendable, Equatable, CaseIterable {
    case notWord, damaged, passwordProtected, tooLarge, tooDeep
    case notText, pagesDocument, finalDraft

    var message: String {
        switch self {
        case .notWord: return "This is not a Word document, whatever its name says."
        case .damaged: return "This file is damaged and could not be read."
        case .passwordProtected: return "It is protected by a password. Save a copy without one and import that."
        case .tooLarge: return "It is too large to read."
        case .tooDeep: return "Its contents are nested deeper than any document’s, so it was not read."
        case .notText: return "Maugham can’t read this: it is neither text nor a document it knows."
        case .pagesDocument: return "Maugham can’t read Pages files. In Pages, choose File ▸ Export To ▸ Word, and import that."
        case .finalDraft: return "Maugham does not read Final Draft files yet."
        }
    }
}
