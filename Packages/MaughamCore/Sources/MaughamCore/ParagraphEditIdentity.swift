import Foundation

/// One edit the editor committed, as its delegate let it through.
public struct CommittedEdit: Equatable, Sendable {
    /// UTF-16 offsets into the text before THIS edit (after the edits before
    /// it in the same delivery).
    public var range: Range<Int>
    public var replacement: String
    public var act: Act

    public enum Act: Equatable, Sendable {
        case typing
        case undo
        case redo
        case paste(token: String?)
        case cut(token: String)
        /// A rewrite that keeps every paragraph where it was. With an equal
        /// paragraph count before and after, identity is positional. The
        /// Mac's door checks the claim before asking (`Document
        /// .chooseIdentities`: an equal count, and no edit that could move a
        /// boundary), falling back as `.inconsistent` otherwise, so the
        /// changed-count branch below is not reached from production.
        case inPlace
    }

    public init(range: Range<Int>, replacement: String, act: Act) {
        self.range = range
        self.replacement = replacement
        self.act = act
    }
}

/// Why a delivery's identity was not chosen from its edits. A fallback runs
/// only through one of these, and is counted by it (counts only, never words).
public enum IdentityFallback {
    public enum Reason: String, CaseIterable, Sendable, Error {
        /// The text changed and no edit was reported.
        case noReport
        /// The edits, applied in order to the text before, do not reproduce
        /// the text after (or a range lies outside the text it applies to);
        /// or (the Mac's door) an all-`.inPlace` report changed the paragraph
        /// count or holds an edit that could move a boundary.
        case inconsistent
        /// The paragraphs before do not describe the text before.
        case staleBaseline
        /// The re-split of the edited window disagrees with `ParagraphParser`.
        case parserDisagrees
        /// An act this build cannot choose identity for.
        case unsupportedAct
    }
}

public enum ParagraphEditIdentity {
    public struct Paragraph: Equatable, Sendable {
        public var id: String
        public var text: String
        public init(id: String, text: String) {
            self.id = id
            self.text = text
        }
    }

    public enum Slot: Equatable, Sendable {
        case kept(String)
        case returned(String)
        case new
    }

    /// A paragraph that is gone whose words now stand inside `into`.
    public struct Join: Equatable, Sendable {
        public var from: String
        public var into: String
        public init(from: String, into: String) {
            self.from = from
            self.into = into
        }
    }

    /// The new paragraph at `slots[newIndex]` carries words that were
    /// `from`'s (which kept its identity in an earlier paragraph).
    public struct Split: Equatable, Sendable {
        public var from: String
        public var newIndex: Int
        public init(from: String, newIndex: Int) {
            self.from = from
            self.newIndex = newIndex
        }
    }

    public struct Outcome: Equatable, Sendable {
        /// One per paragraph of the text after, in order.
        public var slots: [Slot]
        /// In the order of the paragraphs before.
        public var absorbed: [Join]
        /// In the order of `newIndex`.
        public var split: [Split]
        public init(slots: [Slot], absorbed: [Join], split: [Split]) {
            self.slots = slots
            self.absorbed = absorbed
            self.split = split
        }
    }

    // MARK: - Memory

    /// What earlier deliveries leave for later ones: the facts a range alone
    /// does not carry. One per editor buffer, owned by its caller (Task 4:
    /// the document's door). `choose` reads and writes it; it is never
    /// shared between buffers.
    ///
    /// Bounds, and what happens past them (never a wrong choice): undo keeps
    /// at most `undoRecordLimit` deliveries and `undoUnitLimit` stored units
    /// and ids, dropping the oldest whole groups (a group that loses its
    /// first record is dropped entire, and one still open is broken: its
    /// undo falls back with `.staleBaseline`); redo keeps at most
    /// `redoLimit` groups and `undoUnitLimit` units (oldest dropped, same
    /// fallback); cut markers at most `cutLimit` tokens and `cutUnitLimit`
    /// units of paragraph text (oldest dropped: its paste is a copy); a burst
    /// tracks at most `burstRangeLimit` typed runs, past which every delivery
    /// of that burst falls back with `.staleBaseline` until `noteBurstEnd()`,
    /// `reseed`, or a new burst (`noteBurstStart`, or the next
    /// `noteTypingResumed`, which never keeps an overflowed one).
    ///
    /// Every fact below is dropped by `reseed` and by a `choose` that fails
    /// (the caller then reseeds from the fallback's answer), but for the
    /// burst's typed runs in paragraphs an outside change left word for
    /// word, which `reseed(_:carryingTypedRunsFrom:…)` keeps. A merge or
    /// `applyExternalText` changes the text outside the door, so the caller
    /// MUST reseed after it. If it forgets, the next `choose` notices only a
    /// change of length or paragraph count, or one touching the window the
    /// last delivery re-split, and then drops everything; an equal-length
    /// change elsewhere goes unseen (identity outside the patches the memory
    /// holds is never read from it, so what it then returns is still the
    /// ids those patches had). A crash loses the memory (it is not
    /// persisted): the next session starts from `init()`, so an undo of a
    /// pre-crash edit falls back.
    public struct Memory: Sendable {
        public init() {}

        public enum ReleaseReason: String, Sendable, CaseIterable {
            case caretLeft
            case burstEnded
        }

        public static let undoRecordLimit = 256
        public static let undoUnitLimit = 1_000_000
        public static let redoLimit = 256
        public static let cutLimit = 16
        public static let cutUnitLimit = 100_000
        public static let burstRangeLimit = 4096

        /// Freshness. Created and replaced by every `choose` that succeeds
        /// with edits (the text length and paragraph count it left, and the
        /// window it re-split, as units at their offset) and by `reseed` (the
        /// count only). Read at the start of the next `choose`: a mismatch
        /// means the text changed outside the door with no `reseed`, and
        /// everything is dropped. It cannot see an equal-length change
        /// outside that window (see above).
        var expectedLength: Int?
        var expectedCount: Int?
        var expectedWindow: (lo: Int, units: [UInt16])?

        /// One delivery as the inverse needs it: in the text, `removedUnits`
        /// at `textLo` became `insertedUnitCount` units; in the paragraph
        /// order, `removedIds` at `idLo` became `insertedIdCount` paragraphs.
        struct Record: Sendable {
            var textLo: Int
            var removedUnits: [UInt16]
            var insertedUnitCount: Int
            var idLo: Int
            var removedIds: [String]
            var insertedIdCount: Int
            /// The cut markers this delivery ended (a paste took them), as
            /// they stood: its undo puts them back.
            var endedCuts: [(token: String, paragraphs: [Paragraph])] = []
            /// The first record of an undo group (set by `pushUndo`).
            var startsGroup = false
            var size: Int { removedUnits.count + removedIds.count }
        }

        /// Undo memory, in groups as the editor's undo manager groups its
        /// actions. Created: a `Record` per successful ordinary delivery,
        /// joining the open group, or starting one after
        /// `noteUndoGroupBoundary()` (and one per redo, a group of its own).
        /// Ended: an undo takes back exactly the newest group, and only if
        /// its range lies inside the patch that group made and its result is
        /// the text the group began from (else `.staleBaseline`: the report
        /// describes no edit that was made); the group moves to `redo`. The
        /// bounds drop the oldest whole groups; `reseed` and a failed
        /// `choose` drop all. An undo of a text no group leads back to
        /// (after `applyExternalText(preserveUndoStack:)`, past the bounds)
        /// falls back with `.staleBaseline`.
        var undo: [Record] = []
        var undoSize = 0
        /// Whether the newest group is still open (the next record joins
        /// it). Closed by `noteUndoGroupBoundary()`, by an undo or redo, and
        /// at `init`.
        var groupOpen = false
        /// The open group lost records to the bounds: its undo cannot be
        /// told, so it falls back, and its later records are not kept.
        /// Ended when the next group starts.
        var groupBroken = false

