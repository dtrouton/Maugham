import Foundation
import MaughamCore

/// **The safety net's judge** (told-not-silent design Part 5, RULING-69):
/// which paragraphs' words left an open page at a merge with nothing to
/// explain it. Pure: it reads the page before and after, the lines that
/// arrived, and — only for a paragraph nothing cheaper explains — the notes
/// and Core's absences.
///
/// It exists to catch faults in the working-out of the page, so it cannot be
/// worked out from the history: it compares what this Mac showed with what it
/// shows now, and is local to the Mac that saw it (`UnexplainedLossStore`).
/// It should never fire; each firing is a defect report as well as a rescue.
enum UnexplainedLoss {

    /// One paragraph of a page: its id and its visible words.
    struct Paragraph: Equatable, Sendable {
        let id: String
        let text: String
    }

    /// Words that left the page unexplained: what the writer is told, with
    /// the words to show or restore and where they stood.
    struct Lost: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let docId: String
        let paragraphId: String
        /// The paragraph's visible words as the page showed them.
        let text: String
        /// The paragraph before it on the page that still stands (by the id
        /// it stands under now); nil when nothing before it stands.
        let afterParagraphId: String?
        let at: Date
        /// How many paragraphs on the page after the loss still showed the
        /// same words (one of two twins, a lost `CUT TO:`), so `wordsStand`
        /// counts the words back by instance (fix wave M2). Nil in an entry
        /// recorded before the field: none.
        let othersShowingTheWords: Int?

