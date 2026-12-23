import Foundation
import MaughamCore
import AppKit

/// Markdown-flavored prose mode. Used by EditorSurface for `.md` documents.
public struct ProseMode: WritingMode {
    private let tokenizer: MarkdownTokenizer
    private static let wordsPerMinute = 200
    /// Whether each figure line's paragraph reserves the space its thumbnail
    /// is drawn in (plan 3a Task 7, `FigureThumbnailOverlay`): extra
    /// `paragraphSpacing` of `FigureThumbnailLayout.reservedHeight`. True only
    /// for the manuscript editor (`EditorHost`, through
    /// `WritingModeFactory.mode(for:figureThumbnails:)`), the one surface that
    /// draws figures. A research note and a statement share this mode and
    /// keep the default false: no figure, so no gap.
    public let reservesFigureThumbnails: Bool
    /// Whether each picture line of a RESEARCH NOTE has room for its picture
    /// (`NotePictures.swift`). True only for `ResearchNoteEditor`. Nothing a
    /// figure line does follows from it: no faded syntax, number or card.
    public let drawsNotePictures: Bool

    public init(tokenizer: MarkdownTokenizer = MarkdownTokenizer(),
                reservesFigureThumbnails: Bool = false,
                drawsNotePictures: Bool = false) {
        self.tokenizer = tokenizer
        self.reservesFigureThumbnails = reservesFigureThumbnails
        self.drawsNotePictures = drawsNotePictures
    }

    public func tokenize(_ text: String) -> [Token] {
        let tokens = tokenizer.tokenize(text)
        guard drawsNotePictures else { return tokens }
        return tokens + MarkdownBlockParser.soloImageLines(in: text).map {
            Token(range: $0.range, kind: .notePicture(path: $0.path))
        }
    }

    public func smartTypographyTransform(
        currentText: String,
        replacementRange: NSRange,
        replacement: String,
        settings: TypographySettings
    ) -> SmartTypography.TransformResult? {
        SmartTypography.transform(
            currentText: currentText,
            replacementRange: replacementRange,
            replacement: replacement,
            settings: settings)
    }

    public func metrics(_ text: String) -> EditorMetrics {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.isEmpty
            ? 0
            : trimmed.split(whereSeparator: \.isWhitespace).count
        let chars = (text as NSString).length
        let mins = words / Self.wordsPerMinute
        return EditorMetrics(
            wordCount: words,
            characterCount: chars,
            readingMinutes: mins
        )
    }

    /// Protocol witness for `WritingMode.applyTypography`. Forwards to the
    /// resolver-aware overload with no resolver, so wiki-link tokens render
    /// in `palette.link` color but never underlined.
    public func applyTypography(
        in storage: NSTextStorage,
        theme: Theme,
        typography: TypographySettings,
        tokens: [Token],
        parsedScript: FountainScript? = nil,
        restyleWindow: NSRange? = nil
    ) {
        // ProseMode (Markdown) doesn't parse Fountain; `parsedScript` is
        // ignored. The param exists only to satisfy the shared protocol so the
        // screenplay hot path can thread its single parse through.
        applyTypography(in: storage, theme: theme, typography: typography,
                        tokens: tokens, wikiLinkResolver: nil,
                        restyleWindow: restyleWindow)
    }