        /// A group an undo took back: from `before` (the text at `textLo`
        /// and the ids at `idLo` now) to `after` (as they stood before the
        /// undo). Created by an undo; ended by the redo that replays it (it
        /// returns to `undo` as one record), by any ordinary delivery (which
        /// clears it, as the editor's redo stack is cleared), by `reseed` and
        /// by a failed `choose`.
        struct RedoEntry: Sendable {
            var textLo: Int
            var before: [UInt16]
            var after: [UInt16]
            var idLo: Int
            var beforeIds: [String]
            var afterIds: [String]
            /// The cut markers the undo ended, as they stood: the redo puts
            /// them back.
            var endedCuts: [(token: String, paragraphs: [Paragraph])] = []
            var size: Int { before.count + after.count + beforeIds.count + afterIds.count }
        }
        var redo: [RedoEntry] = []
        var redoSize = 0

        /// Cut markers: the paragraphs a cut wholly removed, by its one-use
        /// token. Created by `noteCut` (which `choose` calls for a delivery
        /// that is one `.cut(token:)` edit). Ended by the first delivery
        /// with a `.paste(token:)` edit of that token, matched or not (a
        /// second paste is a copy); by `cutLimit` (oldest first); by
        /// `reseed`; by a failed `choose`. Other deliveries leave it alone,
        /// so a cut, then typing elsewhere, then the paste still moves. An
        /// undo or redo that puts a marked paragraph back on the page ends
        /// its marker (the cut is undone; the clipboard now holds a copy), so
        /// deleting it again and pasting makes a copy. Undo and redo put
        /// back the markers the step they reverse ended: a redone cut is the
        /// standing act again (cut, undo, redo, paste moves), and an undone
        /// paste gives its marker back (cut, paste in the wrong place, undo,
        /// paste elsewhere moves). A
        /// token paste over a selection: each pasted paragraph a marker
        /// matches comes back as the cut paragraph; the replaced paragraph
        /// survives only in a pasted paragraph no marker matched before the
        /// replacement's first break, and otherwise, its words gone, is
        /// removed.
        var cuts: [(token: String, paragraphs: [Paragraph])] = []
        var cutUnits: Int { cuts.reduce(0) { $0 + $1.paragraphs.reduce(0) { $0 + $1.text.utf16.count } } }

        /// The held emptied line: the paragraph a single Backspace/Delete
        /// emptied in place (the edit removed exactly its text), held at the
        /// offset where its text stood. Created by that delivery. Ended by
        /// the very next delivery, whatever it is: if its first edit inserts
        /// text exactly at the held offset, those characters carry the held
        /// id and the paragraph comes back `.returned`; otherwise the hold is
        /// simply dropped, so it can never land on another position after
        /// other edits shift the text. Also ended by `release(reason:)` (the
        /// caret left the line, or the burst ended), `reseed` and a failed
        /// `choose`. While held the paragraph is absent from the page: a
        /// burst flush in that state records its removal like any other
        /// (a later return comes back under the same id).
        struct Held: Sendable {
            var id: String
            var position: Int
        }
        var held: Held?

        /// Burst additions: the runs of text typed since `noteBurstStart`,
        /// as UTF-16 ranges of the current text, kept sorted and merged and
        /// moved through every edit (a run before an edit stays, after it
        /// shifts by the edit's length change, inside it is cut away; the
        /// edit's own insertion is added), an undo's or redo's too (what it
        /// puts back counts as typed). Characters in a run still belong
        /// to their paragraph, but weakly: a paragraph holding a paragraph's
        /// pre-burst characters takes its id before one holding only
        /// characters typed in the burst (b4). Created by
        /// `noteBurstStart(text:)`, or by `noteTypingResumed(text:)` where
        /// none is running. Kept across typing runs, non-typing deliveries,
        /// undo and redo, caret moves and flushes (the whole-branch review's
        /// I2: a broken run must not forget what was typed). Ended by
        /// `noteBurstEnd()`, by a text whose length no longer matches
        /// (`length`), by `reseed` (which `reseed(_:carryingTypedRunsFrom:…)`
        /// follows by carrying the runs in paragraphs the outside change left
        /// alone), by `forgetTheEditorsStack`, by a failed `choose`, and,
        /// once past `burstRangeLimit` runs, by the next
        /// `noteTypingResumed(text:)`.
        ///
        /// Each run carries its **age**, the typing run it was typed in
        /// (`generation` then: 1 at the start, one more at every
        /// `noteTypingResumed` that keeps the burst), so that of two
        /// paragraphs holding only typed characters of one id, the one
        /// holding the oldest takes it: a line typed earlier in the burst is
        /// the paragraph's words, the line typed above it later the new one.
        struct Burst: Sendable {
            var typed: [Range<Int>]
            /// Each run's age, parallel to `typed`.
            var ages: [Int]
            var length: Int
            var overflowed = false
            var generation = 1

            init(typed: [Range<Int>], ages: [Int], length: Int, generation: Int = 1) {
                self.typed = typed
                self.ages = ages
                self.length = length
                self.generation = generation
            }

            mutating func apply(_ range: Range<Int>, insertedCount n: Int) {
                let l = range.lowerBound, e = range.upperBound, delta = n - range.count
                var next: [(Range<Int>, Int)] = []
                next.reserveCapacity(typed.count + 1)
                for (r, age) in zip(typed, ages) {
                    if r.upperBound <= l { next.append((r, age)); continue }
                    if r.lowerBound >= e { next.append(((r.lowerBound + delta)..<(r.upperBound + delta), age)); continue }
                    if r.lowerBound < l { next.append((r.lowerBound..<l, age)) }
                    if r.upperBound > e { next.append(((e + delta)..<(r.upperBound + delta), age)) }
                }
                if n > 0 {
                    // Still sorted: every run kept lies before `l` or after
                    // the insertion.
                    let at = next.firstIndex { $0.0.lowerBound >= l } ?? next.count
                    next.insert((l..<(l + n), generation), at: at)
                }
                var mergedRuns: [Range<Int>] = [], mergedAges: [Int] = []
                for (r, age) in next {
                    if let last = mergedRuns.last, mergedAges.last == age, r.lowerBound <= last.upperBound {
                        mergedRuns[mergedRuns.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
                    } else {
                        mergedRuns.append(r)
                        mergedAges.append(age)
                    }
                }
                typed = mergedRuns
                ages = mergedAges
            }
        }
        var burst: Burst?

        /// **Holds nothing a `reseed` would drop**: no undo or redo record,
        /// no cut, no held line, no burst, no group state, and no freshness
        /// a `choose` left. At most the paragraph count a `reseed` left,
        /// which drops nothing when it misses. Read off the state itself,
        /// so a caller that skips a reseed on a blank memory can never be
        /// told "blank" by a flag that went stale: anything written to the
        /// memory that a reseed would drop (a burst, a cut, a choice, a held
        /// line) makes it false. A boundary, a burst's end or a release on a
        /// blank memory writes nothing a reseed would drop, and leaves it
        /// blank. A stored field added to `Memory` must be named here or in
        /// `ParagraphEditIdentityMemoryBlankTests.storedFields`, which fails
        /// until it is.
        public var isBlank: Bool {
            undo.isEmpty && redo.isEmpty && cuts.isEmpty && held == nil && burst == nil
                && !groupOpen && !groupBroken && expectedLength == nil && expectedWindow == nil
        }

