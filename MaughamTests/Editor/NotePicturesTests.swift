import XCTest
import AppKit
import MaughamCore
@testable import Maugham

/// **Which lines of a research note have a picture drawn under them, and how
/// much room each gets** (`NotePictures.swift`), on a coordinator over real
/// files in a temp project. Values only: tokens, paragraph spacing, what the
/// overlay found. The settle and every look at the disk are awaited as tasks;
/// nothing waits on a clock. The real `ResearchNoteEditor` is
/// `NotePicturesMountedTests`.
@MainActor
final class NotePicturesTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        FontWarmup.ensure()
    }

    private var project: URL!
    private let notePath = "research/harbour.md"

    override func setUp() async throws {
        project = TestTemp.root.appendingPathComponent("note-pictures-unit-\(UUID().uuidString)")
        let assets = project.appendingPathComponent("research/a", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        for (name, width) in [("one.png", 10), ("two.png", 20), ("three.png", 30)] {
            try NotePictureFixture.png(width: width, height: 40)
                .write(to: assets.appendingPathComponent(name))
        }
        try Data("not a picture".utf8).write(to: assets.appendingPathComponent("junk.png"))
        try NotePictureFixture.png(width: 5, height: 5)
            .write(to: project.appendingPathComponent("outside.png"))
    }

    private func harness(_ text: String) -> EditorIntegrationHarness {
        let harness = EditorIntegrationHarness(
            mode: ProseMode(drawsNotePictures: true), initialText: text, cursorLocation: 0)
        harness.coordinator.restyleSettleDelayMs = 0
        harness.coordinator.figureImageResolver = { [project, notePath] in
            NotePictures.resolve($0, notePath: notePath, projectURL: project!)
        }
        harness.coordinator.attach(to: harness.textView)
        harness.textView.scrollToBeginningOfDocument(nil)
        return harness
    }

    /// Every look at the disk under way has answered.
    private func answered(_ harness: EditorIntegrationHarness) async {
        while let running = harness.coordinator.notePictureAnswers?.running { await running.value }
    }

    private func settled(_ harness: EditorIntegrationHarness) async {
        await harness.coordinator.deferredRestyleTask?.value
    }

    /// The room under the line holding `needle`, beyond a prose line's own.
    private func room(_ harness: EditorIntegrationHarness, _ needle: String,
                      file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
        let text = harness.textView.string as NSString
        let at = text.range(of: needle).location
        guard at != NSNotFound else { XCTFail("no \(needle)", file: file, line: line); return -1 }
        let style = harness.textView.textStorage?.attribute(
            .paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle
        let c = harness.coordinator
        let body = c.mode.bodyTypingAttributes(theme: c.theme, typography: c.typography)[.paragraphStyle]
            as? NSParagraphStyle
        return (style?.paragraphSpacing ?? -1) - (body?.paragraphSpacing ?? 0)
    }

    private let full = FigureThumbnailLayout.reservedHeight

    // MARK: - Which lines

    /// The editor and ⌘⇧P draw the same pictures, in the same order.
    func test_theEditorDrawsThePicturesThePreviewDraws() {
        let text = """
        # Harbour

        ![One](./a/one.png)

        Straight under a sentence.
        ![](./a/two.png)

        ```
        ![Fenced](./a/one.png)

        ![Fenced](./a/one.png)
        ```

        - Item
          ![Listed](./a/one.png)

        > ![Quoted](./a/one.png)

        Beside ![words](./a/one.png) here.

        ![Three](./a/three.png)
        """
        let preview = ResearchNotePreviewPane.parse(text: text, notePath: notePath, projectURL: project)
            .compactMap { block -> CGFloat? in
                if case .image(let image) = block { return image.size.width }
                return nil
            }
        let marks = NotePictures.marks(in: ProseMode(drawsNotePictures: true).tokenize(text),
                                       text: text as NSString)
        XCTAssertEqual(preview, [10, 20, 30], "premise: what the preview draws")
        XCTAssertEqual(marks.map(\.path), ["./a/one.png", "./a/two.png", "./a/three.png"])
    }

    /// Only a note's mode makes the token, so a chapter, a statement or a
    /// screenplay draws nothing it did not draw before.
    func test_noOtherSurfaceMakesPictureLines() {
        let text = "Under a sentence.\n![](./a/one.png)\n\n![One](./a/one.png)"
        for mode in [ProseMode(), ProseMode(reservesFigureThumbnails: true)] {
            XCTAssertFalse(mode.tokenize(text).contains {
                if case .notePicture = $0.kind { return true }
                return false
            })
        }
        XCTAssertEqual((WritingModeFactory.mode(for: notePath) as? ProseMode)?.drawsNotePictures, false)
        let manuscript = WritingModeFactory.mode(for: "a.md", figureThumbnails: true) as? ProseMode
        XCTAssertEqual(manuscript?.drawsNotePictures, false)
    }

    /// A note's picture is not a figure: no faded syntax, no figure lines for
    /// the cards, grids and numbers to find, no Insert commands.
    func test_aNoteGainsNoFigureBehaviour() {
        let c = harness("![One](./a/one.png){#fig:one}\n\n![Two](./a/two.png)").coordinator
        XCTAssertTrue(c.showsNotePictures)
        XCTAssertFalse(c.showsFigureThumbnails)
        XCTAssertFalse(c.paintsFigureSyntaxFaded)
        XCTAssertEqual(c.figureThumbnailMarks, [])
        XCTAssertFalse(c.answersInsertCommands)
        XCTAssertEqual(c.linePictureMarks.map(\.path), ["./a/two.png"], "a labelled line is not a picture line")
    }

    // MARK: - Where the picture is

    func test_aPictureIsFoundUnderTheNotesOwnFolderOnly() throws {
        func found(_ path: String, note: String = "research/harbour.md") -> Bool {
            if case .file = NotePictures.resolve(path, notePath: note, projectURL: project) { return true }
            return false
        }
        XCTAssertTrue(found("./a/one.png"))
        XCTAssertFalse(found("./../outside.png"), "above the note's folder")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: project.appendingPathComponent("outside.png").path), "premise: it is there")
        XCTAssertFalse(found(".//etc/hosts"))
        XCTAssertFalse(found("./a/one.png", note: "../elsewhere/harbour.md"), "a note path that leaves the project")
        XCTAssertFalse(found("./a"), "a folder")
        XCTAssertFalse(found("./a/none.png"))
        XCTAssertEqual(mkfifo(project.appendingPathComponent("research/a/pipe.png").path, 0o600), 0)
        XCTAssertFalse(found("./a/pipe.png"), "a pipe would never finish opening")
    }

    // MARK: - The room

    /// A note that opens with its pictures is laid out once: the room is there
    /// from the first paint, and the answers move nothing.
    func test_openingANoteWithItsPicturesMovesNothing() async throws {
        let h = harness("Boats.\n\n![One](./a/one.png)\n\nBetween.\n![](./a/two.png)\nAfter.")
        XCTAssertEqual(room(h, "![One]"), full, "before any look at the disk")
        XCTAssertEqual(room(h, "![](./a/two"), full)
        XCTAssertEqual(room(h, "Between"), 0)
        await answered(h)
        XCTAssertEqual(room(h, "![One]"), full)
        XCTAssertEqual(h.coordinator.figureRoomRefreshCount, 0, "no line was laid out again")
    }

    /// Missing, unreadable, or outside the note's folder: no room, nothing
    /// drawn, and the text as it was.
    func test_aPictureThatWillNotOpenIsLeftAsText() async throws {
        let text = "![Gone](./a/gone.png)\n\n![Junk](./a/junk.png)\n\n![Out](./../outside.png)\n\n![One](./a/one.png)\n\nAfter."
        let h = harness(text)
        await answered(h)
        for line in ["![Gone]", "![Junk]", "![Out]"] { XCTAssertEqual(room(h, line), 0, line) }
        XCTAssertEqual(room(h, "![One]"), full, "the control")
        let overlay = try XCTUnwrap(h.coordinator.figureThumbnailOverlay)
        let store = try XCTUnwrap(h.coordinator.figureThumbnailStore)
        overlay.display()
        for path in h.coordinator.linePictureMarks.map(\.path) { await store.pendingWork(for: path)?.value }
        overlay.display()
        XCTAssertEqual(overlay.lastVisibleFigureCount, 4, "premise: all four lines are in view")
        XCTAssertEqual(overlay.lastDrawn, [.thumbnail], "the one that opens, and no \"not found\" box")
        XCTAssertEqual(h.textView.string, text)
        XCTAssertNil(overlay.hitTest(NSPoint(x: 10, y: 10)), "a click goes to the text")
    }

    /// A small file whose header claims a huge picture is never handed to the
    /// decoder: it has no room and nothing is drawn, like any unreadable one.
    func test_aPictureClaimingTooManyPixelsIsRefusedFromItsHeader() async throws {
        let assets = project.appendingPathComponent("research/a")
        let bomb = assets.appendingPathComponent("bomb.bmp")
        try NotePictureFixture.bmpClaiming(side: 20_000).write(to: bomb)
        let large = assets.appendingPathComponent("large.bmp")
        try NotePictureFixture.bmpClaiming(side: 10_000).write(to: large)
        XCTAssertTrue(FigureThumbnailStore.opens(large), "the control: the same forgery under the cap")
        XCTAssertFalse(FigureThumbnailStore.opens(bomb))
        XCTAssertNil(FigureThumbnailStore.decode(bomb, columnWidth: 400, backingScale: 2))

        // The decode asks it too: an honest picture, against a small cap.
        let honest = assets.appendingPathComponent("one.png")   // 10 × 40
        XCTAssertNotNil(FigureThumbnailStore.decode(honest, columnWidth: 400, backingScale: 2, sourcePixelCap: 400))
        XCTAssertNil(FigureThumbnailStore.decode(honest, columnWidth: 400, backingScale: 2, sourcePixelCap: 399))
        XCTAssertTrue(CanvasThumbnails.claimsTooManyPixels(width: .max, height: 2), "an overflow is over the cap")

        let h = harness("![Bomb](./a/bomb.bmp)\n\n![One](./a/one.png)\n\nAfter.")
        await answered(h)
        XCTAssertEqual(room(h, "![Bomb]"), 0)
        XCTAssertEqual(room(h, "![One]"), full, "the control")
        let overlay = try XCTUnwrap(h.coordinator.figureThumbnailOverlay)
        let store = try XCTUnwrap(h.coordinator.figureThumbnailStore)
        overlay.display()
        for path in h.coordinator.linePictureMarks.map(\.path) { await store.pendingWork(for: path)?.value }
        overlay.display()
        XCTAssertEqual(overlay.lastVisibleFigureCount, 2, "premise: both lines are in view")
        XCTAssertEqual(overlay.lastDrawn, [.thumbnail], "the honest one alone")
    }

    /// A path the writer types has no room until its picture is known to open,
    /// so a half-typed one never pushes the text down and back.
    func test_aTypedPictureGetsItsRoomOnceItOpens() async throws {
        let h = harness("Boats.\n\n\n\nAfter.")
        h.setCursor(to: 8)
        for c in "![](./a/on)" { h.typeCharacter(c) }
        await settled(h)
        XCTAssertEqual(room(h, "![]("), 0, "unanswered")
        await answered(h)
        XCTAssertEqual(room(h, "![]("), 0, "no such picture")
        h.setCursor(to: h.cursorLocation - 1)
        for c in "e.png" { h.typeCharacter(c) }
        XCTAssertEqual(room(h, "![]("), 0, "nothing is laid out while typing")
        await settled(h)
        await answered(h)
        XCTAssertEqual(room(h, "![](./a/one.png)"), full)
        XCTAssertEqual(room(h, "After"), 0)
    }

    /// An answer that lands while the writer is typing waits for the pause.
    func test_anAnswerMidBurstWaitsForTheSettle() async throws {
        let h = harness("Boats.\n\n![One](./a/one.png)\n\nAfter.")
        await answered(h)
        // Only this test answers: a draw between turns would look at the file.
        h.coordinator.figureThumbnailStore?.cancelAll()
        h.setCursor(to: 3)
        for c in "ab" { h.typeCharacter(c) }
        XCTAssertTrue(h.coordinator.isInTypingBurst, "premise")
        h.coordinator.notePictureAnswers?.heard("./a/one.png", opens: false)
        XCTAssertEqual(room(h, "![One]"), full, "mid-burst nothing moves")
        await settled(h)
        XCTAssertEqual(room(h, "![One]"), 0)
    }

    /// A picture whose line has no room yet is not drawn over the words below.
    func test_aPictureWaitingForItsRoomIsNotDrawn() async throws {
        let h = harness("![One](./a/one.png)\n\nAfter.")
        await answered(h)
        let overlay = try XCTUnwrap(h.coordinator.figureThumbnailOverlay)
        overlay.display()
        await h.coordinator.figureThumbnailStore?.pendingWork(for: "./a/one.png")?.value
        overlay.display()
        XCTAssertEqual(overlay.lastDrawn, [.thumbnail], "premise: read, with its room")

        let storage = try XCTUnwrap(h.textView.textStorage)
        storage.addAttribute(.paragraphStyle, value: NSParagraphStyle.default,
                             range: (storage.string as NSString).lineRange(for: NSRange(location: 0, length: 0)))
        overlay.display()
        XCTAssertEqual(overlay.lastVisibleFigureCount, 1, "premise: its line is in view")
        XCTAssertEqual(overlay.lastDrawn, [])
    }

    /// A picture that goes away, or comes, while the note is open is noticed
    /// by the drawing's own re-check, and its room follows.
    func test_theRoomFollowsWhatTheDrawingFinds() async throws {
        let h = harness("![Late](./a/late.png)\n\nAfter.")
        await answered(h)
        XCTAssertEqual(room(h, "![Late]"), 0)
        // The editor's own store, on a clock where every look is due again.
        let mounted = try XCTUnwrap(h.coordinator.figureThumbnailStore)
        var clock = Date(timeIntervalSince1970: 0)
        let store = FigureThumbnailStore(resolve: try XCTUnwrap(h.coordinator.figureImageResolver)) {
            clock += FigureThumbnailStore.recheckInterval
            return clock
        }
        (store.onAnswer, store.onUpdate) = (mounted.onAnswer, mounted.onUpdate)
        _ = store.thumbnail(for: "./a/late.png", columnWidth: 300, backingScale: 1)
        await store.pendingWork(for: "./a/late.png")?.value
        XCTAssertEqual(room(h, "![Late]"), 0, "premise: found missing")
        try NotePictureFixture.png(width: 8, height: 8)
            .write(to: project.appendingPathComponent("research/a/late.png"))
        _ = store.thumbnail(for: "./a/late.png", columnWidth: 300, backingScale: 1)
        await store.pendingWork(for: "./a/late.png")?.value
        XCTAssertEqual(room(h, "![Late]"), full)
    }

    /// A ``` typed far above turns every picture below it into code without
    /// touching their lines; closing the fence gives them back.
    func test_aFenceTypedAboveTakesTheRoomAway_andGivesItBack() async throws {
        let h = harness("Top.\n\n\n\nBoats.\n\n![One](./a/one.png)\n![Two](./a/two.png)\n\nAfter.")
        await answered(h)
        XCTAssertEqual([room(h, "![One]"), room(h, "![Two]")], [full, full])
        h.setCursor(to: 6)
        for c in "```" { h.typeCharacter(c) }
        await settled(h)
        XCTAssertEqual(h.coordinator.linePictureMarks, [])
        XCTAssertEqual([room(h, "![One]"), room(h, "![Two]")], [0, 0], "code, so no gap under it")
        for c in "\n```" { h.typeCharacter(c) }
        await settled(h)
        XCTAssertEqual([room(h, "![One]"), room(h, "![Two]")], [full, full])
        XCTAssertEqual(room(h, "After"), 0)
    }

    /// Text put in behind the editor with new paths (a rename rewrites every
    /// one): the pictures keep their room through it.
    func test_aRewriteFromOutsideKeepsTheRoom() async throws {
        let h = harness("![One](./a/one.png)\n\nAfter.")
        await answered(h)
        h.coordinator.applyExternalText("![One](./a/two.png)\n\nAfter, moved.")
        XCTAssertEqual(room(h, "![One]"), full, "at once")
        await answered(h)
        XCTAssertEqual(room(h, "![One]"), full)
        XCTAssertEqual(h.coordinator.figureRoomRefreshCount, 0)
    }

    /// AppKit re-sizes the text view inside an edit, before the tokens catch
    /// up; the last line's room is then read from the text, fences and all.
    func test_theLastLinesRoomIsReadFromTheTextMidEdit() async throws {
        let h = harness("Boats.\n\n![One](./a/one.png)")
        await answered(h)
        let storage = try XCTUnwrap(h.textView.textStorage)
        for (typed, expected) in [("x", full), ("```\n", 0)] {
            storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: typed)
            XCTAssertTrue(h.coordinator.tokensDescribeAnEarlierText, "premise: mid-edit")
            XCTAssertEqual(h.coordinator.figureTrailingRoom, expected, typed)
        }
    }

    /// What is remembered is bounded by what the note names.
    func test_answersForPathsTheNoteNoLongerNamesAreDropped() async {
        let answers = NotePictureAnswers { _ in .notLocal }
        answers.note((0...NotePictureAnswers.limit).map { "./p\($0).png" }, expected: false)
        await answers.running?.value
        XCTAssertEqual(answers.answers.count, NotePictureAnswers.limit + 1)
        answers.note(["./p3.png"], expected: false)
        XCTAssertEqual(Array(answers.answers.keys), ["./p3.png"])
    }

    /// The editor going away stops the look in flight, and nothing lands.
    func test_detachStopsTheLook() async throws {
        let h = harness("![Gone](./a/gone.png)\n\nAfter.")
        let running = try XCTUnwrap(h.coordinator.notePictureAnswers?.running)
        h.coordinator.detach()
        XCTAssertNil(h.coordinator.notePictureAnswers?.running, "nothing is still looking")
        await running.value
        XCTAssertEqual(h.coordinator.notePictureAnswers?.answers["./a/gone.png"], .expected, "nothing landed")
    }

    /// **An answer heard while the batch looks is newer than the batch's**
    /// (#176 S8): a picture arrives from iCloud and is drawn while the look
    /// that missed it is still out. It keeps its room. And a path the note
    /// stopped naming is not answered back in. Disable experiment: drop
    /// `isWaiting` from the batch's landing and the picture reads `.doesNot`.
    func test_aPictureHeardWhileTheBatchLooksKeepsItsAnswer() async {
        let answers = NotePictureAnswers { _ in .notLocal }
        answers.note(["./arrived.png", "./gone.png"], expected: false)
        let batch = answers.running
        answers.heard("./arrived.png", opens: true)
        await batch?.value
        XCTAssertEqual(answers.answers, ["./arrived.png": .opens, "./gone.png": .doesNot])

        let crowded = NotePictureAnswers { _ in .notLocal }
        crowded.note((0...NotePictureAnswers.limit).map { "./p\($0).png" }, expected: false)
        crowded.note(["./p3.png"], expected: false)
        await crowded.running?.value
        XCTAssertEqual(Array(crowded.answers.keys), ["./p3.png"])
    }
}