    public func applyTypography(
        in storage: NSTextStorage,
        theme: Theme,
        typography: TypographySettings,
        tokens: [Token],
        wikiLinkResolver: ((String) -> Bool)?,
        figureRoom: ((String, Int) -> CGFloat)? = nil,
        restyleWindow: NSRange? = nil
    ) {
        let resolved = theme.resolved(systemAppearanceIsDark: Self.systemIsDark())
        let palette = resolved.palette
        let baseFont = baseFont(for: typography)
        let bodyAttrs = bodyAttributes(palette: palette, baseFont: baseFont,
                                       typography: typography)

        // Structural restyle window (see TokenRestyleWindow / WritingMode doc).
        // nil → whole document. The checkbox pass that stamps a location-
        // encoding `MaughamCheckboxAttr` runs document-wide regardless so those
        // stamps stay current outside the window.
        let fullStorage = NSRange(location: 0, length: storage.length)
        let window = restyleWindow.map {
            NSIntersectionRange($0, fullStorage)
        } ?? fullStorage
        func inWindow(_ range: NSRange) -> Bool {
            NSIntersectionRange(range, window).length > 0
                || (range.length == 0
                    && range.location >= window.location
                    && range.location <= NSMaxRange(window))
        }

        // The caption bar (report plan 7b Task 8, R7b-2): on a manuscript, a
        // figure line's syntax — its `![`, `](path)` and `{#…}` — is painted
        // faint, a pure function of the tokens, so window ≡ whole document.
        // The caret's line is shown again by a layout-manager temporary
        // (`EditorCoordinator.refreshFigureSyntaxUnfade`), never by this paint.
        let fadedFigureSyntax: NSColor? = reservesFigureThumbnails
            ? Self.figureSyntaxColours(palette).faded : nil
        let storageText = storage.string as NSString
        let figureLines: Set<Int> = reservesFigureThumbnails
            ? Self.figureLineStarts(tokens: tokens, text: storageText) : []

        storage.beginEditing()
        storage.setAttributes(bodyAttrs, range: window)
        if reservesFigureThumbnails || drawsNotePictures {
            reserveFigureThumbnailSpace(in: storage, tokens: tokens, window: window,
                                        body: bodyAttrs[.paragraphStyle] as? NSParagraphStyle,
                                        figureRoom: figureRoom ?? { _, _ in FigureThumbnailLayout.reservedHeight })
        }

        for token in tokens {
            guard NSMaxRange(token.range) <= storage.length else { continue }
            // The checkbox pass stamps a location-encoding marker that must
            // stay current document-wide; every other token's styling is
            // purely local and gated to the window.
            if case .checkbox = token.kind {
                // fall through — handled below without a window gate
            } else if !inWindow(token.range) {
                continue
            }
            if case .wikiLink(let title) = token.kind {
                var attrs: [NSAttributedString.Key: Any] = [:]
                attrs[.foregroundColor] = palette.link
                if wikiLinkResolver?(title) ?? false {
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                storage.addAttributes(attrs, range: token.range)
            } else if case .checkbox(let checked) = token.kind {
                // Stamp the marker that mouseDown's hit-test reads back.
                // Bracket stays in the punctuation palette so it reads as
                // syntax, but gains a hand cursor so the click affordance
                // is visible.
                let marker = MaughamCheckboxMarker(
                    bracketLocation: token.range.location, checked: checked,
                    kind: .markdown)
                let attrs: [NSAttributedString.Key: Any] = [
                    .foregroundColor: palette.syntaxPunctuation,
                    .cursor: NSCursor.pointingHand,
                    MaughamCheckboxAttr: marker,
                ]
                storage.addAttributes(attrs, range: token.range)
            } else if case .taskBody(let done) = token.kind {
                // Distinct styling for task body text — secondary color signals
                // "you're in a task" without being garish. Inherits the base
                // font from the full-range setAttributes above.
                // Strikethrough on done state mirrors the pane's visual
                // treatment of completed tasks.
                var attrs: [NSAttributedString.Key: Any] = [
                    .foregroundColor: palette.syntaxPunctuation,
                ]
                if done {
                    attrs[.strikethroughStyle] =
                        NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = palette.syntaxPunctuation
                }
                storage.addAttributes(attrs, range: token.range)
            } else if case .tableHeader = token.kind {
                // An overlay: embolden whatever font the cell's own tokens
                // (emphasis, a footnote reference) already set. Clipped to the
                // window, so text outside it is never re-emboldened.
                let range = NSIntersectionRange(token.range, window)
                storage.enumerateAttribute(.font, in: range) { value, sub, _ in
                    let font = (value as? NSFont) ?? baseFont
                    storage.addAttribute(.font, value: Self.addingBold(to: font), range: sub)
                }
            } else if case .invisibleAnchor = token.kind {
                // Fully transparent — anchor must remain in NSTextStorage for
                // the setFullText round-trip but must be invisible to the writer.
                let attrs: [NSAttributedString.Key: Any] = [
                    .foregroundColor: NSColor.clear,
                ]
                storage.addAttributes(attrs, range: token.range)
            } else {
                var attrs = attributes(
                    for: token.kind, palette: palette, baseFont: baseFont)
                if let fadedFigureSyntax,
                   Self.isFigureLineSyntax(token, figureLines: figureLines, text: storageText) {
                    attrs[.foregroundColor] = fadedFigureSyntax
                }
                storage.addAttributes(attrs, range: token.range)
            }
        }
        storage.endEditing()
    }

    // MARK: - The caption bar's fade (report plan 7b Task 8)

    /// How far a figure line's syntax is blended from `syntaxPunctuation`
    /// toward the page's background (R7b-2).
    static let figureSyntaxFadeFraction: CGFloat = 0.55

    /// A figure line's syntax colours: `faded`, painted on every figure line,
    /// is `syntaxPunctuation` BLENDED toward the background, an opaque colour
    /// — never an alpha, because the focus dim sets alpha absolutely
    /// (`withAlphaComponent(0.4)`) and would make an alpha-faded line
    /// brighter when dimmed; `shown` is the caret's line, plain
    /// `syntaxPunctuation` as every other syntax mark.
    static func figureSyntaxColours(_ palette: ThemePalette) -> (faded: NSColor, shown: NSColor) {
        let faded = palette.syntaxPunctuation.blended(withFraction: figureSyntaxFadeFraction,
                                                      of: palette.background)
        return (faded ?? palette.syntaxPunctuation, palette.syntaxPunctuation)
    }

    /// The palette a paint under `theme` uses now (the system appearance
    /// resolves a Follow System theme), for a caller outside the paint.
    static func palette(for theme: Theme) -> ThemePalette {
        theme.resolved(systemAppearanceIsDark: systemIsDark()).palette
    }

    /// Where each figure line starts: the line of each closing `](path)`
    /// token, as `FigureThumbnailLayout.figurePath(closing:in:)` reads it.
    static func figureLineStarts(tokens: [Token], text: NSString) -> Set<Int> {
        var starts = Set<Int>()
        for token in tokens where FigureThumbnailLayout.figurePath(closing: token, in: text) != nil {
            starts.insert(text.lineRange(for: NSRange(location: token.range.location, length: 0)).location)
        }
        return starts
    }

    /// Whether `token` is a figure line's syntax: a `.figureSyntax` token
    /// (only a figure line has one), or an `.attributeBlock` on a figure line
    /// — a heading's or a pipe table's caption label keeps its own colour.
    static func isFigureLineSyntax(_ token: Token, figureLines: Set<Int>, text: NSString) -> Bool {
        switch token.kind {
        case .figureSyntax:
            return true
        case .attributeBlock:
            guard !figureLines.isEmpty else { return false }
            return figureLines.contains(
                text.lineRange(for: NSRange(location: token.range.location, length: 0)).location)
        default:
            return false
        }
    }

    public func bodyTypingAttributes(
        theme: Theme,
        typography: TypographySettings
    ) -> [NSAttributedString.Key: Any] {
        let resolved = theme.resolved(systemAppearanceIsDark: Self.systemIsDark())
        return bodyAttributes(
            palette: resolved.palette,
            baseFont: baseFont(for: typography),
            typography: typography)
    }

    /// Width of the body text column, in points, given the configured page
    /// width (in characters) and current font. Uses an English pangram to
    /// measure the *average* character width — M-width overestimates by ~2×
    /// for body text and produces uncomfortably wide columns.
    public func textColumnWidth(
        typography: TypographySettings
    ) -> CGFloat {
        let font = baseFont(for: typography)
        let sample = "the quick brown fox jumps over the lazy dog"
        let sampleWidth = (sample as NSString)
            .size(withAttributes: [.font: font]).width
        let avgCharWidth = sampleWidth / CGFloat(sample.count)
        return avgCharWidth * CGFloat(typography.pageWidthCharacters)
    }

    static func systemIsDark() -> Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func baseFont(for typography: TypographySettings) -> NSFont {
        NSFont(name: typography.fontFamily, size: CGFloat(typography.fontSize))
            ?? NSFont.systemFont(ofSize: CGFloat(typography.fontSize))
    }

    private func bodyAttributes(
        palette: ThemePalette,
        baseFont: NSFont,
        typography: TypographySettings
    ) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        // Use lineSpacing rather than lineHeightMultiple so the NSTextView
        // insertion point (which tracks line-box height) stays at glyph height.
        paragraph.lineSpacing =
            max(0, baseFont.pointSize * CGFloat(typography.lineHeightMultiplier - 1.0))
        paragraph.paragraphSpacing =
            baseFont.pointSize * CGFloat(typography.paragraphSpacingMultiplier)
        return [
            .font: baseFont,
            .foregroundColor: palette.bodyText,
            .paragraphStyle: paragraph,
        ]
    }