        /// **Forgets one editor's stack**: the undo and redo records, the
        /// open or broken group, the held emptied line and the burst, which
        /// all describe the undo stack and the caret of the editor that made
        /// them. Keeps the cut markers (a cut's token rides the shared
        /// pasteboard to any editor of the same text) and the freshness (it
        /// describes the text, not an editor). The door calls it when the
        /// editor reporting to it changes, so no delivery is judged against
        /// another editor's undo, burst or held line.
        public mutating func forgetTheEditorsStack() {
            let keep = (cuts, expectedLength, expectedCount, expectedWindow)
            self = Memory()
            (cuts, expectedLength, expectedCount, expectedWindow) = keep
        }

        /// Drops everything: call after any text change that did not come
        /// through the door (a merge, `applyExternalText`, a fallback).
        public mutating func reseed(_ paragraphs: [Paragraph]) {
            self = Memory()
            expectedCount = paragraphs.count
        }

        /// Records the paragraphs a cut wholly removed under its token. A
        /// later `.paste(token:)` paragraph whose text is one of them brings
        /// it back once. `choose` calls this itself for a delivery that is
        /// one `.cut(token:)` edit.
        public mutating func noteCut(token: String, paragraphs: [Paragraph]) {
            cuts.removeAll { $0.token == token }
            guard !paragraphs.isEmpty else { return }
            guard paragraphs.reduce(0, { $0 + $1.text.utf16.count }) <= Self.cutUnitLimit else { return }
            cuts.append((token, paragraphs))
            if cuts.count > Self.cutLimit { cuts.removeFirst(cuts.count - Self.cutLimit) }
            while cutUnits > Self.cutUnitLimit { cuts.removeFirst() }
        }

        /// Marks every character of `text` (the text before the burst's
        /// first edit) as pre-burst. Restarts a burst already running.
        public mutating func noteBurstStart(text: String) {
            burst = Burst(typed: [], ages: [], length: text.utf16.count)
        }

        /// **Typing resumes** (the editor's `typingRunStarted`): keeps a
        /// burst already running over a text of `text`'s length, so the runs
        /// typed before a typo fix, a paste, a click away or an undo still
        /// count as typed, and what is typed now is younger (`Burst.ages`);
        /// otherwise (none running, a text of another length, or a burst
        /// past `burstRangeLimit`) starts one over `text`.
        public mutating func noteTypingResumed(text: String) {
            if var running = burst, !running.overflowed, running.length == text.utf16.count {
                running.generation += 1
                burst = running
                return
            }
            noteBurstStart(text: text)
        }

        /// Whether a burst is running (the carrying reseed is asked only
        /// then).
        public var hasBurst: Bool { burst != nil }

        /// Ends the burst record.
        public mutating func noteBurstEnd() {
            burst = nil
        }

        /// **`reseed`, carrying the burst** through a page change that did
        /// not come through the door (a merge, a restore, an accept): each
        /// typed run inside a paragraph whose id stands in `newIds` with
        /// exactly the same text is moved to that paragraph's new place;
        /// runs in a paragraph the change touched, gone, or in the blank
        /// lines between paragraphs are dropped (none left: no burst).
        /// `oldText` / `oldIds` are the
        /// page the burst was measured on (its `length` must be `oldText`'s,
        /// and the parse must give one paragraph per id); otherwise, or with
        /// no burst, or one past `burstRangeLimit`, it is a plain `reseed`.
        /// O(text) for the two parses; asked only where a burst is running.
        public mutating func reseed(
            _ paragraphs: [Paragraph], carryingTypedRunsFrom oldText: String, oldIds: [String],
            to newText: String, newIds: [String], preservesHeldBlankLines heldBlanks: Bool
        ) {
            let carried = burst.flatMap { b in
                Self.carry(b, from: Array(oldText.utf16), oldIds, to: Array(newText.utf16), newIds, heldBlanks)
            }
            reseed(paragraphs)
            burst = carried
        }

        private static func carry(_ b: Burst, from old: [UInt16], _ oldIds: [String],
                                  to new: [UInt16], _ newIds: [String], _ heldBlanks: Bool) -> Burst? {
            guard !b.overflowed, b.length == old.count else { return nil }
            let oldSpans = ParagraphSpans.spans(old, in: 0..<old.count, preservesHeldBlankLines: heldBlanks,
                                                makingText: false)
            let newSpans = ParagraphSpans.spans(new, in: 0..<new.count, preservesHeldBlankLines: heldBlanks,
                                                makingText: false)
            guard oldSpans.count == oldIds.count, newSpans.count == newIds.count else { return nil }
            var placed: [String: Range<Int>] = [:]
            for (id, span) in zip(newIds, newSpans) { placed[id] = span.range }
            var runs: [(Range<Int>, Int)] = []
            for (id, span) in zip(oldIds, oldSpans) {
                let o = span.range
                guard let n = placed[id], n.count == o.count,
                      old[o].elementsEqual(new[n]) else { continue }
                for (r, age) in zip(b.typed, b.ages) where r.lowerBound < o.upperBound && r.upperBound > o.lowerBound {
                    let lo = max(r.lowerBound, o.lowerBound), hi = min(r.upperBound, o.upperBound)
                    runs.append(((lo - o.lowerBound + n.lowerBound)..<(hi - o.lowerBound + n.lowerBound), age))
                }
            }
            guard !runs.isEmpty else { return nil }
            runs.sort { $0.0.lowerBound < $1.0.lowerBound }
            return Burst(typed: runs.map(\.0), ages: runs.map(\.1), length: new.count, generation: b.generation)
        }

        /// Says the next delivery starts a new undo group. Task 4's door
        /// calls it where the editor's undo manager begins a new undoable
        /// action for the text: a typing run the text view coalesces stays
        /// one group (no call between its keystrokes); a paste, a cut, a
        /// drop, a break in coalescing each start one. Records delivered
        /// between two calls form one group, and an undo takes back exactly
        /// one group, replacing exactly the range the group touched. An undo
        /// or redo closes the group by itself.
        ///
        /// Caller errors: an extra boundary splits one editor group in two,
        /// and its undo (whose range is the whole) then falls back, which is
        /// safe. A missed boundary joins two editor groups; the undo of the
        /// later one then replaces only its own range, which differs from
        /// the joined patch and falls back, also safe, with one exception:
        /// when the earlier half touched nothing outside the later half's
        /// range and left the same words there (net-neutral over look-alike
        /// words, e.g. a paragraph deleted and the same words retyped as a
        /// new one), the ranges and words agree and the undo restores the
        /// ids from before the EARLIER half. That one is wrong, so do not
        /// miss a boundary.
        public mutating func noteUndoGroupBoundary() {
            groupOpen = false
        }

        /// Lets go of a held emptied line.
        public mutating func release(reason: ReleaseReason) {
            held = nil
        }

        mutating func dropAll() {
            self = Memory()
        }

        /// Puts markers back as they stood, each replacing its token's.
        mutating func rearm(_ markers: [(token: String, paragraphs: [Paragraph])]) {
            for m in markers {
                cuts.removeAll { $0.token == m.token }
                cuts.append(m)
            }
            if cuts.count > Self.cutLimit { cuts.removeFirst(cuts.count - Self.cutLimit) }
            while cutUnits > Self.cutUnitLimit { cuts.removeFirst() }
        }

