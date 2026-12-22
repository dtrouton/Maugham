import Foundation

/// One classified line in a parsed Fountain script.
public struct FountainLine: Equatable, Sendable {
    /// NSRange in the source text covering this line, including the trailing
    /// newline if present (so consecutive lines' ranges are contiguous).
    public let range: NSRange

    /// Element classification.
    public let element: ScreenplayElement

    /// Visible content of the line — the source text minus any forced marker
    /// prefix (`@`, `!`, `.`, `>`, `~`, `#`, `=`), minus a backslash that holds
    /// such a mark as text (`FountainTokenizer.holdsItsStart`), and minus the line's
    /// trailing newline. For `.boneyard` and `.note` the content includes
    /// the bracketing markers (so the styler can render them dim alongside
    /// the body).
    public let content: String

    /// True when the element was determined by a forced marker rather than
    /// by context-sensitive inference. Used by the styler to decide whether
    /// to apply display-uppercase.
    public let isForced: Bool

    /// True when this line is the `^`-marked second half of a dual-dialogue
    /// pair, OR a dialogue / parenthetical line that follows such a cue in
    /// the same block. The renderer uses this to apply deeper paragraph
    /// indents; the page-count helper uses it to pair adjacent blocks.
    public let isDualSecond: Bool

    /// Casing of `content`. Used by the styler to decide whether display-
    /// uppercase substitution is needed.
    public let sourceCase: SourceCase

    /// Inline sub-range markers within this line: emphasis (`*italic*`,
    /// `**bold**`, `_underline_`) and inline `[[notes]]`. Document-relative
    /// ranges (same coordinate space as `range`). Empty for lines with no
    /// inline markup. Both surfaces consume these — the Mac editor
    /// (`ScreenplayMode.applyInlineSpan`) and the iOS reader
    /// (`FountainSemanticRenderer`) — so neither re-parses emphasis.
    public let inlineSpans: [FountainInlineSpan]

    /// Where `content` begins, in UTF-16 from the start of `range`: what turns
    /// a span's range into one of `content`. Counted only for a line with a
    /// span that `content` may hold, which a scene number's is not; else 0.
    public let contentOffset: Int

    /// Scene number lifted from a `.sceneHeading` line's trailing `#…#`
    /// bracket (e.g. `INT. HOUSE - DAY #12#` → "12"). Nil for every other
    /// element and for scene headings without an explicit number. Populated
    /// by the tokenizer (Task 11); stays nil until then.
    public let sceneNumber: String?

    /// True for a line of nothing but spaces, Fountain's held blank: inside a
    /// speech or a paragraph of action, a gap the writer typed. A truly empty
    /// line, which ends either, is not one; `content` is empty for both.
    public let isHeldBlank: Bool

    public init(
        range: NSRange,
        element: ScreenplayElement,
        content: String,
        isForced: Bool,
        sourceCase: SourceCase,
        isDualSecond: Bool = false,
        inlineSpans: [FountainInlineSpan] = [],
        contentOffset: Int = 0,
        sceneNumber: String? = nil,
        isHeldBlank: Bool = false
    ) {
        self.range = range
        self.element = element
        self.content = content
        self.isForced = isForced
        self.sourceCase = sourceCase
        self.isDualSecond = isDualSecond
        self.inlineSpans = inlineSpans
        self.contentOffset = contentOffset
        self.sceneNumber = sceneNumber
        self.isHeldBlank = isHeldBlank
    }
}
