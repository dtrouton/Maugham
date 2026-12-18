import XCTest
@testable import MaughamCore

/// The companion file (recorded, not guessed, plan 1 Task 9): which ids a
/// clean render was made from, and when an open may use them. The unsafe
/// direction is "trusted when wrong", so most of these are refusals.
final class RenderIdsTests: XCTestCase {

    private let slugA = DeviceSlug.make(from: "mac-a")
    private let slugB = DeviceSlug.make(from: "mac-b")

    private func render(_ ids: [String], _ texts: [String]) -> (anchored: String, clean: String) {
        let anchored = Materializer.materialize(
            paragraphs: Dictionary(uniqueKeysWithValues: zip(ids, texts)), sequence: ids)
        return (anchored, MarkdownDisplayFilter.stripAnchors(anchored))
    }

    /// Each paragraph's witness, as a renderer's `latestChange` names it.
    /// A well-formed opId per id (a companion refuses any other witness).
    static func witness(_ id: String) -> String? { "01JD000000000000000000" + id.uppercased() }
    /// The vouch a render hands `make` for `id`: its witness, and a told
    /// prior for `ef56` alone (a creation's or an untold witness's is nil).
    static func vouch(_ id: String) -> Op.Vouch? {
        witness(id).map { Op.Vouch(paragraphId: id, witness: $0, prior: id == "ef56" ? .init(text: "Was.") : nil) }
    }

    private func companion(_ ids: [String?], for clean: String) -> RenderIds {
        RenderIds(ids: ids, witnesses: ids.map { $0.flatMap(Self.witness) },
                  priors: ids.map { $0.flatMap(Self.vouch)?.prior },
                  fingerprint: RenderIds.fingerprint(of: Data(clean.utf8)))
    }