        /// Ends the markers of paragraphs that stand on the page; returns
        /// the markers it changed, as they stood.
        mutating func endMarkers(onPage ids: Set<String>) -> [(token: String, paragraphs: [Paragraph])] {
            var changed: [(token: String, paragraphs: [Paragraph])] = []
            var kept: [(token: String, paragraphs: [Paragraph])] = []
            for cut in cuts {
                let left = cut.paragraphs.filter { !ids.contains($0.id) }
                if left.count != cut.paragraphs.count { changed.append(cut) }
                if !left.isEmpty { kept.append((cut.token, left)) }
            }
            cuts = kept
            return changed
        }

        mutating func takeCut(_ token: String) -> [Paragraph]? {
            guard let i = cuts.firstIndex(where: { $0.token == token }) else { return nil }
            return cuts.remove(at: i).paragraphs
        }

        mutating func pushUndo(_ r: Record) {
            var record = r
            record.startsGroup = !groupOpen
            groupOpen = true
            if record.startsGroup { groupBroken = false }
            guard !groupBroken else { return }
            guard record.size <= Self.undoUnitLimit else {
                // Too big to keep: the group it belongs to cannot be undone
                // by records. Its earlier records go too.
                if !record.startsGroup {
                    while let last = undo.popLast() {
                        undoSize -= last.size
                        if last.startsGroup { break }
                    }
                }
                groupBroken = true
                return
            }
            undo.append(record)
            undoSize += record.size
            guard undo.count > Self.undoRecordLimit || undoSize > Self.undoUnitLimit else { return }
            while undo.count > Self.undoRecordLimit || undoSize > Self.undoUnitLimit {
                undoSize -= undo.removeFirst().size
            }
            // Never keep part of a group: one that lost its first record goes
            // whole, and if that was the open one, it is broken.
            while let first = undo.first, !first.startsGroup { undoSize -= undo.removeFirst().size }
            if undo.isEmpty { groupBroken = true }
        }

        mutating func pushRedo(_ entry: RedoEntry) {
            redo.append(entry)
            redoSize += entry.size
            while redo.count > Self.redoLimit || redoSize > Self.undoUnitLimit {
                redoSize -= redo.removeFirst().size
            }
        }

        mutating func popUndo(_ k: Int) {
            for r in undo.suffix(k) { undoSize -= r.size }
            undo.removeLast(k)
        }
    }

    // MARK: - choose

    /// The one function that chooses paragraph identity from the edits the
    /// writer made; it never compares words to decide who is who.
    ///
    /// `before` must be the paragraphs of `beforeText`, in order, each
    /// `text` exactly what `ParagraphParser` reads for that paragraph in the
    /// editor's buffer (the display text the edits apply to), never stored
    /// text that may carry inline anchors such as `¶id` comments; `edits`,
    /// applied in order to `beforeText`, must give `afterText` exactly, or
    /// the delivery falls back by a named reason. Identity is read from which
    /// paragraph each surviving unit came from (`EditIdentityModel`'s header
    /// states the conventions; the generated suite holds this to them):
    /// only a window one paragraph either side of the edits is re-split; a
    /// paragraph there takes the first paragraph-before among its units that
    /// no earlier one took, so the first half of a split keeps the id and the
    /// upper paragraph of a join survives (the lower is `absorbed`); typing
    /// over a range carries the first paragraph it replaced, a pure insertion
    /// carries none; a paragraph with nothing left to take is `.new`, and a
    /// new one holding another's words is a `split` from it. A join or a
    /// split is reported only where written characters (not whitespace or
    /// line breaks) that stood in the paragraph before the delivery stand
    /// in the other (an inherited tag never counts): a paragraph whose characters all went is removed, not
    /// absorbed, whatever its neighbours do (ruled 2026-12-12), since its
    /// notes would follow `absorbed`. When every edit
    /// is `.inPlace` and the count is unchanged, identity is positional.
    /// Several edits in one delivery compose in order, and the text is
    /// re-split once. `memory` adds what the range cannot carry: an undo or
    /// redo returns the paragraphs of the state its undo group began at
    /// (`.returned` for those not in `before`), groups being as the caller
    /// marks them with `noteUndoGroupBoundary()`; a paste of a cut brings back what it cut; a
    /// line emptied and retyped returns; characters typed in a burst give way
    /// to the paragraph's earlier ones at a split. A replacement inherits
    /// the first paragraph it replaces only where it stands, in the real
    /// text after the edit, in the paragraph the edit began in (decided on
    /// the text the edit met, earlier edits of the delivery applied), typed
    /// or pasted alike; a paste with nothing selected inherits
    /// nothing. `before` is checked whole: a paragraph whose text is not its
    /// span of `beforeText`, a count that differs, or an id held twice falls
    /// back with `.staleBaseline`, never a choice on the wrong words. Cost:
    /// the span scan and that check are O(document) per delivery (unit by
    /// unit, no allocation per paragraph); a caller whose cost test needs
    /// less may pass cached spans (a parameter to add then). All identity
    /// work scales with the edited window (an undo also with the records of
    /// the one group it takes back).
    public static func choose(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                              afterText: String, preservesHeldBlankLines: Bool,
                              memory: inout Memory) -> Result<Outcome, IdentityFallback.Reason> {
        choose(before: before, beforeText: beforeText, edits: edits, afterText: afterText,
               preservesHeldBlankLines: preservesHeldBlankLines, memory: &memory,
               windowSplitter: { ParagraphSpans.spans($0, in: $1, preservesHeldBlankLines: $2) })
    }

    /// Splits `units[bounds]` into paragraphs; a test seam for the
    /// `.parserDisagrees` check (production passes `ParagraphSpans.spans`).
    typealias WindowSplitter = ([UInt16], Range<Int>, Bool) -> [ParagraphSpans.Span]

    static func choose(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                       afterText: String, preservesHeldBlankLines heldBlanks: Bool,
                       memory: inout Memory, windowSplitter: WindowSplitter) -> Result<Outcome, IdentityFallback.Reason> {
        let result = chooseAndRemember(before: before, beforeText: beforeText, edits: edits, afterText: afterText,
                                       heldBlanks: heldBlanks, memory: &memory, windowSplitter: windowSplitter)
        if case .failure = result { memory.dropAll() }
        return result
    }

