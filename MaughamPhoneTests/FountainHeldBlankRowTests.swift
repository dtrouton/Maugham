import XCTest
import SwiftUI
@testable import MaughamPhone
import MaughamCore

/// The phone draws the lines and the gaps a published script prints: a row for
/// each typed line, and an empty one, a line high, for a held blank.
@MainActor
final class FountainHeldBlankRowTests: XCTestCase {

    private func heights(_ text: String) -> [CGFloat] {
        let script = DocumentReaderView.parseFountain(text)
        let reader = FountainSemanticRenderer(script: script)
        return script.lines.map {
            UIHostingController(rootView: reader.row(for: $0)).sizeThatFits(in: CGSize(width: 390, height: 2000)).height
        }
    }

    func test_aHeldBlankIsOneLineHigh() {
        let speech = heights("WREN\nOne lamp.\n  \nTwo lamps.\nThree.")
        XCTAssertGreaterThan(speech[1], 10, "premise: a line has a height")
        XCTAssertEqual(speech[2], speech[1], accuracy: 1, "\(speech)")
        XCTAssertEqual(speech[3], speech[4], accuracy: 1, "\(speech)")
        let action = heights("She counts.\n  \nShe stops.")
        XCTAssertEqual(action[1], action[0], accuracy: 1, "\(action)")
    }
}
