import Foundation
import MaughamCore

/// The notes a text's comments and tracked changes become, worked out from the
/// file alone. What lands and what a copy is judged by both come from here, so a
/// second import of a file is known by its notes.
///
/// A comment is one note, on the first paragraph it covers. A change is a
/// suggestion for each place it touches, unless it adds, takes out, joins or
/// splits paragraphs. No suggestion can do that and be taken back: accepting an
/// empty one leaves an empty paragraph, and one that makes two paragraphs of one
/// is put back only in the first of them once anything else is typed. The whole
/// of such a change is one comment, with its words in it.
struct ImportNotes: Sendable, Equatable {

    struct Note: Sendable, Equatable {
        /// As the file has it. `ImportNames` says what may be shown.
        let author: String
        /// Into `WrittenText.paragraphs`; nil for the piece as a whole.
        let paragraph: Int?
        /// Nil for the paragraph as a whole.
        var span: SpanAnchor?
        let body: String
        /// What a suggestion puts in place of the span, or of the paragraph.
        /// Nil for a comment.
        var replacement: String?
        /// The start of what it is about: a comment's words as the file has
        /// them, a change's as they are written.
        var about = ""

        var isChange: Bool { replacement != nil || body.hasPrefix(ImportNotes.changeLead) }

        /// What it says where it cannot stand on its words.
        func unplacedBody(in written: WrittenText) -> String {
            guard let paragraph, written.paragraphs.indices.contains(paragraph) else { return body }
            let on = "On: “\(ImportNotes.opening(span?.quote ?? written.paragraphs[paragraph]))”"
            return ([body, on] + (replacement.map { ["It puts this in its place:", ImportNotes.plain($0)] } ?? [])).joined(separator: "\n\n")
        }
    }

    /// What one piece takes, so that no file can fill the project's history.
    struct Limits: Sendable {
        /// Measured 2026-12-22, optimised, on paragraphs of 500 characters:
        /// 2,000 comments take 11 seconds to add and 5,000 a minute, since each
        /// line is checked against the whole log so far. The main actor is held
        /// for 20 and 46 milliseconds at the longest.
        var notes = 5_000
        /// Of one note's body.
        var body = 10_000
        /// UTF-16 of all of them, each with the paragraph it is on, which its
        /// line in the op log holds.
        var characters = 4_000_000
    }

    private(set) var notes: [Note] = []
    /// What is not here as it was, in sentences.
    private(set) var problems: [String] = []
    /// Past the limits.
    private(set) var leftOut = 0

    init(_ written: WrittenText, of document: ImportedDocument, in paragraphs: Range<Int>, limits: Limits = Limits()) {
        guard !(written.comments.isEmpty && written.changes.isEmpty) else { return }
        var builder = Builder(written: written, limits: limits)
        builder.addComments(document, paragraphs)
        let structural = builder.addChanges(document)
        notes = builder.notes
        leftOut = builder.leftOut
        if structural > 0 { problems.append(Self.notSuggestions(structural)) }
        if builder.shared > 0 {
            problems.append(builder.shared == 1 ? "1 note holds changes by more than one person, because their words overlap."
                : "\(builder.shared) notes hold changes by more than one person, because their words overlap.")
        }
        if builder.cut > 0 {
            problems.append(builder.cut == 1 ? "1 note was too long and was cut. The file has all of it."
                : "\(builder.cut) notes were too long and were cut. The file has all of them.")
        }
        if leftOut > 0 {
            problems.append("\(leftOut) \(leftOut == 1 ? "comment or change was" : "comments and changes were") left out, because there are "
                + "more than one piece can take. The file has \(leftOut == 1 ? "it" : "them").")
        }
    }

    static func notSuggestions(_ count: Int) -> String {
        (count == 1 ? "1 change is a comment here and not a suggestion" : "\(count) changes are comments here and not suggestions")
            + ", because a suggestion can’t add, take out, join or split paragraphs."
    }

    static func unplaced(_ count: Int) -> String {
        (count == 1 ? "1 change is a note on the whole piece" : "\(count) changes are notes on the whole piece")
            + ", because Maugham could not find the words again."
    }

    // MARK: - In a research note