    /// Which units of a replacement inherit the paragraph it replaced, read
    /// on the real text after the edit (`unitAt`): when the character just
    /// before the edit belonged to a paragraph (the edit began inside one),
    /// those standing in the same paragraph as that character; otherwise
    /// (the edit began at a paragraph's start, or in the blank between
    /// paragraphs) those in the first paragraph at or after the edit's
    /// start. So a line break before or after the range that the
    /// replacement completes into a paragraph break counts, and what the
    /// replacement puts beyond a break holds none of the replaced
    /// paragraph's words. A replacement with no line terminator cannot open
    /// a break: all of it inherits, after one scan. Otherwise the cost is a
    /// re-split of the lines around the edit.
    private static func inheritingUnits(_ inserted: [UInt16], at l: Int, beganInside: Bool, heldBlanks: Bool,
                                        unitAt: (Int) -> UInt16?) -> [Bool] {
        guard inserted.contains(where: ParagraphSpans.isNewlineSetMember) else {
            return [Bool](repeating: true, count: inserted.count)
        }
        func isSpace(_ u: UInt16) -> Bool {
            ParagraphSpans.isNewlineSetMember(u) || u == 0x20 || u == 0xA0 || u == 0x1680 || u == 0x3000
                || (0x2000...0x200A).contains(u) || u == 0x202F || u == 0x205F || u == 0x09
        }
        func isTerminator(_ i: Int) -> Bool { unitAt(i).map(ParagraphSpans.isTerminator) ?? false }
        // From the start of the line holding the last written character
        // before the edit, one line further back for context; or, at a
        // paragraph's start, from the edit itself.
        var lo = l
        if beganInside {
            var i = l - 1
            while i >= 0, let u = unitAt(i), isSpace(u) { i -= 1 }
            for _ in 0..<2 {
                while i > 0, !isTerminator(i - 1) { i -= 1 }
                if i > 0 { i -= 1 }
            }
            while i > 0, !isTerminator(i - 1) { i -= 1 }
            lo = max(0, i)
        }
        // To the end of the line holding the first written character after
        // the replacement, so a break the replacement closes is seen.
        var hi = l + inserted.count
        while let u = unitAt(hi), isSpace(u) { hi += 1 }
        while let u = unitAt(hi), !ParagraphSpans.isTerminator(u) { hi += 1 }
        var lines: [UInt16] = []
        lines.reserveCapacity(hi - lo)
        for i in lo..<hi { if let u = unitAt(i) { lines.append(u) } }
        let pieces = ParagraphSpans.spans(lines, in: 0..<lines.count, preservesHeldBlankLines: heldBlanks, makingText: false)
        let anchor = beganInside
            ? pieces.first { $0.range.contains(l - 1 - lo) }
            : pieces.first { $0.range.upperBound > l - lo }
        return (0..<inserted.count).map { anchor?.range.contains(l + $0 - lo) ?? false }
    }

    /// A character that is neither a line break nor blank by the parser's
    /// rule: only these witness a join or a split, and a line holding one
    /// is never blank.
    @inline(__always)
    private static func isWritten(_ u: UInt16) -> Bool {
        !ParagraphSpans.isNewlineSetMember(u) && !ParagraphSpans.isBlankLine([u], 0, 1)
    }

    /// Whether the unit at `i` stands inside a paragraph of the text
    /// `unitAt` reads (not in the blank between paragraphs), exactly as the
    /// whole text's parse would say, by a re-split of only the lines that
    /// decide it: back to the start of the line holding the last written
    /// character at or before `i` (whatever came before such a line, it
    /// opens or keeps a block the same way, and an anchor line flushes it
    /// the same way), so any run of blank and held-blank lines between is
    /// read whole; forward through `i`'s line, its line break, and the next
    /// line (which alone decides whether a block running through `i`'s
    /// line break continues past it). Cost: those lines.
    private static func standsInAParagraph(_ i: Int, heldBlanks: Bool, unitAt: (Int) -> UInt16?) -> Bool {
        guard let u = unitAt(i) else { return false }
        func isTerminator(_ j: Int) -> Bool { unitAt(j).map(ParagraphSpans.isTerminator) ?? false }
        var lo = i
        while lo >= 0, let v = unitAt(lo), !isWritten(v) { lo -= 1 }
        lo = max(lo, 0)
        while lo > 0, !isTerminator(lo - 1) { lo -= 1 }
        var hi = i
        if !ParagraphSpans.isTerminator(u) {
            while let v = unitAt(hi), !ParagraphSpans.isTerminator(v) { hi += 1 }
        }
        // `i`'s line break (a CR LF as one), then the next line.
        if let v = unitAt(hi), ParagraphSpans.isTerminator(v) {
            hi += (v == 0x0D && unitAt(hi + 1) == 0x0A) ? 2 : 1
            while let w = unitAt(hi), !ParagraphSpans.isTerminator(w) { hi += 1 }
        }
        var lines: [UInt16] = []
        lines.reserveCapacity(hi - lo)
        for j in lo..<hi { if let v = unitAt(j) { lines.append(v) } }
        return ParagraphSpans.spans(lines, in: 0..<lines.count, preservesHeldBlankLines: heldBlanks, makingText: false)
            .contains { $0.range.contains(i - lo) }
    }

    /// A unit's owner: `code` >= 0 is an index into `before`; <= -2 an id
    /// that is not in `before` (`foreign[-2 - code]`: a held line or a cut
    /// coming back); -1 none. `age` is 0 for a character not typed in the
    /// burst, else the typing run it was typed in (`Memory.Burst.ages`).
    /// `original` marks a character that stood in that paragraph before
    /// this delivery (not one a replacement inherited, a held line took or
    /// a cut brought back): only these, and of them only written ones
    /// (`isWritten`), witness a join or a split.
    private struct Tag {
        var code: Int32
        var age: Int32
        var original = false
        static let none = Tag(code: -1, age: 0)
    }

