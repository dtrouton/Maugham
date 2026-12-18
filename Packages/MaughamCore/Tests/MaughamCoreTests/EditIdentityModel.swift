import Foundation
@testable import MaughamCore

/// An independent model of `ParagraphEditIdentity.choose` and its `Memory`,
/// for the generated suite. It shares no code with `choose` or
/// `ParagraphSpans`, and it never compares words to decide who is who: it
/// carries an identity tag on every UTF-16 unit, applies the edits to the
/// tagged units, re-splits the result with the real `ParagraphParser`, and
/// reads each paragraph's identity off its tags. Where `choose` keeps
/// compact records, the model keeps whole tagged states.
///
/// Conventions (the design's, with the decisions marked DECIDED):
/// 1. Every unit inside a paragraph before the delivery carries that
///    paragraph's id as its tag; units between paragraphs carry none.
/// 2. The edits apply in order, to the tagged units, inside one delivery;
///    tags persist across the edits of a delivery and the text is re-split
///    once, at the end.
/// 3. Inserted units carry no tag. DECIDED (ruled 2026-12-12): a
///    replacement of a non-empty range carries the first tag among the
///    units it replaces (a2, d1, d2), but only the units that stand, in the
///    whole text after the edit, in the paragraph the edit began in (fix
///    rounds 1–3): the one holding the unit before the edit when that unit
///    stood in a paragraph of the text the edit met, else the first
///    paragraph from the edit on. Inherited units are never original
///    (rules 5 and 6), so a split is reported only for words that were
///    there. Typed or
///    pasted alike; a paste with nothing selected replaces nothing and
///    inherits nothing (ruled: a pasted copy is new).
/// 3a. `before` must be the paragraphs the parser reads in the text, word
///    for word, each id once; otherwise `.staleBaseline`.
/// 4. Each paragraph after, in order, takes the first tag among its strong
///    units that no earlier paragraph took; then each paragraph still
///    without one takes the first untaken tag among all its units. No tag
///    left → new. Without a burst every tag is strong and this is Task 1's
///    rule: the first half of a split keeps the id, the upper paragraph of a
///    join survives, the first of two claimants keeps an identity, no id
///    appears twice. A paragraph pasted whole at another's start is new
///    (ruled 2026-12-12).
/// 5. A before id no paragraph took is absorbed into the first paragraph
///    holding one of its ORIGINAL WRITTEN units (ones that stood in it
///    before the delivery, never inherited ones, and neither whitespace nor
///    a line break), when that paragraph took an id; with none left it is
///    removed (absent from the outcome), whatever happened around it
///    (ruled 2026-12-12).
/// 6. A new paragraph holding any original written unit is a split from
///    the id of its first one.
/// 7. All edits `.inPlace` and the paragraph count unchanged → positional.
///    DECIDED: with a changed count `.inPlace` follows 1–6.
/// The facts a range does not carry, on tags:
/// 8. Undo/redo. The model keeps every state a delivery left (its units,
///    each unit's identity, and its paragraphs' ids), newest last, at most
///    `Memory.undoRecordLimit` deliveries back, and marks the state each undo
///    group began at (`noteUndoGroupBoundary`; an undo or redo closes the
///    group). An undo restores the newest group's base state, only if it
///    gives that state's words and leaves every unit outside its range the
///    very unit the base holds there (it takes back what the group did,
///    where the group did it); the state it undid becomes the redo, which a
///    redo restores on the same terms; otherwise `.staleBaseline`. An ordinary
///    delivery clears redo. Slots are that state's ids (`.returned` for ids
///    not in `before`); a before id gone is absorbed into the paragraph its
///    units now stand in; there are no splits. An undo or redo is judged
///    with no burst; once it succeeds, a burst running over its text is
///    moved through its edits (what it puts back is burst-typed: the
///    whole-branch review's I2). A delivery mixing undo or redo with other acts is
///    `.unsupportedAct`. An undo or redo that puts a parked cut paragraph
///    (9) back on the page unparks it.
/// 9. Cut. A delivery that is one `.cut(token:)` edit parks, under the
///    token, the ids and texts of the paragraphs whose units it removed
///    entirely. The first delivery with a `.paste(token:)` edit of that
///    token takes the parked list (matched or not): each paragraph of the
///    pasted text, in order, whose text is a parked paragraph's (first
///    unused) gets that id as a strong tag on its units, unless the id is in
///    `before`. At most `Memory.cutLimit` tokens, oldest dropped.
/// 10. Held line. A delivery that is one `.typing` edit with an empty
///    replacement whose range is exactly a before paragraph's units parks
///    that id at the edit's offset. The next delivery always unparks it; if
///    its first edit is a `.typing` or `.paste` insertion of text exactly at
///    that offset, the inserted units carry the id as a strong tag (unless it
///    is in `before`). `release` unparks it.
/// 11. Burst. `noteBurstStart(text:)` marks every unit pre-burst (age 0)
///    and starts typing run 1; `noteTypingResumed(text:)` keeps a burst
///    whose ages match the text's length and starts the next typing run,
///    else starts a burst. A unit inserted while the burst runs is
///    burst-typed with the age of the typing run under way, and stays so
///    through later deliveries until `noteBurstEnd`. A burst-typed unit's
///    tag is weak, of its age; an inherited tag (3) is weak, of the run's
///    age, while a burst runs. Rules 2 and 5 then read: each paragraph
///    takes the first id among its units that no earlier one took and that
///    no other paragraph holds older units of (its oldest age the id's
///    oldest anywhere); then, if none, the first among all its units no
///    earlier one took. DECIDED: the lead's "burst-typed ones have none"
///    holds for the split decision only: a weak tag still lets a paragraph
///    made only of burst text keep its id from keystroke to keystroke (b3
///    typed in one burst), and gives way only to a paragraph holding the
///    same id's pre-burst units (b4), or ones typed in an older run (I2); a
///    join keeps the upper paragraph whatever its words' age.
/// 12. A failed delivery and `reseed` forget all of 8–11 (the carrying
///    reseed keeps the burst ages of each unit in a paragraph whose
///    id stands again with the very same text, at its new place); so does a delivery
///    whose text or ids are not the state the last one left (stricter than
///    `choose`, which sees only length, count and the last window; the
///    generator always reseeds, so the two never meet there).
struct EditIdentityModel {
    typealias Paragraph = ParagraphEditIdentity.Paragraph
    typealias Outcome = ParagraphEditIdentity.Outcome
    typealias Reason = IdentityFallback.Reason