    private func attributes(
        for kind: Token.Kind,
        palette: ThemePalette,
        baseFont: NSFont
    ) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .heading(let level):
            let scale: CGFloat = level == 1 ? 1.6 : level == 2 ? 1.4 : level == 3 ? 1.25 : 1.1
            let font = NSFont(
                descriptor: baseFont.fontDescriptor.withSymbolicTraits(.bold),
                size: baseFont.pointSize * scale
            ) ?? baseFont
            return [.font: font, .foregroundColor: palette.heading]

        case .emphasis(let traits):
            var symbolic: NSFontDescriptor.SymbolicTraits = []
            if traits.contains(.bold) { symbolic.insert(.bold) }
            if traits.contains(.italic) { symbolic.insert(.italic) }
            let font = NSFont(
                descriptor: baseFont.fontDescriptor.withSymbolicTraits(symbolic),
                size: baseFont.pointSize
            ) ?? baseFont
            // Strikethrough is an attribute, not a font trait — compose it with
            // any bold/italic font above (mirrors the task-row idiom at the
            // .taskBody case in applyTypography).
            var attrs: [NSAttributedString.Key: Any] = [.font: font]
            if traits.contains(.strikethrough) {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            return attrs

        case .code:
            let mono = NSFont.monospacedSystemFont(
                ofSize: baseFont.pointSize - 1, weight: .regular)
            return [.font: mono, .foregroundColor: palette.code]

        case .link:
            return [.foregroundColor: palette.link,
                    .underlineStyle: NSUnderlineStyle.single.rawValue]

        case .wikiLink:
            // Real styling is added in T6 (with a resolver). Returning
            // empty attrs keeps the exhaustive switch compiling and lets
            // base body attributes apply for now.
            return [:]

        case .listMarker, .blockquote, .horizontalRule:
            return [.foregroundColor: palette.syntaxPunctuation]

        case .syntaxPunctuation:
            return [.foregroundColor: palette.syntaxPunctuation]

        case .plain:
            return [:]

        case .fountainElement:
            // ProseMode never produces fountain element tokens, but the
            // exhaustive switch must handle the case.
            return [:]

        case .checkbox:
            // Handled inline in applyTypography (stamps MaughamCheckboxAttr +
            // hand cursor). This branch is dead code per the dispatch above,
            // but keeps the switch exhaustive.
            return [:]

        case .taskBody:
            // Handled inline in applyTypography. Return [:] here to keep the
            // switch exhaustive; the paint pass calls addAttributes directly.
            return [:]

        case .invisibleAnchor:
            // Handled inline in applyTypography. Return [:] here.
            return [:]

        // Report elements (plan 3a). The raw text stays visible, styled
        // quietly; resolved labels are plan 3b's drawn overlay.
        case .tableSyntax, .footnoteLabel, .figureSyntax, .attributeBlock:
            return [.foregroundColor: palette.syntaxPunctuation]

        case .tableCaption:
            let italic = NSFont(
                descriptor: baseFont.fontDescriptor.withSymbolicTraits(.italic),
                size: baseFont.pointSize
            ) ?? baseFont
            return [.font: italic, .foregroundColor: palette.syntaxPunctuation]

        case .footnoteReference:
            let small = NSFont(
                descriptor: baseFont.fontDescriptor,
                size: (baseFont.pointSize * 0.7).rounded()
            ) ?? baseFont
            return [.font: small,
                    // 0.3×: raised clearly, yet inside the line's own ascent, so
                    // the line doesn't grow (ReportTokenizerTests measures it).
                    .baselineOffset: (baseFont.pointSize * 0.3).rounded(),
                    .foregroundColor: Self.quietTint(palette)]

        case .citation, .crossReference:
            return [.foregroundColor: Self.quietTint(palette)]

        case .tableHeader:
            // Handled inline in applyTypography (adds the bold trait on top
            // of whatever font the cell's own tokens set).
            return [:]

        case .tableBlock, .notePicture:
            // Structure only: how a caret finds its table, and which lines a
            // note's pictures hang under. No styling.
            return [:]
        }
    }

    /// Gives each figure line's paragraph room for its thumbnail or card: the
    /// body paragraph style with `figureRoom(path as written, line start)`
    /// more `paragraphSpacing`. An attribute, never a character (tripwires 1, 26).
    ///
    /// `figureRoom` is the coordinator's `figureRoom(forLinePath:at:)` (report
    /// plan 7a Task 4): an image figure's or a cache miss's
    /// `FigureThumbnailLayout.reservedHeight`, a table figure's card height
    /// from its cached model, and the in-place grid's room for the one line
    /// it is expanded on (report plan 7c Task 6, keyed by the line's start so
    /// the same figure on another line keeps its card, R7c-4). Both paints
    /// read the same function of the path and the line, so window ≡ whole
    /// document holds; it reads memory only. A caller with none (a test, the
    /// protocol witness) gets the fixed height.
    ///
    /// Keyed on the LINE, not the token: a windowed paint that covers any part
    /// of a figure line (the caption, say) has just reset that part to the body
    /// style, so it puts the spacing back on the WHOLE line, as the
    /// whole-document paint does. The whole line, not only the painted part,
    /// because the room now depends on the path: an edit to the path changes
    /// the room of the line's unpainted start too
    /// (`WindowedTypographyEquivalenceTests`' thumbnail and card cases). Only
    /// `.paragraphStyle` is touched outside the window, on that line alone.
    private func reserveFigureThumbnailSpace(
        in storage: NSTextStorage, tokens: [Token], window: NSRange, body: NSParagraphStyle?,
        figureRoom: (String, Int) -> CGFloat
    ) {
        let text = storage.string as NSString
        // One style per distinct room, shared by every line that needs it.
        var styles: [CGFloat: NSParagraphStyle] = [:]
        for token in tokens {
            guard let path = drawsNotePictures
                    ? NotePictures.path(of: token, in: text)
                    : FigureThumbnailLayout.figurePath(closing: token, in: text)
            else { continue }
            let line = text.lineRange(for: NSRange(location: token.range.location, length: 0))
            guard NSIntersectionRange(line, window).length > 0 else { continue }
            let room = figureRoom(path, line.location)
            let figureStyle: NSParagraphStyle
            if let shared = styles[room] {
                figureStyle = shared
            } else {
                figureStyle = Self.figureLineStyle(body: body, room: room)
                styles[room] = figureStyle
            }
            storage.addAttribute(.paragraphStyle, value: figureStyle, range: line)
        }
    }

    /// A figure line's paragraph style: the body's, with `room` added to its
    /// `paragraphSpacing`. The one spelling both paints and
    /// `refreshFigureRooms` use, so they cannot disagree.
    private static func figureLineStyle(body: NSParagraphStyle?, room: CGFloat) -> NSParagraphStyle {
        let style = (body?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.paragraphSpacing += room
        return style
    }

    /// **Re-lays out the figure lines whose room has changed** (report plan
    /// 7a Task 5), and no other: for each of `lines`, the style a paint would
    /// put there now (`figureRoom` of its path and line start) is compared with the style it
    /// carries, and only a line that differs gets an `addAttribute` of
    /// `.paragraphStyle` over the whole line, all in one
    /// `beginEditing`/`endEditing`. Never `setAttributes`, so nothing else
    /// on the line (focus dim, emphasis) is touched, and an attribute-only
    /// edit invalidates layout from that line alone — no scroll snap.
    /// Returns the lines it touched, in order.
    /// - Parameter lines: the figure lines (`FigureThumbnailLayout.Mark`s),
    ///   each with the path as written; the whole line, terminator included,
    ///   is restyled.
    ///
    /// In a note the room is also taken OFF a line that has it and is no
    /// longer a picture: a ``` typed far above turns a picture line into code
    /// without touching it, so the settle's windowed paint never reaches it.
    @discardableResult
    func refreshFigureRooms(
        in storage: NSTextStorage, theme: Theme, typography: TypographySettings,
        lines: [FigureThumbnailLayout.Mark], figureRoom: (String, Int) -> CGFloat
    ) -> [NSRange] {
        guard reservesFigureThumbnails || drawsNotePictures else { return [] }
        let body = bodyTypingAttributes(theme: theme, typography: typography)[.paragraphStyle]
            as? NSParagraphStyle
        let text = storage.string as NSString
        var touched: [NSRange] = []
        if drawsNotePictures, let body {
            for stale in Self.linesWithRoom(in: storage, body: body, besides: lines) {
                if touched.isEmpty { storage.beginEditing() }
                storage.addAttribute(.paragraphStyle, value: body, range: stale)
                touched.append(stale)
            }
        }
        for mark in lines where mark.lineRange.length > 0 && NSMaxRange(mark.lineRange) <= text.length {
            // The line with its terminator, as `reserveFigureThumbnailSpace` styles it.
            let line = text.lineRange(for: NSRange(location: mark.lineRange.location, length: 0))
            let wanted = Self.figureLineStyle(body: body, room: figureRoom(mark.path, line.location))
            let current = storage.attribute(.paragraphStyle, at: line.location,
                                            effectiveRange: nil) as? NSParagraphStyle
            if current?.isEqual(wanted) == true { continue }
            if touched.isEmpty { storage.beginEditing() }
            storage.addAttribute(.paragraphStyle, value: wanted, range: line)
            touched.append(line)
        }
        if !touched.isEmpty { storage.endEditing() }
        return touched
    }

    /// The stretches that carry a picture's room and are on none of `lines`.
    private static func linesWithRoom(
        in storage: NSTextStorage, body: NSParagraphStyle, besides lines: [FigureThumbnailLayout.Mark]
    ) -> [NSRange] {
        let pictures = Set(lines.map(\.lineRange.location))
        let text = storage.string as NSString
        var out: [NSRange] = []
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) {
            value, range, _ in
            guard let style = value as? NSParagraphStyle,
                  style.paragraphSpacing > body.paragraphSpacing else { return }
            // Two picture lines in a row share one run, so ask each line.
            var at = range.location
            while at < NSMaxRange(range) {
                let line = text.lineRange(for: NSRange(location: at, length: 0))
                if !pictures.contains(line.location) { out.append(NSIntersectionRange(line, range)) }
                at = max(NSMaxRange(line), at + 1)
            }
        }
        return out
    }

    /// The tint for citations, cross-references and footnote references: the
    /// theme's link colour folded halfway toward body text, so it reads as a
    /// reference without competing with a real (underlined) link.
    static func quietTint(_ palette: ThemePalette) -> NSColor {
        palette.link.blended(withFraction: 0.45, of: palette.bodyText) ?? palette.link
    }

    /// `font` with the bold trait added to the traits it already has.
    private static func addingBold(to font: NSFont) -> NSFont {
        let traits = font.fontDescriptor.symbolicTraits.union(.bold)
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits),
                      size: font.pointSize) ?? font
    }
}
