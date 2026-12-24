import XCTest
import AppKit
@testable import Maugham

/// Audit A4: `ResearchNotePreviewPane` used to turn every non-empty line into
/// its own `.paragraph` block, so hard-wrapped prose rendered as stacked line
/// fragments instead of flowing paragraphs. `parse` accumulates consecutive
/// non-empty, non-heading, non-solo-image lines and joins them with a
/// newline, preserving the writer's own line break inside the paragraph
/// (parsed with `.inlineOnlyPreservingWhitespace` so Markdown's default
/// soft-break-to-space collapse never eats it); a blank line, heading, solo
/// image, or end of text flushes the buffer.
final class ResearchNotePreviewParseTests: XCTestCase {
    typealias Block = ResearchNotePreviewPane.Block

    private func makeProject() throws -> URL {
        let tmp = TestTemp.root
            .appendingPathComponent("ResearchPreview-\(UUID())")
        try FileManager.default.createDirectory(
            at: tmp.appendingPathComponent("research"), withIntermediateDirectories: true)
        return tmp
    }

    /// Writes a tiny real PNG so `NSImage(contentsOf:)` succeeds the way it
    /// would against a writer's actual pasted image.
    private func writeImage(named name: String, in project: URL) throws {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        image.unlockFocus()
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return XCTFail("failed to build test PNG fixture")
        }
        try pngData.write(to: project.appendingPathComponent("research/\(name)"))
    }

    private func plainText(_ block: Block) -> String? {
        guard case .paragraph(let attr) = block else { return nil }
        return String(attr.characters)
    }

    func test_hardWrappedLinesJoinIntoOneParagraph() throws {
        let project = try makeProject()
        let text = "line one\nline two\n\npara two"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 2, "blank line separates exactly two paragraphs")
        XCTAssertEqual(plainText(blocks[0]), "line one\nline two")
        XCTAssertEqual(plainText(blocks[1]), "para two")
    }

    func test_headingFlushesParagraphBuffer() throws {
        let project = try makeProject()
        let text = "line one\n# Heading\nline two"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(plainText(blocks[0]), "line one")
        guard case .heading(let level, let headingText) = blocks[1] else {
            return XCTFail("expected heading, got \(blocks[1])")
        }
        XCTAssertEqual(level, 1); XCTAssertEqual(headingText, "Heading")
        XCTAssertEqual(plainText(blocks[2]), "line two")
    }

    func test_soloImageFlushesParagraphBuffer() throws {
        let project = try makeProject()
        try writeImage(named: "photo.png", in: project)
        let text = "line one\n![alt](./photo.png)\nline two"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 3, "got \(blocks)")
        XCTAssertEqual(plainText(blocks[0]), "line one")
        guard case .image = blocks[1] else { return XCTFail("expected image, got \(blocks[1])") }
        XCTAssertEqual(plainText(blocks[2]), "line two")
    }

    /// If an `![alt](./path)` line's image can't actually be loaded (missing
    /// file), it is not a real image block — it falls through and joins the
    /// paragraph buffer as text, same as any other line, rather than always
    /// isolating itself as its own paragraph. The joined buffer still goes
    /// through `AttributedString(markdown:)`, which parses `![alt](url)` as
    /// Markdown image syntax and renders only the alt text (no inline image
    /// support in `AttributedString`) — so the surviving text is "alt", not
    /// the raw `![alt](./missing.png)` source line.
    func test_missingImageFile_lineJoinsParagraphBufferAsText() throws {
        let project = try makeProject()
        // Deliberately do NOT write research/missing.png.
        let text = "line one\n![alt](./missing.png)\nline two"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 1, "got \(blocks)")
        XCTAssertEqual(plainText(blocks[0]), "line one\nalt\nline two")
    }

    func test_endOfTextFlushesTrailingParagraph() throws {
        let project = try makeProject()
        let text = "only one\nwrapped line"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(plainText(blocks[0]), "only one\nwrapped line")
    }

    // MARK: - Task 4: a line break inside a paragraph renders as one

    func test_singleNewlineSurvivesInsideOneParagraph() throws {
        let project = try makeProject()
        let text = "first line\nsecond line"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 1, "got \(blocks)")
        let plain = plainText(blocks[0])
        XCTAssertEqual(plain, "first line\nsecond line")
        XCTAssertTrue(plain?.contains("\n") == true, "the line break must survive, not collapse to a space")
    }

    func test_blankLineStillSeparatesTwoParagraphs() throws {
        let project = try makeProject()
        let text = "a\n\nb"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 2, "got \(blocks)")
        XCTAssertEqual(plainText(blocks[0]), "a")
        XCTAssertEqual(plainText(blocks[1]), "b")
    }

    /// Emphasis must still resolve ACROSS a preserved line break: `*a\nb*` is
    /// one run of `AttributedString` inline Markdown, not two runs split by
    /// the newline, so the writer's italics spanning a hard-wrapped sentence
    /// keep working under the new parsing options.
    func test_emphasisSpansAPreservedLineBreak() throws {
        let project = try makeProject()
        let text = "*a\nb*"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 1, "got \(blocks)")
        guard case .paragraph(let attr) = blocks[0] else {
            return XCTFail("expected paragraph, got \(blocks[0])")
        }
        XCTAssertEqual(String(attr.characters), "a\nb")
        let emphasizedRuns = attr.runs.filter {
            $0.inlinePresentationIntent?.contains(.emphasized) == true
        }
        XCTAssertFalse(emphasizedRuns.isEmpty, "expected at least one emphasized run spanning the break")
        for run in emphasizedRuns {
            let runText = String(attr[run.range].characters)
            XCTAssertTrue(runText == "a" || runText == "b" || runText == "a\nb",
                          "unexpected emphasized run text: \(runText)")
        }
    }

    // MARK: - Pictures are read once

    private func picture(width: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 4, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// The pane parses at every draw; a new image each time was a disk read
    /// per picture per draw. A replaced file is still seen.
    func test_aPictureIsReadAgainOnlyWhenItsFileChanges() throws {
        let project = try makeProject()
        let file = project.appendingPathComponent("research/bell.png")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try picture(width: 4).write(to: file)
        func drawn() throws -> NSImage {
            let blocks = ResearchNotePreviewPane.parse(
                text: "![](./bell.png)", notePath: "research/sarah.md", projectURL: project)
            guard case .image(let image)? = blocks.first else {
                XCTFail("no picture in \(blocks)"); return NSImage()
            }
            return image
        }
        XCTAssertEqual(try drawn().representations.first?.pixelsWide, 4)
        // By key, never by asking for the same object twice: macOS empties an
        // `NSCache` when it likes (it did once, in 0.54.1's release run).
        let first = try XCTUnwrap(ResearchNotePreviewPane.cacheKey(for: file))
        XCTAssertEqual(ResearchNotePreviewPane.cacheKey(for: file), first, "the same file is the same picture")

        try picture(width: 9).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceReferenceDate: 1)], ofItemAtPath: file.path)
        XCTAssertNotEqual(ResearchNotePreviewPane.cacheKey(for: file), first)
        XCTAssertEqual(try drawn().representations.first?.pixelsWide, 9, "a replaced file is read again")
    }

    /// A few bytes whose header claims too many pixels: the line's text stays.
    /// The control is the same forgery under the cap.
    func test_aPictureClaimingTooManyPixelsIsNotDrawn() throws {
        let project = try makeProject()
        let file = project.appendingPathComponent("research/huge.bmp")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        func isDrawn(side: Int32) throws -> Bool {
            try NotePictureFixture.bmpClaiming(side: side).write(to: file)
            let blocks = ResearchNotePreviewPane.parse(
                text: "![](./huge.bmp)", notePath: "research/sarah.md", projectURL: project)
            return blocks.contains { if case .image = $0 { return true } else { return false } }
        }
        XCTAssertTrue(try isDrawn(side: 10_000), "the control")
        XCTAssertFalse(try isDrawn(side: 20_000))
    }

    func test_aPictureStatingAnImpossibleSizeCostsTheWholeCacheAndNoCrash() {
        func image(_ side: Int) -> NSImage {
            let pixels = NSCustomImageRep(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
            (pixels.pixelsWide, pixels.pixelsHigh) = (side, side)
            let image = NSImage(size: pixels.size)
            image.addRepresentation(pixels)
            return image
        }
        XCTAssertEqual(ResearchNotePreviewPane.cost(of: image(10)), 400)
        // The largest size a drawing can state: its bytes are past `Int`.
        let huge = image(Int(Int32.max))
        XCTAssertEqual(huge.representations.first?.pixelsWide, Int(Int32.max), "premise")
        XCTAssertEqual(ResearchNotePreviewPane.cost(of: huge), ResearchNotePreviewPane.costLimit)
        XCTAssertEqual(ResearchNotePreviewPane.cost(of: NSImage()), 1)
    }

    /// Neither a folder nor a pipe is opened, whatever its name: opening a
    /// pipe never finishes.
    func test_aFolderOrAPipeNamedLikeAPictureIsNotOpened() throws {
        let project = try makeProject()
        let folder = project.appendingPathComponent("research")
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("folder.png"), withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(folder.appendingPathComponent("pipe.png").path, 0o600), 0)
        for name in ["folder.png", "pipe.png"] {
            let blocks = ResearchNotePreviewPane.parse(
                text: "![](./\(name))", notePath: "research/sarah.md", projectURL: project)
            guard case .paragraph? = blocks.first else { return XCTFail("\(name): \(blocks)") }
        }
    }

    /// Only a file's first picture is read, and at the pane's size: a second
    /// one inside it can claim what it likes. A PDF is still drawn.
    func test_aPictureIsReadOnceAtThePanesSize() throws {
        let project = try makeProject()
        func picture(_ side: Int) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            return try XCTUnwrap(context.makeImage())
        }
        let two = project.appendingPathComponent("two.tiff")
        let file = try XCTUnwrap(CGImageDestinationCreateWithURL(two as CFURL, "public.tiff" as CFString, 2, nil))
        for side in [3000, 40] { CGImageDestinationAddImage(file, try picture(side), nil) }
        XCTAssertTrue(CGImageDestinationFinalize(file))
        let read = try XCTUnwrap(ResearchNotePreviewPane.readImage(at: two))
        XCTAssertEqual(read.representations.map(\.pixelsWide), [ResearchNotePreviewPane.maxPixelSize])

        let pdf = project.appendingPathComponent("plan.pdf")
        var box = CGRect(x: 0, y: 0, width: 30, height: 20)
        let page = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
        page.beginPDFPage(nil); page.endPDFPage(); page.closePDF()
        XCTAssertNotNil(ResearchNotePreviewPane.readImage(at: pdf))
    }

    // MARK: - Shared block parser cutover: new block kinds

    private func codeText(_ block: Block) -> String? {
        guard case .code(let text) = block else { return nil }
        return text
    }

    func test_fenceRendersAsMonospaceVerbatim() throws {
        let project = try makeProject()
        let text = "```swift\nlet x = 1\n  indented\n```"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 1, "got \(blocks)")
        XCTAssertEqual(codeText(blocks[0]), "let x = 1\n  indented")
    }

    func test_listRendersBulletAndOrderedItems() throws {
        let project = try makeProject()
        let text = "- one\n- two\n\n1. first\n2. second"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 4, "got \(blocks)")
        guard case .listItem(let ordered0, let index0, let text0) = blocks[0] else {
            return XCTFail("expected listItem, got \(blocks[0])")
        }
        XCTAssertFalse(ordered0)
        XCTAssertNil(index0)
        XCTAssertEqual(String(text0.characters), "one")

        guard case .listItem(let ordered2, let index2, let text2) = blocks[2] else {
            return XCTFail("expected listItem, got \(blocks[2])")
        }
        XCTAssertTrue(ordered2)
        XCTAssertEqual(index2, 1)
        XCTAssertEqual(String(text2.characters), "first")
    }

    /// **A list item's own whitespace does not reach the rendered row** —
    /// whole-branch review M3, 2026-08-26.
    ///
    /// This pane parses with `.inlineOnlyPreservingWhitespace` so a writer's
    /// hard wrap survives inside a paragraph, and that option preserves every
    /// space it is handed rather than collapsing runs the way `.full` did. A
    /// wrapped list item is joined out of several source lines, so any spacing
    /// left on one of them lands in the middle of the row's text.
    func test_aWrappedListItemCarriesNoneOfItsSourceWhitespace() throws {
        let project = try makeProject()
        // Indented continuation, and a trailing space on the item's first line —
        // both invisible in the writer's file, both preserved by the new options.
        let text = "-   the fog came down   \n    over the whole valley"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 1, "got \(blocks)")
        guard case .listItem(_, _, let attr) = blocks[0] else {
            return XCTFail("expected listItem, got \(blocks[0])")
        }
        XCTAssertEqual(String(attr.characters),
                       "the fog came down over the whole valley",
                       "one space between the joined lines, and none leading — "
                       + "the bullet is drawn by the view, so any indentation "
                       + "here is a second, ragged one beside it")
    }

    func test_tableRendersHeaderAndRows() throws {
        let project = try makeProject()
        let text = "| a | b |\n|---|---|\n| 1 | 2 |"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 1, "got \(blocks)")
        guard case .table(let header, let rows) = blocks[0] else {
            return XCTFail("expected table, got \(blocks[0])")
        }
        XCTAssertEqual(header, ["a", "b"])
        XCTAssertEqual(rows, [["1", "2"]])
    }

    func test_blockquoteFlattensToAccentQuote() throws {
        let project = try makeProject()
        let text = "> quoted line"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 1, "got \(blocks)")
        guard case .quote(let attr) = blocks[0] else {
            return XCTFail("expected quote, got \(blocks[0])")
        }
        XCTAssertEqual(String(attr.characters), "quoted line")
    }

    func test_thematicBreakRendersAsDivider() throws {
        let project = try makeProject()
        let text = "para one\n\n---\n\npara two"
        let blocks = ResearchNotePreviewPane.parse(
            text: text, notePath: "research/sarah.md", projectURL: project)

        XCTAssertEqual(blocks.count, 3, "got \(blocks)")
        XCTAssertEqual(plainText(blocks[0]), "para one")
        guard case .divider = blocks[1] else { return XCTFail("expected divider, got \(blocks[1])") }
        XCTAssertEqual(plainText(blocks[2]), "para two")
    }
}
