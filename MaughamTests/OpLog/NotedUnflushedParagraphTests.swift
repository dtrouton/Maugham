import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A noted paragraph that never reached the log keeps its words** (recorded,
/// not guessed, plan 1 Task 10, fix round 1). Found by `ToldNotSilentPropertyTests`'
/// door shape (seed 11011) and confirmed on main 0071d65b: the writer adds a
/// paragraph, puts a note on it, and the Mac dies before the history is
/// written. The note's own line carries `{pid, prior, next: ""}`, and the
/// recovery counted it as text already given (`givenText`), so the recovery
/// burst never marked the paragraph made and the derive dropped it, words and
/// note. `givenText` is now built from the lines that move the prose only
/// (`Deriver.appliesToManuscript`).
///
/// **Why `Document.idsGivenText` cannot meet the same case** (corrected, fix
/// round 2, M5). It keeps every line's ids, notes' too, so a mint never
/// reuses one. A merge does NOT flush first (`handleExternalLogChange`:
/// "Nothing is flushed before the merge"). What keeps it safe is where a note
/// arrives from: `takeIn` adds only the merge's new lines, and a note on a
/// paragraph that exists only in the live Document's unwritten typing is
/// never one of them. The writer's own note is appended through the live
/// instance (`appendToMirror`; `noteWritten` skips a line with no
/// `orderRule`, so it gives the id no text). Every other annotation writer on
/// this Mac reaches the live Document too, through `withAnnotationDocument`'s
/// open-instance case (`openAnnotationDocument`): MCP's note tools, the
/// compiler's findings, the translation pipeline's round notes, the
/// translator's notes; the editor's own adds (`EditorHost`,
/// `EditorCoordinator`, `EditorSurface`) are the live instance. A transient
/// load is made only when the document is not open, and then no paragraph is
/// unwritten here (a crashed session's file is folded by that load first). No
/// other Mac can know an id that never left this one. So no: a note on an
/// unflushed paragraph cannot arrive here as a new line. The merge test pins
/// the live path.
@MainActor
final class NotedUnflushedParagraphTests: XCTestCase {
    private func run(note: Bool, crash: Bool) async throws -> [String] {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "noted-unflushed")
        let a = rig.macs[0]
        a.doc.setFullText("Alpha.\n\nBeta.\n\nNew.")
        let new = try XCTUnwrap(a.page().first { $0.text == "New." }?.id)
        if note {
            _ = try await a.doc.addAnnotation(kind: .comment, paragraphId: new, body: "on New")
        }
        try await a.doc.performAutosave()
        if crash {
            try await a.crash()
        } else {
            try await a.flush()
            await a.doc.close()
            try await a.open()
        }
        let page = a.page().map(\.text)
        if note { assertNoteOpen(on: "New.", a) }
        await rig.closeAll()
        return page
    }

    private func assertNoteOpen(
        on text: String, _ mac: SyncMac, file: StaticString = #filePath, line: UInt = #line
    ) {
        let open = mac.doc.annotations(filter: AnnotationFilter(statuses: nil))
            .filter { $0.status == .open }
        let on = open.compactMap(\.paragraphId).filter { mac.doc.sequence.contains($0) }
        XCTAssertEqual(on.map { Deriver.visibleText(mac.doc.paragraphs[$0] ?? "") }, [text],
            "the note is open on its paragraph", file: file, line: line)
    }

    func test_aNotedParagraphNeverFlushedSurvivesACrash() async throws {
        let page = try await run(note: true, crash: true)
        XCTAssertEqual(page, ["Alpha.", "Beta.", "New."])
    }

    func test_aParagraphWithNoNoteSurvivesACrash() async throws {
        let page = try await run(note: false, crash: true)
        XCTAssertEqual(page, ["Alpha.", "Beta.", "New."])
    }

    func test_aNotedParagraphSurvivesACleanReopen() async throws {
        let page = try await run(note: true, crash: false)
        XCTAssertEqual(page, ["Alpha.", "Beta.", "New."])
    }

    /// The merge's half: the note's line is read in at a merge before the
    /// paragraph's words are written, and the next burst must still mark it
    /// made, on this Mac, on the other, and cold.
    func test_aNotedParagraphUnflushedAtAMergeSurvivesTheNextBurst() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", macs: 2, prefix: "noted-merge")
        let a = rig.macs[0], b = rig.macs[1]
        a.doc.setFullText("Alpha.\n\nBeta.\n\nNew.")
        let new = try XCTUnwrap(a.page().first { $0.text == "New." }?.id)
        _ = try await a.doc.addAnnotation(kind: .comment, paragraphId: new, body: "on New")
        b.type("Alpha.", "Alpha one.")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["Alpha one.", "Beta.", "New."], mac.device)
            assertNoteOpen(on: "New.", mac)
        }
        let cold = try await b.logged()
        XCTAssertEqual(cold, "Alpha one.\n\nBeta.\n\nNew.")
        await rig.closeAll()
    }
}
