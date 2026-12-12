import XCTest
@testable import MaughamCore

/// **A changed snapshot kept or refreshed** (#157 G1, RULING-66, decision D2):
/// the writer's "source seen" fact rides a `figureSettings` op as an additive
/// `source_seen` field, folds onto `FigureState.sourceSeen`, clears
/// `FigureSource.hasChanged` for the hash it saw, and inverts, simulates and
/// restores like any setting.
final class FigureSourceSeenTests: XCTestCase {

    private let source = FigureSource(researchItemId: "res-cash", path: "research/cash.csv", contentHash: "h1")
    private var counter = 0

    private func op(_ kind: OpKind, _ payload: FigureOpPayload) -> Op {
        counter += 1
        return Op(opId: String(format: "01H%06d", counter), docId: "fig-k3m9q2zt",
                  at: Date(timeIntervalSince1970: TimeInterval(1_000 + counter)),
                  device: "macA", session: "s", kind: kind, changes: [], figure: payload)
    }

    private func create(source: FigureSource?) -> Op {
        op(.figureCreate, FigureOpPayload(kind: .table, source: source))
    }

    private func seen(_ hash: String?, prior: String?) -> Op {
        op(.figureSettings, FigureOpPayload(sourceSeen: FigureSourceSeen(contentHash: hash, priorContentHash: prior)))
    }

    // MARK: - The older build (D2)

    /// **What an older build reads** (decision D2): a seen line carries no
    /// `settings` key, so an older payload decoder (which ignores the
    /// `source_seen` key it does not know) decodes it, and the older
    /// `validate` — `settings != nil` for a `figureSettings` — refuses it, so
    /// the older fold drops the line with a diagnostic and keeps showing the
    /// old "changed" mark. The line stays in the log; nothing is re-saved.
    func test_anOlderBuildDecodesASeenLineAndItsFoldDropsIt() throws {
        let line = seen("h2", prior: "h1")
        let data = try JSONEncoder().encode(line)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let figure = try XCTUnwrap(object["figure"] as? [String: Any])
        XCTAssertNil(figure["settings"], "a seen line carries no settings key")
        XCTAssertEqual(figure["source_seen"] as? [String: String],
                       ["content_hash": "h2", "prior_content_hash": "h1"], "the wire shape is pinned")

        /// The payload as an older build declares it: today's fields but
        /// `source_seen`. Decodable ignores a key it does not name.
        struct OlderPayload: Decodable {
            var kind: FigureKind?
            var cell: CellKey?
            var settings: FigureSettingsChange?
            var source: FigureSource?
        }
        struct OlderLine: Decodable { var kind: OpKind; var figure: OlderPayload? }
        let older = try JSONDecoder().decode(OlderLine.self, from: data)
        let payload = try XCTUnwrap(older.figure, "an older build decodes the payload")
        XCTAssertEqual(older.kind, .figureSettings)
        // D2: the pre-change predicate, copied here so the older reading stays pinned.
        let olderValidate: (OlderPayload) -> Bool = { $0.settings != nil }
        XCTAssertFalse(olderValidate(payload), "the older fold drops a figure_settings with no settings")

        // Today's build reads the field.
        let today = try JSONDecoder().decode(Op.self, from: data)
        XCTAssertEqual(today.figure?.sourceSeen, FigureSourceSeen(contentHash: "h2", priorContentHash: "h1"))
        XCTAssertTrue(FigureOpPayload.validate(kind: .figureSettings, payload: try XCTUnwrap(today.figure)))
        XCTAssertFalse(FigureOpPayload.validate(kind: .figureSettings, payload: FigureOpPayload()),
                       "control: a figure_settings with neither is still invalid")
    }

    // MARK: - The one changed rule

    func test_aSeenHashClearsTheMarkUntilTheSourceChangesAgain() {
        XCTAssertFalse(source.hasChanged(currentHash: "h1", seen: nil), "untouched")
        XCTAssertTrue(source.hasChanged(currentHash: "h2", seen: nil), "edited")
        let kept = FigureSourceSeen(contentHash: "h2", priorContentHash: "h1")
        XCTAssertFalse(source.hasChanged(currentHash: "h2", seen: kept), "kept: the copy answers to h2 now")
        XCTAssertTrue(source.hasChanged(currentHash: "h3", seen: kept), "the source changed again")
        XCTAssertTrue(source.hasChanged(currentHash: "h1", seen: kept), "put back to the copied bytes is a change from what was kept")
    }

    func test_aSeenGoneClearsADeletedSourceUntilItComesBack() {
        XCTAssertTrue(source.hasChanged(currentHash: nil, seen: nil), "gone is changed")
        let keptGone = FigureSourceSeen(contentHash: nil, priorContentHash: "h1")
        XCTAssertFalse(source.hasChanged(currentHash: nil, seen: keptGone), "kept while gone: not changed")
        XCTAssertTrue(source.hasChanged(currentHash: "h1", seen: keptGone), "the item came back: changed")
    }