    private func root() throws -> URL {
        let dir = TestTemp.root.appendingPathComponent("RenderIds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - make

    func test_makeNamesEachParagraphInOrderAndOnlyTheLoggedOnes() throws {
        let (anchored, clean) = render(["ab12", "cd34", "ef56"], ["One.", "Two.", "Three."])
        let made = try XCTUnwrap(RenderIds.make(
            anchored: anchored, clean: clean, preservesHeldBlankLines: false, logged: { $0 != "cd34" }, vouch: Self.vouch))
        XCTAssertEqual(made.ids, ["ab12", nil, "ef56"], "a paragraph whose words the log lacks is not named")
        XCTAssertEqual(made.fingerprint, RenderIds.fingerprint(of: Data(clean.utf8)))
        XCTAssertEqual(made.fingerprint.count, 64, "the whole SHA-256")
        XCTAssertEqual(made.version, RenderIds.currentVersion)
    }

    /// Plan 2a Task 5: each named entry carries its witness, the line whose
    /// words the render shows (the renderer's `latestChange`); a paragraph
    /// whose witness the renderer does not know is not named.
    func test_makeNamesEachIdsWitnessAndNoIdWithoutOne() throws {
        let (anchored, clean) = render(["ab12", "cd34", "ef56"], ["One.", "Two.", "Three."])
        let made = try XCTUnwrap(RenderIds.make(
            anchored: anchored, clean: clean, preservesHeldBlankLines: false,
            logged: { $0 != "cd34" }, vouch: { $0 == "ef56" ? nil : Self.vouch($0) }))
        XCTAssertEqual(made.ids, ["ab12", nil, nil])
        XCTAssertEqual(made.witnesses, [Self.witness("ab12"), nil, nil])
        XCTAssertEqual(made.vouches, [Self.vouch("ab12")!])
        XCTAssertEqual(made.version, 3)
        let shapeless = try XCTUnwrap(RenderIds.make(
            anchored: anchored, clean: clean, preservesHeldBlankLines: false, logged: { _ in true },
            vouch: { $0 == "cd34" ? Op.Vouch(paragraphId: $0, witness: "not-an-op-id") : Self.vouch($0) }))
        XCTAssertEqual(shapeless.ids, ["ab12", nil, "ef56"], "a witness that is not an opId names nothing (review M5)")
    }

    /// Review I1: what a render vouches, read off its latest line. A return
    /// (its `restored` names the paragraph, read through the aliases) vouches
    /// `restores`; a stand-in passes its own vouch on, `restores` with it; a
    /// told change carries its prior.
    func test_aRenderVouchesTheRestoreItsWitnessMade() {
        let w = Self.witness("ab12")!
        let ret = Op(opId: w, docId: "d_x", at: Date(), device: "mac-a", session: "s", kind: .typingBurst,
                     changes: [Op.ParagraphChange(paragraphId: "cp01", prior: "One.", next: "One.")],
                     sequence: ["cp01"], orderRule: Op.currentOrderRule, restored: ["cp01"])
        let v = Op.Vouch.rendered("ab12", root: "ab12", latest: ret, aliases: ["cp01": "ab12"])
        XCTAssertEqual(v, Op.Vouch(paragraphId: "ab12", witness: w, prior: .init(text: "One."), restores: true))
        let other = Op.Vouch.rendered("cd34", root: "cd34", latest: ret, aliases: ["cp01": "ab12"])
        XCTAssertFalse(other.isRestoring, "a return of another paragraph restores nothing here")
        let standIn = Op(opId: "01JD0000000000000000000009", docId: "d_x", at: Date(), device: "mac-e", session: "s",
                         kind: .bootstrap, changes: [Op.ParagraphChange(paragraphId: "ab12", prior: nil, next: "One.")],
                         sequence: ["ab12"], orderRule: Op.currentOrderRule, created: ["ab12"], vouched: [v])
        XCTAssertEqual(Op.Vouch.rendered("ab12", root: "ab12", latest: standIn, aliases: [:]), v,
                       "a stand-in passes its witness, prior and restore on")
    }

    func test_makeNamesNothingWhereTheLogHoldsNone() {
        let (anchored, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        XCTAssertNil(RenderIds.make(anchored: anchored, clean: clean, preservesHeldBlankLines: false, logged: { _ in false }, vouch: Self.vouch))
        XCTAssertNil(RenderIds.make(anchored: "", clean: "", preservesHeldBlankLines: false, logged: { _ in true }, vouch: Self.vouch),
                     "an empty render has no paragraph to name")
    }

    /// A paragraph holding a blank line splits on reading, so entry i would
    /// not be the paragraph an open calls i: nothing is named. An empty
    /// paragraph is on no page, the open's or the render's: the entries name
    /// the paragraphs that show, in order.
    func test_makeRefusesARenderThatDoesNotReadBackParagraphForParagraph() {
        let (splitAnchored, splitClean) = render(["ab12", "cd34"], ["One.\n\nOne and a half.", "Two."])
        XCTAssertNil(RenderIds.make(
            anchored: splitAnchored, clean: splitClean, preservesHeldBlankLines: false, logged: { _ in true }, vouch: Self.vouch))
        let (emptyAnchored, emptyClean) = render(["ab12", "cd34", "ef56"], ["One.", "", "Three."])
        XCTAssertEqual(RenderIds.make(
            anchored: emptyAnchored, clean: emptyClean, preservesHeldBlankLines: false, logged: { _ in true }, vouch: Self.vouch)?.ids,
            ["ab12", "ef56"])
        XCTAssertEqual(ParagraphParser.parse(emptyClean).map(\.text), ["One.", "Three."], "premise")
    }

    /// Task 9 review M1: equal counts are not correspondence. A paragraph
    /// that is only an inline task anchor vanishes from the clean render (the
    /// strip eats the newline before it), and a line ` <!--t-…-->` inside a
    /// paragraph empties and splits it there. Either alone changes the count;
    /// together they keep it and would shift every id between them, so each
    /// clean paragraph must be its anchored paragraph's visible text.
    func test_makeRefusesTwoTaskAnchorFormsSeparatelyAndTogether() {
        let onlyAnAnchor = "<!--t-abcdef-->"
        let anAnchorLine = "Line one.\n <!--t-ghjkmn-->\nLine two."
        let cases: [(String, [String])] = [
            ("a paragraph that is only a task anchor", ["One.", onlyAnAnchor, "Three."]),
            ("a line that is a task anchor", ["One.", anAnchorLine, "Three."]),
            ("both, counts equal", ["One.", onlyAnAnchor, anAnchorLine]),
        ]
        for (what, texts) in cases {
            let (anchored, clean) = render(["ab12", "cd34", "ef56"], texts)
            XCTAssertNil(RenderIds.make(
                anchored: anchored, clean: clean, preservesHeldBlankLines: false, logged: { _ in true }, vouch: Self.vouch), what)
        }
        let (anchored, clean) = render(["ab12", "cd34", "ef56"], ["One.", onlyAnAnchor, anAnchorLine])
        XCTAssertEqual(ParagraphParser.parse(anchored).count, ParagraphParser.parse(clean).count,
                       "premise: the loss and the gain keep the count")
        XCTAssertEqual(ParagraphParser.parse(clean).map(\.text), ["One.", "Line one.", "Line two."], "premise")
    }

    /// Fountain keeps a held blank line inside a paragraph; the companion is
    /// read with the same rule as the open.
    func test_makeReadsAHeldBlankLineAsTheFormatDoes() throws {
        let (anchored, clean) = render(["ab12", "cd34"], ["BOB\nWait.\n  \nNo.", "CUT TO:"])
        XCTAssertEqual(
            RenderIds.make(anchored: anchored, clean: clean, preservesHeldBlankLines: true, logged: { _ in true }, vouch: Self.vouch)?.ids,
            ["ab12", "cd34"])
    }

    // MARK: - The file

    func test_oneFilePerDocumentAndDevice() throws {
        let dir = try root()
        let url = try RenderIds.fileURL(projectRoot: dir, docId: "d_01ABC", device: slugA)
        XCTAssertEqual(url.lastPathComponent, "d_01ABC.\(slugA.raw).json")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "render-ids")
        XCTAssertEqual(url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, ".maugham")
        for bad in ["../x", "a.b", "", ".hidden"] {
            XCTAssertThrowsError(try RenderIds.fileURL(projectRoot: dir, docId: bad, device: slugA), bad)
        }
    }

    func test_writeThenRemove() throws {
        let dir = try root()
        let (anchored, clean) = render(["ab12"], ["One."])
        let made = try XCTUnwrap(RenderIds.make(
            anchored: anchored, clean: clean, preservesHeldBlankLines: false, logged: { _ in true }, vouch: Self.vouch))
        try RenderIds.write(made, projectRoot: dir, docId: "d_x", device: slugA)
        XCTAssertEqual(RenderIds.matching(fileBytes: Data(clean.utf8), paragraphCount: 1, projectRoot: dir, docId: "d_x"),
                       made)
        try RenderIds.remove(projectRoot: dir, docId: "d_x", device: slugA)
        try RenderIds.remove(projectRoot: dir, docId: "d_x", device: slugA)  // nothing there: no throw
        XCTAssertNil(RenderIds.matching(fileBytes: Data(clean.utf8), paragraphCount: 1, projectRoot: dir, docId: "d_x"))
    }

    /// Task 9 review M8: an autosave whose companion is byte-identical to the
    /// device's file on disk leaves it alone (no iCloud upload per autosave);
    /// a changed one is replaced.
    func test_anUnchangedCompanionIsNotWrittenAgain() throws {
        let dir = try root()
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        try RenderIds.write(companion(["ab12", nil], for: clean), projectRoot: dir, docId: "d_x", device: slugA)
        let url = try RenderIds.fileURL(projectRoot: dir, docId: "d_x", device: slugA)
        let long = Date(timeIntervalSince1970: 1_000_000)
        func stamp() throws -> Date? { try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date }
        try FileManager.default.setAttributes([.modificationDate: long], ofItemAtPath: url.path)
        try RenderIds.write(companion(["ab12", nil], for: clean), projectRoot: dir, docId: "d_x", device: slugA)
        XCTAssertEqual(try stamp(), long, "the same bytes: not written")
        try RenderIds.write(companion(["ab12", "cd34"], for: clean), projectRoot: dir, docId: "d_x", device: slugA)
        XCTAssertNotEqual(try stamp(), long, "other bytes: written")
        XCTAssertEqual(RenderIds.matching(fileBytes: Data(clean.utf8), paragraphCount: 2, projectRoot: dir, docId: "d_x")?.ids,
                       ["ab12", "cd34"])
    }

    // MARK: - matching: refusals

    func test_aCompanionOfOtherBytesIsIgnored() throws {
        let dir = try root()
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        try RenderIds.write(companion(["ab12", "cd34"], for: clean), projectRoot: dir, docId: "d_x", device: slugA)
        let (_, typedOn) = render(["ab12", "cd34"], ["One.", "Two, typed on."])
        XCTAssertNil(RenderIds.matching(fileBytes: Data(typedOn.utf8), paragraphCount: 2, projectRoot: dir, docId: "d_x"))
    }

    func test_aMatchingFingerprintWithTheWrongCountIsIgnored() throws {
        let dir = try root()
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        try RenderIds.write(companion(["ab12", "cd34", "ef56"], for: clean), projectRoot: dir, docId: "d_x", device: slugA)
        XCTAssertNil(RenderIds.matching(fileBytes: Data(clean.utf8), paragraphCount: 2, projectRoot: dir, docId: "d_x"))
    }

    func test_duplicateMalformedOrUnnamedIdsAreIgnoredWhole() throws {
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        let bytes = Data(clean.utf8)
        for ids: [String?] in [["ab12", "ab12"], ["ab12", "ABCD"], ["ab12", "cd3"], ["ab12", "cd345"],
                               ["ab12", "cdi4"], ["ab12", ""], [nil, nil]] {
            let dir = try root()
            try RenderIds.write(companion(ids, for: clean), projectRoot: dir, docId: "d_x", device: slugA)
            XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: dir, docId: "d_x"),
                         "\(ids)")
        }
    }