        init(id: String = UUID().uuidString, docId: String, paragraphId: String, text: String,
             afterParagraphId: String?, at: Date, othersShowingTheWords: Int = 0) {
            self.id = id
            self.docId = docId
            self.paragraphId = paragraphId
            self.text = text
            self.afterParagraphId = afterParagraphId
            self.at = at
            self.othersShowingTheWords = othersShowingTheWords
        }
    }

    /// **Where Restore puts the words back** (plan 5 Task 8).
    enum Place: Equatable, Sendable {
        /// After the paragraph that stood before it, still standing.
        case after(String)
        /// First: nothing stood before it.
        case top
        /// Last: the paragraph before it has left the page too.
        case end
    }

    /// Where Restore puts `lost`'s words on a page of `sequence`.
    static func restorePlace(_ lost: Lost, sequence: [String]) -> Place {
        guard let after = lost.afterParagraphId else { return .top }
        return sequence.contains(after) ? .after(after) : .end
    }

    /// Whether `lost`'s words stand on the page again (a later merge brought
    /// them back, or a Restore set them down): Restore would set them down
    /// twice. Counted by instance: more paragraphs show them than did when
    /// the loss was recorded (fix wave M2), so one of two twins leaving is
    /// not hidden by the other.
    static func wordsStand(_ lost: Lost, paragraphs: [String: String], sequence: [String]) -> Bool {
        let showing = sequence.filter { paragraphs[$0].map(Deriver.visibleText) == lost.text }.count
        return showing > (lost.othersShowingTheWords ?? 0)
    }

    /// **Restore refused because the words stand on the page again** (#170
    /// N3): asked after the press has saved the writer's typing, a wait in
    /// which a merge can bring them back. Restore would set them down twice.
    enum RestoreRefusal: Error, Equatable {
        case wordsStandAgain
    }

    /// Where Show goes: the paragraph that stood before it while it stands,
    /// else the chapter's top (its first paragraph; nil for an empty page).
    static func showParagraph(_ lost: Lost, sequence: [String]) -> String? {
        if let after = lost.afterParagraphId, sequence.contains(after) { return after }
        return sequence.first
    }

    /// Each paragraph of `before` with words whose words are not explained
    /// on `after`. A paragraph is explained when any holds:
    /// - its words stand on `after` under any id (counted by instance, so
    ///   one of two identical paragraphs leaving is not hidden by the other;
    ///   a copy and the original it aliases onto, showing the same words, are
    ///   one instance: the log reads them as one paragraph, and an adoption
    ///   of a late alias shows it once — plan 5 Task 5 fix round 2);
    /// - the same paragraph (through `aliases`) holds its words on `after`
    ///   with more typed around them (fix round 2);
    /// - an `arrived` line removes it, its writer having had these words on
    ///   screen: the removal's witness (looked up by `witnessLine`) gave the
    ///   paragraph these words. Read through `aliases`, or by its own id
    ///   only where the removal is exact (Remove This One);
    /// - an `arrived` line changes it (through `aliases`) with `prior` equal
    ///   to its words: the other writer had them on screen;
    /// - an `arrived` line written under a rule older than `Op.toldOrderRule`
    ///   (an older build's) changes it: such a line says nothing of what its
    ///   writer saw and Core raises no note for it, so later wins untold, as
    ///   that build wrote it (Task 7 fix round 1);
    /// - a line that departed for trust (`departedLines`: a revocation, a
    ///   retirement, a registry Restore) gave it these words (RULING-67;
    ///   fix round 1, I1);
    /// - a Maugham note of either kind holds its words (`notes`);
    /// - a join holds its words (`held`, absorbed paragraph → the visible
    ///   words its `AbsorbedVersion`s keep on the survivor): the join won over
    ///   words its writer had not seen, and keeps them (RULING-75; plan 2a
    ///   Task 6). The joined words a writer HAD seen are explained by the
    ///   removal's witness above;
    /// - Core leaves it off as departed for trust (RULING-67) or out of play
    ///   (`absences`), by its id or the original it aliases.
    /// `notes` and `absences` are asked only when a paragraph is otherwise lost.
    /// Of `arrived` and `departedLines`, only lines that move the prose
    /// (`Deriver.appliesToManuscript`) explain anything (#170 N1).
    static func judge(
        docId: String, before: [Paragraph], after: [Paragraph], arrived: [Op], departedLines: [Op],
        aliases: [String: String], witnessLine: (String) -> Op?,
        notes: () -> [MaughamNote], held: () -> [String: Set<String>] = { [:] },
        absences: () -> Set<String>, at: Date
    ) -> [Lost] {
        judgeCounting(
            docId: docId, before: before, after: after, arrived: arrived, departedLines: departedLines,
            aliases: aliases, witnessLine: witnessLine, notes: notes, held: held, absences: absences, at: at).lost
    }

    /// `judge`, also telling how many paragraphs survived the words check
    /// and were then explained (by a line, a note or Core): the property
    /// suite's proof that its silence was judged, not vacuous.
    static func judgeCounting(
        docId: String, before: [Paragraph], after: [Paragraph], arrived: [Op], departedLines: [Op],
        aliases: [String: String], witnessLine: (String) -> Op?,
        notes: () -> [MaughamNote], held: () -> [String: Set<String>] = { [:] },
        absences: () -> Set<String>, at: Date
    ) -> (lost: [Lost], explained: Int) {
        func root(_ id: String) -> String { aliases[id] ?? id }
        func hasWords(_ text: String) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        // Words standing, by instance: first where the same paragraph (through
        // the aliases) still shows them, then anywhere.
        var standing: [String: Int] = [:]
        for p in after { standing[p.text, default: 0] += 1 }
        let afterById = Dictionary(after.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        var candidates: [Int] = []
        var matched = Array(repeating: false, count: before.count)
        var instances: [String: Int] = [:]
        func instance(_ p: Paragraph) -> String { root(p.id) + "\u{0}" + p.text }
        for (i, p) in before.enumerated() where hasWords(p.text) {
            if instances[instance(p)] != nil {
                matched[i] = true
            } else if afterById[root(p.id)] == p.text || afterById[p.id] == p.text, standing[p.text, default: 0] > 0 {
                standing[p.text]! -= 1
                matched[i] = true
                instances[instance(p)] = i
            }
        }
        for (i, p) in before.enumerated() where hasWords(p.text) && !matched[i] {
            if instances[instance(p)] != nil { continue }
            instances[instance(p)] = i
            // Typed on: the same paragraph (through the aliases) still holds
            // these words, with more around them (fix round 2: a re-write the
            // fold left unapplied under newer typing that descends from it).
            if let now = afterById[root(p.id)] ?? afterById[p.id], now.contains(p.text) { continue }
            if standing[p.text, default: 0] > 0 {
                standing[p.text]! -= 1
            } else {
                candidates.append(i)
            }
        }
        guard !candidates.isEmpty else { return ([], 0) }
        let surviving = candidates.count

        // The lines that arrived: a removal by a writer who had these words
        // on screen (its witness is the change that showed them), or a
        // change whose writer had them on screen (its `prior`).
        //
        // Only a line that moves the prose explains anything (#170 N1). A
        // note's line (comment, query, suggestion, edit) carries a change on
        // its paragraph too, never order-marked (`Op.markedStepTwo`): read as
        // a change, a comment arriving with a fault would silence the net.
        let arrived = arrived.filter { Deriver.appliesToManuscript($0.kind) }
        let departedLines = departedLines.filter { Deriver.appliesToManuscript($0.kind) }
        var removals: [(removal: Op.Removal, line: Op)] = []
        var seenBy: [String: Set<String>] = [:]
        var changedUntold: Set<String> = []
        for op in arrived {
            for r in op.removed ?? [] { removals.append((r, op)) }
            let told = (op.orderRule ?? 0) >= Op.toldOrderRule
            for change in op.changes {
                if !told { changedUntold.insert(root(change.paragraphId)) }
                if let prior = change.prior {
                    seenBy[root(change.paragraphId), default: []].insert(Deriver.visibleText(prior))
                }
            }
        }
        // Words a line that departed for trust gave the paragraph (RULING-67).
        var departedGave: [String: Set<String>] = [:]
        for op in departedLines {
            for change in op.changes {
                departedGave[root(change.paragraphId), default: []].insert(Deriver.visibleText(change.next))
            }
        }
        func removedHavingSeen(_ p: Paragraph) -> Bool {
            removals.contains { r in
                let names = r.removal.isExact ? r.removal.paragraphId == p.id
                    : root(r.removal.paragraphId) == root(p.id)
                guard names else { return false }
                let witness = r.removal.witness == r.line.opId ? r.line : witnessLine(r.removal.witness)
                return witness?.changes.contains {
                    ($0.paragraphId == p.id || root($0.paragraphId) == root(p.id))
                        && Deriver.visibleText($0.next) == p.text
                } == true
            }
        }
        candidates.removeAll { i in
            let p = before[i]
            return seenBy[root(p.id)]?.contains(p.text) == true || changedUntold.contains(root(p.id))
                || departedGave[root(p.id)]?.contains(p.text) == true || removedHavingSeen(p)
        }
        guard !candidates.isEmpty else { return ([], surviving) }

        let noted = Set(notes().map { note -> String in
            switch note.kind {
            case .replacedVersion(let facts): return facts.replacedText
            case .possibleDuplicate(let facts): return facts.text
            }
        })
        candidates.removeAll { noted.contains(before[$0].text) }
        guard !candidates.isEmpty else { return ([], surviving) }

        let joinHolds = held()
        candidates.removeAll {
            let p = before[$0]
            return (joinHolds[root(p.id)] ?? joinHolds[p.id])?.contains(p.text) == true
        }
        guard !candidates.isEmpty else { return ([], surviving) }

        let absent = absences()
        candidates.removeAll { absent.contains(before[$0].id) || absent.contains(root(before[$0].id)) }

        let standingIds = Set(after.map(\.id))
        let lost = candidates.map { i in
            let p = before[i]
            let previous = before[..<i].reversed().lazy
                .map { standingIds.contains(root($0.id)) ? root($0.id) : $0.id }
                .first { standingIds.contains($0) }
            return Lost(docId: docId, paragraphId: p.id, text: p.text,
                        afterParagraphId: previous, at: at,
                        othersShowingTheWords: after.filter { $0.text == p.text }.count)
        }
        return (lost, surviving - lost.count)
    }
}
