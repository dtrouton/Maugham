import XCTest
@testable import MaughamCore

/// The tokenizer says which blank lines are gaps the writer typed: `content`
/// is empty for a held blank and for the empty line that ends a block alike.
final class FountainHeldBlankTests: XCTestCase {

    private func held(_ text: String) -> [Bool] { FountainTokenizer().parse(text).lines.map(\.isHeldBlank) }

    func test_aLineOfSpacesIsHeld_inASpeechAndInAction() {
        XCTAssertEqual(held("WREN\nOne.\n  \nTwo.\n \n\t\nThree."), [false, false, true, false, true, true, false])
        XCTAssertEqual(held("She counts.\n  \nShe stops."), [false, true, false])
    }

    func test_anEmptyLineIsNot_howeverTheLineEnds() {
        XCTAssertEqual(held("WREN\nOne.\n\nShe counts.\r\n\r\nShe stops.\n!\n"), Array(repeating: false, count: 8))
    }
}
