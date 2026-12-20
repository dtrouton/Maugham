import Foundation
import ImageIO
import SwiftUI  // `MutableCollection.move(fromOffsets:toOffset:)`, the List's own reorder

/// The rules that turn picked or scanned pages into what `InboxCaptureWriter`
/// writes, kept pure so they are tested without a camera: which route a count
/// takes (one is a single photograph, never a set of one), the order a library
/// pick lands in, and what a failed save says.
///
/// `ScanPagesSheet` and `PhotoCaptureSheet` both draw from here; the VisionKit
/// and PhotosUI bridges stay thin.
enum PageSetBuilder {
    /// The JPEG quality every capture path encodes at. 0.9 keeps a page's
    /// handwriting legible without bloating the inbox.
    static let jpegQuality: CGFloat = 0.9

    enum Route: Equatable {
        case nothing
        /// One page: today's single image capture, no batch fields.
        case single
        /// Several pages: one set (`writeImageSet`).
        case set
    }

    static func route(pageCount: Int) -> Route {
        switch pageCount {
        case ..<1: return .nothing
        case 1: return .single
        default: return .set
        }
    }

    /// The order several library photographs land in: by when each was taken,
    /// ties kept in pick order. If ANY photograph has no date the whole pick
    /// keeps its pick order — sorting the dated ones around an undated one
    /// would put it somewhere nobody chose.
    static func libraryOrder<Pick>(_ picks: [Pick], takenAt: (Pick) -> Date?) -> [Pick] {
        let dated = picks.enumerated().map { (offset: $0.offset, pick: $0.element, date: takenAt($0.element)) }
        guard dated.allSatisfy({ $0.date != nil }) else { return picks }
        return dated.sorted { a, b in
            if a.date! != b.date! { return a.date! < b.date! }
            return a.offset < b.offset
        }.map(\.pick)
    }

    /// When the photograph was taken, from its own metadata (EXIF
    /// `DateTimeOriginal`, else TIFF `DateTime`), read in this phone's time
    /// zone. Reading the file needs no photo-library permission, which asking
    /// the library for the asset's creation date would.
    static func takenAt(imageData: Data) -> Date? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let raw = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
        guard let raw else { return nil }
        return exifDateFormatter.date(from: raw)
    }

    private static let exifDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    /// What a failed save tells the writer, and what it means for the sheet.
    struct FailureReport: Equatable {
        let message: String
        /// How many pages, from the front of the set, are in the inbox.
        let saved: Int
        var anyLanded: Bool { saved > 0 }
    }

    static func report(_ error: Error) -> FailureReport {
        if let failure = error as? InboxCaptureWriter.SetSaveFailure {
            return FailureReport(
                message: failure.errorDescription
                    ?? InboxCaptureWriter.SetSaveFailure.sentence(saved: failure.saved, total: failure.total),
                saved: failure.saved)
        }
        return FailureReport(
            message: (error as? LocalizedError)?.errorDescription ?? "\(error)", saved: 0)
    }
}

/// The review strip's pages before Save: drop, reorder, add more. After a
/// failed save the pages that landed leave the strip, so Save again writes only
/// what is still missing and never a page twice.
struct PageStrip<Page> {
    private(set) var pages: [Page] = []

    var canSave: Bool { !pages.isEmpty }

    mutating func add(_ more: [Page]) { pages.append(contentsOf: more) }

    mutating func drop(atOffsets offsets: IndexSet) {
        pages.remove(atOffsets: offsets)
    }

    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        pages.move(fromOffsets: source, toOffset: destination)
    }

    /// The first `saved` pages are in the inbox; take them off the strip.
    mutating func removeSaved(_ saved: Int) {
        pages.removeFirst(min(max(saved, 0), pages.count))
    }
}
