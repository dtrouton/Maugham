import XCTest
import AppKit
import SwiftUI
import Observation
import MaughamCore
@testable import Maugham

/// **A research note shows its pictures under their lines while it is
/// edited**, in the centre and pulled up beside the text, through the real
/// `ResearchNoteEditor`. The pictures are drawn in code; what the overlay drew
/// and the room the paint left are read as values, never as pixels, and
/// nothing presses a control (tripwire 33).
@MainActor
final class NotePicturesMountedTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        FontWarmup.ensure()
    }

    private var root: URL!
    private var store: ProjectStore!
    private var documentStore: DocumentStore!
    private var preferences: UserPreferences!
    private var defaultsSuite = ""
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        root = TestTemp.root.appendingPathComponent("note-pictures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let projectURL = try await ProjectFactory.createNovelProject(named: "Pictures", in: root)
        store = try await ProjectStore.load(from: projectURL)
        await store.wordCountPopulationTask?.value
        documentStore = try await DocumentStore.open(url: projectURL)
        store.documentStore = documentStore
        documentStore.projectStore = store
        defaultsSuite = "note-pictures-\(UUID().uuidString)"
        preferences = UserPreferences(defaults: UserDefaults(suiteName: defaultsSuite)!)
    }

    override func tearDown() async throws {
        for window in windows { window.contentView = NSView(frame: .zero) }
        pump(0.05)
        windows = []
        await documentStore?.close()
        UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Fixture

    private func note(_ text: String, pictures: [String] = ["harbour.png"]) async throws -> ResearchItem {
        let item = try await store.createResearchNote(scope: .shared, title: "Harbour")
        let file = store.url.appendingPathComponent(try XCTUnwrap(item.path))
        let assets = file.deletingLastPathComponent().appendingPathComponent("harbour_assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        for name in pictures {
            try NotePictureFixture.png(width: 300, height: 450)
                .write(to: assets.appendingPathComponent(name))
        }
        try Data(text.utf8).write(to: file)
        return item
    }

    private func mount(_ item: ResearchItem, second: Bool = false, width: CGFloat = 700,
                       locked: Bool = false) async throws -> (MaughamTextView, EditorCoordinator) {
        let window = TestWindow.mount(
            ResearchNoteEditor(store: store, documentStore: documentStore,
                               path: try XCTUnwrap(item.path), itemId: item.id,
                               previewVisible: false, lockEditing: locked, isSecondEditor: second)
                .environment(preferences),
            size: CGSize(width: width, height: 600))
        windows.append(window)
        await pumpUntil(deadline: 5) { Self.textView(in: window.contentView)?.string.isEmpty == false }
        let textView = try XCTUnwrap(Self.textView(in: window.contentView), "no text view mounted")
        return (textView, try XCTUnwrap(textView.delegate as? EditorCoordinator))
    }

    private static func textView(in view: NSView?) -> MaughamTextView? {
        guard let view else { return nil }
        if let hit = view as? MaughamTextView { return hit }
        for sub in view.subviews { if let hit = textView(in: sub) { return hit } }
        return nil
    }

    private func spacing(_ textView: NSTextView, at needle: String) -> CGFloat {
        let at = (textView.string as NSString).range(of: needle).location
        return (textView.textStorage?.attribute(.paragraphStyle, at: at, effectiveRange: nil)
            as? NSParagraphStyle)?.paragraphSpacing ?? -1
    }

    private let oneInTheMiddle = "Boats.\n\n![Quay](./harbour_assets/harbour.png)\n\nAfter."

    // MARK: - Both places a note is edited

    func test_aNotesPictureHasItsRoomAndItsOverlay_inTheCentreAndPulledUp() async throws {
        let item = try await note(oneInTheMiddle)
        for second in [false, true] {
            let (textView, coordinator) = try await mount(item, second: second, width: second ? 320 : 700)
            XCTAssertNotNil(coordinator.figureThumbnailOverlay, "second editor: \(second)")
            XCTAssertEqual(spacing(textView, at: "![Quay"),
                           spacing(textView, at: "Boats") + FigureThumbnailLayout.reservedHeight,
                           "second editor: \(second)")
            try await drawn(coordinator)
            XCTAssertEqual(coordinator.figureThumbnailOverlay?.lastDrawn, [.thumbnail], "second editor: \(second)")
            XCTAssertEqual(textView.string, oneInTheMiddle)
        }
    }

    /// Draw, wait for each picture's look and decode, and draw again.
    private func drawn(_ coordinator: EditorCoordinator) async throws {
        while let running = coordinator.notePictureAnswers?.running { await running.value }
        let overlay = try XCTUnwrap(coordinator.figureThumbnailOverlay)
        let store = try XCTUnwrap(coordinator.figureThumbnailStore)
        overlay.display()
        for mark in coordinator.linePictureMarks { await store.pendingWork(for: mark.path)?.value }
        overlay.display()
    }

    /// Locked (read-through, a view-only share) refuses typing, not looking.
    func test_aLockedNoteStillShowsItsPictures() async throws {
        let (_, coordinator) = try await mount(try await note(oneInTheMiddle), locked: true)
        try await drawn(coordinator)
        XCTAssertEqual(coordinator.figureThumbnailOverlay?.lastDrawn, [.thumbnail])
    }

    // MARK: - The last line

    private func assertHoldsTheLastPicture(_ textView: MaughamTextView, _ what: String,
                                           line: UInt = #line) throws {
        let layout = try XCTUnwrap(textView.layoutManager)
        layout.ensureLayout(for: try XCTUnwrap(textView.textContainer))
        let last = layout.glyphIndexForCharacter(at: (textView.string as NSString).length - 1)
        let bottom = layout.lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil).maxY
            + textView.textContainerOrigin.y + FigureThumbnailLayout.gap + FigureThumbnailLayout.maxHeight
        XCTAssertGreaterThanOrEqual(textView.frame.maxY, bottom + textView.textContainerInset.height,
                                    what, line: line)
    }

    /// TextKit lays out no spacing after a last line with no newline, so the
    /// view itself makes the room, there too while the writer types on it.
    func test_aPictureOnTheLastLineCanBeScrolledTo() async throws {
        let filler = (0..<30).map { "Boat \($0) on the slip." }.joined(separator: "\n\n")
        let item = try await note(filler + "\n\n![Quay](./harbour_assets/harbour.png)")
        let (textView, coordinator) = try await mount(item)
        try assertHoldsTheLastPicture(textView, "as it opens")
        let alt = (textView.string as NSString).range(of: "Quay")
        textView.setSelectedRange(NSRange(location: NSMaxRange(alt), length: 0))
        for character in ["s", "!"] {
            textView.insertText(character, replacementRange: textView.selectedRange())
            try assertHoldsTheLastPicture(textView, "after typing \(character)")
        }
        XCTAssertEqual(coordinator.figureTrailingRoom, FigureThumbnailLayout.reservedHeight)
        textView.insertText("\n\nAfter.", replacementRange: NSRange(
            location: (textView.string as NSString).length, length: 0))
        XCTAssertEqual(coordinator.figureTrailingRoom, 0, "prose ends the note now")
    }

    /// A picture that arrives on the last line from behind the editor has its
    /// room as soon as it is painted, before AppKit sizes anything again.
    func test_aLastPicturePutInBehindTheEditorHasItsRoomAtOnce() async throws {
        let (textView, coordinator) = try await mount(try await note("Boats."))
        let filler = (0..<30).map { "Boat \($0) on the slip." }.joined(separator: "\n\n")
        coordinator.applyExternalText(filler + "\n\n![](./harbour_assets/harbour.png)")
        XCTAssertEqual(coordinator.lastFigureTrailingRoom, FigureThumbnailLayout.reservedHeight,
                       "the room the view was last sized with")
        try assertHoldsTheLastPicture(textView, "as it is painted")
    }

    // MARK: - What the writer does to a note

    func test_aPastedPictureAppearsUnderItsLine() async throws {
        let (textView, coordinator) = try await mount(try await note("Boats.\n\n"))
        coordinator.restyleSettleDelayMs = 0
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        let pasteboard = NSPasteboard(name: .init("note-pictures-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(try NotePictureFixture.png(width: 60, height: 40), forType: .png)
        textView.paste(from: pasteboard)
        XCTAssertTrue(textView.string.hasPrefix("Boats.\n\n![](./"), textView.string)
        await coordinator.deferredRestyleTask?.value
        try await drawn(coordinator)
        XCTAssertEqual(coordinator.figureThumbnailOverlay?.lastDrawn, [.thumbnail])
        try assertHoldsTheLastPicture(textView, "pasted at the end")
    }

    /// The writer renames the note while it is open: its file, its pictures'
    /// folder and every picture line change together, and the pictures stay.
    /// Then the same window shows another note, with its own.
    func test_renamingTheNoteAndSwitchingNotesKeepThePictures() async throws {
        let item = try await store.createResearchNote(scope: .shared, title: "Quay")
        let file = store.url.appendingPathComponent(try XCTUnwrap(item.path))
        let well = file.deletingPathExtension().lastPathComponent + "_assets"
        let assets = file.deletingLastPathComponent().appendingPathComponent(well)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try NotePictureFixture.png(width: 60, height: 40).write(to: assets.appendingPathComponent("tide.png"))
        try Data("Tide.\n\n![](./\(well)/tide.png)\n\nAfter.".utf8).write(to: file)
        let other = try await note(oneInTheMiddle)

        let shown = ShownNote(id: item.id)
        let window = TestWindow.mount(ShownNoteView(store: store, documentStore: documentStore, shown: shown)
            .environment(preferences), size: CGSize(width: 700, height: 600))
        windows.append(window)
        func editor() -> EditorCoordinator? {
            Self.textView(in: window.contentView)?.delegate as? EditorCoordinator
        }
        await pumpUntil(deadline: 5) { editor()?.linePictureMarks.map(\.path) == ["./\(well)/tide.png"] }
        try await drawn(try XCTUnwrap(editor()))
        XCTAssertEqual(editor()?.figureThumbnailOverlay?.lastDrawn, [.thumbnail], "premise")

        try await store.updateResearchItem(id: item.id, title: "Low Water")
        let renamed = ["./low-water_assets/tide.png"]
        await pumpUntil(deadline: 5) { editor()?.linePictureMarks.map(\.path) == renamed }
        XCTAssertEqual(editor()?.linePictureMarks.map(\.path), renamed)
        try await drawn(try XCTUnwrap(editor()))
        XCTAssertEqual(editor()?.figureThumbnailOverlay?.lastDrawn, [.thumbnail], "after the rename")

        shown.id = other.id
        let others = ["./harbour_assets/harbour.png"]
        await pumpUntil(deadline: 5) { editor()?.linePictureMarks.map(\.path) == others }
        XCTAssertEqual(editor()?.linePictureMarks.map(\.path), others)
        try await drawn(try XCTUnwrap(editor()))
        XCTAssertEqual(editor()?.figureThumbnailOverlay?.lastDrawn, [.thumbnail], "the other note's")
    }

    /// A write behind the editor (the assistant, a restore, an outside change)
    /// reaches the text view through the one binding, and its pictures come too.
    func test_aNoteRewrittenBehindTheEditorShowsItsNewPictures() async throws {
        let item = try await note("Boats.", pictures: ["harbour.png", "slip.png"])
        let (textView, coordinator) = try await mount(item)
        XCTAssertEqual(coordinator.linePictureMarks, [])
        await documentStore.saveResearchNote(
            itemId: item.id, text: "![](./harbour_assets/slip.png)\n\nBoats.", by: .assistant)
        await pumpUntil(deadline: 5) { coordinator.linePictureMarks.count == 1 }
        XCTAssertEqual(spacing(textView, at: "![]("),
                       spacing(textView, at: "Boats") + FigureThumbnailLayout.reservedHeight)
        try await drawn(coordinator)
        XCTAssertEqual(coordinator.figureThumbnailOverlay?.lastDrawn, [.thumbnail])
    }
}

@Observable
@MainActor
private final class ShownNote {
    var id: String
    init(id: String) { self.id = id }
}

/// The note's path read from the manifest, as the binder's selection reads it.
@MainActor
private struct ShownNoteView: View {
    let store: ProjectStore
    let documentStore: DocumentStore
    let shown: ShownNote

    var body: some View {
        if let path = store.findResearchItem(id: shown.id, in: store.manifest.research)?.path {
            ResearchNoteEditor(store: store, documentStore: documentStore, path: path,
                               itemId: shown.id, previewVisible: false, lockEditing: false)
        }
    }
}

/// Pictures drawn in code.
enum NotePictureFixture {
    static func png(width: Int, height: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// 126 bytes whose header says `side` × `side`, two colours: a BMP, whose
    /// claim ImageIO reads as it stands. It gives no size at all for a PNG or
    /// a GIF forged this way, so one would be refused whatever the cap.
    static func bmpClaiming(side: Int32) -> Data {
        var data = Data("BM".utf8)
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        put(UInt32(126)); put(UInt32(0)); put(UInt32(62))        // file size, reserved, where the pixels start
        put(UInt32(40)); put(side); put(side)
        put(UInt16(1)); put(UInt16(1))                           // planes, bits per pixel
        for value: UInt32 in [0, 0, 0, 0, 2, 0] { put(value) }   // …, colours used
        put(UInt32(0)); put(UInt32(0x00FF_FFFF))                 // black, white
        data.append(Data(count: 64))
        return data
    }
}
