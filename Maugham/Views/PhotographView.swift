import SwiftUI
import AppKit
import MaughamCore

/// **Where a photograph sits in its view, as a value** (handwritten pages
/// plan 3, Task 2): a zoom relative to the fit and the image point at the
/// view's centre, in the page's own normalised coordinates (0–1, top-left
/// origin, `NotebookRecord.Region`'s), so a decode at another resolution
/// never moves it. Pure: every rule here is a function of the camera, the
/// image's shape and the view's size.
///
/// Not the canvas's `CanvasCamera` and never `.magnification` or
/// `.scaleEffect` (tripwire 25): the view draws the image into the rect this
/// answers, so a click, an outline and the pixels agree at every zoom.
struct PhotographCamera: Equatable {
    /// 1 is the whole page fitted; 2 is twice that.
    var zoom: CGFloat = 1
    /// The page point at the view's centre.
    var center: CGPoint = CGPoint(x: 0.5, y: 0.5)

    static let fit = PhotographCamera()
    /// Farthest in: eight times the fit.
    static let maxZoom: CGFloat = 8
    /// Room left around a region zoomed to, as a share of the view.
    static let regionMargin: CGFloat = 0.15

    /// The scale that fits an image of `imageSize` in `viewSize`, whole.
    static func fitScale(imageSize: CGSize, viewSize: CGSize) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0, viewSize.width > 0, viewSize.height > 0 else { return 0 }
        return min(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
    }

    /// **Where the image is drawn**, in the view's flipped coordinates.
    func imageRect(imageSize: CGSize, viewSize: CGSize) -> CGRect {
        let scale = Self.fitScale(imageSize: imageSize, viewSize: viewSize) * zoom
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: viewSize.width / 2 - center.x * size.width,
                      y: viewSize.height / 2 - center.y * size.height,
                      width: size.width, height: size.height)
    }

    /// A region of the page, as drawn now.
    func rect(of region: NotebookRecord.Region, imageSize: CGSize, viewSize: CGSize) -> CGRect {
        let image = imageRect(imageSize: imageSize, viewSize: viewSize)
        return CGRect(x: image.minX + region.x * image.width, y: image.minY + region.y * image.height,
                      width: region.width * image.width, height: region.height * image.height)
    }

    /// The page point under `point` in the view.
    func pagePoint(at point: CGPoint, imageSize: CGSize, viewSize: CGSize) -> CGPoint {
        let image = imageRect(imageSize: imageSize, viewSize: viewSize)
        guard image.width > 0, image.height > 0 else { return center }
        return CGPoint(x: (point.x - image.minX) / image.width, y: (point.y - image.minY) / image.height)
    }

    /// **Zoomed so `region` fills the view**, with `regionMargin` around it,
    /// centred on it; never closer than `maxZoom`, never farther than the fit.
    static func zoomed(to region: NotebookRecord.Region, imageSize: CGSize, viewSize: CGSize) -> PhotographCamera {
        let fit = fitScale(imageSize: imageSize, viewSize: viewSize)
        guard fit > 0, region.width > 0, region.height > 0 else { return .fit }
        let room = 1 - regionMargin
        let across = viewSize.width * room / (region.width * imageSize.width * fit)
        let down = viewSize.height * room / (region.height * imageSize.height * fit)
        let camera = PhotographCamera(zoom: min(max(min(across, down), 1), maxZoom),
                                      center: CGPoint(x: region.x + region.width / 2, y: region.y + region.height / 2))
        return camera.clamped(imageSize: imageSize, viewSize: viewSize)
    }

    /// **Zoomed by `factor` about `point`**: the page point under it stays under it.
    func zoomed(by factor: CGFloat, about point: CGPoint, imageSize: CGSize, viewSize: CGSize) -> PhotographCamera {
        let anchor = pagePoint(at: point, imageSize: imageSize, viewSize: viewSize)
        var next = self
        next.zoom = min(max(zoom * factor, 1), Self.maxZoom)
        let image = next.imageRect(imageSize: imageSize, viewSize: viewSize)
        guard image.width > 0, image.height > 0 else { return self }
        // Put `anchor` back under `point`.
        next.center = CGPoint(x: anchor.x - (point.x - viewSize.width / 2) / image.width,
                              y: anchor.y - (point.y - viewSize.height / 2) / image.height)
        return next.clamped(imageSize: imageSize, viewSize: viewSize)
    }

    /// **Moved by `delta` view points** (the page follows the fingers).
    func panned(by delta: CGSize, imageSize: CGSize, viewSize: CGSize) -> PhotographCamera {
        let image = imageRect(imageSize: imageSize, viewSize: viewSize)
        guard image.width > 0, image.height > 0 else { return self }
        var next = self
        next.center = CGPoint(x: center.x - delta.width / image.width, y: center.y - delta.height / image.height)
        return next.clamped(imageSize: imageSize, viewSize: viewSize)
    }

    /// **Kept on the page**: a dimension the image does not fill is centred;
    /// one it overfills shows no empty edge.
    func clamped(imageSize: CGSize, viewSize: CGSize) -> PhotographCamera {
        var next = self
        next.zoom = min(max(zoom, 1), Self.maxZoom)
        let image = next.imageRect(imageSize: imageSize, viewSize: viewSize)
        guard image.width > 0, image.height > 0 else { return .fit }
        func clamp(_ value: CGFloat, drawn: CGFloat, view: CGFloat) -> CGFloat {
            guard drawn > view else { return 0.5 }
            let half = view / 2 / drawn
            return min(max(value, half), 1 - half)
        }
        next.center = CGPoint(x: clamp(center.x, drawn: image.width, view: viewSize.width),
                              y: clamp(center.y, drawn: image.height, view: viewSize.height))
        return next
    }

    /// **How many pixels along its long side the drawn image wants**, on a
    /// display of `backingScale`, rounded up to a bucket so a pinch does not
    /// ask for a fresh decode every frame, and never more than `native`.
    static func pixelsWanted(camera: PhotographCamera, imageSize: CGSize, viewSize: CGSize,
                             backingScale: CGFloat, native: Int?) -> Int {
        let drawn = camera.imageRect(imageSize: imageSize, viewSize: viewSize)
        let wanted = Int((max(drawn.width, drawn.height) * backingScale).rounded(.up))
        let bucket = pixelBuckets.first { $0 >= wanted } ?? pixelBuckets[pixelBuckets.count - 1]
        guard let native, native > 0 else { return bucket }
        return min(bucket, native)
    }

    /// The decode sizes, smallest first. The last is the most a photograph
    /// is ever decoded to.
    static let pixelBuckets = [256, 512, 1024, 2048, 4096, 6144]
}

