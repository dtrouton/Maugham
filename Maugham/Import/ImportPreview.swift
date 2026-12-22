import AppKit
import MaughamCore
import SwiftUI

/// A text as it will be written, ready to be shown: made off the main actor,
/// since a book is a few million characters.
struct ImportPreview: @unchecked Sendable, Equatable {
    /// Which text it is; two of one id are the same.
    let id: String
    /// Never changed once made.
    let text: NSAttributedString
    /// What the writer can point at, in UTF-16: the file's own paragraphs.
    let units: [Range<Int>]
    /// Where a scene may break: the start of the paragraph after it.
    let breaks: [Int]
    /// Paragraphs that are not in the text beside it.
    let differs: [Range<Int>]

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    init(id: String, paragraphs: [String], starts: [Int]?, breaks: [Int] = [], differs: Set<Int> = [], isScript: Bool) {
        self.id = id
        var offsets: [Range<Int>] = []
        var at = 0
        for paragraph in paragraphs {
            let length = paragraph.utf16.count
            offsets.append(at..<(at + length))
            at += length + 2
        }
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.15
        let plain = NSFont.systemFont(ofSize: 14)
        let font = isScript ? .monospacedSystemFont(ofSize: 13, weight: .regular)
            : plain.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 14) } ?? plain
        text = NSAttributedString(string: paragraphs.joined(separator: "\n\n"),
                                  attributes: [.font: font, .paragraphStyle: style, .foregroundColor: NSColor.textColor])
        let end = text.length
        if let starts {
            units = starts.enumerated().map { n, start in
                let next = n + 1 < starts.count ? starts[n + 1] : end
                return start..<max(start, next)
            }
        } else {
            units = offsets
        }
        self.breaks = breaks.compactMap { offsets.indices.contains($0) ? offsets[$0].lowerBound : nil }
        self.differs = differs.sorted().compactMap { offsets.indices.contains($0) ? offsets[$0] : nil }
    }

    init(_ row: ImportPlan.Row) {
        self.init(id: "\(row.textVersion)", paragraphs: row.written.paragraphs, starts: row.written.starts.map(\.offset),
                  breaks: row.writesSceneBreaks ? [] : row.written.possibleSceneBreaks, isScript: row.form == .script)
    }
}

/// The preview: read only, with one paragraph pointed at by a click or the
/// arrow keys, which is where Split Here cuts.
struct ImportTextView: NSViewRepresentable {
    let preview: ImportPreview
    /// Whether a paragraph can be pointed at.
    var points = true
    let label: String
    /// Where the pointed-at paragraph starts, in UTF-16.
    var onPoint: (Int) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        // The older layout, which lays out only what is near the eye.
        let view = PointingTextView(usingTextLayoutManager: false)
        view.layoutManager?.allowsNonContiguousLayout = true
        view.isEditable = false
        view.isRichText = false
        view.drawsBackground = true
        view.backgroundColor = .textBackgroundColor
        view.textContainerInset = NSSize(width: 26, height: 14)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? PointingTextView else { return }
        context.coordinator.onPoint = onPoint
        view.setAccessibilityLabel(label)
        view.points = points
        guard context.coordinator.shown != preview else { return }
        context.coordinator.shown = preview
        view.show(preview)
        view.scroll(.zero)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var shown: ImportPreview?
        var onPoint: (Int) -> Void = { _ in }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? PointingTextView, let start = view.pointAtSelection() else { return }
            // Not while SwiftUI is putting the text in.
            Task { onPoint(start) }
        }
    }
}

final class PointingTextView: NSTextView {
    var points = true
    private var preview: ImportPreview?
    private(set) var pointedAt = 0

    func show(_ preview: ImportPreview) {
        self.preview = preview
        pointedAt = 0
        textStorage?.setAttributedString(preview.text)
        setSelectedRange(NSRange(location: 0, length: 0))
        needsDisplay = true
    }

    /// The start of the paragraph the selection begins in.
    func pointAtSelection() -> Int? {
        guard let preview, !preview.units.isEmpty else { return nil }
        pointedAt = Self.unit(at: selectedRange().location, in: preview.units)
        needsDisplay = true
        return preview.units[pointedAt].lowerBound
    }

    static func unit(at location: Int, in units: [Range<Int>]) -> Int {
        var low = 0, high = units.count
        while low < high {
            let middle = (low + high) / 2
            if units[middle].lowerBound <= location { low = middle + 1 } else { high = middle }
        }
        return max(low - 1, 0)
    }

    /// The arrows go by paragraph, as nothing is typed here.
    override func keyDown(with event: NSEvent) {
        let isPlain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        switch (isPlain && points, event.keyCode) {
        case (true, 125): point(by: 1)
        case (true, 126): point(by: -1)
        default: super.keyDown(with: event)
        }
    }

