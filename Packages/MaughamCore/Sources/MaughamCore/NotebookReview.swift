import Foundation

/// **The writer's check of a transcription, as pure rules** (handwritten
/// pages plan 3, D3, D5, D7): whether a page is checked, whether a doubt is
/// still open, and the text a notebook's checked pages place. Every surface
/// and Scribe ask these; none decides it again.
public enum NotebookReview {

    /// A notebook's page, as the rules need it: its item id and its title
    /// (the title its section's marker names).
    public struct Page: Equatable, Sendable {
        public let id: String
        public let title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    // MARK: - A page's state (D3)

    public enum PageState: Equatable, Sendable {
        /// Never confirmed.
        case unchecked
        /// Confirmed, and the section still holds exactly the text confirmed.
        case checked
        /// Confirmed, but the section has changed since (or is gone). Counts
        /// as unchecked wherever the check matters.
        case changedSinceChecked
    }

    /// **The one rule**: checked while the section hashes to the hash the
    /// writer confirmed. A confirmed page whose section is gone changed.
    public static func state(confirmedHash: String?,
                             section: TranscriptionSections.Section?) -> PageState {
        guard let confirmedHash else { return .unchecked }
        guard let section, section.contentHash == confirmedHash else { return .changedSinceChecked }
        return .checked
    }

    /// Page `page`'s state from the note's sections and the record.
    public static func state(of page: Page, sections: TranscriptionSections,
                             record: NotebookRecord) -> PageState {
        state(confirmedHash: record.page(page.id).confirmedHash, section: sections.section(forPage: page.title))
    }

    // MARK: - A doubt's standing (D5)

    public enum DoubtStanding: Equatable, Sendable {
        case open
        case settled
    }

    /// **Settled when the writer said so, or when its words are gone from the
    /// page's text** (edited away); otherwise open. Read with plain `\n`
    /// line endings on both sides. A doubt with no words is settled only by
    /// the writer.
    public static func standing(of doubt: NotebookRecord.Doubt, inText text: String) -> DoubtStanding {
        if doubt.settled { return .settled }
        guard !doubt.quote.isEmpty else { return .open }
        return occurrences(of: doubt.quote, in: text).isEmpty ? .settled : .open
    }

    /// **Every place `quote` stands in `text`**, the one matcher for a
    /// doubt's words (its standing here, the desk's underline): whole
    /// characters compared as Swift compares them (canonically equivalent
    /// spellings match; a quote never matches part of a letter with its
    /// combining mark), overlapping places included (so "aa" is in "aaa"
    /// twice). Both are read with plain `\n` line endings; the ranges are
    /// UTF-16, the text view's units, in that reading of `text`.
    public static func occurrences(of quote: String, in text: String) -> [NSRange] {
        let quote = quote.replacingOccurrences(of: "\r\n", with: "\n")
        let text = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard !quote.isEmpty else { return [] }
        var found: [NSRange] = []
        var index = text.startIndex
        while index != text.endIndex {
            if text[index...].starts(with: quote),
               let end = text.index(index, offsetBy: quote.count, limitedBy: text.endIndex) {
                found.append(NSRange(index..<end, in: text))
            }
            index = text.index(after: index)
        }
        return found
    }

    /// Page `page`'s doubts still open against its section's text, in the
    /// record's order. A page with no section has none open.
    public static func openDoubts(of page: Page, sections: TranscriptionSections,
                                  record: NotebookRecord) -> [NotebookRecord.Doubt] {
        guard let section = sections.section(forPage: page.title) else { return [] }
        return record.page(page.id).doubts.filter { standing(of: $0, inText: section.text) == .open }
    }

    // MARK: - Placing (D7)

    /// What Place… puts down: the text, and which pages it holds and leaves out.
    public struct Composition: Equatable, Sendable {
        /// The checked pages' text in the notebook's page order, marker lines
        /// stripped. Empty when no page is checked.
        public let text: String
        /// The titles of the pages placed, in page order.
        public let placed: [String]
        /// The titles of the pages left out (unchecked, changed since
        /// checked, or with no text yet), in page order.
        public let leftOut: [String]
    }

    /// **The text a notebook's checked pages place**: in `pages` order (the
    /// notebook's, whatever order the note's sections are in), checked pages
    /// only, each page's section text without its marker line. Pages are
    /// joined by one blank line; a page the record says continues the one
    /// before mid-paragraph joins it with a single space, when that page was
    /// placed with text (else a blank line: the page between is missing or
    /// blank). A checked blank page is placed and adds no text. Only marker LINES are stripped:
    /// a `[[link]]` inside a line is the writer's.
    public static func compose(pages: [Page], sections: TranscriptionSections,
                               record: NotebookRecord) -> Composition {
        var text = ""
        var placed: [String] = []
        var leftOut: [String] = []
        var previousPlaced = false
        for (index, page) in pages.enumerated() {
            guard state(of: page, sections: sections, record: record) == .checked,
                  let section = sections.section(forPage: page.title) else {
                leftOut.append(page.title)
                previousPlaced = false
                continue
            }
            placed.append(page.title)
            let words = section.text
            guard !words.isEmpty else {
                previousPlaced = false
                continue
            }
            if !text.isEmpty {
                let continues = index > 0 && previousPlaced
                    && record.page(page.id).continuesFromPrevious == true
                text += continues ? " " : "\n\n"
            }
            text += words
            previousPlaced = true
        }
        return Composition(text: text, placed: placed, leftOut: leftOut)
    }
}
