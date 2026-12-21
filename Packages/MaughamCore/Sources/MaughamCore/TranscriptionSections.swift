import Foundation

/// **A transcription note's body, one section per page** (handwritten pages
/// plan 2, D5). Each page's text is opened by a marker line, a wiki-link to the
/// page alone on its line (`[[Page 3]]`), then a blank line, then the text.
/// Whatever stands before the first marker is the preamble.
///
/// A marker names a page by title; the caller resolves it within the
/// notebook's own pages, never project-wide (two notebooks both hold a
/// `Page 1`). Every marker-shaped line opens a section, so a section whose
/// page has gone is kept, verbatim, as its own section rather than folded into
/// the page above it.
///
/// **Byte-exact.** `composed` is the body it was parsed from, and a
/// replacement rewrites one section's text and nothing else: the preamble,
/// every other section, the blank lines between them and the line endings are
/// the writer's and stay as they were. A body the writer reordered is never
/// re-sorted; only a section that is inserted is placed in page order.
///
/// **A page's own marker-shaped line is escaped** (plan 3 review, F1): a
/// line of the page's text that would read as a marker (`[[Page 2]]` typed or
/// pasted on page 1) is written with a backslash before it (`\[[Page 2]]`, the
/// Markdown escape, so the note reads it as text) and read back without it
/// (`Section.text`). A line that is already backslashes then a marker gains one
/// more, so the round trip is exact whatever the writer typed. The desk,
/// Scribe's landing and `NotebookReview.compose` all read and write through
/// here, so they agree.
public struct TranscriptionSections: Equatable, Sendable {

    /// One page's section: its marker line through to the next marker.
    public struct Section: Equatable, Sendable {
        /// The title the marker names.
        public let title: String
        /// The marker line with its line ending (none on a body's last line).
        let markerLine: String
        /// Everything after the marker line, up to the next marker.
        let body: String

        /// The section exactly as it stands in the note.
        public var raw: String { markerLine + body }

        /// The page's text: the body without the blank lines and whitespace
        /// around it, read with plain `\n` line endings, its escaped
        /// marker-shaped lines read back as typed.
        public var text: String {
            TranscriptionSections.unescapingMarkerLines(
                body.replacingOccurrences(of: "\r\n", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines))
        }

        /// The hash a record compares against to know the writer has not
        /// changed this page's text (D7).
        public var contentHash: String { TranscriptionSections.contentHash(ofText: text) }
    }

    public let preamble: String
    public let sections: [Section]

    /// The hash of a section's text, as `Section.contentHash` computes it:
    /// the note record's own `ContentHash.of`, over the text read with plain
    /// newlines and trimmed, so the body's line endings and the blank lines
    /// around the text never move it.
    public static func contentHash(ofText text: String) -> String {
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ContentHash.of(Data(normalised.utf8))
    }

    /// The marker line for a page titled `title`, without a line ending.
    public static func markerLine(forPage title: String) -> String { "[[\(title)]]" }

    /// **Whether a page titled `title` can head a section**: its marker line
    /// reads back as exactly that title. A title holding `[[`, `]]` or a line
    /// break, or only spaces, cannot; Scribe and the desk refuse such a page
    /// and ask the writer to rename it.
    public static func canBeMarker(_ title: String) -> Bool {
        !title.contains(where: \.isNewline) && markerTitle(of: markerLine(forPage: title)) == title
    }

    public init(parsing body: String) {
        var preamble = ""
        var sections: [(title: String, marker: String, body: String)] = []
        for line in Self.lines(of: body) {
            if let title = Self.markerTitle(of: line) {
                sections.append((title, line, ""))
            } else if sections.isEmpty {
                preamble += line
            } else {
                sections[sections.count - 1].body += line
            }
        }
        self.preamble = preamble
        self.sections = sections.map { Section(title: $0.title, markerLine: $0.marker, body: $0.body) }
    }

    /// The body, exactly as parsed.
    public var composed: String { preamble + sections.map(\.raw).joined() }

    /// The first section whose marker names `title`, or nil.
    public func section(forPage title: String) -> Section? {
        sections.first { $0.title == title }
    }

