import XCTest
import AppKit
@testable import Maugham

/// Handwritten pages plan 2 Task 1 (S6): the budget fallback reaches the floor
/// it names. At `max_dimension: 4096` on a phone photograph the ladder used to
/// stop at 0.42× the request (1728 px) and say "even at 256px", though 256 was
/// never tried.
final class ImageResponseBuilderTests: XCTestCase {

    /// Noise: the least compressible picture there is, so a JPEG of it stays
    /// over budget well below 1728 px.
    private func noise(width: Int, height: Int) throws -> NSImage {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32))
        let bytes = try XCTUnwrap(rep.bitmapData)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for index in stride(from: 0, to: width * height * 4, by: 4) {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            bytes[index] = UInt8(truncatingIfNeeded: state)
            bytes[index + 1] = UInt8(truncatingIfNeeded: state >> 8)
            bytes[index + 2] = UInt8(truncatingIfNeeded: state >> 16)
            bytes[index + 3] = 255
        }
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    func test_aLargeImageAskedFor4096StepsDownUntilItFits() throws {
        let rendered = try ImageResponseBuilder.render(
            nsImage: try noise(width: 2400, height: 1800), region: nil,
            requestedMax: 4096, quality: ImageResponseBuilder.defaultJPEGQuality)
        XCTAssertTrue(rendered.fallbackUsed)
        XCTAssertLessThan(rendered.effectiveMax, 1728, "it went past where the old ladder stopped")
        XCTAssertGreaterThanOrEqual(rendered.effectiveMax, ImageResponseBuilder.dimensionFloor)
        XCTAssertLessThanOrEqual(rendered.jpeg.count, ImageResponseBuilder.jpegByteBudget)
    }

    /// The ladder starts at the request and ends at the floor, every step
    /// smaller than the one before: so "even at 256px" is said only once
    /// 256 px was tried.
    func test_theLadderEndsAtTheFloorItNames() {
        for requested in [4096, 2048, 1000, 300] {
            let ladder = ImageResponseBuilder.ladder(from: requested)
            XCTAssertEqual(ladder.first, requested)
            XCTAssertEqual(ladder.last, ImageResponseBuilder.dimensionFloor, "\(requested): \(ladder)")
            XCTAssertEqual(ladder, ladder.sorted(by: >), "\(requested): \(ladder)")
            XCTAssertEqual(Set(ladder).count, ladder.count, "\(requested): \(ladder)")
        }
        XCTAssertEqual(ImageResponseBuilder.ladder(from: 256), [256])
        XCTAssertEqual(Array(ImageResponseBuilder.ladder(from: 2048).prefix(2)), [2048, 1536],
                       "the default request's first fallback is unchanged")
    }

    /// Nothing fits: the refusal names the floor, which was tried, and no
    /// over-budget picture is returned.
    func test_whenNothingFitsTheRefusalNamesTheFloor() throws {
        XCTAssertThrowsError(try ImageResponseBuilder.render(
            nsImage: try noise(width: 600, height: 400), region: nil,
            requestedMax: 4096, quality: 85, byteBudget: 10)) { error in
            guard case MCPError.invalidArgument(let message) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(message.contains("even at \(ImageResponseBuilder.dimensionFloor)px"), message)
        }
    }
}