/// One outline drawn over the photograph: a doubt, a passage left out.
struct PhotographRegion: Equatable {
    enum Style: Equatable {
        /// Outlined quietly.
        case plain
        /// The one the writer is on: drawn strong.
        case current
    }

    let region: NotebookRecord.Region
    var style: Style = .plain
}

/// **A request to move the camera**: each new `ticket` is acted on once.
/// `region` nil fits the page. A ticket, never a flag: the view acts when
/// the number moves and never writes it back (tripwire 2's shape).
struct PhotographFocus: Equatable {
    let ticket: Int
    let region: NotebookRecord.Region?
}

/// **A notebook page's photograph, zoomable** (handwritten pages plan 3,
/// Task 2): pinch or ⌘-scroll to zoom, scroll or drag to pan, double-click
/// to fit; `focus` zooms to a region; `regions` are outlined. The picture is
/// decoded off the main thread, downsampled to what the view draws, and
/// cached (`PageImages`); `body` decodes nothing. Reused wherever a page is
/// shown (the desk; beside, Task 7).
struct PhotographView: NSViewRepresentable {
    /// The page's file; nil draws the empty page.
    let source: RowThumbnails.Source?
    var regions: [PhotographRegion] = []
    var focus: PhotographFocus? = nil
    /// What VoiceOver says the picture is ("Photograph of Page 2").
    var label: String = ""

    func makeNSView(context: Context) -> PhotographNSView {
        let view = PhotographNSView()
        update(view)
        return view
    }

    func updateNSView(_ view: PhotographNSView, context: Context) {
        update(view)
    }

    private func update(_ view: PhotographNSView) {
        view.show(source)
        if view.regions != regions { view.regions = regions }
        if let focus { view.take(focus) }
        view.setAccessibilityLabel(label)
    }
}

/// The drawing and the gestures. Holds the camera; asks `PageImages` for the
/// pixels the camera wants whenever the camera, the size or the source
/// moves, off the main thread, and draws what has arrived.
final class PhotographNSView: NSView {
    private(set) var camera = PhotographCamera.fit
    private var source: RowThumbnails.Source?
    private var decoded: PageImages.Decoded?
    private var decodeTask: Task<Void, Never>?
    private var requestedPixels = 0
    private var lastFocusTicket: Int?
    /// A region asked for before the picture arrived: zoomed against the
    /// picture's own shape when it does, never against the placeholder's.
    private(set) var heldRegion: NotebookRecord.Region?
    private var dragStart: CGPoint?