    // MARK: - The fold

    func test_aSeenLineFoldsOntoAFigureMadeFromResearch() {
        let state = FigureDeriver.derive([create(source: source), seen("h2", prior: "h1")])
        XCTAssertEqual(state.sourceSeen, FigureSourceSeen(contentHash: "h2", priorContentHash: "h1"))
        XCTAssertFalse(try XCTUnwrap(state.source).hasChanged(currentHash: "h2", seen: state.sourceSeen))
        XCTAssertEqual(state.diagnostics, [])
        XCTAssertTrue(state.unapplied.isEmpty)
    }

    func test_aSeenLineOnAFigureMadeInTheBookIsDropped() {
        let line = seen("h2", prior: "h1")
        let state = FigureDeriver.derive([create(source: nil), line])
        XCTAssertNil(state.sourceSeen)
        XCTAssertEqual(state.diagnostics.count, 1, "dropped with a diagnostic: \(state.diagnostics)")
        XCTAssertTrue(state.unapplied.contains(line.opId))
    }

    func test_aSeenLineWhileParkedFoldsNothing() {
        let line = seen("h2", prior: "h1")
        let state = FigureDeriver.derive([
            create(source: source),
            op(.figureParked, FigureOpPayload(parkedPath: "research/t.csv", parkedHash: "p")),
            line,
        ])
        XCTAssertNil(state.sourceSeen, "a seen line is content: parked folds nothing")
        XCTAssertTrue(state.unapplied.contains(line.opId))
    }

    // MARK: - Undo, simulation, restore

    func test_theInverseSwapsTheHashes() throws {
        let payload = FigureOpPayload(sourceSeen: FigureSourceSeen(contentHash: "h2", priorContentHash: "h1"))
        let inverse = try XCTUnwrap(FigureInverse.inverse(of: payload, kind: .figureSettings))
        XCTAssertEqual(inverse.0, .figureSettings)
        XCTAssertEqual(inverse.1, FigureOpPayload(sourceSeen: FigureSourceSeen(contentHash: "h1", priorContentHash: "h2")))

        let state = FigureDeriver.derive([create(source: source), seen("h2", prior: "h1")])
        var undone = state
        FigureDeriver.fold(op(inverse.0, inverse.1), into: &undone)
        XCTAssertTrue(try XCTUnwrap(undone.source).hasChanged(currentHash: "h2", seen: undone.sourceSeen),
                      "⌘Z brings the mark back")
    }

    func test_appliedSimulatesASeenLineAndRefusesAWrongPrior() throws {
        let state = FigureDeriver.derive([create(source: source)])
        let change = FigureReturnDiff.Change(
            kind: .figureSettings,
            payload: FigureOpPayload(sourceSeen: FigureSourceSeen(contentHash: "h2", priorContentHash: "h1")))
        let after = try XCTUnwrap(FigureReturnDiff.applied([change], onto: state))
        XCTAssertEqual(after.sourceSeen?.contentHash, "h2")
        let drifted = FigureReturnDiff.Change(
            kind: .figureSettings,
            payload: FigureOpPayload(sourceSeen: FigureSourceSeen(contentHash: "h2", priorContentHash: "h9")))
        XCTAssertNil(FigureReturnDiff.applied([drifted], onto: state),
                     "a seen line whose prior is not the hash the copy answers to misstates what it replaces")
    }

    func test_aRestoreToBeforeTheSeenLineShowsTheMarkAgain() throws {
        var ops = [create(source: source)]
        let pointer = ops.last!.opId
        ops.append(seen("h2", prior: "h1"))
        let current = FigureDeriver.derive(ops)
        let target = FigureRestoreDiff.target(of: ops, through: pointer)
        XCTAssertFalse(try XCTUnwrap(current.source).hasChanged(currentHash: "h2", seen: current.sourceSeen))

        let changes = FigureRestoreDiff.changes(from: current, to: target, parks: [:])
        XCTAssertEqual(changes.map(\.kind), [.figureSettings], "one seen line")
        let restored = try XCTUnwrap(FigureReturnDiff.applied(changes, onto: current))
        XCTAssertTrue(try XCTUnwrap(restored.source).hasChanged(currentHash: "h2", seen: restored.sourceSeen),
                      "the mark is back as it was at the checkpoint")
        XCTAssertEqual(FigureRestoreDiff.changes(from: restored, to: target, parks: [:]), [],
                       "and a second restore has nothing left to do")

        // Forward: a restore to after the seen line puts the seen line back.
        let forward = FigureRestoreDiff.changes(from: restored, to: current, parks: [:])
        let again = try XCTUnwrap(FigureReturnDiff.applied(forward, onto: restored))
        XCTAssertFalse(try XCTUnwrap(again.source).hasChanged(currentHash: "h2", seen: again.sourceSeen))
    }
}
