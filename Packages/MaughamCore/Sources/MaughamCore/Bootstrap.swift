import Foundation

/// First-open migration of a legacy .md to the op-log format. Idempotent.
@MainActor
public enum Bootstrap {
    public struct Result: Sendable {
        public let bootstrapped: Bool
        public let paragraphIds: [String]
    }

    /// - Parameter opStore: the store the CALLER will go on using for this
    ///   document. Passing it is what makes the bootstrap op chain: a store of
    ///   this function's own carries `LocalIdentities.current` and the shared
    ///   chain memory, so where the caller holds anything else — a suite's
    ///   injected quartet — the very first op in the log is signed by a key the
    ///   load does not recognise and reads back as legacy history forever.
    ///
    ///   **Required** (the whole-branch review's M1). It was optional, with a
    ///   store of this function's own behind the nil — which is the defect
    ///   above, preserved for the test call sites that had no store to hand.
    ///   There is one production caller and it threads its store; a test that
    ///   wants the machine's own identities says `OpLogStore(projectURL:)` and
    ///   says it out loud.
    /// - Parameter suppliedIds: the companion of the render this file may be
    ///   (`RenderIds`; Edit Anyway passes `RenderIds.matching`'s answer). It is
    ///   checked again here against the bytes this call reads — the file can
    ///   change between the caller's read and this one — and used only where
    ///   it `names(fileBytes:paragraphCount:)` them and no paragraph carries an
    ///   anchor of its own: then each paragraph it names is minted under that
    ///   id and VOUCHED for with the companion's witness (`Op.vouched`: the
    ///   one writer of the field; plan 2a Task 5), the render's order and
    ///   membership vouched with it (`Op.vouchedOrder`, Task 5b), and only the
    ///   others draw fresh ones (unique against the named and the held off).
    ///   Otherwise it is ignored whole and every id is fresh, as before.
    public static func run(
        projectURL: URL, docId: String, mdURL: URL,
        device: String, session: String,
        opStore: OpLogStore,
        suppliedIds: RenderIds? = nil
    ) async throws -> Result {
        let original = (try? String(contentsOf: mdURL, encoding: .utf8)) ?? ""  // adr-0018-ok: sanctioned import read — mints ids for a new/imported plain file; not read as truth for an existing doc (ADR 0018)
        // The held-blank rule (E1) is the format's: `DocumentFormat
        // .preservesHeldBlankLines`, the same question `Document.load` and
        // `setFullText` ask, so every path splits a doc into the same ¶s.
        let parsed = ParagraphParser.parse(
            original,
            preservesHeldBlankLines: DocumentFormat.ofManuscript(url: mdURL).preservesHeldBlankLines)
        let allHaveIds = !parsed.isEmpty && parsed.allSatisfy { $0.id != nil }
        if allHaveIds {
            // The file is already anchored. Whether there's work to do depends
            // on the op log. An EXISTING log is authoritative (the anchors were
            // minted long ago; the log carries every edit since) — no-op. But an
            // EMPTY op log against an anchored file is a torn state: a crash
            // between the `.md` write below and the op append, a deleted
            // `.maugham/`, or a backup restore that missed the hidden dir. Left
            // un-seeded the doc would open EMPTY (zero ops derive nothing) and
            // the first autosave would clobber the manuscript with the empty
            // render (spec F2). Seed the op log from the file's EXISTING ids —
            // mint nothing, do NOT rewrite the `.md` — so content is recovered
            // and identity stays stable for any synced annotation state.
            let logExists = !OpLogStore
                .opLogFileURLs(forDocId: docId, in: projectURL).isEmpty
            if logExists {
                return Result(bootstrapped: false,
                    paragraphIds: parsed.compactMap(\.id))
            }
            var sequence: [String] = []
            var paragraphMap: [String: String] = [:]
            var changes: [Op.ParagraphChange] = []
            for p in parsed {
                guard let id = p.id else { continue }
                sequence.append(id)
                paragraphMap[id] = p.text
                changes.append(.init(paragraphId: id, prior: nil, next: p.text))
            }
            try await emitBootstrap(
                projectURL: projectURL, docId: docId, device: device,
                session: session, changes: changes, sequence: sequence,
                paragraphMap: paragraphMap, vouched: [], vouchedOrder: nil, opStore: opStore)
            return Result(bootstrapped: true, paragraphIds: sequence)
        }

        // Empty .md: nothing to bootstrap. Earlier builds emitted a
        // junk bootstrap op with empty `changes` and empty `sequence`
        // here, which then clobbered downstream state when folded by
        // the deriver. The empty .md case happens transiently when a
        // new doc is created (before first autosave) or when the
        // user has just deleted everything. In both cases there's no
        // useful work for bootstrap to do — return without emitting.
        if parsed.isEmpty {
            return Result(bootstrapped: false, paragraphIds: [])
        }

        // Mint new ids for any missing — UNIQUE against both the doc's
        // existing anchored ids and the other mints in this pass. A whole-doc
        // bootstrap can mint hundreds-to-thousands of ids at once; with plain
        // mint() over the ~1.05M id space a same-pass birthday collision is
        // probable at that scale (≈55% at 1,300 paragraphs) and would
        // silently merge two paragraphs under one identity in the op log.
        //
        // A supplied companion's ids come first: each is the original's own
        // (`ReMintPlan` reads an id named before the re-mint as such), so they
        // are excluded from the fresh mints like an anchor is. `Data(original
        // .utf8)` is the bytes as read whenever they are UTF-8 a render could
        // have written; any other spelling only fails the fingerprint.
        let companion: RenderIds? = suppliedIds.flatMap { companion in
            parsed.allSatisfy({ $0.id == nil })
                && companion.names(fileBytes: Data(original.utf8), paragraphCount: parsed.count)
                ? companion : nil
        }
        let supplied = companion?.ids
        // The paragraphs the render's history held off (Task 5b) are the
        // original's too: no fresh mint may take one of their ids.
        var usedIds = Set(parsed.compactMap(\.id)).union((supplied ?? []).compactMap { $0 })
            .union((companion?.order?.removed ?? []).map(\.paragraphId))
        var sequence: [String] = []
        var paragraphMap: [String: String] = [:]
        var changes: [Op.ParagraphChange] = []
        for (index, p) in parsed.enumerated() {
            let id: String
            if let existing = p.id {
                id = existing
            } else if let named = supplied?[index] {
                id = named
            } else {
                id = ParagraphID.mintUnique(excluding: usedIds)
                usedIds.insert(id)
            }
            sequence.append(id)
            paragraphMap[id] = p.text
            changes.append(.init(paragraphId: id, prior: nil, next: p.text))
        }

        // Write .md back with IDs.
        let newMd = Materializer.materialize(
            paragraphs: paragraphMap, sequence: sequence)
        try newMd.data(using: .utf8)?.write(to: mdURL, options: .atomic)

        try await emitBootstrap(
            projectURL: projectURL, docId: docId, device: device,
            session: session, changes: changes, sequence: sequence,
            paragraphMap: paragraphMap, vouched: companion?.vouches ?? [], vouchedOrder: companion?.order,
            opStore: opStore)
        return Result(bootstrapped: true, paragraphIds: sequence)
    }

