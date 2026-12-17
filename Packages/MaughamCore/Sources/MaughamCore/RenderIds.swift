import CryptoKit
import Foundation

/// **The companion file: which paragraph ids a clean render was made from**
/// (recorded, not guessed — design part 7). The `.md` on disk carries no
/// anchors (ADR 0019), so a Mac that has the file but not yet the op log can
/// only mint fresh ids for it, and `ReMintPlan` then matches that copy to the
/// original by words — which raises "This paragraph may appear twice." for
/// look-alike lines it cannot pair. This file names, in order, the id each
/// paragraph of one exact render had, so Edit Anyway on such a Mac can mint
/// the opening with the original's own ids (`Bootstrap.run(suppliedIds:)`),
/// each vouched for (`Op.vouched`), which `ReMintPlan` reads as the
/// original's own, so nothing needs matching.
///
/// **A hint, never truth.** It is used only where its `fingerprint` (SHA-256
/// of the render's bytes) equals the bytes the open reads AND it names one
/// entry per paragraph those bytes split into; anything else, and the open
/// mints as it always did. It is not merge state: with it missing, every
/// device behaves as before. The op log's format is unchanged.
///
/// **Which ids it names.** An entry is an id only where the device's log
/// already holds that paragraph's words as rendered (`make`'s `logged`) and
/// the device knows the line that wrote them (`witness`: its
/// `latestChange`), with what the told rule judges that line by (`priors`:
/// its visible `prior`, `Op.Vouch.Prior`). The open vouches for each id it
/// takes with both (`Op.vouched`), and the fold reads the vouched words as
/// the witness's stand-in, at its place in the log: older words never stand
/// over them, words their renderer never saw are told, and a newer line
/// still wins (`VouchedWords`). A paragraph whose words are
/// still in the pending buffer, that is new since the last burst, or whose
/// witness the device does not know is `nil`, and the open mints a fresh id
/// for it alone: today's matching, for that paragraph only.
///
/// **The order and membership** (`order`, version 3; plan 2a Task 5b): the
/// line whose order stood in the renderer's fold, with its device, and the
/// removal that held off each paragraph the render lacks (by id, line,
/// witness, join and guess; `DerivedState.orderVouch`). The open records it
/// (`Op.vouchedOrder`) and the fold stands in for those lines while they are
/// not handed. Ids and opIds only: no order but the render's own, no words.
///
/// **One per device** (tripwire 17): `<folder>/<docId>.<slug>.json`, written
/// by that device's own autosave only. Every device's file is read. Keyed by
/// doc id, so a rename or move keeps it; a duplicate gets a new doc id and no
/// file. A destroyed piece's companion shares its op logs' fate: both stay on
/// disk (`TrashStore.permanentlyDelete` and `sweep` remove neither), the logs
/// with every word, the companion with its priors; it names ids nothing reuses.
///
/// **Lifecycle** (no in-memory state): written by `Document.runAutosave`
/// after each render lands, replacing the device's last; removed there when a
/// render cannot be read back paragraph for paragraph (`make` is nil). A
/// crash between the `.md` write and this one, another device's render on
/// disk (ping-pong damping), or the file arriving before or after its ops all
/// leave a file whose fingerprint does not match the bytes: ignored. Never
/// read by a merge, a flush or `applyExternalText`.
public struct RenderIds: Codable, Equatable, Sendable {
    /// Bumped only if an entry's meaning changes; a file of another version
    /// is ignored. 2: each named id carries its witness and the witness's
    /// told-rule prior (plan 2a Task 5); a version-1 file, which names none,
    /// is never used. 3: the render's arrangement and membership are vouched
    /// too (`order`, plan 2a Task 5b); a version-2 file is never used.
    public static let currentVersion = 3

    /// The folder every companion lives in, project-relative. Spelled here only.
    public static let folder = ".maugham/render-ids"

    public var version: Int
    /// One entry per paragraph of the render, in order: the paragraph's id,
    /// or nil where the log did not yet hold its words (see the type's doc).
    public var ids: [String?]
    /// One per entry: the opId of the line whose words the render shows for
    /// that id (the device's `latestChange`); nil exactly where `ids` is.
    public var witnesses: [String?]
    /// One per entry: what the told rule judges the witness by
    /// (`Op.Vouch.Prior.judging`); nil for an unnamed entry, a creation, or a
    /// witness the told rule does not judge.
    public var priors: [Op.Vouch.Prior?]
    /// One per entry: whether the witness brought the paragraph back (its
    /// `restored` names it); false for an unnamed entry.
    public var restores: [Bool]
    /// What the render vouches for its order and membership (plan 2a Task
    /// 5b): the line whose order stood in the renderer's fold, and the
    /// removal holding off each paragraph it held off (`Op.VouchedOrder`;
    /// the open writes it as `Op.vouchedOrder`). Nil where the renderer's
    /// log had no step-2 line.
    public var order: Op.VouchedOrder?
    /// SHA-256 of the render's bytes, lowercase hex.
    public var fingerprint: String