    private static func chooseAndRemember(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                                          afterText: String, heldBlanks: Bool, memory: inout Memory,
                                          windowSplitter: WindowSplitter) -> Result<Outcome, IdentityFallback.Reason> {
        let old = Array(beforeText.utf16)
        let new = Array(afterText.utf16)
        if let length = memory.expectedLength, length != old.count { memory.dropAll() }
        if let count = memory.expectedCount, count != before.count { memory.dropAll() }
        if let w = memory.expectedWindow, !sameUnits(old, w.lo, w.units, 0, w.units.count) { memory.dropAll() }
        // Ended by the very next delivery, whatever it is (even one with no
        // edits, or one that falls back).
        let heldLine = memory.held
        memory.held = nil
        let spans = ParagraphSpans.spans(old, in: 0..<old.count, preservesHeldBlankLines: heldBlanks, makingText: false)
        guard spans.count == before.count,
              zip(spans, before).allSatisfy({ ParagraphSpans.spanText(old, $0.range, equals: $1.text) }),
              Set(before.map(\.id)).count == before.count
        else { return .failure(.staleBaseline) }
        let keptAll = Outcome(slots: before.map { .kept($0.id) }, absorbed: [], split: [])
        guard !edits.isEmpty else { return old == new ? .success(keptAll) : .failure(.noReport) }

        let undoing = edits.contains { $0.act == .undo }
        let redoing = edits.contains { $0.act == .redo }
        // An undo or redo is judged with no burst, and moves the burst it
        // met through its edits once it is chosen (`undoOrRedo`): what it
        // takes back of the typed runs goes, what it puts back counts as
        // typed (the whole-branch review's I2).
        var burstThroughTheUndo: Memory.Burst?
        if undoing || redoing {
            let act: CommittedEdit.Act = undoing ? .undo : .redo
            guard !(undoing && redoing), edits.allSatisfy({ $0.act == act }) else { return .failure(.unsupportedAct) }
            if let burst = memory.burst, burst.length == old.count, !burst.overflowed { burstThroughTheUndo = burst }
            memory.burst = nil
        }
        if let burst = memory.burst, burst.length != old.count { memory.burst = nil }
        if memory.burst?.overflowed == true { return .failure(.staleBaseline) }

        var foreign: [String] = []
        func foreignCode(_ id: String) -> Int32 {
            if let i = foreign.firstIndex(of: id) { return -2 - Int32(i) }
            foreign.append(id)
            return -1 - Int32(foreign.count)
        }
        var beforeIdSet: Set<String>?
        func inBefore(_ id: String) -> Bool {
            if beforeIdSet == nil { beforeIdSet = Set(before.map(\.id)) }
            return beforeIdSet!.contains(id)
        }
        func idOf(_ code: Int32) -> String { code >= 0 ? before[Int(code)].id : foreign[Int(-2 - code)] }

        // Rule 0: compose the edits in order inside one dirty region, never
        // copying the text outside it. The region is `old[bLo..<bHi]`
        // replaced by `region`; `regionTags` carries each unit's owner.
        let owner = TagReader(spans: spans, typed: memory.burst?.typed ?? [], ages: memory.burst?.ages ?? [])
        // The age of what this delivery types (0: no burst).
        let typingAge = Int32(memory.burst?.generation ?? 0)
        var bLo = 0, bHi = 0, started = false
        var region: [UInt16] = [], regionTags: [Tag] = []
        var takenCuts: [(token: String, paragraphs: [Paragraph])] = []
        for (k, edit) in edits.enumerated() {
            let currentLength = old.count - (bHi - bLo) + region.count
            let l = edit.range.lowerBound, e = edit.range.upperBound
            guard l >= 0, l <= e, e <= currentLength else { return .failure(.inconsistent) }
            if !started { bLo = l; bHi = l; started = true }
            if l < bLo {
                region.insert(contentsOf: old[l..<bLo], at: 0)
                regionTags.insert(contentsOf: owner.tags(l..<bLo), at: 0)
                bLo = l
            }
            let regionEnd = bLo + region.count
            if e > regionEnd {
                let grow = e - regionEnd
                region.append(contentsOf: old[bHi..<(bHi + grow)])
                regionTags.append(contentsOf: owner.tags(bHi..<(bHi + grow)))
                bHi += grow
            }
            let a = l - bLo, b = e - bLo
            let inserted = Array(edit.replacement.utf16)
            let inherited = regionTags[a..<b].first { $0.code != -1 }.map { Tag(code: $0.code, age: typingAge) } ?? .none
            var insertedTags = [Tag](repeating: inherited, count: inserted.count)
            if inherited.code != -1 {
                // Whether the edit began inside a paragraph is read on the
                // text the edit meets (earlier edits of the delivery
                // applied), never from tags: a line break an earlier edit
                // typed has no tag but can stand inside a paragraph.
                let regionNow = region
                // (Only asked when the replacement could open a break.)
                let beganInside = l > 0 && inserted.contains(where: ParagraphSpans.isNewlineSetMember)
                    && standsInAParagraph(l - 1, heldBlanks: heldBlanks) { i in
                    if i < 0 { return nil }
                    if i < bLo { return old[i] }
                    if i < bLo + regionNow.count { return regionNow[i - bLo] }
                    let o = bHi + i - bLo - regionNow.count
                    return o < old.count ? old[o] : nil
                }
                let tailStart = l + inserted.count, rest = region.count - b
                let inherits = inheritingUnits(inserted, at: l, beganInside: beganInside,
                                               heldBlanks: heldBlanks) { i in
                    if i < 0 { return nil }
                    if i < bLo { return old[i] }
                    if i < l { return region[i - bLo] }
                    if i < tailStart { return inserted[i - l] }
                    if i < tailStart + rest { return region[b + i - tailStart] }
                    let o = bHi + i - tailStart - rest
                    return o < old.count ? old[o] : nil
                }
                for u in inserted.indices where !inherits[u] { insertedTags[u] = .none }
            }
            if k == 0, let h = heldLine, edit.range.isEmpty, l == h.position, !inserted.isEmpty,
               edit.act.mayTakeAHeldLine, !inBefore(h.id) {
                insertedTags = [Tag](repeating: Tag(code: foreignCode(h.id), age: 0), count: inserted.count)
            }
            if case .paste(let token?) = edit.act, var pool = memory.takeCut(token) {
                takenCuts.append((token, pool))
                for piece in ParagraphSpans.spans(inserted, in: 0..<inserted.count, preservesHeldBlankLines: heldBlanks) {
                    guard let m = pool.firstIndex(where: { $0.text.utf16.elementsEqual(piece.text.utf16) }) else { continue }
                    let id = pool.remove(at: m).id
                    guard !inBefore(id) else { continue }
                    let code = foreignCode(id)
                    for u in piece.range { insertedTags[u] = Tag(code: code, age: 0) }
                }
            }
            region.replaceSubrange(a..<b, with: inserted)
            regionTags.replaceSubrange(a..<b, with: insertedTags)
        }
        guard new.count == old.count - (bHi - bLo) + region.count,
              sameUnits(new, 0, old, 0, bLo),
              sameUnits(new, bLo, region, 0, region.count),
              sameUnits(new, bLo + region.count, old, bHi, old.count - bHi)
        else { return .failure(.inconsistent) }

        // Rule 1: re-split only a window of one paragraph either side of
        // the paragraphs the edits reached; outside it every paragraph is
        // where it was and keeps its id.
        let count = spans.count
        var lowIdx = 0, highIdx = count - 1
        if count > 0 {
            let i0 = owner.firstEnding(atOrAfter: bLo) ?? count - 1
            let i1 = owner.lastStarting(atOrBefore: bHi) ?? 0
            lowIdx = max(0, i0 - 1)
            highIdx = min(count - 1, max(i0, i1) + 1)
        }
        let lo = (count == 0 || lowIdx == 0) ? 0 : spans[lowIdx].range.lowerBound
        let hi = (count == 0 || highIdx == count - 1) ? old.count : spans[highIdx].range.upperBound
        // The window holds the region by construction; were it ever not to,
        // the split cannot be trusted, so it falls back rather than trap.
        guard lo <= bLo, bHi <= hi else { return .failure(.parserDisagrees) }
        let window = Array(old[lo..<bLo]) + region + Array(old[bHi..<hi])
        let windowTags = owner.tags(lo..<bLo) + regionTags + owner.tags(bHi..<hi)
        let pieces = windowSplitter(window, 0..<window.count, heldBlanks)
        let reference = ParagraphParser.parse(String(decoding: window, as: UTF16.self),
                                              preservesHeldBlankLines: heldBlanks)
        guard reference.map(\.text) == pieces.map(\.text) else { return .failure(.parserDisagrees) }

        let prefix = lowIdx
        let suffix = count == 0 ? 0 : count - 1 - highIdx
        let windowIndices: ClosedRange<Int>? = count > 0 ? lowIdx...highIdx : nil

        // Which owners each new paragraph in the window holds, in order.
        // `witnessed`: the owners whose own written characters (not
        // inherited ones, and not whitespace or line breaks) stand in it, which alone report a join into it or a split from
        // it, in order (`witnessOrdered`).
        // `ordered`: its owners in unit order; `youngest`: each owner's
        // oldest unit's age in it; `oldest`: each owner's oldest age in any.
        var ordered: [[Int32]] = [], youngest: [[Int32: Int32]] = [], oldest: [Int32: Int32] = [:]
        var witnessOrdered: [[Int32]] = [], witnessed: [Set<Int32>] = []
        for piece in pieces {
            var all: [Int32] = [], ages: [Int32: Int32] = [:], witness: [Int32] = []
            var seenWitness = Set<Int32>()
            for u in piece.range where windowTags[u].code != -1 {
                let t = windowTags[u]
                if let a = ages[t.code] { ages[t.code] = min(a, t.age) } else { ages[t.code] = t.age; all.append(t.code) }
                if t.original, isWritten(window[u]), seenWitness.insert(t.code).inserted { witness.append(t.code) }
            }
            for (code, age) in ages { oldest[code] = min(oldest[code] ?? age, age) }
            ordered.append(all)
            youngest.append(ages)
            witnessOrdered.append(witness)
            witnessed.append(seenWitness)
        }

        if undoing || redoing {
            let result = undoOrRedo(undoing: undoing, before: before, old: old, edit: (bLo, bHi - bLo, region),
                                    pieces: pieces.count, prefix: prefix, suffix: suffix, windowIndices: windowIndices,
                                    witnessed: witnessed, newCount: new.count, window: (lo, window), memory: &memory)
            if case .success = result, var burst = burstThroughTheUndo {
                for edit in edits { burst.apply(edit.range, insertedCount: edit.replacement.utf16.count) }
                burst.length = new.count
                if burst.typed.count > Memory.burstRangeLimit { burst.overflowed = true }
                memory.burst = burst
            }
            return result
        }

        let record = Memory.Record(textLo: bLo, removedUnits: Array(old[bLo..<bHi]), insertedUnitCount: region.count,
                                   idLo: prefix, removedIds: windowIndices.map { before[$0].map(\.id) } ?? [],
                                   insertedIdCount: pieces.count, endedCuts: takenCuts)
        func remember(_ outcome: Outcome) -> Result<Outcome, IdentityFallback.Reason> {
            memory.redo.removeAll()
            memory.redoSize = 0
            memory.pushUndo(record)
            if var burst = memory.burst {
                for edit in edits { burst.apply(edit.range, insertedCount: edit.replacement.utf16.count) }
                burst.length = new.count
                if burst.typed.count > Memory.burstRangeLimit { burst.overflowed = true }
                memory.burst = burst
            }
            memory.expectedLength = new.count
            memory.expectedCount = outcome.slots.count
            memory.expectedWindow = (lo, window)
            return .success(outcome)
        }

        if edits.allSatisfy({ $0.act == .inPlace }), prefix + pieces.count + suffix == count {
            return remember(keptAll)
        }

        // Rules 2 and 5: each paragraph in the window takes the first owner
        // among its units that no earlier one took (the first half of a
        // split, the upper paragraph of a join) and that no other paragraph
        // holds older units of (pre-burst before typed, an older typing run
        // before a younger: `Memory.Burst.ages`; b4, I2); then, if it has
        // none, the first among all its units that no earlier one took; one
        // with nothing left is new.
        func usable(_ code: Int32) -> Bool { code >= 0 || !inBefore(idOf(code)) }
        var taken = Set<Int32>()
        var claims = [Int32?](repeating: nil, count: pieces.count)
        for j in pieces.indices {
            if let c = ordered[j].first(where: { usable($0) && !taken.contains($0) && youngest[j][$0] == oldest[$0] }) {
                claims[j] = c
                taken.insert(c)
            }
        }
        for j in pieces.indices where claims[j] == nil {
            if let c = ordered[j].first(where: { usable($0) && !taken.contains($0) }) {
                claims[j] = c
                taken.insert(c)
            }
        }
        var slots: [Slot] = before[0..<prefix].map { .kept($0.id) }
        slots += claims.map { claim in
            guard let claim else { return .new }
            return claim >= 0 ? .kept(before[Int(claim)].id) : .returned(idOf(claim))
        }
        if suffix > 0 { slots += before[(highIdx + 1)...].map { .kept($0.id) } }

        var absorbed: [Join] = []
        if let windowIndices {
            for k in windowIndices where !taken.contains(Int32(k)) {
                // Only where some of its own characters survive: one whose
                // characters all went is removed, not absorbed (its notes
                // must not land where none of its words did). A paragraph
                // holding an untaken one's units always took a paragraph
                // itself (it could have taken this one).
                guard let j = witnessed.firstIndex(where: { $0.contains(Int32(k)) }), let into = claims[j] else { continue }
                absorbed.append(Join(from: before[k].id, into: idOf(into)))
            }
        }
        var split: [Split] = []
        for (j, claim) in claims.enumerated() where claim == nil {
            // Only from a paragraph whose own characters stand in it.
            if let t = witnessOrdered[j].first { split.append(Split(from: idOf(t), newIndex: prefix + j)) }
        }

        // What this delivery leaves for later ones.
        if edits.count == 1, let windowIndices {
            let r = edits[0].range
            if case .cut(let token) = edits[0].act {
                memory.noteCut(token: token, paragraphs: windowIndices.filter {
                    spans[$0].range.lowerBound >= r.lowerBound && spans[$0].range.upperBound <= r.upperBound
                }.map { before[$0] })
            }
            if edits[0].act == .typing, edits[0].replacement.isEmpty,
               let i = windowIndices.first(where: { spans[$0].range == r }), !taken.contains(Int32(i)) {
                memory.held = Memory.Held(id: before[i].id, position: r.lowerBound)
            }
        }
        return remember(Outcome(slots: slots, absorbed: absorbed, split: split))
    }

