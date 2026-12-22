import Foundation
import MaughamCore

/// How a line whose type is known is written so that Fountain reads it as that
/// type, and what was typed in it as text. Every way there is of writing one is
/// tried in turn, the plainest first, and `FountainTokenizer` says which holds.
///
/// A line is read under what stands above it, for its type depends on that, and
/// a script is read whole once it is written (`misread`). So a line costs
/// `mostReads` of three lines at the most, however long its speech.
struct ScriptLineGuard {

    /// What stands over a line in the written text.
    enum Above {
        /// It opens the text, where a title page would be.
        case nothing
        case blank, speech
        /// A line of anything else.
        case line
    }

    /// The reads made, for a test to bound.
    final class Tally {
        private(set) var reads = 0
        private(set) var lines = 0
        fileprivate func add(_ script: FountainScript) {
            reads += 1
            lines += script.lines.count
        }
    }

    /// One way of writing a line.
    struct Form {
        /// Fountain's own marks, and the backslash that holds a typed one as
        /// text. None prints.
        var mark = "", end = ""
        /// The brackets that are added, which do.
        var front = "", back = ""

        func written(_ text: String) -> String { mark + front + text + back + end }

        /// How many of the marks added print. A backslash after a typed one
        /// holds nothing.
        func shown(in text: String) -> Int {
            (front.isEmpty ? 0 : 1) + (back.isEmpty && !(end.hasPrefix("\\") && text.hasSuffix("\\")) ? 0 : 1)
        }
    }

    static let mostReads = 7

    /// A backslash holds the mark a line starts with.
    static let held = Form(mark: "\\")

    /// A heading, a name or a transition longer than this, in UTF-16, is none.
    /// Its stars cannot be escaped, and what stars cost to read grows with their
    /// square.
    static let longestName = 1_000

    /// A line that changes its look more often than this is written without any,
    /// for the same reason. Five thousand took a third of a second in Debug.
    static let mostLooks = 1_000

    let tally: Tally?

    /// The first form of `text` that reads as `kind`, or the last there is.
    func form(of text: String, as kind: ScriptLine, under above: Above) -> Form {
        let forms = Self.forms(of: text, as: kind)
        return forms.first { reads($0, text, as: kind, under: above) } ?? forms[forms.count - 1]
    }

    /// Whether Fountain can hold a scene's number.
    func holds(number: String) -> Bool {
        read(".x #\(number)#").first?.sceneNumber == number
    }

    /// The source paragraphs with a line in `written` that reads as another type.
    func misread(_ written: WrittenText, of document: ImportedDocument) -> Int {
        var n = 0
        var found: Set<Int> = []
        for line in read(written.text) where !line.content.isEmpty {
            while n + 1 < written.starts.count, written.starts[n + 1].offset <= line.range.location { n += 1 }
            guard written.starts.indices.contains(n) else { break }
            let source = written.starts[n].paragraph
            if let kind = document.paragraphs[source].scriptLine, !Self.matches(line, kind) { found.insert(source) }
        }
        return found.count
    }

    static func matches(_ line: FountainLine, _ kind: ScriptLine) -> Bool {
        switch kind {
        case .sceneHeading, .shot: return line.element == .sceneHeading
        case .action: return line.element == .action
        case .character(let isDual): return line.element == .character && line.isDualSecond == isDual
        case .parenthetical: return line.element == .parenthetical
        case .dialogue: return line.element == .dialogue
        case .transition: return line.element == .transition
        case .lyric: return line.element == .lyric
        case .centred: return line.element == .centered
        }
    }

    // MARK: -

    private static func forms(of text: String, as kind: ScriptLine) -> [Form] {
        /// Those of a line that prints letter for letter: a mark typed at its
        /// end is held by a backslash after it.
        func named(_ marks: [String], end: String = "") -> [Form] {
            ["", "\\"].flatMap { hold in marks.map { Form(mark: $0, end: hold + end) } }
        }
        switch kind {
        // With a space where the mark and the text would be read as one.
        case .sceneHeading(let number): return named(["", ".", ". "], end: number.map { " #\($0)#" } ?? "")
        case .shot: return named([".", ". "])
        case .character(let isDual): return named(["", "@", "@ "], end: isDual ? " ^" : "")
        case .transition: return named(["", "> "])
        case .action: return [Form(), Form(mark: "!"), Form(mark: "! ")]
        case .lyric: return [Form(mark: "~"), Form(mark: "~ ")]
        case .centred: return [Form(mark: ">", end: "<"), Form(mark: "> ", end: " <")]
        case .dialogue: return [Form(), held]
        case .parenthetical:
            let opens = text.hasPrefix("("), closes = text.hasSuffix(")")
            if opens, closes { return [Form()] }
            let back = closes && !text.contains("(") ? "" : ")"
            if opens, !text.contains(")") { return [Form(back: back)] }
            // The space is for a text that starts with an accent on nothing.
            return [Form(front: "(", back: back), Form(front: "( ", back: back)]
        }
    }

    func reads(_ form: Form, _ text: String, as kind: ScriptLine, under above: Above) -> Bool {
        let over: String
        switch above {
        case .nothing: over = ""
        case .blank: over = "x\n\n"
        case .speech: over = "X\n"
        case .line: over = "x\n"
        }
        guard let line = read(over + form.written(text)).last else { return false }
        // Speech in brackets prints as typed; a backslash would only be in the way.
        guard Self.matches(line, kind) || (kind == .dialogue && line.element == .parenthetical) else { return false }
        // A mark that was typed, or a scene's number, would be gone from it.
        let whole = form.front + text + form.back
        return line.content.trimmingCharacters(in: .whitespaces) == whole.trimmingCharacters(in: .whitespaces)
    }

    private func read(_ text: String) -> [FountainLine] {
        let script = FountainTokenizer().parse(text)
        tally?.add(script)
        return script.lines
    }
}
