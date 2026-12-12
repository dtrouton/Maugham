import Foundation
@testable import MaughamCore

/// An independent model of `ParagraphEditIdentity.choose`, for the generated
/// suite. It shares no code with `choose` or `ParagraphSpans`, and it never
/// compares words: it carries an identity tag on every UTF-16 unit, applies
/// the edits to the tagged units, re-splits the result with the real
/// `ParagraphParser`, and reads each paragraph's identity off its tags.
///
/// Conventions (the design's, with the decisions this task had to make
/// marked DECIDED):
/// 1. Every unit inside a paragraph before the delivery carries that
///    paragraph's tag; units between paragraphs carry none.
/// 2. The edits apply in order, to the tagged units, inside one delivery;
///    tags persist across the edits of a delivery and the text is re-split
///    once, at the end.
/// 3. Inserted units carry no tag. DECIDED: a replacement of a non-empty
///    range is the exception: its units carry the first tag among the units
///    it replaces, so typing over a whole paragraph keeps it (spike a2), and
///    a selection that starts in the upper paragraph keeps the upper one
///    (spike d1, d2).
/// 4. Each paragraph after, in order, takes the first tag among its units
///    that no earlier paragraph took. That makes the first half of a split
///    keep the id, the upper paragraph of a join survive, and the first of
///    two claimants keep an identity; no id appears twice. A paragraph with
///    no tag left to take is new. DECIDED: a paragraph whose first tag was
///    taken earlier takes its next untaken tag (a paragraph made of a split's
///    tail and a whole following paragraph keeps the following paragraph's
///    id), and a pure insertion made in front of a paragraph's words in the
///    same delivery (`A\n\n` pasted at its start) is new, while the words
///    keep the id.
/// 5. A before identity no paragraph took is absorbed into the first
///    paragraph holding one of its units (that paragraph always kept an id,
///    by 4), or removed when none of its units survive (it is then absent
///    from the outcome).
/// 6. A new paragraph holding any tagged unit is a split from the identity
///    of its first tagged unit.
/// 7. When every edit is `.inPlace` and the paragraph count is unchanged,
///    identity is positional: paragraph i keeps paragraph i's id.
///    DECIDED: with a changed count, `.inPlace` edits follow 1–6.
/// Every other act (`.undo`, `.redo`, `.paste`, `.cut`) follows 1–6 in this
/// build.
enum EditIdentityModel {
    typealias Paragraph = ParagraphEditIdentity.Paragraph
    typealias Outcome = ParagraphEditIdentity.Outcome

    /// The outcome the conventions give, or nil when the input is not one
    /// the model reads (the paragraphs before do not match the text, or an
    /// edit does not fit, or the edits do not reproduce `afterText`).
    static func expected(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                         afterText: String, held: Bool) -> Outcome? {
        var units = Array(beforeText.utf16)
        guard let beforeRanges = locate(ParagraphParser.parse(beforeText, preservesHeldBlankLines: held).map(\.text),
                                        in: units),
              beforeRanges.count == before.count else { return nil }
        for (k, r) in beforeRanges.enumerated() where Array(units[r]) != Array(before[k].text.utf16) { return nil }

        var tags = [Int?](repeating: nil, count: units.count)
        for (k, r) in beforeRanges.enumerated() { for u in r { tags[u] = k } }

        for edit in edits {
            guard edit.range.lowerBound >= 0, edit.range.upperBound <= units.count,
                  edit.range.lowerBound <= edit.range.upperBound else { return nil }
            let inherited = tags[edit.range].first { $0 != nil } ?? nil
            let inserted = Array(edit.replacement.utf16)
            units.replaceSubrange(edit.range, with: inserted)
            tags.replaceSubrange(edit.range, with: [Int?](repeating: inherited, count: inserted.count))
        }
        guard units == Array(afterText.utf16) else { return nil }

        let afterTexts = ParagraphParser.parse(afterText, preservesHeldBlankLines: held).map(\.text)
        guard let afterRanges = locate(afterTexts, in: units) else { return nil }

        if !edits.isEmpty, edits.allSatisfy({ $0.act == .inPlace }), afterRanges.count == before.count {
            return Outcome(slots: before.map { .kept($0.id) }, absorbed: [], split: [])
        }

        var taken = Set<Int>()
        var owner: [Int?] = []
        var firstTag: [Int?] = []
        var holds: [Set<Int>] = []
        for r in afterRanges {
            var ordered: [Int] = []
            var seen = Set<Int>()
            for u in r { if let t = tags[u], !seen.contains(t) { seen.insert(t); ordered.append(t) } }
            let claim = ordered.first { !taken.contains($0) }
            if let claim { taken.insert(claim) }
            owner.append(claim)
            firstTag.append(ordered.first)
            holds.append(seen)
        }
        let slots: [ParagraphEditIdentity.Slot] = owner.map { $0.map { .kept(before[$0].id) } ?? .new }
        var absorbed: [ParagraphEditIdentity.Join] = []
        for k in before.indices where !taken.contains(k) {
            guard let j = holds.firstIndex(where: { $0.contains(k) }) else { continue }
            guard let into = owner[j] else { return nil }   // convention 4 says this cannot happen
            absorbed.append(.init(from: before[k].id, into: before[into].id))
        }
        var split: [ParagraphEditIdentity.Split] = []
        for j in afterRanges.indices where owner[j] == nil {
            if let t = firstTag[j] { split.append(.init(from: before[t].id, newIndex: j)) }
        }
        return Outcome(slots: slots, absorbed: absorbed, split: split)
    }

    /// Each paragraph's units, found in order: the first occurrence of its
    /// text at or after the end of the one before. Texts made only with `\n`
    /// terminators stand verbatim in the text, and nothing between two
    /// paragraphs can hold a paragraph's first non-blank character.
    static func locate(_ texts: [String], in units: [UInt16]) -> [Range<Int>]? {
        var cursor = 0
        var out: [Range<Int>] = []
        for text in texts {
            let needle = Array(text.utf16)
            guard !needle.isEmpty else { return nil }
            var found: Int?
            var s = cursor
            while s + needle.count <= units.count {
                if units[s] == needle[0], Array(units[s..<(s + needle.count)]) == needle { found = s; break }
                s += 1
            }
            guard let start = found else { return nil }
            out.append(start..<(start + needle.count))
            cursor = start + needle.count
        }
        return out
    }
}
