import XCTest
@testable import MaughamCore

/// The cut marker's pasteboard type (recorded, not guessed, plan 1 Task 4)
/// is spelled in `BuildVariant` (tripwire 13), in the app's own namespace,
/// and is not another of its types: a board holding a cut's words and its
/// token must never read as figure cells.
final class CutMarkerPasteboardTypeTests: XCTestCase {
    func test_theCutMarkerIsItsOwnTypeInTheAppsNamespace() {
        XCTAssertTrue(BuildVariant.cutMarkerPasteboardType.hasPrefix("com.maugham.Maugham."))
        XCTAssertNotEqual(BuildVariant.cutMarkerPasteboardType, BuildVariant.figureCellsPasteboardType)
    }
}
