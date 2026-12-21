import SwiftUI
import CoreGraphics
import MaughamCore

/// **A notebook page's pixels, decoded once at the size they are drawn**
/// (handwritten pages plan 3, Task 2): the photograph (`PhotographView`) and
/// the thumbnail strip (`PageThumbnailStrip`) ask here, one cache per process.
///
/// - **The decode is the canvas's** (`CanvasThumbnails.decode`): ImageIO's
///   thumbnailer at a capped pixel size, EXIF orientation applied, the
///   decompression-bomb gate. Never `NSImage(contentsOf:)` at full camera
///   resolution, and never in a view's `body`.
/// - **Keyed on the file's path, modification date and size, and the pixels
///   asked for** (`RowThumbnails.Key`), so a page replaced at the same path
///   decodes afresh, and a picture already decoded larger answers a smaller
///   request.
/// - **Bounded in bytes**, least recently used first.
/// - **Nothing touches the disk on the main actor**: the stat and the decode
///   run detached; the path resolves through `SafeRelativePath` (tripwire 58).
@MainActor
final class PageImages {

    static let shared = PageImages()

    /// Three full-size page decodes and room to spare.
    nonisolated static let defaultByteBudget = 192 * 1024 * 1024

    /// A decoded picture, and how large the file itself is along its long side
    /// when the decode reached it (nil: it may hold more).
    struct Decoded {
        let image: CGImage
        let nativeLongSide: Int?

        var bytes: Int { image.bytesPerRow * image.height }
    }

    private struct Entry {
        let decoded: Decoded?
        var lastUsed: UInt64
    }

    private var entries: [RowThumbnails.Key: Entry] = [:]
    private var inFlight: [RowThumbnails.Key: Task<Decoded?, Never>] = [:]
    private var clock: UInt64 = 0
    private let byteBudget: Int

    /// Decode attempts, counted for the tests instead of timing anything.
    private(set) var decodeCount = 0

    init(byteBudget: Int = PageImages.defaultByteBudget) {
        self.byteBudget = max(1, byteBudget)
    }

    /// `source` decoded to at most `pixels` along its long side, or nil when
    /// there is no file or it is not a picture. Answered from the cache when
    /// a decode of at least that size, or of the whole file, is held.
    func image(for source: RowThumbnails.Source, pixels: Int) async -> Decoded? {
        guard let (url, key) = await Task.detached(priority: .userInitiated, operation: {
            () -> (URL, RowThumbnails.Key)? in
            guard let url = source.resolved(), let stat = RowThumbnails.key(for: url, points: 0) else { return nil }
            return (url, RowThumbnails.Key(path: stat.path, modified: stat.modified, size: stat.size,
                                           pixels: pixels))
        }).value else { return nil }
        if let held = held(covering: key) { return held }
        if let running = inFlight[key] { return await running.value }
        let task = Task.detached(priority: .userInitiated) { () -> Decoded? in
            guard let image = CanvasThumbnails.decode(url, maxPixelSize: pixels) else { return nil }
            let long = max(image.width, image.height)
            // The thumbnailer never enlarges: a decode short of the request is the whole file.
            return Decoded(image: image, nativeLongSide: long < pixels ? long : nil)
        }
        inFlight[key] = task
        let decoded = await task.value
        inFlight[key] = nil
        decodeCount += 1
        store(decoded, for: key)
        return decoded
    }

    /// A held decode of the same file at least `key.pixels` large, or of all of it.
    private func held(covering key: RowThumbnails.Key) -> Decoded?? {
        let match = entries.filter { entry in
            entry.key.path == key.path && entry.key.modified == key.modified && entry.key.size == key.size
                && (entry.key.pixels >= key.pixels || entry.value.decoded?.nativeLongSide != nil)
        }.min { $0.key.pixels < $1.key.pixels }
        guard let match else { return nil }
        clock += 1
        entries[match.key]?.lastUsed = clock
        return .some(match.value.decoded)
    }

    private func store(_ decoded: Decoded?, for key: RowThumbnails.Key) {
        // The file at this path changed: what was decoded from it before is gone.
        for stale in entries.keys where stale.path == key.path
            && (stale.modified != key.modified || stale.size != key.size) {
            entries.removeValue(forKey: stale)
        }
        clock += 1
        entries[key] = Entry(decoded: decoded, lastUsed: clock)
        while entries.values.reduce(0, { $0 + ($1.decoded?.bytes ?? 0) }) > byteBudget, entries.count > 1,
              let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            entries.removeValue(forKey: oldest.key)
        }
    }
}

/// One page in the strip: its photograph and what the writer is told of it.
struct PageThumbnail: Equatable, Identifiable {
    let id: String
    let title: String
    let source: RowThumbnails.Source?
    /// The line under it ("Checked", "Unchecked", "Not read yet").
    let caption: String
    /// Drawn as a warning (a page that could not be read, or changed since checked).
    let warns: Bool
}

/// **The notebook's pages, beneath the photograph** (handwritten pages plan
/// 3, D6): selecting one shows it. Not a reorder surface: pages are
/// reordered in the binder. Values in, one closure out; nothing decoded in
/// `body` (`PageThumbnailImage` asks `PageImages` in its `.task`).
struct PageThumbnailStrip: View {
    let pages: [PageThumbnail]
    let selected: String?
    let select: (String) -> Void

    static let side: CGFloat = 72

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(pages) { page in
                        Button { select(page.id) } label: {
                            VStack(spacing: 4) {
                                PageThumbnailImage(source: page.source, side: Self.side)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(page.id == selected ? Color.accentColor : Color.secondary.opacity(0.3),
                                                    lineWidth: page.id == selected ? 2.5 : 1)
                                    }
                                Text(page.title)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(page.caption)
                                    .font(.caption2)
                                    .foregroundStyle(page.warns ? Color.orange : Color.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: Self.side + 16)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(page.id)
                        .accessibilityLabel("\(page.title), \(page.caption)")
                        .accessibilityAddTraits(page.id == selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .onChange(of: selected) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

/// A page's picture in a `side`-point box, or a page glyph until it arrives.
struct PageThumbnailImage: View {
    let source: RowThumbnails.Source?
    let side: CGFloat

    @State private var image: CGImage?
    @State private var loadedFor: RowThumbnails.Source?

    var body: some View {
        ZStack {
            if let image, loadedFor == source {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "doc.richtext")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: source) {
            guard let source else { image = nil; return }
            let pixels = Int((side * CanvasThumbnails.assumedPixelScale).rounded(.up))
            let found = await PageImages.shared.image(for: source, pixels: pixels)
            guard !Task.isCancelled else { return }
            image = found?.image
            loadedFor = source
        }
    }
}