    /// An undo returns the paragraphs of the state its group began at; a
    /// redo returns those of the group the last undo took back. Either must
    /// stand inside the patch it takes back and give that patch's text, or
    /// the report describes no edit that was made: `.staleBaseline`.
    private static func undoOrRedo(undoing: Bool, before: [Paragraph], old: [UInt16],
                                   edit: (lo: Int, length: Int, units: [UInt16]),
                                   pieces: Int, prefix: Int, suffix: Int, windowIndices: ClosedRange<Int>?,
                                   witnessed: [Set<Int32>], newCount: Int, window: (lo: Int, units: [UInt16]),
                                   memory: inout Memory) -> Result<Outcome, IdentityFallback.Reason> {
        let currentIds = before.map(\.id)
        // The editor's undo (redo) replaces exactly the range its group
        // touched; any other range describes no edit that was made.
        func exactly(_ lo: Int, _ count: Int) -> Bool { lo == edit.lo && edit.length == count }
        var ids: [String]
        if undoing {
            guard !memory.groupBroken, let start = memory.undo.lastIndex(where: \.startsGroup) else {
                return .failure(.staleBaseline)
            }
            let records = memory.undo[start...]
            guard let text = Restored(records.map { ($0.textLo, $0.removedUnits, $0.insertedUnitCount) }, current: old),
                  exactly(text.lo, text.currentCount),
                  samePatch(old, (text.lo, text.currentCount, text.base), edit),
                  let order = Restored(records.map { ($0.idLo, $0.removedIds, $0.insertedIdCount) }, current: currentIds)
            else { return .failure(.staleBaseline) }
            ids = Array(currentIds[0..<order.lo]) + order.base + Array(currentIds[(order.lo + order.currentCount)...])
            guard ids.count == prefix + pieces + suffix, Set(ids).count == ids.count else { return .failure(.staleBaseline) }
            for r in records.reversed() { memory.rearm(r.endedCuts) }
            let ended = memory.endMarkers(onPage: Set(ids))
            memory.popUndo(records.count)
            memory.pushRedo(Memory.RedoEntry(
                textLo: text.lo, before: text.base, after: Array(old[text.lo..<(text.lo + text.currentCount)]),
                idLo: order.lo, beforeIds: order.base,
                afterIds: Array(currentIds[order.lo..<(order.lo + order.currentCount)]), endedCuts: ended))
        } else {
            guard let entry = memory.redo.last,
                  exactly(entry.textLo, entry.before.count),
                  entry.textLo + entry.before.count <= old.count,
                  sameUnits(old, entry.textLo, entry.before, 0, entry.before.count),
                  entry.idLo + entry.beforeIds.count <= currentIds.count,
                  Array(currentIds[entry.idLo..<(entry.idLo + entry.beforeIds.count)]) == entry.beforeIds,
                  samePatch(old, (entry.textLo, entry.before.count, entry.after), edit)
            else { return .failure(.staleBaseline) }
            ids = Array(currentIds[0..<entry.idLo]) + entry.afterIds
                + Array(currentIds[(entry.idLo + entry.beforeIds.count)...])
            guard ids.count == prefix + pieces + suffix, Set(ids).count == ids.count else { return .failure(.staleBaseline) }
            memory.rearm(entry.endedCuts)
            let ended = memory.endMarkers(onPage: Set(ids))
            memory.redo.removeLast()
            memory.redoSize -= entry.size
            memory.groupOpen = false
            memory.pushUndo(Memory.Record(textLo: entry.textLo, removedUnits: entry.before,
                                          insertedUnitCount: entry.after.count, idLo: entry.idLo,
                                          removedIds: entry.beforeIds, insertedIdCount: entry.afterIds.count,
                                          endedCuts: ended))
        }
        guard ids.count == prefix + pieces + suffix, Set(ids).count == ids.count else { return .failure(.staleBaseline) }
        let beforeSet = Set(currentIds)
        let afterSet = Set(ids)
        let slots: [Slot] = ids.map { beforeSet.contains($0) ? .kept($0) : .returned($0) }
        // A paragraph that leaves gives way to the piece its words now stand
        // in. The undo stands inside its patch, so only paragraphs in the
        // window can leave.
        var absorbed: [Join] = []
        if let windowIndices {
            for k in windowIndices where !afterSet.contains(before[k].id) {
                guard let j = witnessed.firstIndex(where: { $0.contains(Int32(k)) }) else { continue }
                absorbed.append(Join(from: before[k].id, into: ids[prefix + j]))
            }
        }
        memory.groupOpen = false
        memory.held = nil
        memory.burst = nil
        memory.expectedLength = newCount
        memory.expectedCount = ids.count
        memory.expectedWindow = window
        return .success(Outcome(slots: slots, absorbed: absorbed, split: []))
    }

