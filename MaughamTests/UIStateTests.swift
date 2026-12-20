import XCTest
@testable import Maugham

final class UIStateTests: XCTestCase {

    func test_empty_hasExpectedDefaults() {
        let s = UIState.empty
        XCTAssertEqual(s.schemaVersion, UIState.currentSchemaVersion)
        XCTAssertEqual(s.windowSubject, .book)
        XCTAssertFalse(s.isNoChromeOn)
    }

    func test_codable_roundTrip() throws {
        let original = UIState(
            schemaVersion: 1,
            windowSubject: WindowSubject(open: .item("doc-abc"), faces: .item("doc-abc")),
            isNoChromeOn: true)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(UIState.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func test_loadOrEmpty_returnsEmpty_whenFileMissing() throws {
        let temp = try TempDirectory()
        let url = temp.url.appendingPathComponent("missing.json")
        XCTAssertEqual(UIState.loadOrEmpty(from: url), .empty)
    }

    func test_loadOrEmpty_returnsEmpty_whenJSONMalformed() throws {
        let temp = try TempDirectory()
        let url = temp.url.appendingPathComponent("ui-state.json")
        try "not json".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(UIState.loadOrEmpty(from: url), .empty)
    }

    func test_loadOrEmpty_returnsEmpty_whenSchemaVersionUnknown() throws {
        let temp = try TempDirectory()
        let url = temp.url.appendingPathComponent("ui-state.json")
        let badJSON = #"""
        {"schemaVersion": 99, "selectedItemId": "x", "isNoChromeOn": false}
        """#
        try badJSON.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(UIState.loadOrEmpty(from: url), .empty)
    }

    func test_loadOrEmpty_loadsValidFile() throws {
        let temp = try TempDirectory()
        let url = temp.url.appendingPathComponent("ui-state.json")
        let s = UIState(
            schemaVersion: UIState.currentSchemaVersion,
            windowSubject: WindowSubject(open: .item("doc-x"), faces: .item("doc-x")),
            isNoChromeOn: true)
        try JSONEncoder().encode(s).write(to: url)
        XCTAssertEqual(UIState.loadOrEmpty(from: url), s)
    }

    /// Forward-compatibility: unknown keys on disk (e.g., `scrollLine` left
    /// over from pre-v0.3.1 builds) must not break decode.
    func test_loadOrEmpty_ignoresUnknownKeys() throws {
        let temp = try TempDirectory()
        let url = temp.url.appendingPathComponent("ui-state.json")
        let withGhostKey = #"""
        {"schemaVersion": 2, "selectedItemId": "doc-x", "isNoChromeOn": false, "scrollLine": 42, "hasShownOpLogBootstrapNotice": true}
        """#
        try withGhostKey.write(to: url, atomically: true, encoding: .utf8)
        let loaded = UIState.loadOrEmpty(from: url)
        XCTAssertEqual(loaded.windowSubject.open, .item("doc-x"))
        XCTAssertFalse(loaded.isNoChromeOn)
    }
}

/// The schema, and what an older file brings with it. The window-mode keys
/// (`persona`, `personaMemory`) a build before shell p1 Task 6 wrote are
/// unknown keys now: they decode away and are never written back.
final class UIStateSchemaTests: XCTestCase {
    func test_currentSchemaVersion_is5() {
        // UIState's OWN constant — `ProjectManifest`'s is a different one.
        XCTAssertEqual(UIState.currentSchemaVersion, 5)
    }

    /// **A window left in Manual Review Mode opens writing** (plan call 12,
    /// shell read-through Task 3): the old key decodes without error, nothing
    /// reads it, and it is never written back.
    func test_aFileLeftInReviewModeOpensWriting() throws {
        let json = Data("""
        {"schemaVersion":5,"isNoChromeOn":false,"isReviewModeOn":true}
        """.utf8)
        let decoded = try JSONDecoder().decode(UIState.self, from: json)
        XCTAssertEqual(decoded, try JSONDecoder().decode(UIState.self, from: Data("""
        {"schemaVersion":5,"isNoChromeOn":false}
        """.utf8)), "the old key changes nothing a window reads")
        let written = try XCTUnwrap(String(data: JSONEncoder().encode(decoded), encoding: .utf8))
        XCTAssertFalse(written.contains("isReviewModeOn"), "and is not written back: \(written)")
    }

    /// **A project saved by the build that had window modes opens on the same
    /// piece, with nothing lost and no error** (shell p1 review focus 1).
    func test_aFileWithTheOldModeKeysOpensOnTheSamePiece() throws {
        let json = Data("""
        {"schemaVersion":5,"isNoChromeOn":true,"selectedItemId":"doc-1",
         "researchPreviewVisible":false,"detailSegment":"tasks",
         "outlineLayout":"cards","isReviewModeOn":false,"persona":"review",
         "personaMemory":{"detail":{"author":"history","plan":"inbox"}}}
        """.utf8)
        let decoded = try JSONDecoder().decode(UIState.self, from: json)
        XCTAssertEqual(decoded.windowSubject,
                       WindowSubject(open: .item("doc-1"), faces: .item("doc-1")))
        // The old pane key is ignored (shell plan 3 Task 9): To resolve.
        XCTAssertEqual(decoded.rightColumnPosition, .resolve)
        XCTAssertEqual(decoded.bookView, .cards)
        XCTAssertTrue(decoded.isNoChromeOn)

        let written = try XCTUnwrap(String(data: JSONEncoder().encode(decoded), encoding: .utf8))
        for dead in ["\"persona\"", "personaMemory", "selectedItemId", "outlineLayout"] {
            XCTAssertFalse(written.contains(dead), "\(dead) was written back: \(written)")
        }
    }

    /// The Inbox stopped being a right-column segment (shell p1 Task 6): a
    /// stored `"inbox"` opens on To resolve rather than failing the file.
    func test_aStoredInboxSegmentFallsBackToToResolve() throws {
        let json = Data(#"{"schemaVersion":5,"detailSegment":"inbox","isNoChromeOn":true}"#.utf8)
        let decoded = try JSONDecoder().decode(UIState.self, from: json)
        XCTAssertEqual(decoded.rightColumnPosition, .resolve)
        XCTAssertTrue(decoded.isNoChromeOn, "the rest of the file survives")
    }

    /// **Every legacy `binderSegment` value meets a decoder with no field for
    /// it, and none of them costs the writer anything else** (stage 2b Task 7).
    ///
    /// Asked over the whole set the old enum could write — including the two
    /// (`find`, `trash`) that stopped being written a task or two earlier and
    /// the one (`manuscript`) that was the default — because "unknown keys are
    /// skipped" is a property of the container and a per-value assertion is what
    /// makes it a property of THIS type. A hand-rolled decoder that grew a
    /// `binderSegment` case again would fail here rather than in a writer's
    /// window.
    func test_everyLegacyBinderSegmentValueDecodesAwayWithoutCost() throws {
        for legacy in ["manuscript", "tree", "research", "palette",
                       "scenes", "canvas", "trash", "find"] {
            let json = Data("""
            {"schemaVersion":5,"isNoChromeOn":true,"binderSegment":"\(legacy)",
             "researchPreviewVisible":false,"detailSegment":"tasks",
             "outlineLayout":"table","isReviewModeOn":false,"persona":"review",
             "selectedItemId":"doc-1"}
            """.utf8)
            let decoded = try JSONDecoder().decode(UIState.self, from: json)
            XCTAssertEqual(decoded.rightColumnPosition, .resolve, legacy)
            XCTAssertEqual(decoded.windowSubject.open, .item("doc-1"), legacy)
            XCTAssertTrue(decoded.isNoChromeOn, legacy)
        }
    }

    // MARK: - Active pass memory (additive, no schema bump — M3-P1 Task 5)

    func test_activePassMemory_roundTripsThroughEncoding() throws {
        var state = UIState.empty
        state.activePassMemory.record(piece: "piece-1", passId: "line")
        state.activePassMemory.record(piece: "piece-2", passId: "proof")
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(UIState.self, from: data)
        XCTAssertEqual(decoded.activePassMemory, state.activePassMemory)
        XCTAssertEqual(decoded.activePassMemory.activePass(forPiece: "piece-1"), "line")
        XCTAssertEqual(decoded.activePassMemory.activePass(forPiece: "piece-2"), "proof")
    }

    /// A project last opened by a pre-Task-5 build has no `activePassMemory`
    /// key. It must decode, not throw, land on `.empty`, and cost the schema
    /// no bump — `currentSchemaVersion` stays 5, this is one additive key
    /// with a default (`compilerModel`'s own no-bump reason).
    func test_decode_ofStateWithoutActivePassMemory_isEmptyNotAFailure() throws {
        let json = Data("""
        {"schemaVersion":5,"isNoChromeOn":false,
         "researchPreviewVisible":true,"detailSegment":"inspector",
         "outlineLayout":"table","isReviewModeOn":false,"persona":"author"}
        """.utf8)
        let decoded = try JSONDecoder().decode(UIState.self, from: json)
        XCTAssertEqual(decoded.activePassMemory, .empty)
        XCTAssertTrue(decoded.researchPreviewVisible,
                       "the fields this build still has come through beside the "
                       + "one it did not carry yet")
    }

    func test_currentSchemaVersion_didNotBumpForActivePassMemory() {
        // Additive key with a default — see the property's doc comment.
        XCTAssertEqual(UIState.currentSchemaVersion, 5)
    }

    /// A stored pass id no longer present in a project's current pass list
    /// still reads back raw from `UIState` — sitting harmlessly, never swept
    /// — because `UIState`'s decode is `ActivePassMemory`'s own tolerant
    /// decode; there is nothing UIState-specific to filter here. Threading a
    /// validity check against `effectiveReviewPasses` happens where the
    /// board reads the memory (a later task), not at this decode.
    func test_decode_ofAStalePassId_stillReadsBackRawFromUIState() throws {
        let json = Data("""
        {"schemaVersion":5,"isNoChromeOn":false,
         "researchPreviewVisible":false,"detailSegment":"inspector",
         "outlineLayout":"table","isReviewModeOn":false,"persona":"author",
         "activePassMemory":{"active":{"piece-1":"retired-pass"}}}
        """.utf8)
        let decoded = try JSONDecoder().decode(UIState.self, from: json)
        XCTAssertEqual(decoded.activePassMemory.activePass(forPiece: "piece-1"), "retired-pass")
    }

    func test_loadOrEmpty_rejectsStateFromANewerSchema() throws {
        let dir = TestTemp.root
            .appendingPathComponent("UIStateSchemaTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ui-state.json")
        try Data(#"{"schemaVersion":99,"isNoChromeOn":true}"#.utf8).write(to: url)

        XCTAssertEqual(UIState.loadOrEmpty(from: url), .empty,
                       "a newer schema must fall back to .empty, not adopt its values")
    }

    // MARK: - The desk's imprint (imprints P3 Task 5)

    /// **Which imprint the Publish desk is standing on, remembered per
    /// project.** `nil` is the book itself, and it is the value a project that
    /// has never had an imprint picked decodes to — so a writer who never
    /// touches the picker compiles the book, which is what every version of
    /// this app before P3 did.
    func test_theDesksImprintIsNilForTheBookItself() {
        XCTAssertNil(UIState.empty.publishImprint)
    }

    func test_publishImprint_roundTripsThroughEncoding() throws {
        var state = UIState.empty
        state.publishImprint = "special"
        let decoded = try JSONDecoder().decode(
            UIState.self, from: try JSONEncoder().encode(state))
        XCTAssertEqual(decoded.publishImprint, "special")
    }

    /// **An older file has never heard of the key and decodes to the book** —
    /// the tolerated-missing default every additive field on this type takes.
    /// The fields it DOES carry come through beside it, which is what makes
    /// this a skew test rather than a default test.
    func test_decode_ofAStateWithoutAnImprint_isTheBookNotAFailure() throws {
        let json = Data("""
        {"schemaVersion":5,"isNoChromeOn":false,
         "researchPreviewVisible":true,"detailSegment":"inspector",
         "outlineLayout":"table","isReviewModeOn":false,"persona":"publish"}
        """.utf8)
        let decoded = try JSONDecoder().decode(UIState.self, from: json)
        XCTAssertNil(decoded.publishImprint)
        XCTAssertTrue(decoded.researchPreviewVisible,
                       "the fields this build still has come through beside the "
                       + "one it did not carry yet")
    }

    func test_currentSchemaVersion_didNotBumpForPublishImprint() {
        // Additive key with a tolerated-missing default — see the property.
        XCTAssertEqual(UIState.currentSchemaVersion, 5)
    }
}

/// **The writer's choice of who reads a check** (two loops P2, Task 2).
///
/// The choice is UI state and the NAME is manifest identity — never the
/// reverse. A reader's name is a fact about the book that travels with it; a
/// pick from a menu is a preference this machine holds, and it is tolerated
/// missing for exactly the reason every other additive key here is: a file
/// written by an older build has never heard of it, and a raw value written by
/// a NEWER one must read as "unchosen" rather than throwing the whole of the
/// window's state away.
final class UIStateAuthorReaderChoiceTests: XCTestCase {

    func test_empty_hasNoChoice() {
        XCTAssertNil(UIState.empty.authorReaderChoice,
                     "unchosen is the state every project starts in")
    }

    func test_everyChoiceSurvivesARoundTrip() throws {
        for choice in [AuthorReaderChoice.coach, .firstReader, .nobody] {
            var state = UIState.empty
            state.authorReaderChoice = choice
            let decoded = try JSONDecoder().decode(
                UIState.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(decoded.authorReaderChoice, choice)
            XCTAssertEqual(decoded, state, "and nothing else moves with it")
        }
    }

    /// A raw value this build has never heard of — a choice added by a newer
    /// build, read on an older one — decodes to nil, and every other field of
    /// the file still arrives.
    func test_anUnknownRawValueDecodesAsUnchosenAndCostsNothingElse() throws {
        let raw = #"""
        {"schemaVersion": 5, "selectedItemId": "doc-x", "isNoChromeOn": true,
         "authorReaderChoice": "someday"}
        """#
        let decoded = try JSONDecoder().decode(
            UIState.self, from: raw.data(using: .utf8)!)
        XCTAssertNil(decoded.authorReaderChoice)
        XCTAssertEqual(decoded.windowSubject.open, .item("doc-x"),
                       "the rest of the file must survive an unreadable choice")
        XCTAssertTrue(decoded.isNoChromeOn)
    }

    /// A file written before this milestone carries no such key at all.
    func test_aFileWithoutTheKeyDecodesAsUnchosen() throws {
        let raw = #"{"schemaVersion": 5, "isNoChromeOn": false}"#
        let decoded = try JSONDecoder().decode(
            UIState.self, from: raw.data(using: .utf8)!)
        XCTAssertNil(decoded.authorReaderChoice)
    }

    /// **No schema bump** — the key is additive with a tolerated-missing
    /// default, so both directions of the version skew read cleanly. This is
    /// the same claim `UIStateSchemaTests` pins for the constant itself; here
    /// it is the reason this milestone did not touch it.
    func test_theChoiceCostsNoSchemaBump() {
        XCTAssertEqual(UIState.currentSchemaVersion, 5)
    }

    /// An unchosen state writes no key at all, rather than a null: an older
    /// build reading the file sees exactly what it would have written itself.
    func test_anUnchosenStateWritesNoKey() throws {
        let json = try XCTUnwrap(
            String(data: JSONEncoder().encode(UIState.empty), encoding: .utf8))
        XCTAssertFalse(json.contains("authorReaderChoice"), json)
    }

    // MARK: - The window's subject (shell p1 task 1)

    private func decode(_ json: String) throws -> UIState {
        try JSONDecoder().decode(UIState.self, from: Data(json.utf8))
    }

    func test_aLegacyStateWithAModeAndASelectionDecodesToThatSubject() throws {
        let s = try decode(#"{"schemaVersion":5,"selectedItemId":"ch-1","persona":"review"}"#)
        XCTAssertEqual(s.windowSubject,
                       WindowSubject(open: .item("ch-1"), faces: .item("ch-1"), beside: nil))
    }

    func test_aLegacyStateWithNoSubjectDecodesToTheBook() throws {
        let s = try decode(#"{"schemaVersion":5,"persona":"author"}"#)
        XCTAssertEqual(s.windowSubject, .book)
    }

    func test_windowSubjectRoundTrips() throws {
        var s = UIState.empty
        s.windowSubject = WindowSubject(open: .canvas, faces: .item("ch-1"),
                                        beside: .research("r-1"))
        s.bookView = .status
        let back = try JSONDecoder().decode(UIState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.windowSubject, s.windowSubject)
        XCTAssertEqual(back.bookView, .status)
        XCTAssertEqual(back, s)
    }

    /// An edition's view round-trips, and a file written before shell p4 (no
    /// key) or by a newer build (an unknown value) opens on the Book.
    func test_theEditionViewRoundTripsAndDefaultsToTheBook() throws {
        var s = UIState.empty
        XCTAssertEqual(s.editionView, .book)
        s.editionView = .status
        let back = try JSONDecoder().decode(UIState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.editionView, .status)
        XCTAssertEqual(try decode(#"{"schemaVersion":5}"#).editionView, .book)
        XCTAssertEqual(try decode(#"{"schemaVersion":5,"editionView":"spread"}"#).editionView, .book)
    }

    func test_legacyOutlineLayoutSeedsTheBookView() throws {
        XCTAssertEqual(try decode(#"{"schemaVersion":5,"outlineLayout":"table"}"#).bookView,
                       .outline)
        XCTAssertEqual(try decode(#"{"schemaVersion":5,"outlineLayout":"cards"}"#).bookView,
                       .cards)
    }

    // MARK: - The study column's width key (dead since 2026-08-25)

    /// `assistantColumnWidth` died with the fourth column (the study column's
    /// own width), and the study column itself with the pane picker (shell
    /// plan 3 Task 9). What is left to assert is the on-disk half: a
    /// `ui-state.json` written by every build up to v0.31.0 still carries the
    /// key, and it must still open. `CodingKeys` has no case for it, and a
    /// keyed container never asks for a key it has no case for — so the value
    /// decodes away and is dropped on the next write, which is what "no
    /// migration" (tripwire 11) means here.
    func test_aFileStillCarryingTheDeadWidthKeyDecodes() throws {
        let json = """
        {"schemaVersion": \(UIState.currentSchemaVersion), \
        "assistantColumnWidth": 400, "detailColumnWidth": 320, \
        "isNoChromeOn": true}
        """
        let decoded = try JSONDecoder().decode(UIState.self, from: Data(json.utf8))

        XCTAssertEqual(decoded.detailColumnWidth, 320,
                       "the dead key must not derail the keys either side of it")
        XCTAssertTrue(decoded.isNoChromeOn)
        XCTAssertEqual(decoded.schemaVersion, UIState.currentSchemaVersion,
                       "and the field's death cost no schema bump — there was "
                       + "nothing to migrate")
    }

    /// The write half of the same fact: what this build encodes carries no
    /// `assistantColumnWidth` at all, so the key really is gone from disk on the
    /// next save rather than merely ignored on load.
    func test_theDeadKeyIsNotWrittenBack() throws {
        let data = try JSONEncoder().encode(UIState(detailColumnWidth: 320))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("assistantColumnWidth"), text)
    }
}

/// **The book's crossed-out writing setting** (handwritten pages plan 2, D11):
/// Leave out, the default, or Keep struck through. It lives beside
/// `compilerModel`, in the project's UI state, so it costs no schema bump.
final class UIStateCrossedOutWritingTests: XCTestCase {

    func test_theDefaultIsLeaveOut() {
        XCTAssertEqual(UIState.empty.crossedOutWriting, .leaveOut)
        XCTAssertEqual(CrossedOutWriting.allCases, [.leaveOut, .keepStruckThrough])
    }

    func test_eachValueSurvivesARoundTrip() throws {
        for value in CrossedOutWriting.allCases {
            var state = UIState.empty
            state.crossedOutWriting = value
            let decoded = try JSONDecoder().decode(UIState.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(decoded.crossedOutWriting, value)
            XCTAssertEqual(decoded, state, "and nothing else moves with it")
        }
    }

    /// A file written before the setting, and a value a newer build wrote,
    /// both read as the default, and the rest of the file still arrives.
    func test_aMissingOrUnknownValueReadsAsLeaveOut() throws {
        let missing = try JSONDecoder().decode(
            UIState.self, from: Data(#"{"schemaVersion": 5, "isNoChromeOn": true}"#.utf8))
        XCTAssertEqual(missing.crossedOutWriting, .leaveOut)
        let unknown = try JSONDecoder().decode(UIState.self, from: Data(
            #"{"schemaVersion": 5, "isNoChromeOn": true, "crossedOutWriting": "someday"}"#.utf8))
        XCTAssertEqual(unknown.crossedOutWriting, .leaveOut)
        XCTAssertTrue(unknown.isNoChromeOn, "the rest of the file survives an unreadable value")
    }

    /// The default writes no key, so a project that never changed it keeps
    /// the file it had; the other value does.
    func test_onlyTheNonDefaultValueIsWritten() throws {
        let plain = try XCTUnwrap(String(data: JSONEncoder().encode(UIState.empty), encoding: .utf8))
        XCTAssertFalse(plain.contains("crossedOutWriting"), plain)
        let kept = try XCTUnwrap(String(
            data: JSONEncoder().encode(UIState(crossedOutWriting: .keepStruckThrough)), encoding: .utf8))
        XCTAssertTrue(kept.contains(#""crossedOutWriting":"keepStruckThrough""#), kept)
    }

    func test_theSettingCostsNoSchemaBump() {
        XCTAssertEqual(UIState.currentSchemaVersion, 5)
    }
}
