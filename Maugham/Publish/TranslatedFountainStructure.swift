import Foundation
import MaughamCore

/// Carries a source paragraph's Fountain STRUCTURE across to its translation.
///
/// The translation layer is keyed per source paragraph, and a translation must
/// never change a block's structural role — but the publish path re-tokenizes
/// the translated text, and Fountain's inference is written for Latin script:
/// `ЕКСТ. ТЕРАСА - ДАН` matches none of `INT./EXT./EST./I/E.`, is uppercase,
/// and so re-parses as a character cue. The first Serbian preview of a
/// screenplay emitted every one of its ~45 sluglines as `\character{…}`
/// (2026-08-27). The same inference failure awaits every non-Latin script,
/// every language that translates INT/EXT, an unforced `CUT TO:` rendered in
/// Cyrillic, and any language whose cue casing differs.
///
/// The source element is authoritative. This tokenizes the source paragraph
/// and the translated paragraph side by side and, where the two disagree on a
/// line and the source's element has a forced marker in Fountain's own grammar
/// (`.` heading, `>` transition, `@` cue, `!` action, `~` lyric), prefixes the
/// translated line with that marker. The result is ordinary Fountain: the ONE
/// tokenizer the editor, the phone and the emitter share classifies it as the
/// source, `FountainLine.content` strips the marker, and nothing downstream
/// learns a new rule. A mark the source holds as text with a backslash is held
/// in the translation the same way, dialogue's too, which has no marker. The marker is injected here, never asked of a translator
/// — pushing a parser detail onto every translator in every language was
/// considered and rejected.
///
/// Where the two paragraphs do not have the same number of lines the structure
/// cannot be aligned and the translated text is returned untouched; that
/// residual is exactly what `TranslationCoverage`'s drift warning reports,
/// since it reads the same preserved text (`displayText(for:)`) the emitter
/// renders. A warning therefore means the output IS affected, never that it
/// was quietly fixed.
enum TranslatedFountainStructure {

    /// The translated text with the source paragraph's line elements forced
    /// wherever a re-parse would otherwise disagree. Identity when the two
    /// already agree line for line (so an identity translation reproduces the
    /// source AST byte-for-byte — `ASTTranslationSubstitutionTests`).
    static func preserving(source: String, translated: String) -> String {
        let tokenizer = FountainTokenizer()
        let sourceLines = tokenizer.parse(source).lines
        let translated = holdingBlanks(as: sourceLines, in: translated, tokenizer)
        let translatedLines = tokenizer.parse(translated).lines
        guard !sourceLines.isEmpty,
              sourceLines.count == translatedLines.count else { return translated }

        let ns = translated as NSString
        // The tokenizer's line ranges tile the text (each includes its own
        // terminator). Refuse to rebuild from anything that doesn't — a
        // reassembly that dropped a character would lose a writer's words.
        guard translatedLines.reduce(0, { $0 + $1.range.length }) == ns.length
        else { return translated }

        // Line by line, each read again after the one before it was set right:
        // a speech read as action for its cue's sake needs no mark of its own.
        // A mark stands only where the re-parse honours it: a `.` in front of
        // a line that already begins `..` forces no heading in Fountain's
        // grammar (`..` is exempt), it is a stray dot in the translator's
        // words. Such a line stays as it was typed, for the drift warning to
        // report.
        let sourceText = source as NSString
        var pieces = translatedLines.map { ns.substring(with: $0.range) }
        var read = translatedLines
        for (i, src) in sourceLines.enumerated() where read[i].element != src.element {
            let ways = marked(pieces[i], readAs: read[i], as: src, typed: sourceText.substring(with: src.range))
            for way in ways {
                var tried = pieces
                tried[i] = way
                let reparsed = tokenizer.parse(tried.joined()).lines
                guard reparsed.count == sourceLines.count, reparsed[i].element == src.element else { continue }
                (pieces, read) = (tried, reparsed)
                break
            }
        }
        return pieces.joined()
    }

