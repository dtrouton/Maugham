import Foundation
import MaughamCore

/// Whether text is laid out as a script. Judged on shape alone, unless the file
/// says what its lines are, and only ever a suggestion: the writer's choice
/// stands over it.
///
/// Three shapes count, each only where it is a fair part of the lines, so that
/// a page of script quoted in a novel makes no script of it: two scene headings
/// (or one with two speeches), as Fountain knows them; three lines that are a
/// comic's "Page 2" or "Panel 5"; or, for a play, four speeches among which two
/// speakers come back. Names in capitals over a line of text are an outline's
/// too, but nobody in one speaks twice.
enum ScriptShape {
    static func suggests(_ document: ImportedDocument, _ range: Range<Int>) -> Bool {
        if document.manuscriptFormat?.isScreenplay == true { return !range.isEmpty }
        var lines = 0, headings = 0, panels = 0, speeches = 0
        var speakers: [String: Int] = [:]
        /// Who the line above names, if it is a name.
        var cue: String?
        for paragraph in document.paragraphs[range] {
            switch paragraph.role {
            case .body, .verbatim, .heading, .title, .quote: break
            case .listItem, .sceneBreak, .table, .image: cue = nil; lines += 1; continue
            case .possibleSceneBreak: continue
            case .script: return true
            }
            for raw in paragraph.plainText.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                lines += 1
                let isCapitals = !line.contains(where: \.isLowercase) && line.contains(where: \.isLetter)
                if isCapitals, isSceneHeading(line) {
                    headings += 1
                    cue = nil
                } else if isPanel(line) {
                    panels += 1
                    cue = nil
                } else if let name = speaker(line) {
                    cue = name
                } else {
                    if let cue, !isCapitals {
                        speeches += 1
                        speakers[cue, default: 0] += 1
                    }
                    cue = nil
                }
            }
        }
        func isShare(_ count: Int, _ percent: Int) -> Bool { count * 100 >= lines * percent }
        return (headings >= 2 && isShare(headings, 5))
            || (headings >= 1 && speeches >= 2 && isShare(headings + 2 * speeches, 5))
            || (panels >= 3 && isShare(panels, 5))
            || (speeches >= 4 && speakers.values.filter { $0 > 1 }.count >= 2 && isShare(2 * speeches, 30))
    }

    private static func isSceneHeading(_ line: String) -> Bool {
        guard line.utf16.count <= 200, let read = FountainTokenizer().parse("x\n\n" + line).lines.last else { return false }
        return read.element == .sceneHeading && !read.isForced
    }

    /// "Page 2", "PANEL ONE: The pier", "Page 3 (four panels)".
    private static func isPanel(_ line: String) -> Bool {
        guard line.utf16.count <= 200, let match = line.lowercased().prefixMatch(of: /(page|panel)\s+([a-z]+|\d+)\s*($|[:.(,–—-])/) else {
            return false
        }
        return ChapterLabel.isNumber(String(match.2))
    }

    /// The name on a line that is only who speaks, without what follows it in
    /// brackets.
    private static func speaker(_ line: String) -> String? {
        var name = line
        if let open = name.firstIndex(of: "("), open > name.startIndex, name.hasSuffix(")") { name = String(name[..<open]) }
        name = name.trimmingCharacters(in: CharacterSet.whitespaces.union(.init(charactersIn: ":")))
        guard (1...40).contains(name.count), name.first?.isLetter == true, name.contains(where: \.isUppercase), !name.contains(where: \.isLowercase),
              !name.contains(where: { "!?,\"“”".contains($0) }), !name.hasSuffix(".") else { return nil }
        return name
    }
}