    struct State {
        var units: [UInt16]
        /// The paragraphs' ids; nil for one minted after this state was
        /// left (filled from the next delivery's `before`).
        var ids: [String?]
        /// Each unit's identity: a number given when the unit was inserted
        /// and kept while it stands (an undo puts the base's units back).
        var serials: [Int]
        /// The state an undo group began at.
        var isBase = false
        /// What the group that left this state touched, since its base:
        /// each unit it put in, and each place between units where it took
        /// some out (`touchedPlaces` has one more entry than `units`).
        var touchedUnits: [Bool] = []
        var touchedPlaces: [Bool] = []
        /// The cut markers the delivery (or redo) that left this state
        /// ended, as they stood: undoing it puts them back.
        var endedCuts: [(token: String, paragraphs: [(id: String, text: String)])] = []
        /// On a state the redo stack holds: the markers the undo that took
        /// it back ended, which its redo puts back.
        var rearmOnRedo: [(token: String, paragraphs: [(id: String, text: String)])] = []

        /// The span from the first thing the group touched to the last.
        var touchedSpan: Range<Int>? {
            let units = touchedUnits.indices.filter { touchedUnits[$0] }
            let places = touchedPlaces.indices.filter { touchedPlaces[$0] }
            let lows = (units.first.map { [$0] } ?? []) + (places.first.map { [$0] } ?? [])
            let highs = (units.last.map { [$0 + 1] } ?? []) + (places.last.map { [$0] } ?? [])
            guard let lo = lows.min(), let hi = highs.max() else { return nil }
            return lo..<hi
        }
    }
    struct Tag: Equatable {
        var id: String
        /// 0: not typed in the burst; else the typing run it was typed in.
        var age: Int
        /// The character stood in paragraph `id` before this delivery:
        /// only such characters show a join or a split.
        var original = false
    }

    var history: [State] = []
    var redo: [State] = []
    var cuts: [(token: String, paragraphs: [(id: String, text: String)])] = []
    var held: (id: String, position: Int)?
    /// Each unit's age in the burst (0 pre-burst), and the typing run now
    /// under way.
    var burstTyped: [Int]?
    var burstGeneration = 1
    var nextSerial = 0
    /// The next delivery starts an undo group.
    var boundaryPending = true
    /// For each paragraph the last delivery left, the before ids whose
    /// written characters survive in it, read from unit serials (a unit
    /// older than the delivery, and the paragraph it stood in when the
    /// delivery began), never from tags: the generated suites' join
    /// invariant, independent of how the tags mark `original`.
    var lastSurvivors: [[String]] = []

