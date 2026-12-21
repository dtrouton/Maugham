import XCTest
import AppKit
import ImageIO
import UniformTypeIdentifiers
import MaughamCore
@testable import Maugham

/// **The photograph view's maths and its decode** (handwritten pages plan 3,
/// Task 2): the camera as pure values, the cache as counts. No window.
@MainActor
final class PhotographViewTests: XCTestCase {

    private let portrait = CGSize(width: 3000, height: 4000)
    private let view = CGSize(width: 600, height: 400)

    private func assertRect(_ a: CGRect, _ b: CGRect, accuracy: CGFloat = 0.01,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.minX, b.minX, accuracy: accuracy, "minX", file: file, line: line)
        XCTAssertEqual(a.minY, b.minY, accuracy: accuracy, "minY", file: file, line: line)
        XCTAssertEqual(a.width, b.width, accuracy: accuracy, "width", file: file, line: line)
        XCTAssertEqual(a.height, b.height, accuracy: accuracy, "height", file: file, line: line)
    }

    // MARK: - The camera

    /// The fit is the whole page, centred: a portrait page in a landscape
    /// view is as tall as the view.
    func test_theFitShowsTheWholePageCentred() {
        let rect = PhotographCamera.fit.imageRect(imageSize: portrait, viewSize: view)
        assertRect(rect, CGRect(x: 150, y: 0, width: 300, height: 400))
    }

    /// A region zoomed to is centred and fills the view less its margin,
    /// along the side that binds.
    func test_zoomingToARegionCentresItAndFillsTheView() {
        let region = NotebookRecord.Region(x: 0.25, y: 0.5, width: 0.5, height: 0.05)
        let camera = PhotographCamera.zoomed(to: region, imageSize: portrait, viewSize: view)
        let drawn = camera.rect(of: region, imageSize: portrait, viewSize: view)
        XCTAssertEqual(drawn.midX, view.width / 2, accuracy: 0.01)
        XCTAssertEqual(drawn.midY, view.height / 2, accuracy: 0.01)
        XCTAssertEqual(drawn.width, view.width * (1 - PhotographCamera.regionMargin), accuracy: 0.01,
                       "the width binds: the line spans most of the view")
        XCTAssertLessThanOrEqual(drawn.height, view.height)
    }

    /// A tiny region is not zoomed past the ceiling; a region at the page's
    /// edge is not centred past the edge (no empty margin shown).
    func test_aRegionZoomIsBoundedByTheCeilingAndThePageEdge() {
        let speck = NotebookRecord.Region(x: 0.5, y: 0.5, width: 0.001, height: 0.001)
        XCTAssertEqual(PhotographCamera.zoomed(to: speck, imageSize: portrait, viewSize: view).zoom,
                       PhotographCamera.maxZoom)
        let corner = NotebookRecord.Region(x: 0, y: 0, width: 0.1, height: 0.02)
        let camera = PhotographCamera.zoomed(to: corner, imageSize: portrait, viewSize: view)
        let image = camera.imageRect(imageSize: portrait, viewSize: view)
        XCTAssertEqual(image.minX, 0, accuracy: 0.01, "the page's left edge stays at the view's")
        XCTAssertEqual(image.minY, 0, accuracy: 0.01, "and its top at the view's top")
    }

    /// Zooming about a point keeps the page point under it where it was.
    /// Disable experiment: zoom about the centre instead and the anchor moves.
    func test_zoomingAboutAPointKeepsThatPointStill() {
        let start = PhotographCamera(zoom: 2, center: CGPoint(x: 0.5, y: 0.5))
        let point = CGPoint(x: 400, y: 150)
        let before = start.pagePoint(at: point, imageSize: portrait, viewSize: view)
        let after = start.zoomed(by: 1.5, about: point, imageSize: portrait, viewSize: view)
        XCTAssertEqual(after.zoom, 3, accuracy: 0.0001)
        let still = after.pagePoint(at: point, imageSize: portrait, viewSize: view)
        XCTAssertEqual(still.x, before.x, accuracy: 0.0001)
        XCTAssertEqual(still.y, before.y, accuracy: 0.0001)
    }

    /// Zoom never goes out past the fit, and a pan never shows past the page.
    func test_thePageStaysInTheView() {
        XCTAssertEqual(PhotographCamera.fit.zoomed(by: 0.2, about: .zero, imageSize: portrait, viewSize: view),
                       PhotographCamera.fit)
        let zoomed = PhotographCamera(zoom: 4, center: CGPoint(x: 0.5, y: 0.5))
        let panned = zoomed.panned(by: CGSize(width: 100_000, height: 100_000), imageSize: portrait, viewSize: view)
        let image = panned.imageRect(imageSize: portrait, viewSize: view)
        XCTAssertEqual(image.minX, 0, accuracy: 0.01)
        XCTAssertEqual(image.minY, 0, accuracy: 0.01)
        // At the fit the page is narrower than the view: it stays centred.
        XCTAssertEqual(PhotographCamera.fit.panned(by: CGSize(width: 50, height: 0), imageSize: portrait,
                                                   viewSize: view).center.x, 0.5)
    }

    /// The decode asked for follows what is drawn, in buckets, and never
    /// more than the file holds.
    func test_thePixelsWantedFollowTheDrawnSizeInBuckets() {
        let fit = PhotographCamera.pixelsWanted(camera: .fit, imageSize: portrait, viewSize: view,
                                                backingScale: 2, native: nil)
        XCTAssertEqual(fit, 1024, "400 points tall at 2× is 800 pixels: the 1024 bucket")
        let close = PhotographCamera.pixelsWanted(camera: PhotographCamera(zoom: 4), imageSize: portrait,
                                                  viewSize: view, backingScale: 2, native: nil)
        XCTAssertEqual(close, 4096)
        XCTAssertEqual(PhotographCamera.pixelsWanted(camera: PhotographCamera(zoom: 8), imageSize: portrait,
                                                     viewSize: view, backingScale: 2, native: 4000), 4000,
                       "never more than the file holds")
    }

    // MARK: - The decode

    private func writePicture(width: Int, height: Int) throws -> RowThumbnails.Source {
        let root = TestTemp.root.appendingPathComponent("photo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let url = root.appendingPathComponent("page.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString,
                                                                        1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return RowThumbnails.Source(path: "page.png", root: root)
    }

    /// **Decoded once, downsampled, cached**: two asks at one size decode
    /// once; a larger ask decodes again; a smaller one after it is answered
    /// from the larger. Disable experiment: skip `held(covering:)` and the
    /// counts read 2, 3, 4 instead of 1, 2, 2.
    func test_aPageIsDecodedOnceAtTheSizeAsked() async throws {
        let source = try writePicture(width: 1200, height: 1600)
        let images = PageImages()
        let smallFound = await images.image(for: source, pixels: 256)
        let small = try XCTUnwrap(smallFound)
        XCTAssertEqual(max(small.image.width, small.image.height), 256, "downsampled to the ask")
        _ = await images.image(for: source, pixels: 256)
        XCTAssertEqual(images.decodeCount, 1)
        let largeFound = await images.image(for: source, pixels: 1024)
        let large = try XCTUnwrap(largeFound)
        XCTAssertEqual(max(large.image.width, large.image.height), 1024)
        XCTAssertEqual(images.decodeCount, 2)
        _ = await images.image(for: source, pixels: 512)
        XCTAssertEqual(images.decodeCount, 2, "a smaller ask is answered by the larger decode")
    }

    /// A file smaller than the ask is decoded whole once, and a larger ask
    /// is answered by it: the view stops asking for pixels that are not there.
    func test_aSmallFileIsDecodedWholeOnce() async throws {
        let source = try writePicture(width: 300, height: 200)
        let images = PageImages()
        let wholeFound = await images.image(for: source, pixels: 1024)
        let whole = try XCTUnwrap(wholeFound)
        XCTAssertEqual(whole.nativeLongSide, 300)
        _ = await images.image(for: source, pixels: 6144)
        XCTAssertEqual(images.decodeCount, 1)
    }

    /// **No decode in a view's body** (Task 2): the photograph view, the strip
    /// and the desk name no decoder; `PageImages` decodes, off the main actor.
    /// Control: a planted `NSImage(contentsOf:` is caught.
    func test_noPageViewDecodesAPicture() throws {
        let decoders = ["NSImage(contentsOf", "CGImageSourceCreate", "CanvasThumbnails.decode(", "Data(contentsOf"]
        func offenders(_ text: String) -> [String] {
            SourceScan.codeLines(of: text).filter { line in decoders.contains { line.contains($0) } }
        }
        for name in ["PhotographView.swift", "NotebookDesk.swift"] {
            let text = try SourceTree.read("Maugham/Views/\(name)")
            XCTAssertEqual(offenders(text), [], "\(name) decodes a picture")
        }
        let images = try SourceTree.read("Maugham/Views/PageImages.swift")
        XCTAssertEqual(offenders(images).count, 1, "PageImages decodes in one place")
        XCTAssertTrue(images.contains("Task.detached(priority: .userInitiated) { () -> Decoded? in"),
                      "and off the main actor")
        XCTAssertEqual(offenders("let image = NSImage(contentsOf: url)"), ["let image = NSImage(contentsOf: url)"],
                       "control: a planted decoder is caught")
    }

    // MARK: - A focus before the picture arrives (plan 3 review)

    /// **A region asked for before the decode arrives is zoomed against the
    /// picture's own shape**, not the placeholder's: held, then applied on
    /// arrival. A landscape page shows it (the placeholder is portrait).
    /// Disable experiment: zoom at once in `take` (drop the hold) and the
    /// camera is the placeholder's zoom, clamped: `("nil") is not equal to
    /// ("Optional(…Region(x: 0.6, y: 0.1, width: 0.2, height: 0.1))") - held
    /// while the shape is unknown`, and `("PhotographCamera(zoom: 8.0, …)") is
    /// not equal to ("PhotographCamera(zoom: 4.78125, …)")`.
    func test_aFocusTakenBeforeThePictureArrivesWaitsForItsShape() throws {
        let view = PhotographNSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.show(RowThumbnails.Source(path: "missing/never.jpg", root: TestTemp.root))
        let region = NotebookRecord.Region(x: 0.6, y: 0.1, width: 0.2, height: 0.1)
        view.take(PhotographFocus(ticket: 1, region: region))
        XCTAssertEqual(view.heldRegion, region, "held while the shape is unknown")
        XCTAssertEqual(view.camera, .fit)

        let landscape = CGSize(width: 40, height: 30)
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        view.arrived(PageImages.Decoded(image: try XCTUnwrap(context.makeImage()), nativeLongSide: 40))
        XCTAssertNil(view.heldRegion)
        XCTAssertEqual(view.camera, PhotographCamera.zoomed(to: region, imageSize: landscape,
                                                            viewSize: CGSize(width: 600, height: 400)))
    }
}
