import XCTest
@testable import MaughamCore

/// **One answer for an image figure's picture** (#157 G4): the file the op log
/// names inside `figures/`, never the record's path.
final class FigureImageFileTests: XCTestCase {
    private let root = TestTemp.root
        .appendingPathComponent("FigureImageFileTests-\(UUID().uuidString)")

    private func state(named name: String?) -> FigureState {
        var state = FigureState()
        state.kind = .image
        if let name { state.image = FigureImageRef(filename: name, contentHash: "h") }
        return state
    }

    func test_aPlainNameIsInsideFigures() throws {
        let url = try XCTUnwrap(FigureImageFile.url(of: state(named: "map.png"), under: root))
        XCTAssertEqual(url.lastPathComponent, "map.png")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "figures")
    }

    func test_aClimbingNameIsNil() {
        for name in ["../secret.png", "research/elsewhere.png", "/etc/passwd", ""] {
            XCTAssertNil(FigureImageFile.url(of: state(named: name), under: root), name)
        }
    }

    func test_noImageIsNil() {
        XCTAssertNil(FigureImageFile.url(of: state(named: nil), under: root))
    }
}