    /// The body with page `title`'s section holding `text`. An existing
    /// section keeps its marker line and the whitespace after its text, and
    /// only its text changes; an absent one is inserted before the first
    /// section of a later page in `pageOrder` (else at the end), with a blank
    /// line on either side. `text` is trimmed and written in the body's line
    /// endings.
    public func replacingSection(forPage title: String, with text: String,
                                 pageOrder: [String]) -> String {
        let eol = composed.contains("\r\n") ? "\r\n" : "\n"
        let words = Self.escapingMarkerLines(
            text.replacingOccurrences(of: "\r\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines))
            .replacingOccurrences(of: "\n", with: eol)

        if let index = sections.firstIndex(where: { $0.title == title }) {
            let old = sections[index]
            let trailing = String(old.body.reversed().prefix { $0.isWhitespace }.reversed())
            // On the UTF-8 view: `"x\r\n".hasSuffix("\n")` is false.
            let marker = old.markerLine.utf8.last == UInt8(ascii: "\n") ? old.markerLine : old.markerLine + eol
            let replaced = marker + eol + words + trailing
            return preamble + sections[..<index].map(\.raw).joined() + replaced
                + sections[(index + 1)...].map(\.raw).joined()
        }

        let rank = pageOrder.firstIndex(of: title) ?? pageOrder.count
        let position = sections.firstIndex { section in
            guard let other = pageOrder.firstIndex(of: section.title) else { return false }
            return other > rank
        } ?? sections.count
        let before = preamble + sections[..<position].map(\.raw).joined()
        let after = sections[position...].map(\.raw).joined()
        let separator: String
        if before.isEmpty || Self.ends(before, with: eol + eol) {
            separator = ""
        } else if Self.ends(before, with: eol) {
            separator = eol
        } else {
            separator = eol + eol
        }
        let inserted = Self.markerLine(forPage: title) + eol + eol + words + eol + (after.isEmpty ? "" : eol)
        return before + separator + inserted + after
    }

    /// The body with the marker line of page `oldTitle` naming `newTitle`
    /// (a page renamed inside its notebook), or nil when that is not one
    /// unambiguous change: no section, or more than one, names `oldTitle`; a
    /// section already names `newTitle`; or `newTitle` cannot be a marker.
    /// Only that marker line changes; its line ending is kept.
    public func renamingSection(from oldTitle: String, to newTitle: String) -> String? {
        guard oldTitle != newTitle,
              Self.markerTitle(of: Self.markerLine(forPage: newTitle)) == newTitle,
              !sections.contains(where: { $0.title == newTitle }) else { return nil }
        let matching = sections.indices.filter { sections[$0].title == oldTitle }
        guard matching.count == 1, let index = matching.first else { return nil }
        let old = sections[index]
        let ending = String(old.markerLine.reversed().prefix { $0.isNewline }.reversed())
        let renamed = Self.markerLine(forPage: newTitle) + ending + old.body
        return preamble + sections[..<index].map(\.raw).joined() + renamed
            + sections[(index + 1)...].map(\.raw).joined()
    }

    // MARK: - A page's marker-shaped lines

    /// `text` (plain `\n` endings) with each line that is backslashes, then
    /// a marker, given one backslash more, after its leading spaces: none of
    /// them then reads as a marker.
    static func escapingMarkerLines(_ text: String) -> String {
        mapLines(text) { lead, rest in isEscapable(rest) ? lead + "\\" + rest : nil }
    }

    /// The inverse: each such line with at least one backslash loses one.
    static func unescapingMarkerLines(_ text: String) -> String {
        mapLines(text) { lead, rest in
            rest.hasPrefix("\\") && isEscapable(rest) ? lead + String(rest.dropFirst()) : nil
        }
    }

    /// Whether `rest` (a line after its leading spaces) is any number of
    /// backslashes, then a line `markerTitle` reads as a marker.
    private static func isEscapable(_ rest: String) -> Bool {
        markerTitle(of: String(rest.drop { $0 == "\\" })) != nil
    }

    /// `text` cut at `\n`, each line split into its leading spaces and the
    /// rest and handed to `change` (nil leaves it), joined again.
    private static func mapLines(_ text: String, _ change: (String, String) -> String?) -> String {
        guard text.contains("[[") else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let lead = line.prefix { $0 == " " || $0 == "\t" }
            return change(String(lead), String(line.dropFirst(lead.count))) ?? String(line)
        }.joined(separator: "\n")
    }

    // MARK: - Lines

    /// A suffix test on the UTF-8 view, where `\n` is a byte of its own.
    private static func ends(_ text: String, with suffix: String) -> Bool {
        text.utf8.reversed().starts(with: suffix.utf8.reversed())
    }

    /// `body` cut after each `\n`, every line keeping its ending. Cut on the
    /// UTF-8 view: a `\r\n` is one `Character`, and never equals `"\n"`.
    private static func lines(of body: String) -> [String] {
        var lines: [String] = []
        var start = body.startIndex
        var index = body.utf8.startIndex
        while index != body.utf8.endIndex {
            let next = body.utf8.index(after: index)
            if body.utf8[index] == UInt8(ascii: "\n") {
                lines.append(String(body[start..<next]))
                start = next
            }
            index = next
        }
        if start != body.endIndex { lines.append(String(body[start...])) }
        return lines
    }

    /// The title a marker line names: the line, without its ending and the
    /// spaces around it, is `[[` + a title + `]]`.
    private static func markerTitle(of line: String) -> String? {
        let content = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard content.hasPrefix("[["), content.hasSuffix("]]"), content.count > 4 else { return nil }
        let title = String(content.dropFirst(2).dropLast(2))
        guard !title.contains("[["), !title.contains("]]"),
              !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return title
    }
}