    var regions: [PhotographRegion] = [] {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { decodeTask?.cancel() }

    /// The page's shape: the decoded picture's, else a page's.
    private var imageSize: CGSize {
        decoded.map { CGSize(width: $0.image.width, height: $0.image.height) } ?? CGSize(width: 3, height: 4)
    }

    // MARK: What it shows

    func show(_ next: RowThumbnails.Source?) {
        guard next != source else { return }
        source = next
        decoded = nil
        heldRegion = nil
        requestedPixels = 0
        camera = .fit
        decodeTask?.cancel()
        needsDisplay = true
        requestPixels()
    }

    func take(_ focus: PhotographFocus) {
        guard focus.ticket != lastFocusTicket else { return }
        lastFocusTicket = focus.ticket
        heldRegion = nil
        if let region = focus.region, decoded == nil, source != nil {
            // The picture's shape is not known yet: held until it arrives.
            heldRegion = region
            camera = .fit
        } else if let region = focus.region {
            camera = .zoomed(to: region, imageSize: imageSize, viewSize: bounds.size)
        } else {
            camera = .fit
        }
        cameraMoved()
    }

    private func cameraMoved() {
        needsDisplay = true
        requestPixels()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        camera = camera.clamped(imageSize: imageSize, viewSize: newSize)
        requestPixels()
    }

    /// Asks for a sharper decode when the camera wants more pixels than
    /// have arrived or been asked for. Never decodes here.
    private func requestPixels() {
        guard let source, bounds.width > 0, bounds.height > 0 else { return }
        let wanted = PhotographCamera.pixelsWanted(
            camera: camera, imageSize: imageSize, viewSize: bounds.size,
            backingScale: window?.backingScaleFactor ?? 2, native: decoded?.nativeLongSide)
        guard wanted > requestedPixels else { return }
        requestedPixels = wanted
        decodeTask?.cancel()
        decodeTask = Task { @MainActor [weak self] in
            guard let found = await PageImages.shared.image(for: source, pixels: wanted),
                  !Task.isCancelled, let self, self.source == source else { return }
            self.arrived(found)
        }
    }

    /// A decode arrived for the source shown. The first one fixes the
    /// picture's shape: a region held for it is zoomed to now.
    func arrived(_ found: PageImages.Decoded) {
        let firstArrival = decoded == nil
        decoded = found
        if firstArrival {
            if let region = heldRegion {
                heldRegion = nil
                camera = .zoomed(to: region, imageSize: imageSize, viewSize: bounds.size)
                requestPixels()
            } else {
                camera = camera.clamped(imageSize: imageSize, viewSize: bounds.size)
            }
        }
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        let rect = camera.imageRect(imageSize: imageSize, viewSize: bounds.size)
        if let decoded {
            NSImage(cgImage: decoded.image, size: rect.size)
                .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                      respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        } else if source != nil {
            NSColor.textBackgroundColor.withAlphaComponent(0.4).setFill()
            rect.fill()
        }
        for outline in regions {
            let frame = camera.rect(of: outline.region, imageSize: imageSize, viewSize: bounds.size)
                .insetBy(dx: -3, dy: -3)
            let path = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
            switch outline.style {
            case .plain:
                path.lineWidth = 1.5
                NSColor.systemOrange.withAlphaComponent(0.7).setStroke()
            case .current:
                path.lineWidth = 3
                NSColor.controlAccentColor.setStroke()
            }
            path.stroke()
        }
    }

    // MARK: Gestures

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if camera.zoom > 1 {
            camera = .fit
            cameraMoved()
        } else {
            zoom(by: 2.5, at: point)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            // A mouse wheel, or ⌘ with a trackpad: zoom about the pointer.
            let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
            zoom(by: 1 + step, at: convert(event.locationInWindow, from: nil))
            return
        }
        camera = camera.panned(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY),
                               imageSize: imageSize, viewSize: bounds.size)
        cameraMoved()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            camera = .fit
            cameraMoved()
            return
        }
        dragStart = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        camera = camera.panned(by: CGSize(width: point.x - start.x, height: point.y - start.y),
                               imageSize: imageSize, viewSize: bounds.size)
        dragStart = point
        cameraMoved()
    }

    override func mouseUp(with event: NSEvent) { dragStart = nil }

    private func zoom(by factor: CGFloat, at point: CGPoint) {
        camera = camera.zoomed(by: factor, about: point, imageSize: imageSize, viewSize: bounds.size)
        cameraMoved()
    }
}
