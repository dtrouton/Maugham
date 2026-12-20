import XCTest
import ImageIO
import UniformTypeIdentifiers
import UIKit
@testable import MaughamPhone

/// The set-building rules behind Scan Pages and the multi-photo library pick
/// (handwritten pages, plan 1 Task 4): one is a single, a library pick lands in
/// the order the photographs were taken, and a failed save says what landed.
final class PageSetBuilderTests: XCTestCase {
    private struct Pick: Equatable { let name: String; let date: Date? }
    private struct Planted: Error {}

    // MARK: - One is a single

    func test_oneIsASingleAndSeveralAreASet() {
        XCTAssertEqual(PageSetBuilder.route(pageCount: 0), .nothing)
        XCTAssertEqual(PageSetBuilder.route(pageCount: 1), .single,
                       "one photograph is today's capture, not a set of one")
        XCTAssertEqual(PageSetBuilder.route(pageCount: 2), .set)
        XCTAssertEqual(PageSetBuilder.route(pageCount: 30), .set)
    }

    // MARK: - Library order

    func test_aLibraryPickLandsInTheOrderThePhotographsWereTaken() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let picks = [
            Pick(name: "third", date: t.addingTimeInterval(120)),
            Pick(name: "first", date: t),
            Pick(name: "second", date: t.addingTimeInterval(60)),
        ]
        let ordered = PageSetBuilder.libraryOrder(picks, takenAt: \.date)
        XCTAssertEqual(ordered.map(\.name), ["first", "second", "third"])
    }

    func test_photographsTakenInTheSameSecondKeepTheirPickOrder() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let picks = [Pick(name: "a", date: t), Pick(name: "b", date: t), Pick(name: "c", date: t)]
        XCTAssertEqual(PageSetBuilder.libraryOrder(picks, takenAt: \.date).map(\.name), ["a", "b", "c"])
    }

    func test_oneUndatedPhotographKeepsTheWholePickInPickOrder() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let picks = [
            Pick(name: "b", date: t.addingTimeInterval(60)),
            Pick(name: "undated", date: nil),
            Pick(name: "a", date: t),
        ]
        XCTAssertEqual(PageSetBuilder.libraryOrder(picks, takenAt: \.date).map(\.name),
                       ["b", "undated", "a"],
                       "an undated photograph is not sorted to a place nobody chose")
    }

    // MARK: - When a photograph was taken

    func test_takenAtReadsTheExifDate() throws {
        let data = try jpeg(exifDate: "2026:12:20 09:30:15")
        let date = try XCTUnwrap(PageSetBuilder.takenAt(imageData: data))
        let parts = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second],
                       [2026, 12, 20, 9, 30, 15])
    }

    func test_takenAtIsNilWithoutADateOrAnImage() throws {
        XCTAssertNil(PageSetBuilder.takenAt(imageData: try jpeg(exifDate: nil)))
        XCTAssertNil(PageSetBuilder.takenAt(imageData: Data("not an image".utf8)))
    }

    // MARK: - The review strip

    func test_theStripDropsReordersAndAddsMore() {
        var strip = PageStrip<String>()
        XCTAssertFalse(strip.canSave, "nothing to save")
        strip.add(["one", "two", "three"])
        strip.move(fromOffsets: [2], toOffset: 0)
        XCTAssertEqual(strip.pages, ["three", "one", "two"])
        strip.drop(atOffsets: [1])
        XCTAssertEqual(strip.pages, ["three", "two"])
        strip.add(["four"])
        XCTAssertEqual(strip.pages, ["three", "two", "four"])
        XCTAssertTrue(strip.canSave)
    }

    func test_pagesThatLandedLeaveTheStripSoNoneIsSavedTwice() {
        var strip = PageStrip<String>()
        strip.add(["a", "b", "c", "d"])
        strip.removeSaved(0)
        XCTAssertEqual(strip.pages, ["a", "b", "c", "d"])
        strip.removeSaved(3)
        XCTAssertEqual(strip.pages, ["d"])
        strip.removeSaved(5)
        XCTAssertEqual(strip.pages, [])
    }

    // MARK: - The honest sentence

    func test_aFailedSaveSaysWhatLanded() {
        let none = PageSetBuilder.report(
            InboxCaptureWriter.SetSaveFailure(saved: 0, total: 6, underlying: Planted()))
        XCTAssertTrue(none.message.hasPrefix("None of the 6 pages were saved."), none.message)
        XCTAssertFalse(none.anyLanded, "nothing landed is never reported as something landed")

        let some = PageSetBuilder.report(
            InboxCaptureWriter.SetSaveFailure(saved: 3, total: 6, underlying: Planted()))
        XCTAssertTrue(some.message.hasPrefix("3 of 6 pages were saved."), some.message)
        XCTAssertEqual(some.saved, 3)
        XCTAssertTrue(some.anyLanded)

        let other = PageSetBuilder.report(Planted())
        XCTAssertEqual(other.saved, 0)
    }

    // MARK: - Fixture

    private func jpeg(exifDate: String?) throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let cg = try XCTUnwrap(image.cgImage)
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(
            out, UTType.jpeg.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [:]
        if let exifDate {
            props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: exifDate]
        }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }
}