    /// Not whitespace (`CharacterSet.whitespaces`) and not a line break
    /// (`CharacterSet.newlines`): only such characters witness a join or a
    /// split. A lone surrogate half is part of a written character.
    static func isWritten(_ u: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(u) else { return true }
        return !CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    // MARK: - the Task 1 surface: one delivery, no memory

    static func expected(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                         afterText: String, held: Bool) -> Outcome? {
        var model = EditIdentityModel()
        return try? model.deliver(before: before, beforeText: beforeText, edits: edits,
                                  afterText: afterText, heldBlanks: held).get()
    }

    /// The join invariant: every join's paragraph has characters of its own
    /// standing in the paragraph it joined. Nil when it holds.
    func joinWithoutWitness(_ outcome: Outcome) -> String? {
        for join in outcome.absorbed {
            guard let j = outcome.slots.firstIndex(where: { slot in
                switch slot { case .kept(let id), .returned(let id): return id == join.into; case .new: return false }
            }), j < lastSurvivors.count, lastSurvivors[j].contains(join.from) else {
                return "\(join.from) joined \(join.into) with none of its characters there"
            }
        }
        return nil
    }

    // MARK: - the memory's calls

    mutating func reseed() { self = EditIdentityModel() }
    mutating func noteBurstStart(text: String) {
        burstTyped = [Int](repeating: 0, count: text.utf16.count)
        burstGeneration = 1
    }
    mutating func noteBurstEnd() { burstTyped = nil }
    mutating func noteTypingResumed(text: String) {
        if let flags = burstTyped, flags.count == text.utf16.count { burstGeneration += 1; return }
        noteBurstStart(text: text)
    }
    /// `reseed`, keeping the flags of units in paragraphs that stand again,
    /// by id, word for word (rule 12).
    mutating func reseed(carryingFrom oldText: String, oldIds: [String], to newText: String, newIds: [String],
                         heldBlanks: Bool) {
        var carried: [Int]?
        let generation = burstGeneration
        let old = Array(oldText.utf16), new = Array(newText.utf16)
        if let flags = burstTyped, flags.count == old.count,
           let oldRanges = Self.locate(ParagraphParser.parse(oldText, preservesHeldBlankLines: heldBlanks).map(\.text), in: old),
           let newRanges = Self.locate(ParagraphParser.parse(newText, preservesHeldBlankLines: heldBlanks).map(\.text), in: new),
           oldRanges.count == oldIds.count, newRanges.count == newIds.count {
            var next = [Int](repeating: 0, count: new.count)
            for (k, o) in oldRanges.enumerated() {
                guard let j = newIds.firstIndex(of: oldIds[k]), Array(old[o]) == Array(new[newRanges[j]]) else { continue }
                for (i, u) in o.enumerated() where flags[u] > 0 { next[newRanges[j].lowerBound + i] = flags[u] }
            }
            if next.contains(where: { $0 > 0 }) { carried = next }
        }
        reseed()
        burstTyped = carried
        if carried != nil { burstGeneration = generation }
    }
    mutating func release() { held = nil }
    mutating func noteUndoGroupBoundary() { boundaryPending = true }
    private mutating func fresh(_ n: Int) -> [Int] {
        defer { nextSerial += n }
        return Array(nextSerial..<(nextSerial + n))
    }

    // MARK: - one delivery

    mutating func deliver(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                          afterText: String, heldBlanks: Bool) -> Result<Outcome, Reason> {
        let result = deliverOrFail(before: before, beforeText: beforeText, edits: edits,
                                   afterText: afterText, heldBlanks: heldBlanks)
        if case .failure = result { self = EditIdentityModel() }
        return result
    }

    private mutating func deliverOrFail(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                                        afterText: String, heldBlanks: Bool) -> Result<Outcome, Reason> {
        var units = Array(beforeText.utf16)
        let beforeIds = before.map(\.id)
        if var top = history.last {
            if top.units == units, top.ids.count == beforeIds.count,
               zip(top.ids, beforeIds).allSatisfy({ $0 == nil || $0 == $1 }) {
                top.ids = beforeIds
                history[history.count - 1] = top
            } else {
                self = EditIdentityModel()
            }
        }
        // A held line is ended by the very next delivery, whatever it is.
        let parked = held
        held = nil
        // `before` must be the paragraphs the parser reads in the text, word
        // for word and in order, each id once.
        let beforeTexts = ParagraphParser.parse(beforeText, preservesHeldBlankLines: heldBlanks).map(\.text)
        guard beforeTexts.count == before.count,
              zip(beforeTexts, before).allSatisfy({ Array($0.utf16) == Array($1.text.utf16) }),
              Set(beforeIds).count == beforeIds.count,
              let beforeRanges = Self.locate(beforeTexts, in: units) else { return .failure(.staleBaseline) }
        guard !edits.isEmpty else {
            return units == Array(afterText.utf16)
                ? .success(Outcome(slots: beforeIds.map { .kept($0) }, absorbed: [], split: []))
                : .failure(.noReport)
        }
        let undoing = edits.contains { $0.act == .undo }, redoing = edits.contains { $0.act == .redo }
        var burstThroughTheUndo: [Int]?
        if undoing || redoing {
            guard !(undoing && redoing), edits.allSatisfy({ $0.act == (undoing ? .undo : .redo) }) else {
                return .failure(.unsupportedAct)
            }
            if let flags = burstTyped, flags.count == units.count { burstThroughTheUndo = flags }
            burstTyped = nil
        }
        if let flags = burstTyped, flags.count != units.count { burstTyped = nil }
        if history.isEmpty {
            history = [State(units: units, ids: beforeIds, serials: fresh(units.count),
                             touchedUnits: [Bool](repeating: false, count: units.count),
                             touchedPlaces: [Bool](repeating: false, count: units.count + 1))]
        }
        // The group this delivery belongs to: the open one, or a new one.
        let top = history[history.count - 1]
        var touchedUnits = boundaryPending ? [Bool](repeating: false, count: units.count) : top.touchedUnits
        var touchedPlaces = boundaryPending ? [Bool](repeating: false, count: units.count + 1) : top.touchedPlaces
        var takenCuts: [(token: String, paragraphs: [(id: String, text: String)])] = []
        var serials = history[history.count - 1].serials
        // Which before paragraph each unit standing now belongs to, by serial.
        var stoodIn: [Int: String] = [:]
        for (k, r) in beforeRanges.enumerated() { for u in r { stoodIn[serials[u]] = before[k].id } }
        let bursting = burstTyped != nil
        let inBefore = Set(beforeIds)
        // Units left alone at either end: before the first edit's start, and
        // after the end of the edit that reaches nearest the text's end.
        var untouchedHead = units.count, untouchedTail = units.count

        var tags = [Tag?](repeating: nil, count: units.count)
        for (k, r) in beforeRanges.enumerated() {
            for u in r { tags[u] = Tag(id: before[k].id, age: burstTyped?[u] ?? 0, original: true) }
        }
        var flags = burstTyped
        for (k, edit) in edits.enumerated() {
            guard edit.range.lowerBound >= 0, edit.range.upperBound <= units.count,
                  edit.range.lowerBound <= edit.range.upperBound else { return .failure(.inconsistent) }
            let inserted = Array(edit.replacement.utf16)
            let inherited = tags[edit.range].compactMap { $0 }.first.map { Tag(id: $0.id, age: bursting ? burstGeneration : 0) }
            var insertedTags = [Tag?](repeating: inherited, count: inserted.count)
            if inherited != nil, !inserted.isEmpty {
                // The replacement carries the replaced paragraph only as far
                // as the paragraph the edit began in reaches in the whole
                // text after the edit: the one holding the unit before the
                // edit, if that unit stood in a paragraph of the text this
                // edit met (the whole of it parsed); at a paragraph's start,
                // the first paragraph from the edit on.
                let l = edit.range.lowerBound
                let met = ParagraphParser.parse(String(decoding: units, as: UTF16.self),
                                                preservesHeldBlankLines: heldBlanks).map(\.text)
                let metRanges = Self.locate(met, in: units) ?? []
                let beganInside = l > 0 && metRanges.contains { $0.contains(l - 1) }
                var post = units
                post.replaceSubrange(edit.range, with: inserted)
                let texts = ParagraphParser.parse(String(decoding: post, as: UTF16.self),
                                                  preservesHeldBlankLines: heldBlanks).map(\.text)
                let ranges = Self.locate(texts, in: post) ?? []
                let anchor = beganInside
                    ? ranges.first { $0.contains(l - 1) }
                    : ranges.first { $0.upperBound > l }
                for u in inserted.indices where !(anchor?.contains(l + u) ?? false) { insertedTags[u] = nil }
            }
            var takesHeld = edit.act == .typing
            if case .paste = edit.act { takesHeld = true }
            if k == 0, let parked, takesHeld, edit.range.isEmpty, edit.range.lowerBound == parked.position,
               !inserted.isEmpty, !inBefore.contains(parked.id) {
                insertedTags = [Tag?](repeating: Tag(id: parked.id, age: 0), count: inserted.count)
            }
            if case .paste(let token?) = edit.act, let i = cuts.firstIndex(where: { $0.token == token }) {
                var pool = cuts.remove(at: i).paragraphs
                takenCuts.append((token: token, paragraphs: pool))
                let texts = ParagraphParser.parse(edit.replacement, preservesHeldBlankLines: heldBlanks).map(\.text)
                if let ranges = Self.locate(texts, in: inserted) {
                    for (text, r) in zip(texts, ranges) {
                        guard let m = pool.firstIndex(where: { Array($0.text.utf16) == Array(text.utf16) }) else { continue }
                        let id = pool.remove(at: m).id
                        guard !inBefore.contains(id) else { continue }
                        for u in r { insertedTags[u] = Tag(id: id, age: 0) }
                    }
                }
            }
            untouchedHead = min(untouchedHead, edit.range.lowerBound)
            untouchedTail = min(untouchedTail, units.count - edit.range.upperBound)
            units.replaceSubrange(edit.range, with: inserted)
            serials.replaceSubrange(edit.range, with: fresh(inserted.count))
            touchedUnits.replaceSubrange(edit.range, with: [Bool](repeating: true, count: inserted.count))
            let l = edit.range.lowerBound, e = edit.range.upperBound
            if inserted.isEmpty {
                touchedPlaces.replaceSubrange(l...e, with: [true])
            } else {
                touchedPlaces.replaceSubrange(l...e, with: [touchedPlaces[l]]
                    + [Bool](repeating: false, count: inserted.count - 1) + [touchedPlaces[e]])
            }
            tags.replaceSubrange(edit.range, with: insertedTags)
            flags?.replaceSubrange(edit.range, with: [Int](repeating: burstGeneration, count: inserted.count))
        }
        guard units == Array(afterText.utf16) else { return .failure(.inconsistent) }
        let afterTexts = ParagraphParser.parse(afterText, preservesHeldBlankLines: heldBlanks).map(\.text)
        guard let afterRanges = Self.locate(afterTexts, in: units) else { return .failure(.parserDisagrees) }
        lastSurvivors = afterRanges.map { r in
            var w: [String] = []
            for u in r where Self.isWritten(units[u]) {
                if let id = stoodIn[serials[u]], !w.contains(id) { w.append(id) }
            }
            return w
        }

        if undoing || redoing {
            // The undo (redo) must give the words of the state it goes back
            // (forward) to, and leave every unit outside its range the very
            // unit that state holds there: it takes back what the group did,
            // where the group did it.
            let current = history[history.count - 1]
            func takesBack(_ target: State, span: Range<Int>?) -> Bool {
                let n = current.serials.count, m = target.serials.count
                return target.units == units
                    && span == untouchedHead..<(n - untouchedTail)
                    && untouchedHead <= m && untouchedTail <= m - untouchedHead
                    && current.serials[..<untouchedHead] == target.serials[..<untouchedHead]
                    && current.serials[(n - untouchedTail)...] == target.serials[(m - untouchedTail)...]
            }
            let restored: State
            if undoing {
                // The undo replaces exactly what the group touched.
                guard let b = history.indices.dropLast().last(where: { history[$0].isBase }),
                      takesBack(history[b], span: current.touchedSpan) else { return .failure(.staleBaseline) }
                restored = history[b]
            } else {
                // The redo replaces, in the text the undo left, exactly what
                // the group had touched.
                guard let target = redo.last,
                      takesBack(target, span: target.touchedSpan.map {
                          $0.lowerBound..<($0.upperBound - target.units.count + current.units.count)
                      }) else { return .failure(.staleBaseline) }
                restored = target
            }
            let ids = restored.ids.compactMap { $0 }
            guard ids.count == afterRanges.count, Set(ids).count == ids.count else { return .failure(.staleBaseline) }
            // Markers: put back what the reversed step ended, then end those
            // whose paragraphs stand on the page again.
            if undoing {
                let b = history.indices.dropLast().last(where: { history[$0].isBase })!
                for state in history[(b + 1)...].reversed() { rearm(state.endedCuts) }
                var undone = current
                undone.rearmOnRedo = endMarkers(onPage: ids)
                redo.append(undone)
                history.removeSubrange((b + 1)...)
            } else {
                let target = redo.removeLast()
                rearm(target.rearmOnRedo)
                history[history.count - 1].isBase = true
                var next = target
                next.isBase = false
                next.rearmOnRedo = []
                next.endedCuts = endMarkers(onPage: ids)
                history.append(next)
            }
            boundaryPending = true
            var absorbed: [ParagraphEditIdentity.Join] = []
            for id in beforeIds where !ids.contains(id) {
                guard let j = afterRanges.firstIndex(where: { r in
                    r.contains { tags[$0]?.id == id && tags[$0]?.original == true && Self.isWritten(units[$0]) }
                }) else { continue }
                absorbed.append(.init(from: id, into: ids[j]))
            }
            trim()
            if var carried = burstThroughTheUndo {
                for edit in edits {
                    carried.replaceSubrange(edit.range, with: [Int](repeating: burstGeneration, count: edit.replacement.utf16.count))
                }
                burstTyped = carried
            }
            return .success(Outcome(slots: ids.map { inBefore.contains($0) ? .kept($0) : .returned($0) },
                                    absorbed: absorbed, split: []))
        }

        burstTyped = flags
        func leave(_ ids: [String?], _ outcome: Outcome) -> Result<Outcome, Reason> {
            redo.removeAll()
            if boundaryPending { history[history.count - 1].isBase = true; boundaryPending = false }
            history.append(State(units: units, ids: ids, serials: serials, touchedUnits: touchedUnits,
                                 touchedPlaces: touchedPlaces, endedCuts: takenCuts))
            trim()
            return .success(outcome)
        }
        if edits.allSatisfy({ $0.act == .inPlace }), afterRanges.count == before.count {
            return leave(beforeIds, Outcome(slots: beforeIds.map { .kept($0) }, absorbed: [], split: []))
        }

        // Per paragraph, its tags in unit order. A paragraph claims the
        // first id among its units no other paragraph holds older units
        // of, then the first among all.
        var tagged: [[Tag]] = [], witness: [[String]] = []
        for r in afterRanges {
            var t: [Tag] = [], w: [String] = []
            for u in r {
                guard let tag = tags[u] else { continue }
                t.append(tag)
                if tag.original, Self.isWritten(units[u]), !w.contains(tag.id) { w.append(tag.id) }
            }
            tagged.append(t)
            witness.append(w)
        }

        // An id's oldest age in each paragraph, and in any.
        func age(_ id: String, in j: Int) -> Int { tagged[j].filter { $0.id == id }.map(\.age).min()! }
        func oldest(_ id: String) -> Int {
            tagged.indices.compactMap { j in tagged[j].contains { $0.id == id } ? age(id, in: j) : nil }.min()!
        }
        var taken = Set<String>()
        var owner = [String?](repeating: nil, count: afterRanges.count)
        for j in afterRanges.indices {
            if let id = tagged[j].map(\.id).first(where: { !taken.contains($0) && age($0, in: j) == oldest($0) }) {
                owner[j] = id; taken.insert(id)
            }
        }
        for j in afterRanges.indices where owner[j] == nil {
            if let id = tagged[j].first(where: { !taken.contains($0.id) })?.id { owner[j] = id; taken.insert(id) }
        }
        let slots: [ParagraphEditIdentity.Slot] = owner.map { id in
            guard let id else { return .new }
            return inBefore.contains(id) ? .kept(id) : .returned(id)
        }
        var absorbed: [ParagraphEditIdentity.Join] = []
        // Joins and splits only where the paragraph's own characters stand.
        for id in beforeIds where !taken.contains(id) {
            guard let j = witness.firstIndex(where: { $0.contains(id) }), let into = owner[j] else { continue }
            absorbed.append(.init(from: id, into: into))
        }
        var split: [ParagraphEditIdentity.Split] = []
        for j in afterRanges.indices where owner[j] == nil {
            if let first = witness[j].first { split.append(.init(from: first, newIndex: j)) }
        }

        if edits.count == 1 {
            let r = edits[0].range
            if case .cut(let token) = edits[0].act {
                cuts.removeAll { $0.token == token }
                let whole = beforeRanges.indices.filter {
                    beforeRanges[$0].lowerBound >= r.lowerBound && beforeRanges[$0].upperBound <= r.upperBound
                }
                let parkedUnits = whole.reduce(0) { $0 + before[$1].text.utf16.count }
                if !whole.isEmpty, parkedUnits <= ParagraphEditIdentity.Memory.cutUnitLimit {
                    cuts.append((token, whole.map { (before[$0].id, before[$0].text) }))
                }
                if cuts.count > ParagraphEditIdentity.Memory.cutLimit { cuts.removeFirst() }
                while cuts.reduce(0, { $0 + $1.paragraphs.reduce(0) { $0 + $1.text.utf16.count } })
                        > ParagraphEditIdentity.Memory.cutUnitLimit { cuts.removeFirst() }
            }
            if edits[0].act == .typing, edits[0].replacement.isEmpty,
               let k = beforeRanges.firstIndex(of: r), !taken.contains(before[k].id) {
                held = (before[k].id, r.lowerBound)
            }
        }
        return leave(owner, Outcome(slots: slots, absorbed: absorbed, split: split))
    }

    private mutating func rearm(_ markers: [(token: String, paragraphs: [(id: String, text: String)])]) {
        for m in markers {
            cuts.removeAll { $0.token == m.token }
            cuts.append(m)
        }
        if cuts.count > ParagraphEditIdentity.Memory.cutLimit { cuts.removeFirst(cuts.count - ParagraphEditIdentity.Memory.cutLimit) }
        while cuts.reduce(0, { $0 + $1.paragraphs.reduce(0) { $0 + $1.text.utf16.count } })
                > ParagraphEditIdentity.Memory.cutUnitLimit { cuts.removeFirst() }
    }

    private mutating func endMarkers(onPage ids: [String]) -> [(token: String, paragraphs: [(id: String, text: String)])] {
        var changed: [(token: String, paragraphs: [(id: String, text: String)])] = []
        var kept: [(token: String, paragraphs: [(id: String, text: String)])] = []
        for cut in cuts {
            let left = cut.paragraphs.filter { !ids.contains($0.id) }
            if left.count != cut.paragraphs.count { changed.append(cut) }
            if !left.isEmpty { kept.append((token: cut.token, paragraphs: left)) }
        }
        cuts = kept
        return changed
    }

    private mutating func trim() {
        let limit = ParagraphEditIdentity.Memory.undoRecordLimit + 1
        if history.count > limit { history.removeFirst(history.count - limit) }
    }

    /// Each paragraph's units, found in order: the first place at or after
    /// the end of the one before where its text stands, a `\n` in the text
    /// standing for any one line terminator in the units (CR LF together,
    /// or one of LF, CR, NEL, LS, PS). Nothing between two paragraphs can
    /// hold a paragraph's first non-blank character.
    static func locate(_ texts: [String], in units: [UInt16]) -> [Range<Int>]? {
        func isTerminator(_ u: UInt16) -> Bool { [0x0A, 0x0D, 0x85, 0x2028, 0x2029].contains(u) }
        /// The end of `needle` read from `s`, or nil where it does not stand.
        func match(_ needle: [UInt16], at s: Int) -> Int? {
            var k = s
            for t in needle {
                guard k < units.count else { return nil }
                if t == 0x0A {
                    guard isTerminator(units[k]) else { return nil }
                    k += (units[k] == 0x0D && k + 1 < units.count && units[k + 1] == 0x0A) ? 2 : 1
                } else {
                    guard units[k] == t else { return nil }
                    k += 1
                }
            }
            return k
        }
        var cursor = 0
        var out: [Range<Int>] = []
        for text in texts {
            let needle = Array(text.utf16)
            guard !needle.isEmpty else { return nil }
            var found: Range<Int>?
            var s = cursor
            while s < units.count {
                if let end = match(needle, at: s) { found = s..<end; break }
                s += 1
            }
            guard let range = found else { return nil }
            out.append(range)
            cursor = range.upperBound
        }
        return out
    }
}