    public init(ids: [String?], witnesses: [String?], priors: [Op.Vouch.Prior?]? = nil, restores: [Bool]? = nil,
                order: Op.VouchedOrder? = nil, fingerprint: String, version: Int = RenderIds.currentVersion) {
        self.version = version
        self.order = order
        self.ids = ids
        self.witnesses = witnesses
        self.priors = priors ?? Array(repeating: nil, count: ids.count)
        self.restores = restores ?? Array(repeating: false, count: ids.count)
        self.fingerprint = fingerprint
    }

    /// Each named entry as the vouch an open writes for it (`Op.vouched`),
    /// in order.
    public var vouches: [Op.Vouch] {
        ids.indices.compactMap { i in
            guard let id = ids[i], let witness = witnesses[i] else { return nil }
            return Op.Vouch(paragraphId: id, witness: witness, prior: priors[i], restores: restores[i])
        }
    }

    /// SHA-256 of `bytes`, as 64 lowercase hex digits.
    public static func fingerprint(of bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Writing

    /// **The companion of one render**, or nil when there is nothing safe to
    /// name. `anchored` is the materialized text (`Materializer`), `clean` its
    /// anchor-free render (the bytes written to disk). The ids are read back
    /// from `anchored` by the same parser an open uses, and the render is
    /// accepted only where every paragraph carries its own id and `clean`
    /// splits into the same paragraphs, each the visible text of the anchored
    /// one at its index: so entry `i` names the paragraph an open of `clean`
    /// calls `i`. (A paragraph holding a blank line splits, and one that is
    /// only a task anchor vanishes; either is refused.)
    /// `logged(id)` says the log already holds that paragraph's words, and
    /// `vouch(id)` names the line that wrote them and its told-rule prior (its
    /// `paragraphId` is not read); an entry lacking either is nil, and a
    /// render with no id to name gives nil. `order` is what the renderer
    /// vouches for the render's order and membership
    /// (`DerivedState.orderVouch`, kept by the writer); its removals of a
    /// paragraph the render names (by `root`) are dropped, and an order whose
    /// witness or a removal whose ids are not of their shapes is not carried.
    public static func make(
        anchored: String, clean: String, preservesHeldBlankLines: Bool,
        logged: (String) -> Bool, vouch: (String) -> Op.Vouch?,
        order: Op.VouchedOrder? = nil, root: (String) -> String = { $0 }
    ) -> RenderIds? {
        let read = ParagraphParser.parse(anchored, preservesHeldBlankLines: preservesHeldBlankLines)
        var seen: Set<String> = []
        var ids: [String] = []
        for p in read {
            guard let id = p.id, seen.insert(id).inserted else { return nil }
            ids.append(id)
        }
        let opened = ParagraphParser.parse(clean, preservesHeldBlankLines: preservesHeldBlankLines)
        guard !ids.isEmpty, opened.count == ids.count, opened.allSatisfy({ $0.id == nil }) else { return nil }
        // Equal counts are not correspondence: a lost paragraph and a split
        // one elsewhere keep the count and shift every id between them. Each
        // clean paragraph must be its anchored paragraph's visible text
        // (compared trimmed: the render trims the document's own ends).
        for (cleanParagraph, anchoredParagraph) in zip(opened, read)
        where cleanParagraph.text.trimmingCharacters(in: .whitespacesAndNewlines)
            != Deriver.visibleText(anchoredParagraph.text) {
            return nil
        }
        var entries: [String?] = []
        var witnesses: [String?] = []
        var priors: [Op.Vouch.Prior?] = []
        var restores: [Bool] = []
        for id in ids {
            let v = logged(id) ? vouch(id).flatMap { ULID.isWellFormed($0.witness) ? $0 : nil } : nil
            entries.append(v == nil ? nil : id)
            witnesses.append(v?.witness)
            priors.append(v?.prior)
            restores.append(v?.isRestoring ?? false)
        }
        guard entries.contains(where: { $0 != nil }) else { return nil }
        let rendered = Set(ids.map(root))
        let carried = order.flatMap { order -> Op.VouchedOrder? in
            let removed = (order.removed ?? []).filter { !rendered.contains(root($0.paragraphId)) }
            let vouched = Op.VouchedOrder(witness: order.witness, device: order.device, removed: removed)
            return Self.isWellFormed(vouched, named: Set(entries.compactMap { $0 })) ? vouched : nil
        }
        return RenderIds(ids: entries, witnesses: witnesses, priors: priors, restores: restores,
                         order: carried, fingerprint: fingerprint(of: Data(clean.utf8)))
    }

    /// An order vouch a companion may carry: its witness and every removal's
    /// line and witness of an opId's shape, its device named, each removed
    /// id and survivor of an id's shape, no paragraph removed twice, and none
    /// of them named on the page.
    static func isWellFormed(_ order: Op.VouchedOrder, named: Set<String>) -> Bool {
        guard ULID.isWellFormed(order.witness), !order.device.isEmpty else { return false }
        var removed: Set<String> = []
        for r in order.removed ?? [] {
            guard ParagraphID.isWellFormed(r.paragraphId), !named.contains(r.paragraphId),
                  removed.insert(r.paragraphId).inserted,
                  ULID.isWellFormed(r.line), ULID.isWellFormed(r.witness),
                  r.into.map(ParagraphID.isWellFormed) ?? true else { return false }
        }
        return true
    }

    /// Where `device`'s companion for `docId` lives. The doc id comes from
    /// the synced manifest, so it must name a file (`requireDocId`), and the
    /// folder is checked on disk (`resolveFile`, tripwire 58); the slug is
    /// in the name only (tripwire 24).
    public static func fileURL(projectRoot: URL, docId: String, device: DeviceSlug) throws -> URL {
        let fileId = try SafeRelativePath.requireDocId(docId)
        return try SafeRelativePath.resolveFile(
            named: "\(fileId).\(device.raw).json", in: folder, under: projectRoot)
    }

    /// **The one writer of a companion**: `device`'s file for `docId`,
    /// replaced atomically, and left alone when it already holds these exact
    /// bytes (each write is an iCloud upload). Called by the clean render's
    /// writer only (`Document.runAutosave`; `TripwireGrepTests` counts the callers).
    public static func write(_ companion: RenderIds, projectRoot: URL, docId: String, device: DeviceSlug) throws {
        let url = try fileURL(projectRoot: projectRoot, docId: docId, device: device)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(companion)
        if (try? Data(contentsOf: url)) == bytes { return } // adr-0018-ok: this device's own companion JSON, compared to skip an identical write
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: .atomic)
    }

