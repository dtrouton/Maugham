import XCTest
@testable import MaughamCore

/// The research-root predicate, in Core so the phone shares it (#156 N9).
final class ResearchRootsTests: XCTestCase {
    private let loose = StructureItem(id: "p_1", title: "One", type: .document,
                                      path: "pieces/01-one/one.md", pieceKind: .loose)
    private var structure: [StructureItem] { [loose] }

    func test_theSharedResearchFolderIsARoot() {
        XCTAssertTrue(ResearchRoots.isInsideAResearchRoot("research/n.md", structure: []))
        XCTAssertTrue(ResearchRoots.isInsideAResearchRoot("research/g/n.md", structure: []))
    }

    func test_aLoosePiecesOwnResearchFolderIsARoot() {
        XCTAssertTrue(ResearchRoots.isInsideAResearchRoot("pieces/01-one/research/n.md", structure: structure))
        XCTAssertFalse(ResearchRoots.isInsideAResearchRoot("pieces/01-one/research/n.md", structure: []),
                       "no piece, no root")
        XCTAssertFalse(ResearchRoots.isInsideAResearchRoot("pieces/01-one/one.md", structure: structure))
    }

    func test_nothingElseIsARoot() {
        for path in ["manuscript/ch1.md", ".maugham/ops/x.jsonl", "research-old/x.md", "research",
                     "research/../manuscript/a.md", "research/.hidden", "research//n.md",
                     "research/.maugham/x", "pieces/01-one/research/.trash/x", ""] {
            XCTAssertFalse(ResearchRoots.isInsideAResearchRoot(path, structure: structure), path)
        }
    }

    func test_theOwningPiece() {
        XCTAssertEqual(ResearchRoots.researchScopePieceId(ofPath: "pieces/01-one/research/n.md",
                                                          structure: structure), "p_1")
        XCTAssertNil(ResearchRoots.researchScopePieceId(ofPath: "research/n.md", structure: structure))
        XCTAssertNil(ResearchRoots.researchScopePieceId(ofPath: nil, structure: structure))
        XCTAssertEqual(ResearchRoots.pieceResearchPrefix(for: loose), "pieces/01-one/research/")
    }
}