    func test_anotherVersionOrUnreadableJSONIsIgnored() throws {
        let (_, clean) = render(["ab12"], ["One."])
        let bytes = Data(clean.utf8)
        let dir = try root()
        for version in [1, 2, 4] {
            try RenderIds.write(RenderIds(ids: ["ab12"], witnesses: ["01JD0000000000000000000001"], fingerprint: RenderIds.fingerprint(of: bytes),
                                          version: version),
                                projectRoot: dir, docId: "d_x", device: slugA)
            XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 1, projectRoot: dir, docId: "d_x"),
                         "version \(version)")
        }
        try Data("not json".utf8).write(to: RenderIds.fileURL(projectRoot: dir, docId: "d_x", device: slugA))
        XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 1, projectRoot: dir, docId: "d_x"))
    }

    /// A companion whose witnesses do not stand beside its ids one for one
    /// (a missing, extra, empty or stray witness) is ignored whole; so is a
    /// version-1 file, which carries no witnesses at all.
    func test_aCompanionWhoseWitnessesDoNotMatchItsIdsIsIgnoredWhole() throws {
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        let bytes = Data(clean.utf8)
        let fingerprint = RenderIds.fingerprint(of: bytes)
        for witnesses: [String?] in [["w1"], ["w1", "w2", "w3"], ["w1", nil], ["w1", ""], [nil, "w2"]] {
            let dir = try root()
            try RenderIds.write(RenderIds(ids: ["ab12", "cd34"], witnesses: witnesses, fingerprint: fingerprint),
                                projectRoot: dir, docId: "d_x", device: slugA)
            XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: dir, docId: "d_x"),
                         "\(witnesses)")
        }
        let strayDir = try root()
        try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: ["w1", "w2"], fingerprint: fingerprint),
                            projectRoot: strayDir, docId: "d_x", device: slugA)
        XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: strayDir, docId: "d_x"),
                     "a witness for an unnamed entry")
        let w1 = try XCTUnwrap(Self.witness("ab12"))
        for priors: [Op.Vouch.Prior?] in [[nil], [nil, .init(text: "x")]] {
            let dir = try root()
            try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: [w1, nil], priors: priors, fingerprint: fingerprint),
                                projectRoot: dir, docId: "d_x", device: slugA)
            XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: dir, docId: "d_x"),
                         "priors \(priors): a missing entry or one for an unnamed entry")
        }
        for restores in [[false], [false, true]] {
            let dir = try root()
            try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: [w1, nil], restores: restores, fingerprint: fingerprint),
                                projectRoot: dir, docId: "d_x", device: slugA)
            XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: dir, docId: "d_x"),
                         "restores \(restores): a missing entry or one for an unnamed entry")
        }
        // Review M5: a witness must have an opId's shape.
        for bad in ["w1", "01JDW1", "01JD0000000000000000000IL1", "01JD00000000000000000000001"] {
            let dir = try root()
            try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: [bad, nil], fingerprint: fingerprint),
                                projectRoot: dir, docId: "d_x", device: slugA)
            XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: dir, docId: "d_x"),
                         "a witness \(bad) that is not an opId")
        }
        let good = try root()
        try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: [w1, nil], fingerprint: fingerprint),
                            projectRoot: good, docId: "d_x", device: slugA)
        XCTAssertNotNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: good, docId: "d_x"),
                        "control: a well-formed witness is believed")
        let oldDir = try root()
        let v1 = #"{"fingerprint":"\#(fingerprint)","ids":["ab12","cd34"],"version":1}"#
        try FileManager.default.createDirectory(
            at: RenderIds.fileURL(projectRoot: oldDir, docId: "d_x", device: slugA).deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(v1.utf8).write(to: RenderIds.fileURL(projectRoot: oldDir, docId: "d_x", device: slugA))
        XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: oldDir, docId: "d_x"),
                     "a plan-1 companion names no witness: never used")
    }

    /// An empty file, a file of blank lines only: no paragraph, nothing to
    /// name, even for a companion whose fingerprint is of those very bytes.
    func test_anEmptyOrBlankFileMatchesNothing() throws {
        for text in ["", "\n\n  \n\n"] {
            let dir = try root()
            let bytes = Data(text.utf8)
            try RenderIds.write(RenderIds(ids: [], witnesses: [], fingerprint: RenderIds.fingerprint(of: bytes)),
                                projectRoot: dir, docId: "d_x", device: slugA)
            try RenderIds.write(RenderIds(ids: ["ab12"], witnesses: ["01JD0000000000000000000001"], fingerprint: RenderIds.fingerprint(of: bytes)),
                                projectRoot: dir, docId: "d_x", device: slugB)
            let count = ParagraphParser.parse(text).count
            XCTAssertEqual(count, 0)
            XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: count, projectRoot: dir, docId: "d_x"))
        }
    }

    func test_anotherDocumentsCompanionIsNeverRead() throws {
        let dir = try root()
        let (_, clean) = render(["ab12"], ["One."])
        try RenderIds.write(companion(["ab12"], for: clean), projectRoot: dir, docId: "d_xy", device: slugA)
        XCTAssertNil(RenderIds.matching(fileBytes: Data(clean.utf8), paragraphCount: 1, projectRoot: dir, docId: "d_x"))
        XCTAssertNil(RenderIds.matching(fileBytes: Data(clean.utf8), paragraphCount: 1, projectRoot: dir, docId: "../d_xy"))
    }

    /// A daemon flags `.maugham/` files hidden (`DotfileScan`); the listing
    /// reads by name.
    func test_aCompanionFlaggedHiddenIsStillRead() throws {
        let dir = try root()
        let (_, clean) = render(["ab12"], ["One."])
        try RenderIds.write(companion(["ab12"], for: clean), projectRoot: dir, docId: "d_x", device: slugA)
        var url = try RenderIds.fileURL(projectRoot: dir, docId: "d_x", device: slugA)
        var values = URLResourceValues()
        values.isHidden = true
        try url.setResourceValues(values)
        XCTAssertEqual(try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isHiddenKey]).isHidden, true,
                       "premise: the flag is set")
        XCTAssertEqual(RenderIds.matching(fileBytes: Data(clean.utf8), paragraphCount: 1, projectRoot: dir, docId: "d_x")?.ids,
                       ["ab12"])
    }

    // MARK: - matching: several devices

    func test_devicesThatAgreeAreCombinedAndADisputedParagraphIsNamedByNone() throws {
        let dir = try root()
        let (_, clean) = render(["ab12", "cd34", "ef56"], ["One.", "Two.", "Three."])
        let bytes = Data(clean.utf8)
        let slugC = DeviceSlug.make(from: "mac-c")
        try RenderIds.write(companion(["ab12", nil, "ef56"], for: clean), projectRoot: dir, docId: "d_x", device: slugA)
        try RenderIds.write(companion(["ab12", "cd34", "gh78"], for: clean), projectRoot: dir, docId: "d_x", device: slugB)
        try RenderIds.write(companion([nil, nil, "ef56"], for: clean), projectRoot: dir, docId: "d_x", device: slugC)
        XCTAssertEqual(RenderIds.matching(fileBytes: bytes, paragraphCount: 3, projectRoot: dir, docId: "d_x")?.ids,
                       ["ab12", "cd34", nil],
                       "named alike or by one: used; named differently: nobody's, whatever a third says")
    }

    /// Two devices name one paragraph alike from different lines (each log
    /// held those words): the newest witness is kept; an id one device alone
    /// names keeps that device's witness.
    func test_devicesNamingAnIdAlikeKeepTheNewestWitness() throws {
        let dir = try root()
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        let fingerprint = RenderIds.fingerprint(of: Data(clean.utf8))
        try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: ["01JD0000000000000000000002", nil],
                                      priors: [.init(text: "two"), nil], fingerprint: fingerprint),
                            projectRoot: dir, docId: "d_x", device: slugA)
        try RenderIds.write(RenderIds(ids: ["ab12", "cd34"], witnesses: ["01JD0000000000000000000005", "01JD0000000000000000000003"],
                                      priors: [.init(text: "five"), .init(text: "three")], fingerprint: fingerprint),
                            projectRoot: dir, docId: "d_x", device: slugB)
        try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: ["01JD0000000000000000000004", nil],
                                      priors: [.init(text: "four"), nil], fingerprint: fingerprint),
                            projectRoot: dir, docId: "d_x", device: DeviceSlug.make(from: "mac-c"))
        let combined = try XCTUnwrap(RenderIds.matching(
            fileBytes: Data(clean.utf8), paragraphCount: 2, projectRoot: dir, docId: "d_x"))
        XCTAssertEqual(combined.ids, ["ab12", "cd34"])
        XCTAssertEqual(combined.witnesses, ["01JD0000000000000000000005", "01JD0000000000000000000003"])
        XCTAssertEqual(combined.priors, [.init(text: "five"), .init(text: "three")], "each witness keeps its own prior")
    }

    func test_aCombinationThatNamesOneIdTwiceIsRefused() throws {
        let dir = try root()
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        try RenderIds.write(companion(["ab12", nil], for: clean), projectRoot: dir, docId: "d_x", device: slugA)
        try RenderIds.write(companion([nil, "ab12"], for: clean), projectRoot: dir, docId: "d_x", device: slugB)
        XCTAssertNil(RenderIds.matching(fileBytes: Data(clean.utf8), paragraphCount: 2, projectRoot: dir, docId: "d_x"))
    }

    // MARK: - Bootstrap(suppliedIds:)

    @MainActor
    private func bootstrap(_ text: String, supplied: RenderIds?) async throws -> [String] {
        try await bootstrapLine(text, supplied: supplied).ids
    }

    /// The bootstrap's ids and the line it wrote.
    @MainActor
    private func bootstrapLine(_ text: String, supplied: RenderIds?) async throws -> (ids: [String], line: Op?) {
        let dir = try root()
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        let md = dir.appendingPathComponent("manuscript/c1.md")
        try text.write(to: md, atomically: true, encoding: .utf8)
        let store = OpLogStore(projectURL: dir)
        let ids = try await Bootstrap.run(
            projectURL: dir, docId: "d_x", mdURL: md, device: "dev", session: "s",
            opStore: store, suppliedIds: supplied).paragraphIds
        return (ids, try await store.load(docId: "d_x").first { $0.kind == .bootstrap })
    }

    @MainActor
    func test_bootstrapMintsUnderTheSuppliedIdsAndFreshOnlyWhereNoneIsNamed() async throws {
        let (_, clean) = render(["ab12", "cd34", "ef56"], ["One.", "Two.", "Three."])
        ParagraphID.queuedForTesting = ["ab12", "ef56", "zz99"]
        defer { ParagraphID.queuedForTesting = [] }
        let (ids, line) = try await bootstrapLine(clean, supplied: companion(["ab12", nil, "ef56"], for: clean))
        XCTAssertEqual(ids, ["ab12", "zz99", "ef56"], "a fresh mint never takes a named id")
        XCTAssertEqual(line?.vouched, [Self.vouch("ab12")!, Self.vouch("ef56")!],
                       "each id taken from the companion is vouched for with its witness and prior; a fresh one is not")
        XCTAssertEqual(line?.vouched?.last?.prior, Op.Vouch.Prior(text: "Was."), "premise: a prior is carried")
        XCTAssertEqual(line?.orderRule, Op.currentOrderRule)
    }

    @MainActor
    func test_bootstrapIgnoresACompanionThatDoesNotNameTheBytesItReads() async throws {
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        let (_, other) = render(["ab12", "cd34"], ["One.", "Two, typed on."])
        let named: Set<String> = ["ab12", "cd34"]
        for supplied in [companion(["ab12", "cd34"], for: other),          // another render's bytes
                         companion(["ab12", "cd34", "ef56"], for: clean),  // the wrong count
                         companion(["ab12", "ab12"], for: clean)] {        // an id twice
            let (ids, line) = try await bootstrapLine(clean, supplied: supplied)
            XCTAssertEqual(ids.count, 2)
            XCTAssertTrue(Set(ids).isDisjoint(with: named), "nothing taken from a refused companion: \(ids)")
            XCTAssertNil(line?.vouched, "nothing vouched for")
        }
        let (none, line) = try await bootstrapLine(clean, supplied: nil)
        XCTAssertTrue(Set(none).isDisjoint(with: named))
        XCTAssertNil(line?.vouched)
    }

    /// A file with an anchor of its own is not a clean render: its own id
    /// stands and the companion is not used.
    @MainActor
    func test_bootstrapIgnoresACompanionOverAnAnchoredFile() async throws {
        let text = "<!-- ¶ab12 -->\n\nOne.\n\nTwo."
        let ids = try await bootstrap(text, supplied: companion([nil, "cd34"], for: text))
        XCTAssertEqual(ids.first, "ab12")
        XCTAssertNotEqual(ids.last, "cd34")
    }
    // MARK: - The order and membership (plan 2a Task 5b)

    private static let w9 = "01JD0000000000000000000009"
    private static func removal(_ id: String, line: String = "01JD0000000000000000000005",
                                into: String? = nil) -> Op.VouchedRemoval {
        Op.VouchedRemoval(paragraph: id, line: line, witness: "01JD0000000000000000000001", into: into)
    }

    /// The render carries what its renderer vouched for its order and
    /// membership, less any removal of a paragraph the render names (by
    /// its root): that paragraph is on the page.
    func test_makeCarriesTheOrderLessAnyRemovalOfARenderedParagraph() throws {
        let (anchored, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        let order = Op.VouchedOrder(witness: Self.w9, device: "mac-r",
                                    removed: [Self.removal("zz99"), Self.removal("cd34"), Self.removal("copy")])
        let made = try XCTUnwrap(RenderIds.make(
            anchored: anchored, clean: clean, preservesHeldBlankLines: false, logged: { _ in true },
            vouch: Self.vouch, order: order, root: { $0 == "copy" ? "ab12" : $0 }))
        XCTAssertEqual(made.order, Op.VouchedOrder(witness: Self.w9, device: "mac-r", removed: [Self.removal("zz99")]))
        let unshaped = try XCTUnwrap(RenderIds.make(
            anchored: anchored, clean: clean, preservesHeldBlankLines: false, logged: { _ in true },
            vouch: Self.vouch, order: Op.VouchedOrder(witness: "not-an-op-id", device: "mac-r")))
        XCTAssertNil(unshaped.order, "an order whose witness is not an opId is not carried")
        XCTAssertNotNil(unshaped.ids.first ?? nil, "the ids still are")
    }

    /// A companion whose order is not of its shape is ignored whole.
    func test_aCompanionWithAMalformedOrderIsIgnoredWhole() throws {
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        let bytes = Data(clean.utf8)
        let ids: [String?] = ["ab12", "cd34"]
        let witnesses = ids.map { $0.flatMap(Self.witness) }
        let bad: [Op.VouchedOrder] = [
            Op.VouchedOrder(witness: "w9", device: "mac-r"),
            Op.VouchedOrder(witness: Self.w9, device: ""),
            Op.VouchedOrder(witness: Self.w9, device: "mac-r", removed: [Self.removal("ab12")]),
            Op.VouchedOrder(witness: Self.w9, device: "mac-r", removed: [Self.removal("zz99"), Self.removal("zz99")]),
            Op.VouchedOrder(witness: Self.w9, device: "mac-r", removed: [Self.removal("zz99", line: "L")]),
            Op.VouchedOrder(witness: Self.w9, device: "mac-r", removed: [Self.removal("not an id")]),
            Op.VouchedOrder(witness: Self.w9, device: "mac-r", removed: [Self.removal("zz99", into: "??")])]
        for order in bad {
            let dir = try root()
            try RenderIds.write(RenderIds(ids: ids, witnesses: witnesses, order: order,
                                          fingerprint: RenderIds.fingerprint(of: bytes)),
                                projectRoot: dir, docId: "d_x", device: slugA)
            XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: dir, docId: "d_x"),
                         "\(order)")
        }
        let dir = try root()
        let good = Op.VouchedOrder(witness: Self.w9, device: "mac-r", removed: [Self.removal("zz99", into: "ab12")])
        try RenderIds.write(RenderIds(ids: ids, witnesses: witnesses, order: good,
                                      fingerprint: RenderIds.fingerprint(of: bytes)),
                            projectRoot: dir, docId: "d_x", device: slugA)
        XCTAssertEqual(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: dir, docId: "d_x")?.order,
                       good, "control: a well-formed order is believed")
    }

    /// Two devices' files for the same bytes: the newest order witness, and
    /// every removal (the newest line per paragraph), less a paragraph an
    /// entry names after the combining.
    func test_combiningTakesTheNewestOrderWitnessAndEveryRemoval() throws {
        let (_, clean) = render(["ab12", "cd34"], ["One.", "Two."])
        let bytes = Data(clean.utf8)
        let fp = RenderIds.fingerprint(of: bytes)
        let dir = try root()
        let older = "01JD0000000000000000000002", newer = "01JD0000000000000000000007"
        try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: [Self.witness("ab12"), nil],
                                      order: Op.VouchedOrder(witness: newer, device: "mac-a",
                                                             removed: [Self.removal("zz99", line: older),
                                                                       Self.removal("yy88")]),
                                      fingerprint: fp), projectRoot: dir, docId: "d_x", device: slugA)
        try RenderIds.write(RenderIds(ids: [nil, "cd34"], witnesses: [nil, Self.witness("cd34")],
                                      order: Op.VouchedOrder(witness: older, device: "mac-b",
                                                             removed: [Self.removal("zz99", line: newer)]),
                                      fingerprint: fp), projectRoot: dir, docId: "d_x", device: slugB)
        let combined = try XCTUnwrap(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: dir, docId: "d_x"))
        XCTAssertEqual(combined.ids, ["ab12", "cd34"])
        XCTAssertEqual(combined.order, Op.VouchedOrder(witness: newer, device: "mac-a",
                                                       removed: [Self.removal("yy88"), Self.removal("zz99", line: newer)]))
        // A removal of a paragraph another file names is dropped.
        let disputed = try root()
        try RenderIds.write(RenderIds(ids: ["ab12", nil], witnesses: [Self.witness("ab12"), nil],
                                      order: Op.VouchedOrder(witness: newer, device: "mac-a", removed: [Self.removal("cd34")]),
                                      fingerprint: fp), projectRoot: disputed, docId: "d_x", device: slugA)
        try RenderIds.write(RenderIds(ids: [nil, "cd34"], witnesses: [nil, Self.witness("cd34")], fingerprint: fp),
                            projectRoot: disputed, docId: "d_x", device: slugB)
        let both = try XCTUnwrap(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: disputed, docId: "d_x"))
        XCTAssertEqual(both.ids, ["ab12", "cd34"])
        XCTAssertEqual(both.order?.removed, nil, "cd34 is on the page: not held off")
    }

    /// Bootstrap writes the companion's order on the line, and mints no
    /// fresh id over a held-off paragraph's.
    @MainActor
    func test_bootstrapVouchesTheOrderAndMintsNoHeldOffId() async throws {
        let (_, clean) = render(["ab12", "cd34", "ef56"], ["One.", "Two.", "Three."])
        ParagraphID.queuedForTesting = ["zz99", "yy88"]
        defer { ParagraphID.queuedForTesting = [] }
        var supplied = companion(["ab12", nil, "ef56"], for: clean)
        let order = Op.VouchedOrder(witness: Self.w9, device: "mac-r", removed: [Self.removal("zz99")])
        supplied.order = order
        let (ids, line) = try await bootstrapLine(clean, supplied: supplied)
        XCTAssertEqual(ids, ["ab12", "yy88", "ef56"], "a fresh mint never takes a held-off id")
        XCTAssertEqual(line?.vouchedOrder, order)
    }
}