    /// Them all as the end of a note, in Markdown: under a line and a heading
    /// of their own, the words each is about as a quotation and what was said
    /// below it, under a name. Everything from the file goes through
    /// `MarkdownWriter`, so none of it can end the list or read as a mark.
    func listed(_ names: ImportNames) -> String {
        // A line that is only marks would be written as a break, which is the list's own.
        func lines(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline).map { $0.allSatisfy { "-*_ \t".contains($0) } ? "“\($0)”" : String($0) }
        }
        let hasChanges = notes.contains { $0.isChange }, hasComments = notes.contains { !$0.isChange }
        let heading = hasChanges && hasComments ? "Comments and changes in the file" : hasChanges ? "Changes in the file" : "Comments in the file"
        var document = ImportedDocument()
        document.paragraphs = [ImportedParagraph(role: .sceneBreak), ImportedParagraph(role: .heading(level: 2), runs: [ImportedRun(text: heading)])]
        for note in notes {
            let about = note.isChange ? ImportText.shown(note.about) : note.about
            if !about.isEmpty { document.paragraphs.append(ImportedParagraph(role: .quote, runs: [ImportedRun(text: about)])) }
            var said = lines(note.body).map { note.isChange ? ImportText.shown($0) : $0 }
            if let new = note.replacement.map(ImportText.shown) {
                said += new.allSatisfy(\.isWhitespace) ? ["It takes this out."] : ["It puts this in its place:"] + lines(new)
            }
            for (n, line) in said.enumerated() {
                let by = n == 0 ? [ImportedRun(text: names.name(for: note.author) + ":", traits: .bold), ImportedRun(text: " ")] : []
                document.paragraphs.append(ImportedParagraph(runs: by + [ImportedRun(text: line)]))
            }
        }
        return MarkdownWriter.write(document).text
    }

    // MARK: - In words

    static let changeLead = "A change made in the file"

    /// The day as the file has it, the same on every Mac and in every zone, so
    /// that one comment always reads alike.
    static func day(_ date: Date?) -> String? {
        guard let date else { return nil }
        let day = Calendar.utc.dateComponents([.year, .month, .day], from: date)
        guard let y = day.year, let m = day.month, let d = day.day, (1...12).contains(m) else { return nil }
        return "\(d) \(["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][m - 1]) \(y)"
    }

    /// The start of a text, on one line.
    static func opening(_ text: String, _ length: Int = 80) -> String {
        let start = text.prefix(length * 8)
        let line = start.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > length || start.endIndex < text.endIndex ? line.prefix(length).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    /// Text from a file with nothing in it but what it shows: no control or
    /// direction characters, one kind of line end, and no mark Maugham reads.
    static func plain(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var ends = 0
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            if scalar != "\t", CharacterSet.newlines.contains(scalar) {
                ends += 1
                if ends <= 2 { out.append("\n") }
                continue
            }
            switch scalar.properties.generalCategory {
            case .control where scalar != "\t": continue
            // Joiners are part of some scripts and of many emoji.
            case .format where scalar != "\u{200C}" && scalar != "\u{200D}": continue
            default: break
            }
            if !scalar.properties.isWhitespace { ends = 0 }
            out.append(scalar)
        }
        return String(out).replacingOccurrences(of: "<!--", with: "<! --").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Building

    private struct Builder {
        let written: WrittenText
        let limits: Limits
        var notes: [Note] = []
        var cut = 0
        var leftOut = 0
        /// Changes by several people that are one note.
        var shared = 0
        private var characters = 0

        init(written: WrittenText, limits: Limits) {
            self.written = written
            self.limits = limits
        }

        /// Whether there is room for a note on `paragraph` with this much of its own.
        private mutating func takes(_ paragraph: Int?, _ own: Int, _ count: Int = 1) -> Bool {
            let size = own + (paragraph.map { written.paragraphs[$0].utf16.count } ?? 0)
            guard notes.count < limits.notes, characters + size <= limits.characters else { leftOut += count; return false }
            characters += size
            return true
        }

        private mutating func bounded(_ body: String) -> String {
            guard body.unicodeScalars.count > limits.body else { return body }
            cut += 1
            return String(String.UnicodeScalarView(body.unicodeScalars.prefix(limits.body))) + "… (The file has the rest.)"
        }

        private func span(_ range: Range<Int>?, _ paragraph: Int?) -> SpanAnchor? {
            guard let range, let paragraph, !range.isEmpty else { return nil }
            let span = written.anchor(range, in: paragraph)
            return span.quote.allSatisfy(\.isWhitespace) ? nil : span
        }

        private func about(_ paragraph: Int?, _ span: SpanAnchor?) -> String {
            opening(span?.quote ?? paragraph.map { written.paragraphs[$0] } ?? "", 200)
        }

        // MARK: Comments

        mutating func addComments(_ document: ImportedDocument, _ paragraphs: Range<Int>) {
            var order: [String] = []
            var places: [String: (first: WrittenComment, paragraphs: Int)] = [:]
            for place in written.comments {
                if let known = places[place.comment] {
                    let first = known.first.range == nil && place.range != nil ? place : known.first
                    places[place.comment] = (first, known.paragraphs + (place.range == nil ? 0 : 1))
                } else {
                    order.append(place.comment)
                    places[place.comment] = (place, place.range == nil ? 0 : 1)
                }
            }
            let own = Dictionary(document.comments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let words = order.isEmpty ? [:] : ImportNotes.words(in: document, paragraphs)
            for id in order {
                // One that is resolved is told by its reader.
                guard let place = places[id], let comment = own[id], !comment.isResolved else { continue }
                let said = comment.text.utf16.count + comment.replies.reduce(0) { $0 + $1.text.utf16.count }
                guard takes(place.first.paragraph, min(said, limits.body)) else { continue }
                var about: String?
                if place.paragraphs > 1 {
                    about = "On \(place.paragraphs) paragraphs, from here."
                } else if place.first.range == nil, let said = words[id], !said.text.isEmpty {
                    about = "\(said.isInserted ? "On words that are only in a change" : "On"): “\(opening(said.text))”"
                }
                notes.append(Note(author: comment.author, paragraph: place.first.paragraph, span: span(place.first.range, place.first.paragraph),
                                  body: bounded(ImportNotes.body(of: comment, about: about)), about: opening(words[id]?.text ?? "", 200)))
            }
        }

        // MARK: Changes

        /// Answers how many could only be comments. Changes joined anywhere are
        /// one all through the piece.
        mutating func addChanges(_ document: ImportedDocument) -> Int {
            var head: [String: String] = [:]
            func find(_ id: String) -> String {
                var id = id
                while let next = head[id], next != id { id = next }
                return id
            }
            var order: [String] = []
            for change in written.changes {
                for id in [change.change] + change.joined {
                    if head[id] == nil { head[id] = id; order.append(id) }
                    let mine = find(id), first = find(change.change)
                    if mine != first { head[mine] = first }
                }
            }
            var effects: [String: [WrittenChange]] = [:], members: [String: [ImportedChange]] = [:]
            for change in written.changes { effects[find(change.change), default: []].append(change) }
            let own = Dictionary(document.changes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for id in order { members[find(id), default: []].append(own[id] ?? ImportedChange(id: id, author: "", date: nil)) }
            var structural = 0
            for id in order {
                guard let each = effects[id], let by = members[id] else { continue }
                let lead = lead(by)
                if each.contains(where: { $0.changesParagraphs($0.paragraph.map { written.paragraphs[$0] }) }) {
                    let first = each[0].paragraph
                    let said = each.reduce(0) { $0 + size($1) }
                    guard takes(first, min(said, limits.body), by.count) else { continue }
                    structural += by.count
                    var on: SpanAnchor?
                    if case .replace(let range, _, false) = each[0].effect { on = span(range, first) }
                    notes.append(Note(author: by[0].author, paragraph: first, span: on,
                                      body: bounded(([lead] + described(each)).joined(separator: "\n\n")), about: about(first, on)))
                    continue
                }
                for (n, change) in each.enumerated() {
                    guard case .replace(let range, let with, let isWhole) = change.effect,
                          takes(change.paragraph, size(change), n == 0 ? by.count : 0) else { continue }
                    let on = isWhole ? nil : span(range, change.paragraph)
                    notes.append(Note(author: by[0].author, paragraph: change.paragraph, span: on,
                                      body: each.count == 1 ? lead : "\(lead) Part \(n + 1) of \(each.count).", replacement: with,
                                      about: about(change.paragraph, on)))
                }
            }
            return structural
        }

        /// When it was made, and by whom else where several are taken together.
        private mutating func lead(_ by: [ImportedChange]) -> String {
            var signed: [String] = []
            for change in by {
                let sign = ImportNames.cleaned(change.author) + (ImportNotes.day(change.date).map { ", \($0)" } ?? "")
                if !signed.contains(sign) { signed.append(sign) }
            }
            if Set(by.map(\.author)).count > 1 {
                shared += 1
                let more = signed.count > 6 ? " and \(signed.count - 6) more" : ""
                return "\(changeLead) by more than one person: \(signed.prefix(6).joined(separator: "; "))\(more)."
            }
            return changeLead + (ImportNotes.day(by[0].date).map { ", \($0)." } ?? ".")
        }

        private func size(_ change: WrittenChange) -> Int {
            switch change.effect {
            case .replace(_, let with, _): return with.utf16.count
            case .addAfter(let text): return text.utf16.count
            case .removeParagraph: return 0
            }
        }

        /// What a change would do, a paragraph for each part of it.
        private func described(_ each: [WrittenChange]) -> [String] {
            let here = each[0].paragraph
            func which(_ n: Int?) -> String {
                n == here ? "this paragraph" : "the paragraph that starts “\(opening(n.map { written.paragraphs[$0] } ?? "", 40))”"
            }
            func capital(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
            var out: [String] = []
            var gone: [Int] = []
            func close() {
                if gone.count == 1 { out.append("It takes out \(which(gone[0])).") }
                if gone.count > 1 { out.append("It takes out \(gone.count) paragraphs, from \(which(gone[0])) to \(which(gone[gone.count - 1])).") }
                gone = []
            }
            for change in each {
                if case .removeParagraph = change.effect, let n = change.paragraph { gone.append(n); continue }
                close()
                switch change.effect {
                case .removeParagraph: break
                case .addAfter(let text):
                    out.append(change.paragraph == nil ? "At the start, it adds:" : "After \(which(change.paragraph)), it adds:")
                    out.append(plain(text))
                case .replace(let range, let with, let isWhole):
                    guard let n = change.paragraph else { continue }
                    let old = String(written.paragraphs[n].dropFirst(range.lowerBound).prefix(range.count))
                    out.append(isWhole ? "It makes \(which(n)) read:" : "In \(which(n)), it puts this in place of “\(opening(old))”:")
                    out.append(plain(with))
                }
            }
            close()
            return out
        }
    }

    /// A comment, its answers and its date. What it is about comes first where
    /// the note itself cannot show it.
    private static func body(of comment: ImportedComment, about: String?) -> String {
        var out = about.map { [$0] } ?? []
        let text = plain(comment.text)
        out.append(text.isEmpty ? "(A comment with no words.)" : text)
        for reply in comment.replies {
            out.append("\(ImportNames.cleaned(reply.author))\(day(reply.date).map { ", \($0)" } ?? "") answered: \(plain(reply.text))")
        }
        if let day = day(comment.date) { out.append("Written \(day).") }
        return out.joined(separator: "\n\n")
    }

    /// The words some comments are on, as the file has them.
    private static func words(in document: ImportedDocument, _ paragraphs: Range<Int>) -> [String: (text: String, isInserted: Bool)] {
        var out: [String: (text: String, isInserted: Bool)] = [:]
        let notes = document.footnotes(shownIn: paragraphs).flatMap { document.footnotes[$0] ?? [] }
        for run in document.paragraphs[paragraphs].flatMap(\.allRuns) + notes {
            for comment in run.comments where (out[comment]?.text.utf16.count ?? 0) < 1_000 {
                out[comment, default: ("", true)].text += run.text
                if run.isShown(accepting: []) { out[comment]?.isInserted = false }
            }
        }
        return out
    }
}

private extension Calendar {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()
}
