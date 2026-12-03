import Foundation
import os
@testable import MaughamCore

private let deriverLog = Logger(subsystem: "com.maugham.core.tests", category: "LegacyDeriver")

/// A frozen copy of `Deriver.derive(ops:)` and `deriveWithSequenceFallback(ops:)`
/// as they stood at 464a76e2, before step 2 of issue #162 (the paragraph-order
/// fold). Copied verbatim except for the enclosing type.
/// Test target only: it is the oracle that
/// pins "a log with no step-2 line derives byte-identically to today".
enum LegacyDeriver {
    typealias DerivedState = Deriver.DerivedState
    static func opOrder(_ a: Op, _ b: Op) -> Bool { Deriver.opOrder(a, b) }

    static func derive(ops: [Op]) -> DerivedState {
        var paragraphs: [String: String] = [:]
        var sequence: [String] = []
        var sawBootstrap = false
        for op in ops.sorted(by: opOrder) {
            // F3 — first-bootstrap-wins. A doc bootstraps exactly once; any
            // LATER `.bootstrap` op is a partial-sync re-mint (iCloud delivered
            // the clean `.md` before `.maugham/ops/`, so device B re-minted every
            // ¶id). Skip its SEQUENCE — the re-mint must not win ordering — but
            // KEEP its changes (paragraph text), so a subsequent burst carrying an
            // explicit sequence of the re-minted ids renders full content instead
            // of a near-empty doc (Minor 4). Ordered by opId (ULID), so the FIRST
            // bootstrap is the original; the original sequence therefore still
            // orders the doc. Residual risk: with no post-re-mint edit the kept
            // re-mint texts are orphan paragraphs (ids not in the surviving
            // sequence) that `Document.reconcile` drops; WITH a post-re-mint edit
            // the doc degrades to content-preserved-under-new-ids (an annotation
            // archive) rather than the near-empty render the old drop-changes
            // behavior produced (ADR 0019 addendum).
            var skipSequence = false
            if op.kind == .bootstrap {
                if sawBootstrap {
                    deriverLog.error(
                        "ignoring re-mint bootstrap op \(op.opId, privacy: .public) for doc \(op.docId, privacy: .public) — first-bootstrap-wins (keeping its changes as orphan text, dropping its ordering)")
                    skipSequence = true
                } else {
                    sawBootstrap = true
                }
            }
            if Deriver.appliesToManuscript(op.kind) {
                for change in op.changes {
                    paragraphs[change.paragraphId] = change.next
                }
            }
            if let s = op.sequence, !skipSequence {
                // Defensive: ignore empty-sequence bootstrap ops. Earlier
                // builds emitted a junk bootstrap with `sequence: []` and
                // `changes: []` when a doc was opened against a momentarily-
                // empty .md mid-session. Folding such an op clobbered the
                // accumulated sequence to [], corrupting the display until
                // load-time recovery ran. The emission path is now guarded
                // (Bootstrap.run + Document.load) but existing op logs in
                // the wild still carry these junk ops; this defensive
                // filter heals them transparently. Legitimate empty
                // sequence (writer deleted all paragraphs) only happens
                // via typing_burst, which is unaffected.
                if op.kind == .bootstrap && s.isEmpty {
                    continue
                }
                sequence = s
            }
        }
        return DerivedState(paragraphs: paragraphs, sequence: sequence)
    }

    /// Same as `derive(ops:)` but with a fallback: when no op in the stream
    /// provided an explicit `sequence` field (legacy projects whose typing
    /// bursts predate the "always capture sequence" fix in
    /// `Document.flushBurstNow`), synthesize one from paragraph_id
    /// insertion order in changes.
    ///
    /// Used by `RewindWindow` so the preview / scrubber works on legacy
    /// projects whose ops have non-empty `changes` but no `sequence`.
    /// Otherwise the deriver returns `sequence == []` and the materialized
    /// preview collapses to "" even though `paragraphs` is fully populated.
    ///
    /// Now the `Document.load` derivation path (ADR 0019) as well as
    /// `RewindWindow`; for legacy sequence-less logs order is synthesized
    /// from first-appearance — the `.md` is no longer consulted for order.
    static func deriveWithSequenceFallback(ops: [Op]) -> DerivedState {
        var paragraphs: [String: String] = [:]
        var sequence: [String] = []
        var synthesized: [String] = []
        var synthesizedSet: Set<String> = []
        var sequenceWasExplicit = false
        var sawBootstrap = false
        // Same internal opId-order sort as `derive(ops:)` for full determinism.
        // The first-appearance sequence synthesis below then runs over the
        // canonical order, so the fallback sequence is also order-independent.
        for op in ops.sorted(by: opOrder) {
            // F3 — first-bootstrap-wins (see `derive(ops:)` for the rationale):
            // skip a re-mint's SEQUENCE, keep its changes (Minor 4).
            var skipSequence = false
            if op.kind == .bootstrap {
                if sawBootstrap {
                    deriverLog.error(
                        "ignoring re-mint bootstrap op \(op.opId, privacy: .public) for doc \(op.docId, privacy: .public) — first-bootstrap-wins (keeping its changes as orphan text, dropping its ordering)")
                    skipSequence = true
                } else {
                    sawBootstrap = true
                }
            }
            if Deriver.appliesToManuscript(op.kind) {
                for change in op.changes {
                    paragraphs[change.paragraphId] = change.next
                    if !synthesizedSet.contains(change.paragraphId) {
                        synthesized.append(change.paragraphId)
                        synthesizedSet.insert(change.paragraphId)
                    }
                }
            }
            if let s = op.sequence, !skipSequence {
                // Same junk-bootstrap guard as `derive(ops:)` — see that function's comment.
                if op.kind == .bootstrap && s.isEmpty {
                    continue
                }
                sequence = s
                sequenceWasExplicit = true
            }
        }
        if !sequenceWasExplicit {
            sequence = synthesized
        }
        return DerivedState(paragraphs: paragraphs, sequence: sequence)
    }
}