    /// Removes `device`'s companion for `docId`, if there is one: its last
    /// render could not be named, and an older file must not outlive it.
    public static func remove(projectRoot: URL, docId: String, device: DeviceSlug) throws {
        let url = try fileURL(projectRoot: projectRoot, docId: docId, device: device)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    // MARK: Reading

    /// Whether this companion may name the paragraphs of `fileBytes`, split
    /// into `paragraphCount` paragraphs: this version, the bytes' own
    /// fingerprint, one entry per paragraph, at least one id, every id of an
    /// id's shape and none twice, a witness of an opId's shape
    /// (`ULID.isWellFormed`) exactly where an id is named, and a prior or a
    /// restore only where one is. All or nothing: a companion failing any of these is not used
    /// at all.
    public func names(fileBytes: Data, paragraphCount: Int) -> Bool {
        guard version == Self.currentVersion, paragraphCount > 0, ids.count == paragraphCount,
              witnesses.count == paragraphCount, priors.count == paragraphCount,
              restores.count == paragraphCount,
              fingerprint == Self.fingerprint(of: fileBytes) else { return false }
        for (id, witness) in zip(ids, witnesses)
        where (id == nil) != (witness == nil) || witness.map({ !ULID.isWellFormed($0) }) ?? false {
            return false
        }
        for i in ids.indices where ids[i] == nil && (priors[i] != nil || restores[i]) { return false }
        let named = ids.compactMap { $0 }
        return !named.isEmpty && named.allSatisfy(ParagraphID.isWellFormed)
            && Set(named).count == named.count
            && (order.map { Self.isWellFormed($0, named: Set(named)) } ?? true)
    }

    /// **The companion for these bytes**, from every device's file for
    /// `docId` that `names(fileBytes:paragraphCount:)`, or nil.
    ///
    /// Several devices' files can match the same bytes. Where they name a
    /// paragraph alike (or only one names it), that id is used; where two
    /// name it differently — their logs differed when they rendered, so
    /// which is the paragraph's own cannot be told here — the entry is nil
    /// and that paragraph is minted fresh. No device's file wins over
    /// another's, so the answer does not depend on the order files arrived
    /// in. Where they name it alike under different witnesses (each device's
    /// log held those words, written by different lines), the newest witness
    /// by opId is kept: the vouch then reads the words at the latest place
    /// they were written, so a line between the two witnesses (words since
    /// typed back) cannot stand over them. The result is checked again as a
    /// whole (an id named at two places after the combining is refused: nil).
    ///
    /// **Why entry by entry** (Task 9 review M4; kept by ruling): each named
    /// id is one its device's log held with exactly those words, so any
    /// device's name for a paragraph is a safe name, and taking the union
    /// joins more paragraphs than requiring every file to agree. The stale
    /// case: device C's last render equals today's bytes and names X at `i`,
    /// while D, whose render is the newest, has nil there (D deleted X and
    /// retyped the same words as a pending paragraph). The result names X,
    /// and ends as words matching would: the copy pairs with the standing X,
    /// and typing on it resurrects X (RULING-68), with or without this file.
    /// Uniqueness is checked by id, not by root: two ids a later log aliases
    /// onto one root would need an earlier mis-paired twin, never built.
    ///
    /// The folder is listed by name, never by the hidden flag (`DotfileScan`):
    /// a daemon flags `.maugham/` files hidden. Read synchronously on the
    /// main actor at Edit Anyway's load, like the `.md` read just before it
    /// (a dataless iCloud file blocks until it downloads; M7).
    public static func matching(
        fileBytes: Data, paragraphCount: Int, projectRoot: URL, docId: String
    ) -> RenderIds? {
        guard let fileId = try? SafeRelativePath.requireDocId(docId),
              let dir = try? SafeRelativePath.resolve(folder, under: projectRoot),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        else { return nil }
        let candidates = names.filter { $0.hasPrefix("\(fileId).") && $0.hasSuffix(".json") }.sorted()
        var lists: [RenderIds] = []
        for name in candidates {
            guard let url = try? SafeRelativePath.resolveFile(named: name, in: folder, under: projectRoot),
                  let data = try? Data(contentsOf: url), // adr-0018-ok: a render-ids companion's JSON (ids, witnesses, the witnesses' told-rule priors and restores, and a fingerprint); a prior is a comparand the fold judges by, never text put on the page
                  let companion = try? JSONDecoder().decode(RenderIds.self, from: data),
                  companion.names(fileBytes: fileBytes, paragraphCount: paragraphCount)
            else { continue }
            lists.append(companion)
        }
        guard let first = lists.first else { return nil }
        var combined = first.ids
        var witnesses = first.witnesses
        var priors = first.priors
        var restores = first.restores
        var disputed: Set<Int> = []
        for list in lists.dropFirst() {
            for i in combined.indices where !disputed.contains(i) {
                switch (combined[i], list.ids[i]) {
                case (nil, let other?):
                    combined[i] = other
                    witnesses[i] = list.witnesses[i]
                    priors[i] = list.priors[i]
                    restores[i] = list.restores[i]
                case (let mine?, let other?) where mine != other:
                    combined[i] = nil
                    witnesses[i] = nil
                    priors[i] = nil
                    restores[i] = false
                    disputed.insert(i)
                case (_?, _?):
                    if let theirs = list.witnesses[i], theirs > (witnesses[i] ?? "") {
                        witnesses[i] = theirs
                        priors[i] = list.priors[i]
                        restores[i] = list.restores[i]
                    }
                default: break
                }
            }
        }
        // The order: the newest witness by opId (its line decided the order
        // last; an older one is in the whole log before it). The removals:
        // every file's, the newest line per paragraph, less any paragraph an
        // entry names (two devices disagree about it: it is not held off).
        var order: Op.VouchedOrder?
        var removal: [String: Op.VouchedRemoval] = [:]
        for list in lists {
            guard let o = list.order else { continue }
            if order.map({ o.witness > $0.witness }) ?? true { order = Op.VouchedOrder(witness: o.witness, device: o.device) }
            for r in o.removed ?? [] where removal[r.paragraphId].map({ r.line > $0.line }) ?? true {
                removal[r.paragraphId] = r
            }
        }
        let named = Set(combined.compactMap { $0 })
        order = order.map { o in
            Op.VouchedOrder(witness: o.witness, device: o.device,
                            removed: removal.values.filter { !named.contains($0.paragraphId) }
                                .sorted { $0.paragraphId < $1.paragraphId })
        }
        let result = RenderIds(ids: combined, witnesses: witnesses, priors: priors, restores: restores,
                               order: order, fingerprint: fingerprint(of: fileBytes))
        return result.names(fileBytes: fileBytes, paragraphCount: paragraphCount) ? result : nil
    }
}