    /// Append the `.bootstrap` op + the initial auto-labeled checkpoint. Shared
    /// by the mint path (unanchored `.md`) and the seed path (anchored `.md` +
    /// empty op log). The caller has already decided the ids/order and — for
    /// the mint path only — rewritten the `.md`.
    private static func emitBootstrap(
        projectURL: URL, docId: String, device: String, session: String,
        changes: [Op.ParagraphChange], sequence: [String],
        paragraphMap: [String: String], vouched: [Op.Vouch], vouchedOrder: Op.VouchedOrder?,
        opStore: OpLogStore
    ) async throws {
        // A step-2 line (issue #162): it marks every id it gives text as
        // created, the reused anchors' too. This device has no log for the
        // document (that is why it bootstraps), so for it every id here is a
        // first: an unmarked one would have no trusted creation and leave the
        // text, and where the real log arrives later the re-mint fold
        // (`ReMintPlan`) keeps the original's words under a reused id —
        // except an id taken from a render companion, which the line vouches
        // for with its witness: its words read as the witness's, at the
        // witness's place in the log (`VouchedWords`).
        let op = Op(
            opId: ULID.generate(), docId: docId, at: Date(),
            device: device, session: session, kind: .bootstrap,
            changes: changes, sequence: sequence, provenance: nil
        ).markedStepTwo(created: sequence, vouched: vouched, vouchedOrder: vouched.isEmpty ? nil : vouchedOrder)
        try await opStore.append(op)

        let wordCount = paragraphMap.values
            .map { $0.split { $0.isWhitespace || $0.isNewline }.count }
            .reduce(0, +)
        let cp = Checkpoint(
            checkpointId: ULID.generate(),
            label: "Initial — pre-tracking content",
            labelSource: .auto,
            at: Date(),
            device: device,
            activeDoc: docId,
            docPointers: [docId: op.opId],
            manuscriptWordCount: wordCount)
        try await CheckpointStore(projectURL: projectURL).append(cp)
    }
}