    /// The ways `raw` may be given `source`'s type, best first. Where the
    /// source holds a mark as text with a backslash (`\.38 calibre`), so does
    /// the translation, if it too begins or ends with one; the backslash does
    /// not print. Then the type's own forced marker, in front of whatever the
    /// line begins with, unless the translator forced it: a mark the source
    /// does not hold is theirs.
    private static func marked(
        _ raw: String, readAs line: FountainLine, as source: FountainLine, typed: String
    ) -> [String] {
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let holdsStart = FountainTokenizer.holdsItsStart(typed)
        var ways: [String] = []
        if holdsStart, FountainTokenizer.holdsItsStart("\\" + words), let at = raw.range(of: words) {
            ways.append(raw.replacingCharacters(in: at, with: "\\" + words))
        }
        // The tokenizer took the source's last backslash out of its words.
        if typed.last == "\\", source.content.last != "\\", let at = raw.range(of: words) {
            ways.append(raw.replacingCharacters(in: at, with: words + "\\"))
        }
        if holdsStart || !line.isForced, let marker = forcedMarker(for: source.element) {
            ways.append(inserting(marker, into: raw, of: line))
        }
        return ways
    }

    /// The translated text with each blank line held where the source's is. A
    /// translator that dropped the spaces typed no end to the speech, and an
    /// empty line there would make action of all that follows.
    private static func holdingBlanks(
        as source: [FountainLine], in translated: String, _ tokenizer: FountainTokenizer
    ) -> String {
        guard source.contains(where: \.isHeldBlank) else { return translated }
        let lines = tokenizer.parse(translated).lines
        let ns = translated as NSString
        guard lines.count == source.count,
              lines.reduce(0, { $0 + $1.range.length }) == ns.length else { return translated }
        return zip(source, lines).map { src, dst in
            let raw = ns.substring(with: dst.range)
            let isEmpty = src.isHeldBlank && dst.content.isEmpty && !dst.isHeldBlank
            return (isEmpty ? "  " : "") + raw
        }.joined()
    }

    /// Per-entry display text for a fountain piece: the translation with the
    /// source's structure preserved, or the source text where there is no
    /// translation (the `allow_stale` fallback). The emitter
    /// (`ProjectStoreASTSource`) and the drift check (`TranslationCoverage`)
    /// both read THIS, so the warning and the output cannot disagree.
    static func displayText(for entry: TranslatedDocument.Entry) -> String {
        guard let translated = entry.translatedText else { return entry.sourceText }
        return preserving(source: entry.sourceText, translated: translated)
    }

    /// Fountain's forced-marker grammar, from the tokenizer's own dispatch
    /// (`FountainTokenizer.classify`). Dialogue and parentheticals have no
    /// marker — they follow a recognised cue — so forcing the cue is what
    /// carries them, and a backslash what holds a mark at their start. Centered text, sections, synopses and the title page are
    /// content-marked on both sides already and are not forced here.
    private static func forcedMarker(for element: ScreenplayElement) -> String? {
        switch element {
        case .sceneHeading: return "."
        case .transition: return ">"
        case .character: return "@"
        case .action: return "!"
        case .lyric: return "~"
        default: return nil
        }
    }

    /// Insert the marker before the line's first non-whitespace character so
    /// it is the first unit the tokenizer trims to. A whitespace-only line
    /// gets it at the front. A backslash there that holds a typed mark as text
    /// gives way to it: it would be one no longer at the line's start, and print.
    private static func inserting(_ marker: String, into raw: String, of line: FountainLine) -> String {
        guard let idx = raw.firstIndex(where: { !$0.isWhitespace }) else {
            return marker + raw
        }
        let isHeld = raw[idx] == "\\" && line.content.first != "\\"
        return String(raw[..<idx]) + marker + String(raw[idx...].dropFirst(isHeld ? 1 : 0))
    }
}