    /// The text (or order) as it stood before some records, over the one
    /// region they changed: `base` there then, `currentCount` elements of
    /// the current sequence at `lo` now. Built from the records' removed
    /// elements alone: the bounds forward, then the content backward from
    /// the current sequence.
    private struct Restored<T: Equatable> {
        var lo: Int
        var base: [T]
        var currentCount: Int

        init?(_ records: [(lo: Int, removed: [T], insertedCount: Int)], current: [T]) {
            guard let first = records.first else { return nil }
            var lo = first.lo, baseCount = 0, currentCount = 0
            var started = false
            for r in records {
                let l = r.lo, e = r.lo + r.removed.count
                if !started {
                    lo = l; baseCount = e - l; currentCount = e - l; started = true
                } else {
                    if l < lo { baseCount += lo - l; currentCount += lo - l; lo = l }
                    if e > lo + currentCount {
                        let grow = e - (lo + currentCount)
                        baseCount += grow; currentCount += grow
                    }
                }
                currentCount += r.insertedCount - r.removed.count
            }
            guard lo >= 0, currentCount >= 0, lo + currentCount <= current.count else { return nil }
            var content = Array(current[lo..<(lo + currentCount)])
            for r in records.reversed() {
                let offset = r.lo - lo
                guard offset >= 0, offset + r.insertedCount <= content.count else { return nil }
                content.replaceSubrange(offset..<(offset + r.insertedCount), with: r.removed)
            }
            guard content.count == baseCount else { return nil }
            self.lo = lo
            self.base = content
            self.currentCount = currentCount
        }
    }

    /// Whether two patches of `old` (each: `length` units at `lo` replaced
    /// by `units`) give the same text.
    private static func samePatch(_ old: [UInt16], _ a: (lo: Int, length: Int, units: [UInt16]),
                                  _ b: (lo: Int, length: Int, units: [UInt16])) -> Bool {
        guard a.units.count - a.length == b.units.count - b.length else { return false }
        let x = min(a.lo, b.lo), y = max(a.lo + a.length, b.lo + b.length)
        guard x >= 0, y <= old.count else { return false }
        func patched(_ p: (lo: Int, length: Int, units: [UInt16])) -> [UInt16] {
            Array(old[x..<p.lo]) + p.units + Array(old[(p.lo + p.length)..<y])
        }
        return patched(a) == patched(b)
    }

    /// `a[aFrom..<aFrom+n] == b[bFrom..<bFrom+n]`, unit for unit.
    private static func sameUnits(_ a: [UInt16], _ aFrom: Int, _ b: [UInt16], _ bFrom: Int, _ n: Int) -> Bool {
        guard n > 0 else { return true }
        guard aFrom >= 0, bFrom >= 0, aFrom + n <= a.count, bFrom + n <= b.count else { return false }
        return a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                memcmp(pa.baseAddress! + aFrom, pb.baseAddress! + bFrom, n * MemoryLayout<UInt16>.stride) == 0
            }
        }
    }

    /// Which paragraph before owns a unit of the text before, and whether
    /// it was typed in the burst.
    private struct TagReader {
        let spans: [ParagraphSpans.Span]
        let typed: [Range<Int>]
        let ages: [Int]

        /// The first paragraph ending at or after `offset`.
        func firstEnding(atOrAfter offset: Int) -> Int? {
            var lo = 0, hi = spans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if spans[mid].range.upperBound >= offset { hi = mid } else { lo = mid + 1 }
            }
            return lo < spans.count ? lo : nil
        }

        /// The last paragraph starting at or before `offset`.
        func lastStarting(atOrBefore offset: Int) -> Int? {
            var lo = 0, hi = spans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if spans[mid].range.lowerBound <= offset { lo = mid + 1 } else { hi = mid }
            }
            return lo > 0 ? lo - 1 : nil
        }

        func tags(_ r: Range<Int>) -> [Tag] {
            var out = [Tag](repeating: .none, count: r.count)
            guard !r.isEmpty else { return out }
            var lo = 0, hi = spans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if spans[mid].range.upperBound > r.lowerBound { hi = mid } else { lo = mid + 1 }
            }
            var i = lo
            while i < spans.count, spans[i].range.lowerBound < r.upperBound {
                let s = max(spans[i].range.lowerBound, r.lowerBound), e = min(spans[i].range.upperBound, r.upperBound)
                for p in s..<e {
                    out[p - r.lowerBound].code = Int32(i)
                    out[p - r.lowerBound].original = true
                }
                i += 1
            }
            // The typed runs are sorted and disjoint: start at the first
            // one ending after the range begins.
            lo = 0; hi = typed.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if typed[mid].upperBound > r.lowerBound { hi = mid } else { lo = mid + 1 }
            }
            var t = lo
            while t < typed.count, typed[t].lowerBound < r.upperBound {
                for p in max(typed[t].lowerBound, r.lowerBound)..<min(typed[t].upperBound, r.upperBound) {
                    out[p - r.lowerBound].age = Int32(ages[t])
                }
                t += 1
            }
            return out
        }
    }
}

extension CommittedEdit.Act {
    /// Whether text this act inserts at a held emptied line takes it back.
    var mayTakeAHeldLine: Bool {
        switch self {
        case .typing, .paste: return true
        case .undo, .redo, .cut, .inPlace: return false
        }
    }
}