    func point(by step: Int) {
        guard let preview, preview.units.indices.contains(pointedAt + step) else { return }
        let unit = preview.units[pointedAt + step]
        setSelectedRange(NSRange(location: unit.lowerBound, length: 0))
        scrollRangeToVisible(NSRange(location: unit.lowerBound, length: min(unit.count, 200)))
    }

    /// The bar beside the paragraph pointed at, or beside each that differs, and
    /// a dashed line where a scene may break. Shapes, so no colour is needed.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let preview, let layoutManager, let textContainer, preview.text.length > 0 else { return }
        let origin = textContainerOrigin
        let seen = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: seen, actualGlyphRange: nil)
        let shown = characters.location..<(characters.location + characters.length)

        func box(_ range: Range<Int>) -> NSRect {
            let end = min(range.upperBound, preview.text.length)
            var range = range.lowerBound..<max(range.lowerBound, end)
            // Not the blank line after it.
            let text = preview.text.string as NSString
            while range.count > 1, text.character(at: range.upperBound - 1) == 10 { range = range.lowerBound..<(range.upperBound - 1) }
            let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: range.lowerBound, length: range.count), actualCharacterRange: nil)
            return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).offsetBy(dx: origin.x, dy: origin.y)
        }
        func bar(_ range: Range<Int>, _ colour: NSColor) {
            let box = box(range)
            colour.setFill()
            NSBezierPath(roundedRect: NSRect(x: 10, y: box.minY, width: 4, height: box.height), xRadius: 2, yRadius: 2).fill()
        }
        for range in preview.differs where range.overlaps(shown) { bar(range, .systemOrange) }
        if points, preview.units.indices.contains(pointedAt) {
            let unit = preview.units[pointedAt]
            if unit.overlaps(shown) { bar(unit, .controlAccentColor) }
        }
        for start in preview.breaks where shown.contains(start) {
            let y = box(start..<(start + 1)).minY - 9
            let line = NSBezierPath()
            line.move(to: NSPoint(x: origin.x, y: y))
            line.line(to: NSPoint(x: bounds.width - origin.x, y: y))
            line.setLineDash([3, 4], count: 2, phase: 0)
            NSColor.secondaryLabelColor.setStroke()
            line.stroke()
        }
    }
}

/// Two texts side by side. Nothing can be changed here.
struct ImportCompareView: View {
    struct Side: Sendable, Equatable {
        let other: ImportDuplicates.Other
        let title: String
        let detail: String
        let paragraphs: [String]
        let isScript: Bool
        let key: String
    }

    let left: Side
    /// What it can be beside: the others of its group, or a piece.
    let others: [Side]
    let done: () -> Void
    @State private var chosen: ImportDuplicates.Other?
    @State private var shown: (left: ImportPreview, right: ImportPreview)?

    private var right: Side? { others.first { $0.other == chosen } ?? others.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Compare").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if others.count > 1 {
                    Picker("with", selection: Binding(get: { right?.other }, set: { chosen = $0 })) {
                        ForEach(others, id: \.other) { Text("\($0.title), \($0.detail)").tag(Optional($0.other)) }
                    }
                    .fixedSize()
                }
                Spacer()
                Label {
                    Text("A bar marks a paragraph that is not in the other, word for word.")
                } icon: {
                    RoundedRectangle(cornerRadius: 2).fill(.orange).frame(width: 4, height: 14)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            if let right {
                HStack(spacing: 0) {
                    column(left, shown?.left)
                    Divider()
                    column(right, shown?.right)
                }
            }
            Divider()
            HStack {
                Text("Nothing is changed here.").foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .onExitCommand(perform: done)
        .task(id: right) {
            guard let right else { return }
            let left = left
            shown = await Task.detached(priority: .userInitiated) {
                let mine = left.paragraphs.map(ImportText.evened), theirs = right.paragraphs.map(ImportText.evened)
                func apart(_ a: [String], from b: [String]) -> Set<Int> {
                    let known = Set(b)
                    return Set(a.indices.filter { !a[$0].isEmpty && !known.contains(a[$0]) })
                }
                return (ImportPreview(id: "\(left.key) beside \(right.key)", paragraphs: left.paragraphs, starts: nil,
                                      differs: apart(mine, from: theirs), isScript: left.isScript),
                        ImportPreview(id: "\(right.key) beside \(left.key)", paragraphs: right.paragraphs, starts: nil,
                                      differs: apart(theirs, from: mine), isScript: right.isScript))
            }.value
        }
    }

    private func column(_ side: Side, _ preview: ImportPreview?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(side.title).font(.headline).lineLimit(1)
                Text(side.detail + (preview.map { " · " + Self.differing($0.differs.count) } ?? ""))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(12)
            .accessibilityElement(children: .combine)
            if let preview {
                ImportTextView(preview: preview, points: false, label: side.title)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
    }

    static func differing(_ count: Int) -> String {
        count == 0 ? "nothing the other has not" : ImportWords.counted(count, "paragraph differs", "paragraphs differ")
    }
}
