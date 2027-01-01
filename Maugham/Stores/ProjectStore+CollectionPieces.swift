import Foundation
import MaughamCore

// MARK: - Collection Pieces

/// One move `promotePieceToProject` made into its staging tree, recorded as it
/// happened so the failure path can move it **back**.
///
/// A record rather than a re-derivation, and that is the whole design. Working
/// out on the failure path what *should* have been staged means writing the
/// staging rules a second time, in a place no successful promotion ever
/// exercises — and the two copies drift. The drifting one hands the writer's
/// research to `removeItem`.
private struct PromotionStagedMove {
    /// Where it was in the Collection, and where it goes back to.
    let original: URL
    /// Where it is now, inside the staging tree.
    let staged: URL
}

/// **What a piece's promotion answers** (report plan 6c Task 5): the new
/// project's URL, and what of the book's figures did not carry whole —
/// `figureProblems` as data, `figureNotice` as the one sentence the window
/// shows (nil when there is nothing to say).
public struct PiecePromotion: Sendable {
    public let url: URL
    public let figureProblems: [FigureCarryProblem]
    public let figureNotice: String?

    /// One line per figure and problem, in the order the problems came,
    /// each naming the figure by `figureNames` (its id when the name is not
    /// known) and a Research source by `researchTitles`. Several cells
    /// reading the same source say it once.
    static func notice(
        for problems: [FigureCarryProblem], figureNames: [String: String],
        researchTitles: [String: String]
    ) -> String? {
        var seen = Set<String>()
        var lines: [String] = []
        for problem in problems {
            let key = "\(problem.figureId)|\(problem.read.rawValue)|\(problem.source)"
            guard seen.insert(key).inserted else { continue }
            let figure = figureNames[problem.figureId] ?? problem.figureId
            let source = researchTitles[problem.source] ?? figureNames[problem.source] ?? problem.source
            switch problem.read {
            case .formula:
                lines.append("\(figure) reads \(source), which stays in the Collection, so it shows #REF! here.")
            case .pin:
                lines.append("\(figure) keeps the value it pinned from \(source), which stays in the Collection.")
            case .parkedCopy:
                lines.append("\(figure) is in Research, but its working copy \(source) stays in the Collection.")
            case .unknownKind:
                lines.append("\(figure) was made by a newer Maugham, so it stays in the Collection.")
            case .pictureMissing:
                lines.append("\(figure)\u{2019}s picture \(source) isn\u{2019}t in the figures folder, so it didn\u{2019}t come along.")
            case .pictureChanged:
                lines.append("\(figure)\u{2019}s picture \(source) isn\u{2019}t the one its history names; it was copied as it is.")
            case .notRemoved:
                lines.append("\(figure) came along, but it couldn\u{2019}t be taken out of the Collection (\(source)).")
            case .collectionFormula:
                lines.append("\(figure) in the Collection reads \(source), which goes with the piece, so it will show #REF! there.")
            case .collectionPin:
                lines.append("\(figure) in the Collection keeps the value it pinned from \(source), which goes with the piece.")
            case .readInTheCollection:
                lines.append("\(figure) came along and stays in the Collection too, because \(source) there reads it.")
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// **A promotion refused because another is running** (fix round 1, M1).
public struct PromotionAlreadyRunning: LocalizedError, Equatable {
    public let title: String?
    public var errorDescription: String? {
        let which = title.map { "\u{201C}\($0)\u{201D} is" } ?? "Another piece is"
        return "\(which) being promoted right now \u{2014} try again when it has finished."
    }
}

/// **A promotion that failed once something had moved** (shell p4 Task 11):
/// the cause, and where the writer's files are now — the one sentence the
/// window's alert shows. A refusal before anything moves (a parked figure,
/// a piece that is not loose) throws its own error instead: nothing moved,
/// and that error already says why.
public struct PiecePromotionFailed: LocalizedError {
    /// Where the files are, as the rollback found them.
    public enum Where: Equatable, Sendable {
        /// Every staged file went back: the Collection is as it was.
        case putBack
        /// Some could not go back; they are in this folder beside the
        /// destination, kept for recovery by hand.
        case keptIn(URL)
        /// The new project was already in place: it is whole at the
        /// destination, and the Collection still lists the piece as its own.
        case atTheDestination(URL)
        /// The staging tree was consumed and nothing is at the destination.
        case atNeitherPath(URL)
    }

    public let title: String
    public let cause: Error
    public let filesAre: Where
    /// The piece's own figures already sent to the Collection's Trash when
    /// the failure came (step 7b ran; step 8 failed), by name — restorable
    /// there, and whole in the new project (fix round 1, M5).
    public var figuresInTrash: [String] = []

    public var errorDescription: String? {
        let why = cause.localizedDescription
        switch filesAre {
        case .putBack:
            return "\u{201C}\(title)\u{201D} couldn\u{2019}t be promoted: \(why) Everything was put back where it was."
        case .keptIn(let folder):
            return "\u{201C}\(title)\u{201D} couldn\u{2019}t be promoted: \(why) Some of its files couldn\u{2019}t be put back; they are in a hidden folder beside the Collection, \(folder.path). Reveal in Finder shows it."
        case .atTheDestination(let url):
            let figures = figuresInTrash.isEmpty ? "" :
                " Its figures \(figuresInTrash.joined(separator: ", ")) are in the Collection\u{2019}s Trash, and in the new project."
            return "\u{201C}\(title)\u{201D} is now a project at \(url.path), but the Collection couldn\u{2019}t be changed to point at it: \(why) The Collection still lists it as its own piece.\(figures)"
        case .atNeitherPath(let url):
            return "\u{201C}\(title)\u{201D} couldn\u{2019}t be promoted: \(why) Its files are at neither the Collection nor \(url.path); see the log."
        }
    }
}

extension ProjectStore {

    /// Add a loose piece to a Collection. Creates `pieces/<NN>-<slug>/`
    /// containing `<slug>.<format.fileExtension>` (the main doc) plus an empty
    /// `research/` subfolder. Returns the manifest StructureItem for the new piece.
    /// `bytes`, `linkedResearchIds`, `id` and `landing` as `addStructureItem`'s.
    public func addLoosePiece(
        title: String, format: DocumentFormat,
        holding bytes: Data = Data(), linkedResearchIds: [String]? = nil, id: String? = nil, landing: UUID? = nil
    ) async throws -> StructureItem {
        guard manifest.type.holdsPieces else {
            throw ProjectStoreError.fileSystemError(
                "addLoosePiece only valid for Collection projects")
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseTitle = trimmed.isEmpty ? "Untitled Piece" : trimmed
        let baseSlug = Slugifier.slug(from: baseTitle)

        // Slug dedup against existing piece doc basenames
        let existingSlugs: Set<String> = Set(manifest.structure.compactMap { piece -> String? in
            guard let path = piece.path else { return nil }
            // path for a loose piece is "pieces/<NN>-<slug>/<docSlug>.<ext>";
            // the doc slug is the basename with every ".<fileExtension>" of
            // each `DocumentFormat` removed, anywhere in it, in `allCases`
            // order (pinned by `AddLoosePieceTests.test_slugDedup_*`).
            let basename = (path as NSString).lastPathComponent
            return DocumentFormat.allCases.reduce(basename) { slug, format in
                slug.replacingOccurrences(of: ".\(format.fileExtension)", with: "")
            }
        })
        let slug = Self.dedupedName(baseSlug) { existingSlugs.contains($0) }
        // The title is the writer's, and is numbered only where it is taken
        // itself, as links find it: by case-blind title (RULING-10, -16).
        let takenTitles = Set(manifest.structure.map { $0.title.lowercased() })
        var resolvedTitle = baseTitle
        var counter = 2
        while takenTitles.contains(resolvedTitle.lowercased()) {
            resolvedTitle = "\(baseTitle) \(counter)"
            counter += 1
        }

        // Folder NN prefix — next-available among existing piece folder names.
        let nn = String(format: "%02d", nextPieceNumber())
        let folderName = "\(nn)-\(slug)"
        let docName = "\(slug).\(format.fileExtension)"

        let piecesURL = url.appendingPathComponent("pieces")
        let folderURL = piecesURL.appendingPathComponent(folderName)
        let researchURL = folderURL.appendingPathComponent("research")
        let docURL = folderURL.appendingPathComponent(docName)

        let isVacant = !Self.isAnythingAt(folderURL)
        do {
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: researchURL, withIntermediateDirectories: true)
            try bytes.write(to: docURL, options: .withoutOverwriting)  // a link already there (even a dangling one) refuses rather than being followed
        } catch {
            // A full disk can leave the first part of a file no row will name.
            if isVacant { try? FileManager.default.removeItem(at: folderURL) } // raw-delete: the folder this call made a moment ago, never listed
            throw error
        }

        let relativePath = "pieces/\(folderName)/\(docName)"
        let item = StructureItem(
            id: id ?? Self.newId(prefix: "doc"),
            title: resolvedTitle,
            type: .document,
            path: relativePath,
            pieceKind: .loose,
            linkedResearchIds: linkedResearchIds,
            startedBy: Self.thisMacAsAStarter)

        if let landing { documentStore?.withdrawForLanding(path: relativePath, by: landing) }
        manifest.structure.append(item)
        manifest.modified = Date()
        try await saveManifest()
        return item
    }

    private func nextPieceNumber() -> Int {
        let prefixes: [Int] = manifest.structure.compactMap { piece -> Int? in
            guard let path = piece.path else { return nil }
            // Path for a piece: "pieces/<NN>-<slug>/<file>"; folder is the parent
            // dir of the doc. Pull "<NN>" off the folder name.
            let folderName = ((path as NSString).deletingLastPathComponent
                as NSString).lastPathComponent
            let parts = folderName.components(separatedBy: "-")
            guard let first = parts.first, let n = Int(first) else { return nil }
            return n
        }
        return (prefixes.max() ?? 0) + 1
    }

    /// Link an existing standalone Maugham project as a reference piece in
    /// this Collection. Reads target's project.maugham.json for the title
    /// seed, generates a security-scoped bookmark, writes .maugham-link.json
    /// inside pieces/<NN>-<slug>/.
    public func addProjectReference(targetURL: URL) async throws -> StructureItem {
        guard manifest.type.holdsPieces else {
            throw ProjectStoreError.fileSystemError(
                "addProjectReference only valid for Collection projects")
        }
        // Validate target is a Maugham project (has project.maugham.json)
        let targetManifestURL = targetURL.appendingPathComponent(ProjectManifest.fileName)
        guard FileManager.default.fileExists(atPath: targetManifestURL.path) else {
            throw ProjectStoreError.fileSystemError(
                "Selected folder is not a Maugham project: \(targetURL.path)")
        }
        let data = try Data(contentsOf: targetManifestURL)  // adr-0018-ok: piece project manifest JSON read, not manuscript
        // Respect the schemaVersion gate (ADR 0015): don't add a reference to a
        // project written by a newer Maugham this build can't fully read.
        let targetManifest: ProjectManifest
        do {
            targetManifest = try ProjectManifest.decodeGuardingSchema(data)
        } catch let e as ProjectManifest.SchemaTooNewError {
            throw ProjectStoreError.manifestSchemaTooNew(
                found: e.found, supported: e.supported)
        }
        let title = targetManifest.title

        // Slug from title; dedup against existing pieces by folder slug.
        let baseSlug = Slugifier.slug(from: title)
        let existingSlugs: Set<String> = Set(manifest.structure.compactMap { piece -> String? in
            guard let path = piece.path else { return nil }
            let folderName = ((path as NSString).deletingLastPathComponent
                as NSString).lastPathComponent
            // Folder name shape: "<NN>-<slug>". Pull off the leading "<NN>-".
            let parts = folderName.components(separatedBy: "-")
            guard parts.count >= 2 else { return folderName }
            return parts.dropFirst().joined(separator: "-")
        })
        let slug = Self.dedupedName(baseSlug) { existingSlugs.contains($0) }

        let nn = String(format: "%02d", nextPieceNumber())
        let folderName = "\(nn)-\(slug)"
        let folderURL = url.appendingPathComponent("pieces/\(folderName)")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        // Create security-scoped bookmark
        let bookmarkData = try targetURL.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil)
        let bookmarkBase64 = bookmarkData.base64EncodedString()

        let linkFile = CollectionLinkFile(
            version: 1,
            title: title,
            path: targetURL.path,
            bookmark: bookmarkBase64,
            linkedAt: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let linkData = try encoder.encode(linkFile)
        let linkURL = folderURL.appendingPathComponent(".maugham-link.json")
        try linkData.write(to: linkURL, options: .atomic)

        let relativePath = "pieces/\(folderName)/.maugham-link.json"
        let item = StructureItem(
            id: Self.newId(prefix: "doc"),
            title: title,
            type: .document,
            path: relativePath,
            pieceKind: .reference,
            linkedProjectPath: targetURL.path,
            linkedProjectBookmark: bookmarkData,
            startedBy: Self.thisMacAsAStarter)

        manifest.structure.append(item)
        manifest.modified = Date()
        try await saveManifest()
        return item
    }

    /// Promote a loose Collection piece into a standalone Maugham project.
    /// Moves the piece's main doc, its research/ subfolder and its intent
    /// statement to a fresh project at `destination`. Converts the Collection's manifest entry into a
    /// reference. Returns the new project's URL, and what of the book's
    /// figures did not carry whole (`PiecePromotion`).
    ///
    /// **The figures** (report plan 6c, rulings Q-4 to Q-6): the piece's own
    /// figures and every figure its text or their formulas name are
    /// re-created in the new project with their ids (`figureCarryPlan`,
    /// `writeCarriedFigureStreams`); the piece's own then leave the
    /// Collection through `removeFigure` (a restorable Trash entry), and the
    /// others stay where they are.
    public func promotePieceToProject(
        pieceId: String, destination: URL
    ) async throws -> PiecePromotion {
        try await promotePieceToProject(
            pieceId: pieceId, destination: destination, afterStaging: nil)
    }

    /// The promotion, with a seam at the one moment a test needs: every staging
    /// move done, nothing else yet.
    ///
    /// **The seam cannot throw**, and that restraint is the point. A hook that
    /// threw would let a test assert a rollback against an error the code below
    /// can never produce; this one can only *arrange the world* so that a real
    /// step fails — occupy the manifest's path and `writePromotedManifest`'s own
    /// `.write` throws; occupy the piece's old research folder and the
    /// compensating move-back throws. The error under test is always production
    /// code's.
    ///
    /// It exists because nothing else reaches the failure path. Measured before
    /// writing it: the parent directory is created *before* the staging tree, so
    /// a read-only parent fails ahead of any move; `replaceItemAt` happily
    /// replaces a regular file at the destination with the staged directory; and
    /// the remaining steps take no input a caller can spoil. An untested
    /// rollback is exactly how the defect this closes survived to be found by
    /// reading rather than by a red test.
    ///
    /// `internal`, and the public entry point above passes `nil` — the same body
    /// runs in Release, so the tested path is the shipped path.
    func promotePieceToProject(
        pieceId: String, destination: URL, afterStaging: (() -> Void)?
    ) async throws -> PiecePromotion {
        guard manifest.type.holdsPieces else {
            throw ProjectStoreError.fileSystemError(
                "promotePieceToProject only valid for Collection projects")
        }
        guard let pieceIdx = manifest.structure.firstIndex(where: { $0.id == pieceId }),
              manifest.structure[pieceIdx].pieceKind == .loose,
              let piecePath = manifest.structure[pieceIdx].path else {
            throw ProjectStoreError.fileSystemError(
                "Piece not found or not a loose piece: \(pieceId)")
        }
        try documentStore?.refuseWhileLanding([piecePath])
        // **One promotion at a time** (fix round 1, M1). The save panel is
        // not modal and nothing else serialises the verb, so a second
        // promotion — of this piece or another — could start while one is
        // staging: of the same piece it found the file moved, rolled back
        // nothing and (before holds carried a token) gave back the first
        // one's hold; of another it would read the manifest, the figures
        // and the Trash mid-change. Taken before the first suspension.
        if let running = promotionInFlight {
            throw PromotionAlreadyRunning(title: TreeWalk.find(id: running, in: manifest.structure)?.title)
        }
        promotionInFlight = pieceId
        defer { promotionInFlight = nil }
        let piece = manifest.structure[pieceIdx]
        let pieceFolderRel = (piecePath as NSString).deletingLastPathComponent
        let pieceFolderURL = try resolvedProjectPathToChange(pieceFolderRel)
        let mainDocName = (piecePath as NSString).lastPathComponent
        let newType = ProjectType.forPromotedPiece(
            format: DocumentFormat.ofManuscript(path: mainDocName))
        // **The piece's intent travels with it** (M1A Task 8). Before M1A this
        // was a research note under `pieces/<n>-<slug>/research/`, which the
        // prefix rewrite below carried for free; a statement lives at
        // `intent/<slug>.md` at the Collection's ROOT, which no research prefix
        // matches — so leaving it behind would strand the writer's intent in a
        // project whose piece has just become a reference. Read before anything
        // moves, because `manifest.statements` is pruned on the way out.
        let carriedIntent = statement(kind: .intent, scope: .document(pieceId))
        let researchPrefix = "\(pieceFolderRel)/research/"
        // The new document's id, minted now: the carried figures that were
        // the piece's own name it as their piece.
        let newDocId = Self.newId(prefix: "doc")

        // 0. What the figures carry, read while the window still holds the
        // piece's text and the figures' open hosts — `figureCarryPlan` reads
        // both, and the close below drops them. It throws before anything
        // moves when the piece's own figure cannot be re-created here.
        // Every item the piece's Research carries, groups' children too
        // (final review I3), at its path in the new book.
        let carriedResearch = Self.promotedResearch(manifest.research, researchPrefix: researchPrefix)
        let carriedResearchPaths = Dictionary(
            TreeWalk.collect(in: carriedResearch) { _ in true }.map { ($0.id, $0.path) },
            uniquingKeysWith: { first, _ in first })
        let carriedResearchIds = Set(carriedResearchPaths.keys)
        let figurePlan = try await figureCarryPlan(
            forPiece: pieceId, carriedResearch: carriedResearchIds)
        let carriedFigures = Self.repointedForPromotion(figurePlan, newDocId: newDocId)
        let figureNames = Dictionary(
            (manifest.figures ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        // Read now: step 8 takes the carried items out of this manifest.
        let figureResearchTitles = researchTitles(of: figurePlan.problems)
        var figureProblems = figurePlan.problems

        // 1. The piece's own `Document` — flushed, closed, unregistered — and
        // nothing else (shell p4 Task 11, call 6). This used to `close()` the
        // window's whole store, which drained every other piece's open
        // `Document` and removed the presenter, and nothing reopened it on
        // either path: the Collection window went on over a dead store. Its
        // path is held until the promotion is over, success or failure, so a
        // load of it (the centre's editor, closed under here) waits and then
        // binds the piece the rollback put back, or finds a reference. The
        // moved figures' open hosts close too, now their state has been read
        // for the carry; every other figure, and the presenter, stay.
        let docStore = documentStore
        var hold: PromotionHold?
        if let docStore {
            hold = await docStore.withdrawForPromotion(path: piecePath)
            for record in figurePlan.moved { await docStore.closeFigure(figureId: record.id) }
        }
        defer { if let hold { docStore?.returnFromPromotion(hold) } }
        // The Intent pane can be showing this piece's intent in the right column
        // while the promotion runs, and a statement is deliberately in no
        // `DocumentStore` registry (spec §8), so the close above cannot reach it.
        // Withdrawn from the registry first, so no window exists in which it
        // offers a `Document` on its way to being a husk — `StatementEditorHost`'s
        // own ordering. The close is also what RENDERS the `.md` the new project
        // bootstraps from, so it must happen before the file is staged.
        //
        // **Both halves of the seam, not just the registry.** `lockStatementOpen`
        // exists for exactly this read: `Document.load` is `async` and constructs
        // a fresh instance per call, so a pane that is midway through opening
        // this statement answers the registry with nil and then registers a live
        // `Document` on a path we are about to move. Inside the gate that case is
        // closed — the pane finishes, registers and releases, and the re-asked
        // registry hands us its `Document` to close. `ProjectStore+Statements.swift`
        // says "the same rule binds the next one"; this is the next one.
        //
        // What the gate does NOT close is the reverse ordering: a pane whose load
        // begins after we release re-materialises from the op log left behind and
        // recreates the file at the old path. That is the piece's own manuscript's
        // window too, and it costs a stray file rather than the writer's words.
        //
        // **Held to the end of the promotion, success or failure** (shell p3
        // final wave, I3). The host whose `Document` this closes sees it
        // withdrawn (`StatementEditorHost.wasWithdrawn`), puts its placeholder
        // up and loads again — and that load queues here until the promotion
        // is over: after a failure it binds the statement the rollback put
        // back, after a success it finds the statement gone from the manifest.
        // Released any earlier, the host re-bound the file the next step moves.
        if let carriedIntent {
            await lockStatementOpen(carriedIntent.id)
        }
        defer { if let carriedIntent { unlockStatementOpen(carriedIntent.id) } }
        if let carriedIntent, let live = openStatementDocument(id: carriedIntent.id) {
            forgetStatementDocument(id: carriedIntent.id)
            await live.close()
        }

        // 2. Stage the new project under a sibling .maugham-staging-* folder.
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true)
        let stagingURL = parent.appendingPathComponent(
            ".maugham-staging-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: true)

        let now = Date()
        // For the piece's `.maugham-link.json` only; the promoted project's
        // manifest goes through `ProjectManifest.encodeForDisk`, the one door.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // Declared outside the `do` so the failure path can read it. Appended to
        // as each move lands, never before — a move that threw is not a move to
        // undo.
        var stagedMoves: [PromotionStagedMove] = []
        // The piece's own figures 7b has sent to the Collection's Trash, by
        // name — for the failure path's log, should step 8 fail after them.
        var trashedFigures: [String] = []
        #if DEBUG
        // Per-promotion, not cumulative: left to accumulate, a store that had
        // stranded something earlier would make every later promotion look like
        // it stranded something too.
        _debugPromotionStrandedMoveBacks = []
        #endif

        // **The carried Research is in flight from here until the manifest
        // names where it went** (#142 T2's span, which this verb never
        // entered): the store stays live now, so a note's editor can still be
        // saving while its file is staged away — the note door stops a
        // timer's save (its text stays pending) instead of writing the note
        // afresh at its old path, where it would block the rollback's
        // move-back. After a failure the span's end lets the pending text
        // land on the note put back; after a success the note is gone from
        // this Collection and the door says so.
        return try await withResearchItemsInFlight(Array(carriedResearchIds)) {
            do {
                // 2b. Create the new project's empty subfolders.
                try stagePromotedSubfolders(staging: stagingURL)

                // 3. Move main doc into staging/manuscript/
                stagedMoves.append(try stagePromotedMainDocument(
                    staging: stagingURL,
                    from: pieceFolderURL,
                    docName: mainDocName))

                // 4. Move piece's research/ subfolder into staging/research/ (if non-empty)
                if let researchMove = try stagePromotedResearch(
                    staging: stagingURL, from: pieceFolderURL) {
                    stagedMoves.append(researchMove)
                }

                // 4b. Move the piece's intent statement, if it has one.
                let stagedIntent = try stagePromotedIntent(
                    staging: stagingURL, statement: carriedIntent)
                if let stagedIntent { stagedMoves.append(stagedIntent.move) }

                // 4c. The carried Research items' table sidecars, under the same
                // ids — a parked figure's working copy finds its figure by one.
                try stagePromotedResearchTableSidecars(
                    staging: stagingURL, itemIds: carriedResearchIds, recordingInto: &stagedMoves)

                // 4c-2. Their versions folders, whole, beside the sidecars.
                try stagePromotedResearchVersions(
                    staging: stagingURL, itemIds: carriedResearchIds, recordingInto: &stagedMoves)

                // 4c-3. Their note records (who wrote a note's text), as the sidecars.
                try stagePromotedResearchNoteRecords(
                    staging: stagingURL, itemIds: carriedResearchIds, recordingInto: &stagedMoves)

                // 4d. The carried figures, re-created as this Mac's author in the
                // staged root, and their pictures copied. Written into the staging
                // tree only, so the rollback's removal of it takes them back.
                figureProblems += try await writeCarriedFigureStreams(
                    carriedFigures, states: figurePlan.states, parks: figurePlan.parks,
                    researchPaths: carriedResearchPaths.compactMapValues { $0 }, into: stagingURL)

                afterStaging?()

                // 5. Build + write new project manifest
                try writePromotedManifest(
                    staging: stagingURL,
                    piece: piece,
                    newDocId: newDocId,
                    newType: newType,
                    docName: mainDocName,
                    carriedResearch: carriedResearch,
                    carriedIntent: stagedIntent?.statement,
                    carriedFigures: carriedFigures,
                    now: now)

                // 6. Validate by loading
                try await validatePromotedProject(staging: stagingURL)

                // 7. Atomic replace to final destination
                try atomicReplacePromotedProject(staging: stagingURL, destination: destination)

                // 7b. The piece's own figures leave the Collection, each through
                // the removal route (a restorable Trash entry); the copied ones
                // stay. The promotion has happened by now, so a figure that will
                // not go is listed rather than thrown — a throw here would roll
                // back nothing and report a promotion that is already on disk as
                // a failure.
                figureProblems += await removePromotedFigures(figurePlan.moved)
                trashedFigures = figurePlan.moved.filter { record in
                    manifest.figures?.contains(where: { $0.id == record.id }) != true
                }.map(\.name)

                // 8. Convert Collection piece to a reference + prune carried research.
                try await convertPromotedPieceToReference(
                    pieceIdx: pieceIdx,
                    piece: piece,
                    pieceFolderURL: pieceFolderURL,
                    pieceFolderRel: pieceFolderRel,
                    researchPrefix: researchPrefix,
                    carriedIntent: stagedIntent?.statement,
                    destination: destination,
                    now: now,
                    encoder: encoder)

                return PiecePromotion(
                    url: destination, figureProblems: figureProblems,
                    figureNotice: PiecePromotion.notice(
                        for: figureProblems, figureNames: figureNames,
                        researchTitles: figureResearchTitles))
            } catch {
                let filesAre = rollbackPromotionStaging(stagedMoves, staging: stagingURL,
                                                        destination: destination, cause: error)
                if !trashedFigures.isEmpty {
                    // Step 8 failed after 7b: the piece is still loose, and these
                    // figures, now in the promoted project, are in the
                    // Collection's Trash, restorable from there.
                    projectStoreLog.error(
                        "Promotion failed after the piece's figures left the Collection; these are in its Trash and in \(destination.path, privacy: .public): \(trashedFigures.joined(separator: ", "), privacy: .public)")
                }
                // What the writer is told: the cause, and where the files are.
                throw PiecePromotionFailed(title: piece.title, cause: error, filesAre: filesAre,
                                       figuresInTrash: trashedFigures)
            }
        }
    }

    /// Put back everything the promotion moved into `staging`, then remove the
    /// tree — and if anything could **not** go back, leave the tree standing.
    ///
    /// **Non-throwing on purpose.** The writer must be told why the promotion
    /// failed, not why its cleanup did, so `cause` is what the caller re-throws
    /// and this reports only through the log.
    ///
    /// But *not* silent, and never `try?` over a move-back. A directory the
    /// writer can recover by hand beats a correct-looking error and no files, so
    /// a failed compensation logs loudly and keeps the staging tree — the only
    /// remaining copy of what could not be returned.
    ///
    /// **Why this is worth the machinery at all:** the blast radius is uneven.
    /// The main document and the intent statement each leave their op log behind
    /// in the Collection — `.maugham/ops/` is not staged — and `Document.load`
    /// reads a missing file as empty stored bytes with the log intact, so both
    /// re-materialise on next open. The `research/` folder has **no op log at
    /// all**; research notes are plain-edited by design. Deleting it took the
    /// writer's notes, images and assets with nothing behind them.
    private func rollbackPromotionStaging(
        _ moves: [PromotionStagedMove], staging: URL, destination: URL, cause: Error
    ) -> PiecePromotionFailed.Where {
        let fm = FileManager.default

        // The tree is gone only when step 7 already consumed it — in which case
        // "putting them back" from paths that no longer exist would be inventing
        // a second promotion out of a failure in step 8. The Collection's
        // manifest is stale, which is a wrong label on the right files.
        //
        // **The sentence CHECKS rather than claiming** (whole-branch review).
        // Its whole job is telling a writer where their files went, and it said
        // "the files are there" unconditionally — true on the ordinary
        // `moveItem` path and unverified on the `replaceItemAt` one, which can
        // consume the staging tree and still not leave a whole project at the
        // destination. So it says what was observed, and says it loudly when
        // what was observed is that nothing is at either path.
        guard fm.fileExists(atPath: staging.path) else {
            if fm.fileExists(atPath: destination.path) {
                projectStoreLog.error(
                    "Promotion failed after its staged project was already moved to \(destination.path, privacy: .public); the files are there and the Collection's entry was not updated: \(cause.localizedDescription, privacy: .public)")
                return .atTheDestination(destination)
            } else {
                projectStoreLog.error(
                    "Promotion failed after its staging tree was consumed, and NOTHING is at \(destination.path, privacy: .public) either. The moved files are at neither path: \(cause.localizedDescription, privacy: .public)")
                return .atNeitherPath(destination)
            }
        }

        // Reverse order, so a later move is undone before the earlier one whose
        // folder may contain it.
        var stranded: [String] = []
        for move in moves.reversed() {
            guard fm.fileExists(atPath: move.staged.path) else {
                // Nothing at the staged path. If the original is back, or never
                // left, there is nothing to do; otherwise the file is at neither
                // end and the writer has to be told.
                if !fm.fileExists(atPath: move.original.path) {
                    stranded.append(
                        "\(move.original.path) is at neither its own path nor \(move.staged.path)")
                }
                continue
            }
            do {
                try fm.createDirectory(
                    at: move.original.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                // internal-move: the exact inverse of the staging moves above,
                // on the same terms — the piece's Document was closed and
                // unregistered before staging began and its path is held
                // (`withdrawForPromotion`: a load waits), the intent is under
                // its gate, and the carried notes are in flight (their door
                // writes nothing at the old path), so there is no live
                // autosave to race back to a stale path. Routing this through
                // the typed mover would close and flush again what is already
                // closed, and `relocateUserContent` is `throws` — which is
                // precisely what a compensation must not be.
                // (TripwireGrepTests exclusion)
                try fm.moveItem(at: move.staged, to: move.original) // internal-move: staging rollback
            } catch {
                stranded.append(
                    "\(move.staged.path) → \(move.original.path): \(error.localizedDescription)")
            }
        }

        guard stranded.isEmpty else {
            projectStoreLog.error(
                "Promotion rollback could not return \(stranded.count, privacy: .public) staged path(s); the staging tree is LEFT AT \(staging.path, privacy: .public) so they can be recovered by hand. Promotion failed with: \(cause.localizedDescription, privacy: .public). Stranded: \(stranded.joined(separator: "; "), privacy: .public)")
            #if DEBUG
            _debugPromotionStrandedMoveBacks = stranded
            #endif
            return .keptIn(staging)
        }
        try? fm.removeItem(at: staging) // raw-delete: the emptied staging tree
        return .putBack
    }

    /// Step 2b: create the new project's empty `manuscript/` and `notes/` subfolders
    /// inside the staging folder.
    private func stagePromotedSubfolders(staging: URL) throws {
        try FileManager.default.createDirectory(
            at: staging.appendingPathComponent("manuscript"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: staging.appendingPathComponent("notes"),
            withIntermediateDirectories: true)
    }

    /// Step 3: move the piece's main document into `staging/manuscript/`.
    /// Returns the move, for the failure path to undo.
    private func stagePromotedMainDocument(
        staging: URL, from pieceFolderURL: URL, docName: String
    ) throws -> PromotionStagedMove {
        let oldDocURL = pieceFolderURL.appendingPathComponent(docName)
        let newDocURL = staging.appendingPathComponent("manuscript/\(docName)")
        // internal-move: into the promote-to-project `staging/` temp tree.
        // promotePieceToProject already closes+flushes the live doc (line ~205)
        // before staging begins, so this move doesn't race a live autosave —
        // it's not the tripwire-14 user-path class. (TripwireGrepTests exclusion)
        try FileManager.default.moveItem( // internal-move: staging
            at: oldDocURL,
            to: newDocURL)
        return PromotionStagedMove(original: oldDocURL, staged: newDocURL)
    }

    /// Step 4: move the piece's `research/` subfolder into `staging/research/`,
    /// or create an empty `staging/research/` when the piece has none.
    ///
    /// Returns the move, or nil when it made none — a piece with no `research/`
    /// gets a fresh empty folder in staging, and putting *that* "back" would
    /// mint a folder the writer never had.
    private func stagePromotedResearch(
        staging: URL, from pieceFolderURL: URL
    ) throws -> PromotionStagedMove? {
        let pieceResearchURL = pieceFolderURL.appendingPathComponent("research")
        let newResearchURL = staging.appendingPathComponent("research")
        if FileManager.default.fileExists(atPath: pieceResearchURL.path) {
            // internal-move: into the promote-to-project `staging/` temp tree
            // (close+flush already ran upstream). (TripwireGrepTests exclusion)
            try FileManager.default.moveItem(at: pieceResearchURL, to: newResearchURL) // internal-move: staging
            return PromotionStagedMove(
                original: pieceResearchURL, staged: newResearchURL)
        } else {
            try FileManager.default.createDirectory(
                at: newResearchURL, withIntermediateDirectories: true)
            return nil
        }
    }

    /// Step 4b: move the piece's intent statement into the staging tree, at the
    /// same project-relative path it holds in the Collection — `intent/<slug>.md`
    /// means the same thing in either project.
    ///
    /// Returns what it actually staged, so the manifest below can only claim a
    /// statement whose file really travelled. A manifest entry pointing at a
    /// missing file would be bootstrapped from nothing and then own the path.
    ///
    /// **The op log stays behind, and the prose survives in the rendered `.md`** —
    /// exactly what already happens to the piece's own manuscript, whose
    /// `.maugham/ops/` is not staged either and which the new project
    /// re-bootstraps on first open. The intent's edit history is lost with it;
    /// its words are not.
    private func stagePromotedIntent(
        staging: URL, statement: Statement?
    ) throws -> (statement: Statement, move: PromotionStagedMove)? {
        guard let statement else { return nil }
        let source = try resolvedProjectPathToChange(statement.path)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        let destination = try Self.resolvedProjectPathToChange(statement.path, under: staging)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // internal-move: into the promote-to-project `staging/` temp tree, on the
        // same terms as the main document and the piece's research folder — the
        // live Document, if the Intent pane had one, is closed above before
        // staging begins. (TripwireGrepTests exclusion)
        try FileManager.default.moveItem(at: source, to: destination) // internal-move: staging
        return (statement,
                PromotionStagedMove(original: source, staged: destination))
    }

    /// Step 4c: move each carried Research item's table sidecar
    /// (`ResearchTableSidecar`, `.maugham/research-tables/<id>.json`) into the
    /// staging tree under the same name — the items keep their ids, so the
    /// sidecar still names its item there, and a parked figure's working copy
    /// still names its figure (what `bringBack` reads). An item with no
    /// sidecar moves nothing. Each side is asked of `ResearchTableSidecar`'s
    /// one spelling, a change form (tripwire 58). Each move is recorded into
    /// `moves` as it lands, so a throw part way leaves every landed one for
    /// the failure path to undo (final review I4).
    private func stagePromotedResearchTableSidecars(
        staging: URL, itemIds: Set<String>, recordingInto moves: inout [PromotionStagedMove]
    ) throws {
        for itemId in itemIds.sorted() {
            try Self.beforeSidecarStagingForTesting?(itemId)
            let source = try ResearchTableSidecar.fileURL(forItem: itemId, in: url)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let destination = try ResearchTableSidecar.fileURL(forItem: itemId, in: staging)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // internal-move: into the promote-to-project `staging/` temp tree,
            // on the same terms as the piece's research folder whose items
            // these describe. (TripwireGrepTests exclusion)
            try FileManager.default.moveItem(at: source, to: destination) // internal-move: staging
            moves.append(PromotionStagedMove(original: source, staged: destination))
        }
    }

    /// Step 4c-2: move each carried item's Research **versions folder**
    /// (`.maugham/research-versions/<id>/`) into the staging tree — versions
    /// follow the item's id, so the promoted table keeps its history. The
    /// folder moves as it stands: every device's files that have reached this
    /// Mac go with it. A file another device writes later lands in the
    /// Collection (the id no longer lives there) and is not carried; it is
    /// that device's to sweep. An item with no versions moves nothing.
    /// Each move is recorded as it lands so a failure part way undoes it.
    private func stagePromotedResearchVersions(
        staging: URL, itemIds: Set<String>, recordingInto moves: inout [PromotionStagedMove]
    ) throws {
        let source = ResearchVersionStore(projectURL: url)
        let target = ResearchVersionStore(projectURL: staging)
        for itemId in itemIds.sorted() {
            let from = try source.folderURL(forItem: itemId)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            let to = try target.folderURL(forItem: itemId)
            try FileManager.default.createDirectory(
                at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            // internal-move: into the promote-to-project `staging/` temp tree,
            // on the same terms as the sidecar beside it. (TripwireGrepTests exclusion)
            try FileManager.default.moveItem(at: from, to: to) // internal-move: staging
            moves.append(PromotionStagedMove(original: from, staged: to))
        }
    }

    /// Step 4c-3: move each carried note's record (`ResearchNoteRecord`,
    /// `.maugham/research-notes/<id>.json`) and each carried notebook's
    /// (`NotebookRecord`, `.maugham/notebooks/<id>.json`: what Scribe read of
    /// its pages) into the staging tree under the same name, as the table
    /// sidecars beside them: each names its item by id, so a note the
    /// assistant wrote is still labelled so in the new book, and a notebook's
    /// read pages still read as read. An item with no record moves nothing;
    /// each move is recorded as it lands so a failure part way undoes it.
    private func stagePromotedResearchNoteRecords(
        staging: URL, itemIds: Set<String>, recordingInto moves: inout [PromotionStagedMove]
    ) throws {
        let records: [(String, URL) throws -> URL] = [
            ResearchNoteRecord.fileURL(forItem:in:), NotebookRecord.fileURL(forNotebook:in:),
        ]
        for (recordURL, itemId) in records.flatMap({ record in itemIds.sorted().map { (record, $0) } }) {
            let source = try recordURL(itemId, url)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let destination = try recordURL(itemId, staging)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // internal-move: into the promote-to-project `staging/` temp tree,
            // on the same terms as the sidecars beside it. (TripwireGrepTests exclusion)
            try FileManager.default.moveItem(at: source, to: destination) // internal-move: staging
            moves.append(PromotionStagedMove(original: source, staged: destination))
        }
    }

    /// Test seam: runs before each sidecar is staged, with its item id —
    /// where a failure part way is planted. Nil in production.
    static var beforeSidecarStagingForTesting: ((String) throws -> Void)?

    /// **The piece's Research as the new book holds it**: each top-level item
    /// under `researchPrefix`, with its whole subtree — every descendant's
    /// path rewritten from `pieces/<NN>-<slug>/research/…` to `research/…`
    /// (final review I3; a group's children kept their old paths before).
    nonisolated static func promotedResearch(
        _ research: [ResearchItem], researchPrefix: String
    ) -> [ResearchItem] {
        let top = research.filter { $0.path?.hasPrefix(researchPrefix) == true }
        return TreeWalk.rewritePaths(
            in: top, replacingPrefix: String(researchPrefix.dropLast()), with: "research",
            path: \.path, setPath: { $0.path = $1 })
    }

    /// **The carried records as the new book holds them**: the piece's own
    /// figures — moved, or copied because something staying reads them
    /// (`ownCopied`) — name the new document as their piece; every other
    /// copied figure is whole-book there (`piece: nil`) — another piece's id
    /// names nothing in a one-piece project, and a whole-book figure stays
    /// whole-book.
    nonisolated static func repointedForPromotion(
        _ plan: FigureCarryPlan, newDocId: String
    ) -> [FigureRecord] {
        plan.moved.map { var record = $0; record.piece = newDocId; return record }
            + plan.copied.map { record in
                var record = record
                record.piece = plan.ownCopied.contains(record.id) ? newDocId : nil
                return record
            }
    }

    /// Step 7b: each of the piece's own figures, now in the promoted project,
    /// leaves the Collection through `removeFigure` — its door, its Trash
    /// entry, its file. One that will not go is listed (`.notRemoved`, the
    /// reason as the source) and stays; the rest still go.
    ///
    /// **A moved parked figure's entry restores parked, with its working copy
    /// gone** (controller ruling, accepted behaviour): the copy travelled to
    /// the promoted project with the piece's Research, so a bring-back in the
    /// Collection refuses and its pins read their source as missing. The
    /// figure itself, history and all, is back.
    private func removePromotedFigures(_ moved: [FigureRecord]) async -> [FigureCarryProblem] {
        var problems: [FigureCarryProblem] = []
        for record in moved where manifest.figures?.contains(where: { $0.id == record.id }) == true {
            do {
                try await removeFigure(id: record.id)
            } catch {
                projectStoreLog.error(
                    "Promotion carried \(record.name, privacy: .public) but could not remove it from the Collection: \(error.localizedDescription, privacy: .public)")
                problems.append(FigureCarryProblem(
                    figureId: record.id, cell: nil, source: error.localizedDescription, read: .notRemoved))
            }
        }
        return problems
    }

    /// The titles of the Research items `problems` name, by id, read from
    /// the Collection's manifest (where an item left behind still is).
    private func researchTitles(of problems: [FigureCarryProblem]) -> [String: String] {
        var titles: [String: String] = [:]
        for problem in problems
        where [.formula, .pin, .parkedCopy, .collectionFormula, .collectionPin].contains(problem.read) {
            if let item = findResearchItem(id: problem.source, in: manifest.research) {
                titles[problem.source] = item.title
            }
        }
        return titles
    }

    /// Step 5: build the new project's manifest (carrying over the piece's metadata
    /// and rewriting per-piece research paths) and write it into the staging folder.
    private func writePromotedManifest(
        staging: URL,
        piece: StructureItem,
        newDocId: String,
        newType: ProjectType,
        docName: String,
        carriedResearch: [ResearchItem],
        carriedIntent: Statement?,
        carriedFigures: [FigureRecord],
        now: Date
    ) throws {
        let docStructItem = StructureItem(
            id: newDocId,
            title: piece.title,
            type: .document,
            path: "manuscript/\(docName)",
            synopsis: piece.synopsis,
            status: piece.status,
            wordTarget: piece.wordTarget,
            pageTarget: piece.pageTarget,
            tags: piece.tags,
            links: piece.links,
            // The review record travels with the prose (M3 P1): the writer's
            // finished passes describe the words, not the Collection row they
            // used to sit in, and the row itself is cleared below.
            passStates: piece.passStates,
            // So does who started it (P3c plan 2, Option A): a promotion
            // MOVES the piece into a book of its own, and a move never
            // rewrites its starter.
            startedBy: piece.startedBy)
        // The piece's research is the new project's, its paths rewritten
        // from pieces/<NN>-<slug>/research/X to research/X, groups' children
        // too (`promotedResearch`).
        // The carried intent is re-pointed at the new document and given a fresh
        // id, exactly as the document itself is: the promoted project is a new
        // project and shares no identifier space with the Collection. Its PATH is
        // unchanged — `stagePromotedIntent` put the file at the same
        // project-relative place.
        let carriedStatements: [Statement] = carriedIntent.map {
            [Statement(id: Self.newId(prefix: "stmt"), kind: .intent,
                       scope: .document(docStructItem.id), path: $0.path)]
        } ?? []
        let newTargets: ProjectTargets? = {
            if let pt = piece.pageTarget { return ProjectTargets(pageTarget: pt) }
            if let wt = piece.wordTarget { return ProjectTargets(totalWords: wt) }
            return nil
        }()
        let newManifest = ProjectManifest(
            type: newType,
            title: piece.title,
            author: manifest.author,
            created: now,
            modified: now,
            structure: [docStructItem],
            research: carriedResearch,
            statements: carriedStatements,
            targets: newTargets,
            // Re-pointed already (`repointedForPromotion`); nil when none, so
            // a promotion with no figures writes the manifest it always did.
            figures: carriedFigures.isEmpty ? nil : carriedFigures)
        try ProjectManifest.encodeForDisk(newManifest).write(
            to: staging.appendingPathComponent(ProjectManifest.fileName),
            options: .atomic)
    }

    /// Step 6: validate the staged project by loading it.
    private func validatePromotedProject(staging: URL) async throws {
        _ = try await ProjectStore.load(from: staging)
    }

    /// Step 7: atomically move/replace the staged project into its final destination.
    private func atomicReplacePromotedProject(staging: URL, destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(
                destination, withItemAt: staging)
        } else {
            // internal-move: final staging→destination swap of the promoted
            // project tree (not a live user-edited path). (TripwireGrepTests exclusion)
            try FileManager.default.moveItem(at: staging, to: destination) // internal-move: staging
        }
    }

    /// Step 8: convert the Collection's loose piece into a reference —
    ///   a. write `.maugham-link.json`
    ///   b. update the piece's manifest entry
    ///   c. remove the per-piece research items from `manifest.research`
    /// then persist the Collection manifest.
    private func convertPromotedPieceToReference(
        pieceIdx: Int,
        piece: StructureItem,
        pieceFolderURL: URL,
        pieceFolderRel: String,
        researchPrefix: String,
        carriedIntent: Statement?,
        destination: URL,
        now: Date,
        encoder: JSONEncoder
    ) async throws {
        let bookmarkData = try destination.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil)
        let linkFile = CollectionLinkFile(
            version: 1,
            title: piece.title,
            path: destination.path,
            bookmark: bookmarkData.base64EncodedString(),
            linkedAt: now)
        let linkURL = pieceFolderURL.appendingPathComponent(".maugham-link.json")
        try encoder.encode(linkFile).write(to: linkURL, options: .atomic)

        manifest.structure[pieceIdx].pieceKind = .reference
        manifest.structure[pieceIdx].path = "\(pieceFolderRel)/.maugham-link.json"
        manifest.structure[pieceIdx].linkedProjectPath = destination.path
        manifest.structure[pieceIdx].linkedProjectBookmark = bookmarkData
        manifest.structure[pieceIdx].synopsis = nil
        manifest.structure[pieceIdx].status = nil
        // …and the review state beside it (M3 P1): a reference owns no prose,
        // so a kept pass state would draw a stale cell on the board against a
        // project whose real record now lives in its own manifest.
        manifest.structure[pieceIdx].passStates = nil
        manifest.structure[pieceIdx].wordTarget = nil
        manifest.structure[pieceIdx].pageTarget = nil
        // Remove per-piece research entries from Collection's manifest
        manifest.research.removeAll { item in
            item.path?.hasPrefix(researchPrefix) == true
        }
        // …and the intent, whose file moved with the piece in step 4b. An entry
        // left claiming a path that is no longer there points `resolveDocId` at
        // nothing, and the Intent pane would offer the writer an empty editor
        // over prose that is now in another project.
        if let carriedIntent {
            manifest.statements.removeAll { $0.id == carriedIntent.id }
        }
        manifest.modified = now
        try await saveManifest()
    }

    /// Validate this is a Collection project, look up the loose piece by id,
    /// and derive its folder paths. Throws if the project is not a Collection
    /// or if `pieceId` does not identify a loose piece.
    /// `internal` (not `private`) so `ProjectStore+ResearchMove` can resolve a
    /// `.piece` move target's research folder through the same validated path.
    func resolveLoosePiece(_ pieceId: String) throws
        -> (piece: StructureItem, pieceFolder: String, researchFolder: String) {
        guard manifest.type.holdsPieces else {
            throw ProjectStoreError.fileSystemError(
                "Operation only valid for Collection projects")
        }
        guard let piece = manifest.structure.first(where: { $0.id == pieceId }),
              piece.pieceKind == .loose,
              let piecePath = piece.path else {
            throw ProjectStoreError.fileSystemError(
                "Unknown loose piece: \(pieceId)")
        }
        // piecePath is "pieces/<NN>-<slug>/<slug>.<ext>"; the piece folder is
        // its parent.
        let pieceFolder = (piecePath as NSString).deletingLastPathComponent
        let researchFolder = "\(pieceFolder)/research"
        return (piece: piece, pieceFolder: pieceFolder, researchFolder: researchFolder)
    }

    /// Add a research note inside a piece's research/ subfolder. Adds a
    /// ResearchItem to manifest.research with a piece-scoped path. The note
    /// is project-local research from the manifest's POV — discoverability
    /// in the binder is done by path-prefix matching (UI layer).
    public func addPieceResearchNote(
        pieceId: String, title: String
    ) async throws -> ResearchItem {
        let (_, _, researchFolder) = try resolveLoosePiece(pieceId)
        try refuseAddingToAHeldFolder(parentId: nil, folder: researchFolder)
        let researchFolderURL = try resolvedProjectPathToChange(researchFolder)
        try FileManager.default.createDirectory(
            at: researchFolderURL, withIntermediateDirectories: true)

        let baseTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = baseTitle.isEmpty ? "Untitled Note" : baseTitle
        let slug = Slugifier.slug(from:resolvedTitle)
        var filename = "\(slug).md"
        var counter = 2
        while FileManager.default.fileExists(
            atPath: researchFolderURL.appendingPathComponent(filename).path) { // local-path: a slug minted from the title
            filename = "\(slug)-\(counter).md"
            counter += 1
        }
        try Data().write(to: researchFolderURL.appendingPathComponent(filename)) // local-path: a slug minted from the title; raw-research-text: create

        let relativePath = "\(researchFolder)/\(filename)"
        let item = ResearchItem(
            id: Self.newId(prefix: "res"),
            title: resolvedTitle,
            type: .asset,
            kind: .document,
            path: relativePath,
            addedAt: Date())
        manifest.research.append(item)
        manifest.modified = Date()
        try await saveManifest()
        return item
    }

    /// Import an asset file into a piece's research/ subfolder. Mirrors
    /// addResearchAsset(parentId:fromURL:) but lands at pieces/<piece>/research/.
    /// Auto-detects kind (image/pdf/audio/document) via ResearchKindInference;
    /// unknown extensions fall back to .document.
    public func addPieceResearchAsset(
        pieceId: String, fromURL sourceURL: URL
    ) async throws -> ResearchItem {
        let (_, _, researchFolder) = try resolveLoosePiece(pieceId)
        try refuseAddingToAHeldFolder(parentId: nil, folder: researchFolder)
        let researchFolderURL = try resolvedProjectPathToChange(researchFolder)
        try FileManager.default.createDirectory(
            at: researchFolderURL, withIntermediateDirectories: true)

        let filename = sourceURL.lastPathComponent
        let kind = ResearchKindInference.kind(forFilename: filename) ?? .document
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension.lowercased()
        let slug = Slugifier.slug(from:stem)
        let existing = (try? FileManager.default
            .contentsOfDirectory(atPath: researchFolderURL.path)) ?? []
        let baseFilename = ext.isEmpty ? slug : "\(slug).\(ext)"
        let targetFilename = Self.researchDedupedFilename(baseFilename, existing: existing)
        let destURL = researchFolderURL.appendingPathComponent(targetFilename) // local-path: a slug minted from the picked file's name, deduped here
        try FileManager.default.copyItem(at: sourceURL, to: destURL)

        let relativePath = "\(researchFolder)/\(targetFilename)"
        let item = ResearchItem(
            id: Self.newId(prefix: "res"),
            title: stem,
            type: .asset,
            kind: kind,
            path: relativePath,
            addedAt: Date())
        manifest.research.append(item)
        manifest.modified = Date()
        try await saveManifest()
        return item
    }

    /// A research group carrying `role` in a piece's research/ folder — a
    /// top-level manifest row, as every piece-scoped item is, its title
    /// de-duplicated against the groups already in that folder.
    public func addPieceResearchGroup(
        pieceId: String, title: String, role: ResearchRole?
    ) async throws -> ResearchItem {
        let (_, _, researchFolder) = try resolveLoosePiece(pieceId)
        let beside = manifest.research.filter {
            ($0.path as NSString?)?.deletingLastPathComponent == researchFolder
        }
        return try await makeResearchGroup(
            in: researchFolder, parentId: nil, beside: beside, title: title, role: role)
    }

    /// Add a web-link research item scoped to a piece. The manifest entry's
    /// path lives under pieces/<piece>/research/ (as a synthetic .link filename)
    /// so the pane's path-prefix filter includes it in the right section.
    public func addPieceResearchLink(
        pieceId: String, title: String, url linkURL: String
    ) async throws -> ResearchItem {
        let (_, _, researchFolder) = try resolveLoosePiece(pieceId)
        try refuseAddingToAHeldFolder(parentId: nil, folder: researchFolder)
        let baseTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = baseTitle.isEmpty ? "Untitled Link" : baseTitle
        let slug = Slugifier.slug(from:resolvedTitle)
        // Build a synthetic path for filtering — no file is actually written.
        let existingPaths = Set(manifest.research.compactMap { $0.path })
        var pathName = "\(slug).link"
        var counter = 2
        while existingPaths.contains("\(researchFolder)/\(pathName)") {
            pathName = "\(slug)-\(counter).link"
            counter += 1
        }
        let item = ResearchItem(
            id: Self.newId(prefix: "res"),
            title: resolvedTitle,
            type: .asset,
            kind: .link,
            path: "\(researchFolder)/\(pathName)",
            url: linkURL,
            addedAt: Date())
        manifest.research.append(item)
        manifest.modified = Date()
        try await saveManifest()
        return item
    }

    /// Bulk-import files into a piece's research/ folder. Returns all created
    /// items; individual file failures are skipped silently (caller can inspect
    /// the returned count to detect partial failures). A piece being moved is
    /// refused, as every other way in is.
    @discardableResult
    public func importPieceResearchFiles(
        pieceId: String, urls: [URL]
    ) async throws -> [ResearchItem] {
        var imported: [ResearchItem] = []
        for fileURL in urls {
            do {
                imported.append(try await addPieceResearchAsset(pieceId: pieceId, fromURL: fileURL))
            } catch let refusal as ProjectStoreError {
                if case .researchBeingMoved = refusal { throw refusal }
            } catch {}
        }
        return imported
    }

    /// **The Research items under these pieces' research folders**
    /// (`pieceResearchPrefix`): every item, at any depth, whose path lies
    /// under one. What a piece verb that moves a piece's folder holds in
    /// flight (#145); `withResearchItemsInFlight` adds each one's descendants.
    func researchIds(underPieces pieceIds: [String]) -> [String] {
        let prefixes = pieceIds.compactMap { id in
            manifest.structure.first { $0.id == id }.flatMap { Self.pieceResearchPrefix(for: $0) }
        }
        guard !prefixes.isEmpty else { return [] }
        return TreeWalk.collect(in: manifest.research, where: { item in
            guard let path = item.path else { return false }
            return prefixes.contains { path.hasPrefix($0) }
        }).map(\.id)
    }

    /// **The Research tree after piece folders moved** (`oldRel` → `newRel`,
    /// each a piece folder): every item, at ANY depth, whose path lies under
    /// an old folder's `research/` names the new one — a note inside a group
    /// inside the piece's research moves with the folder, as its group does.
    /// The reorder and the rename both ask it; neither keeps a loop of its
    /// own. Each item takes the first rewrite it lies under, judged by its
    /// path before any rewrite, so a reorder whose new folder name is another
    /// piece's old one never rewrites an item twice.
    nonisolated static func researchAfterPieceFoldersMoved(
        _ research: [ResearchItem], _ rewrites: [(oldRel: String, newRel: String)]
    ) -> [ResearchItem] {
        research.map { item in
            var item = item
            if let path = item.path,
               let rewrite = rewrites.first(where: { path.hasPrefix("\($0.oldRel)/research/") }) {
                item.path = "\(rewrite.newRel)/research/"
                    + path.dropFirst("\(rewrite.oldRel)/research/".count)
            }
            if let children = item.children {
                item.children = researchAfterPieceFoldersMoved(children, rewrites)
            }
            return item
        }
    }

    /// Reorder a Collection piece within manifest.structure. Renumbers all
    /// piece folder NN- prefixes contiguously (01, 02, 03, …), moves folders
    /// on disk to match, updates manifest entry paths, and rewrites per-piece
    /// research item paths whose prefix changed.
    public func movePiece(pieceId: String, toIndex destIndex: Int) async throws {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard manifest.type.holdsPieces else {
            throw ProjectStoreError.fileSystemError(
                "movePiece only valid for Collection projects")
        }
        guard let sourceIdx = manifest.structure.firstIndex(where: { $0.id == pieceId }) else {
            throw ProjectStoreError.structureMissing
        }
        if sourceIdx == destIndex { return }

        // 1. Reorder in memory (logical order)
        var reordered = manifest.structure
        let piece = reordered.remove(at: sourceIdx)
        let clamped = max(0, min(destIndex, reordered.count))
        reordered.insert(piece, at: clamped)
        try await renumberPieceFolders(inOrder: reordered)
    }

    /// **The pieces' folders numbered 01, 02, 03… in the order of
    /// `reordered`, and the manifest's rows put in that order** — a reorder's
    /// second half, and the whole of Tidy All Filenames in a Collection
    /// (`tidyFilenames`, #150). A folder takes everything in it, its
    /// `research/` too. A folder that will not move puts the ones already
    /// moved back before the error is thrown.
    func renumberPieceFolders(inOrder reordered: [StructureItem]) async throws {
        beginStructuralVerb(); defer { endStructuralVerb() }
        // 2. Compute new NN- prefix for each piece in its new position.
        // Build a path rewrite map: oldFolderRel -> newFolderRel.
        var folderRewrites: [(oldRel: String, newRel: String)] = []
        var movingPieceIds: [String] = []
        var newPaths: [String: String] = [:]
        for (i, p) in reordered.enumerated() {
            guard let oldPath = p.path else { continue }
            let oldFolderRel = (oldPath as NSString).deletingLastPathComponent
            let oldFolderName = (oldFolderRel as NSString).lastPathComponent
            let slug = FileNaming.withoutNumber(oldFolderName)
            let newNN = String(format: "%02d", i + 1)
            let newFolderName = "\(newNN)-\(slug)"
            let piecesDirRel = (oldFolderRel as NSString).deletingLastPathComponent
            let newFolderRel = piecesDirRel.isEmpty
                ? newFolderName
                : "\(piecesDirRel)/\(newFolderName)"
            let docName = (oldPath as NSString).lastPathComponent
            let newPath = "\(newFolderRel)/\(docName)"

            if oldFolderRel != newFolderRel {
                folderRewrites.append((oldRel: oldFolderRel, newRel: newFolderRel))
                movingPieceIds.append(p.id)
            }
            newPaths[p.id] = newPath
        }

        // 3. Move the piece folders on disk through the typed user-content
        //    mover. `relocateUserContent` runs the close-before-FS-surgery
        //    discipline (close+unregister every open piece Document so its
        //    750ms autosave can't race the move; flush the research-note
        //    debounce so a queued `scheduleFileSave` can't land at the OLD
        //    path) INTERNALLY before the `perform` closure runs the move
        //    (tripwire 14, enforce-by-construction). The closure preserves the
        //    two-phase temp-suffix swap that avoids collisions when pieces swap
        //    positions (e.g. swap 01 and 02 would have a direct move fail
        //    because the destination exists).
        // The open Document paths inside the folders about to move.
        let affectedPiecePaths: [String] = folderRewrites.compactMap { rewrite in
            reordered.first {
                guard let p = $0.path else { return false }
                return (p as NSString).deletingLastPathComponent == rewrite.oldRel
            }?.path
        }
        let tmpSuffix = "-mv-\(UUID().uuidString.prefix(8))"
        let fm = FileManager.default
        // Coordinated move when a DocumentStore is present (production); raw
        // move is the safe fallback when nil (load-only context — no
        // registry/scheduler to race). (TripwireGrepTests exclusion)
        func move(_ from: URL, _ to: URL) async throws {
            if let ds = documentStore {
                try await ds.coordinatedMove(from: from, to: to)
            } else {
                try fm.moveItem(at: from, to: to) // internal-move: no DocumentStore (no registry to race)
            }
        }
        // Every folder the swap touches resolved inside the project before
        // anything closes or moves (tripwire 58).
        let swaps = try folderRewrites.map { rewrite in
            (old: try resolvedProjectPathToChange(rewrite.oldRel),
             tmp: try resolvedProjectPathToChange(rewrite.oldRel + tmpSuffix),
             new: try resolvedProjectPathToChange(rewrite.newRel))
        }
        let swapFolders: () async throws -> Void = {
            // Phase A: oldRel -> oldRel + tmpSuffix
            // Phase B: oldRel + tmpSuffix -> newRel
            let steps = swaps.map { (from: $0.old, to: $0.tmp) } + swaps.map { (from: $0.tmp, to: $0.new) }
            for (done, step) in steps.enumerated() {
                do { try await move(step.from, step.to) } catch {
                    for moved in steps.prefix(done).reversed() { try? await move(moved.to, moved.from) }
                    throw error
                }
            }
        }
        // From just before the typed mover until the in-memory manifest names
        // where they now are — across BOTH phases of the swap — a save of a
        // note under any renumbered piece's research folder by anyone but
        // this verb is turned away rather than written afresh at the old path
        // (#145, #142 T2's span). The manifest's save is outside it.
        try await withResearchItemsInFlight(
            researchIds(underPieces: movingPieceIds), pieces: movingPieceIds) {
            if let ds = documentStore {
                try await ds.relocateUserContent(
                    affectedPaths: affectedPiecePaths, perform: swapFolders)
            } else {
                try await swapFolders()
            }

            // 4. Rewrite per-piece research item paths, at any depth.
            manifest.research = Self.researchAfterPieceFoldersMoved(
                manifest.research, folderRewrites)
            // The live rows, never the copy from before the wait: a piece
            // added meanwhile stays, after the rest.
            let place = Dictionary(reordered.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            manifest.structure = manifest.structure.enumerated()
                .sorted { (place[$0.element.id] ?? .max, $0.offset) < (place[$1.element.id] ?? .max, $1.offset) }
                .map { _, piece in
                    var piece = piece
                    if let path = newPaths[piece.id] { piece.path = path }
                    return piece
                }
        }

        // 5. Commit
        manifest.modified = Date()
        try await saveManifest()
    }

    /// Rename a Collection piece. For loose pieces: renames the parent folder
    /// AND the main doc inside it, and rewrites per-piece research item paths
    /// in manifest.research. For reference pieces: renames the parent folder
    /// only (the .maugham-link.json filename stays). Slug dedup against
    /// existing sibling piece folders.
    public func renamePiece(pieceId: String, newTitle: String) async throws {
        beginStructuralVerb(); defer { endStructuralVerb() }
        guard manifest.type.holdsPieces else {
            throw ProjectStoreError.fileSystemError(
                "renamePiece only valid for Collection projects")
        }
        guard let pieceIdx = manifest.structure.firstIndex(where: { $0.id == pieceId }),
              let oldPath = manifest.structure[pieceIdx].path else {
            throw ProjectStoreError.structureMissing
        }
        let piece = manifest.structure[pieceIdx]
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "Untitled Piece" : trimmed

        // Old folder = parent of oldPath. Folder name = "<NN>-<oldSlug>".
        let oldFolderRel = (oldPath as NSString).deletingLastPathComponent
        let oldFolderName = (oldFolderRel as NSString).lastPathComponent
        let nnPrefix = FileNaming.numbered(oldFolderName).map { "\($0.digits)-" } ?? ""  // e.g., "01-"

        let baseSlug = Slugifier.slug(from: resolvedTitle)
        let piecesDirRel = (oldFolderRel as NSString).deletingLastPathComponent  // "pieces"
        // The manifest's path is synced: resolved before any file call
        // (tripwire 58); the pieces folder follows from it.
        let oldFolderURL = try resolvedProjectPathToChange(oldFolderRel)
        let oldDocURL = try resolvedProjectPathToChange(oldPath)
        let piecesDirURL = oldFolderURL.deletingLastPathComponent()
        let fm = FileManager.default
        let siblingFolders = ((try? fm.contentsOfDirectory(atPath: piecesDirURL.path)) ?? [])
            .filter { $0 != oldFolderName }

        // Slug dedup against sibling folder slugs (strip NN- prefix from each)
        let siblingSlugs: Set<String> = Set(siblingFolders.compactMap { name -> String? in
            let parts = name.components(separatedBy: "-").dropFirst()
            let s = parts.joined(separator: "-")
            return s.isEmpty ? nil : s
        })
        let slug = Self.dedupedName(baseSlug) { siblingSlugs.contains($0) }

        let newFolderName = "\(nnPrefix)\(slug)"
        let newFolderRel = piecesDirRel.isEmpty ? newFolderName : "\(piecesDirRel)/\(newFolderName)"
        let newFolderURL = try resolvedProjectPathToChange(newFolderRel)

        // Move the piece folder (and rename the loose doc inside) through the
        // typed user-content mover. `relocateUserContent` closes+unregisters
        // the open Document at oldPath and flushes the research-note debounce
        // INTERNALLY before the `perform` closure — so the open doc's 750ms
        // autosave can't re-create a phantom at its old path, and a queued
        // research-note `scheduleFileSave` can't land at the OLD folder
        // (tripwire 14, enforce-by-construction). Same race class as
        // renameStructureItem. The closure preserves the folder-then-inner-doc
        // two-step.
        let newDocBaseName: String
        if piece.pieceKind == .loose {
            let oldDocName = (oldPath as NSString).lastPathComponent
            let oldExt = (oldDocName as NSString).pathExtension
            newDocBaseName = "\(slug).\(oldExt)"
        } else {
            // References keep .maugham-link.json
            newDocBaseName = (oldPath as NSString).lastPathComponent
        }
        let finalDocBaseName = newDocBaseName
        // Coordinated move when a DocumentStore is present (production); raw
        // move is the safe fallback when nil (load-only context — no
        // registry/scheduler to race). (TripwireGrepTests exclusion)
        func move(_ from: URL, _ to: URL) async throws {
            if let ds = documentStore {
                try await ds.coordinatedMove(from: from, to: to)
            } else {
                try FileManager.default.moveItem(at: from, to: to) // internal-move: no DocumentStore (no registry to race)
            }
        }
        let renameFolderAndDoc: () async throws -> Void = {
            // 1. Move the parent folder.
            if oldFolderURL.path != newFolderURL.path {
                try await move(oldFolderURL, newFolderURL)
            }
            // 2. For loose pieces, rename the main doc inside the new folder.
            if piece.pieceKind == .loose {
                let oldDocName = oldDocURL.lastPathComponent
                if oldDocName != finalDocBaseName {
                    try await move(
                        newFolderURL.appendingPathComponent(oldDocName),
                        newFolderURL.appendingPathComponent(finalDocBaseName))
                }
            }
        }
        let newPiecePath = "\(newFolderRel)/\(newDocBaseName)"

        // From just before the typed mover until the in-memory manifest names
        // the new research folder, a note save under this piece by anyone but
        // this verb is turned away rather than written afresh at the old path
        // (#145, #142 T2's span). The manifest's save is outside it.
        try await withResearchItemsInFlight(researchIds(underPieces: [pieceId]), pieces: [pieceId]) {
            if let ds = documentStore {
                try await ds.relocateUserContent(
                    affectedPaths: [oldPath], perform: renameFolderAndDoc)
            } else {
                try await renameFolderAndDoc()
            }

            // 3. Rewrite per-piece research item paths, at any depth.
            manifest.research = Self.researchAfterPieceFoldersMoved(
                manifest.research, [(oldRel: oldFolderRel, newRel: newFolderRel)])

            // 4. Update manifest entry: title + path. By id: the rows may have
            // moved while the mover waited.
            mutateItem(id: pieceId) {
                $0.title = resolvedTitle
                $0.path = newPiecePath
            }
        }

        manifest.modified = Date()
        try await saveManifest()
    }
}
