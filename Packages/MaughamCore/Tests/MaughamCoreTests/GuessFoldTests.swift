import XCTest
@testable import MaughamCore

/// Recorded, not guessed, plan 2a Task 3: the fold reads the word matcher's
/// guess marks (`Op.guessed`, `Op.Removal.guess`, `Op.Removal.into`) on a
/// rule-5 line and tells the writer instead of staying silent (design part
/// 2, RULING-72, M9-OL-058; D4). A note on a guessed id is stale for
/// `.guessed` until answered; a guessed removal's notes follow its likely
/// successor while it stands; the crossing duplicate through the fallback is
/// a guessed copy ("This paragraph may appear twice."); a guessed removal
/// that covers with no successor standing is listed. Nothing writes the marks
/// yet (Task 7), so the lines are built by hand. Every rule is a function of
/// the sorted lines: each test derives every input order.
final class GuessFoldTests: XCTestCase {

    // MARK: - Builders (toy text)

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String?, String)] = [], seq: [String]? = nil,
        removed: [Op.Removal]? = nil, created: [String]? = nil, restored: [String]? = nil,
        guessed: [String]? = nil, rule: Int? = Op.currentOrderRule
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, removed: removed, orderRule: rule,
           created: created, restored: restored, guessed: guessed)
    }

    /// A note on `pid` captured over `captured`.
    private func note(_ n: Int, on pid: String, captured: String) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: "mac-a", session: "s", kind: .claudeComment,
           changes: [Op.ParagraphChange(paragraphId: pid, prior: captured, next: "")],
           provenance: Op.Provenance(annotationBody: "note \(n)"))
    }

    /// The writer's answer at line `n` to the note created at line `noteAt`.
    private func answer(_ n: Int, _ kind: OpKind = .claudeArchive, to noteAt: Int) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: "mac-a", session: "s", kind: kind, changes: [],
           provenance: Op.Provenance(sourceAnnotationId: u(noteAt)))
    }

    private func guessRemoval(_ pid: String, witness: Int, into: String? = nil) -> Op.Removal {
        Op.Removal(paragraphId: pid, witness: u(witness), into: into, guess: true)
    }

    /// "It was late." | "Rain." | "Morning came.", minted at line 1.
    private func mint() -> Op {
        line(1, .bootstrap,
             changes: [("pppp", nil, "It was late."), ("qqqq", nil, "Rain."), ("rrrr", nil, "Morning came.")],
             seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"])
    }

    /// The fallback at line `n`: it could not pair "Rain." with the new words,
    /// so it removes "Rain." (a guess, having seen line `witness`'s words) and
    /// mints "ssss" for "Rain fell hard." (guessed). `into` names the
    /// matcher's likely successor.
    private func fallbackRain(_ n: Int, witness: Int = 1, into: String? = "ssss", device: String = "mac-a") -> Op {
        line(n, device: device, changes: [("ssss", nil, "Rain fell hard.")], seq: ["pppp", "ssss", "rrrr"],
             removed: [guessRemoval("qqqq", witness: witness, into: into)], created: ["ssss"], guessed: ["ssss"])
    }

    private let both: [([Op]) -> Deriver.DerivedState] = [Deriver.derive, Deriver.deriveWithSequenceFallback]

    /// Derives `ops` in every input order by both derives, asserts one state
    /// per derive, and answers `derive(ops:)`'s.
    @discardableResult
    private func everyOrder(_ ops: [Op], file: StaticString = #filePath, line: UInt = #line) -> Deriver.DerivedState {
        for derive in both {
            let want = derive(ops)
            for order in JoinSplitFoldTests.orders(ops) {
                XCTAssertEqual(derive(order), want, "input order \(order.map { $0.opId.suffix(2) })",
                               file: file, line: line)
            }
        }
        return Deriver.derive(ops: ops)
    }

    /// The notes of `ops`, checked equal in every input order and by both
    /// aggregation spellings.
    private func notes(_ ops: [Op], file: StaticString = #filePath, line: UInt = #line) -> [String: Annotation] {
        let want = AnnotationAggregation.allAnnotations(ops: ops)
        for order in JoinSplitFoldTests.orders(ops) {
            XCTAssertEqual(AnnotationAggregation.allAnnotations(ops: order), want, file: file, line: line)
        }
        let state = Deriver.deriveWithSequenceFallback(ops: ops)
        XCTAssertEqual(AnnotationAggregation.allAnnotations(ops: ops, paragraphs: state.paragraphs, homes: state.homes),
                       want, "both spellings agree", file: file, line: line)
        return Dictionary(uniqueKeysWithValues: want.map { ($0.id, $0) })
    }

    /// Maugham's notes on `ops`, the same in every input order.
    private func maughamNotes(_ ops: [Op], file: StaticString = #filePath, line: UInt = #line) -> [MaughamNote] {
        let want = MaughamNotes.derive(ops: ops, state: Deriver.deriveWithSequenceFallback(ops: ops), docId: "d_test")
        for order in JoinSplitFoldTests.orders(ops) {
            XCTAssertEqual(MaughamNotes.derive(ops: order, state: Deriver.deriveWithSequenceFallback(ops: order),
                                               docId: "d_test").map(\.id),
                           want.map(\.id), file: file, line: line)
        }
        return want
    }

    private func render(_ s: Deriver.DerivedState) -> [String] {
        s.sequence.map { s.paragraphs[$0] ?? "<missing \($0)>" }
    }

    // MARK: - A guessed id's notes

    func test_aNoteOnAGuessedIdIsStaleWithTheGuessReason() throws {
        // The fallback paired "Rain." with "Rain fell." by likeness (a guess).
        let likeness = line(3, changes: [("qqqq", "Rain.", "Rain fell.")], guessed: ["qqqq"])
        let before = note(2, on: "qqqq", captured: "Rain.")
        let after = note(4, on: "qqqq", captured: "Rain fell.")
        let onLate = note(5, on: "pppp", captured: "It was late.")
        var byId = notes([mint(), before, likeness, after, onLate])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "qqqq", "a guess moves nothing in place")
        XCTAssertEqual(byId[u(2)]?.staleReason, .guessed, "created before the guess: Maugham had to guess")
        XCTAssertNil(byId[u(4)]?.staleReason, "created after the guessing line: not stale")
        XCTAssertNil(byId[u(5)]?.staleReason, "another paragraph: untouched")

        // Answered after the guess: the guess reason clears (on every device:
        // the answer is a line), leaving the words' own change.
        byId = notes([mint(), before, likeness, answer(6, to: 2)])
        XCTAssertEqual(byId[u(2)]?.status, .archived)
        XCTAssertEqual(byId[u(2)]?.staleReason, .textChanged)
        // A reopen after the guess is an answer too: the writer acted on it.
        byId = notes([mint(), before, likeness, answer(6, to: 2), answer(7, .annotationReopen, to: 2)])
        XCTAssertEqual(byId[u(2)]?.status, .open)
        XCTAssertEqual(byId[u(2)]?.staleReason, .textChanged)
        // An answer before the guess does not: the note was not looked at since.
        byId = notes([mint(), before, answer(3, to: 2), line(4, changes: [("qqqq", "Rain.", "Rain fell.")],
                                                              guessed: ["qqqq"])])
        XCTAssertEqual(byId[u(2)]?.staleReason, .guessed, "answered before the guess")

        // The words unchanged by the guess: still stale for the guess alone.
        byId = notes([mint(), before, line(3, changes: [("qqqq", "Rain.", "Rain.")], guessed: ["qqqq"])])
        XCTAssertEqual(byId[u(2)]?.staleReason, .guessed)

        // The mark read only on a rule-5 line.
        byId = notes([mint(), before, line(3, changes: [("qqqq", "Rain.", "Rain fell.")], guessed: ["qqqq"],
                                           rule: Op.wordsOnlyReMintRule)])
        XCTAssertEqual(byId[u(2)]?.staleReason, .textChanged, "a mark below rule 5 is no mark")
    }

    func test_guessMarksBesideAJoinOnOneLine() throws {
        // One line joins "Rain." into "It was late." (the writer's act) and
        // marks the survivor's identity a guess.
        let both = line(4, changes: [("pppp", "It was late.", "It was late. Rain.")], seq: ["pppp", "rrrr"],
                        removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "pppp")], guessed: ["pppp"])
        let byId = notes([mint(), note(2, on: "qqqq", captured: "Rain."), note(3, on: "pppp", captured: "It was late."),
                          both])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "pppp")
        XCTAssertEqual(byId[u(2)]?.staleReason, .joined, "a join first")
        XCTAssertEqual(byId[u(3)]?.paragraphId, "pppp")
        XCTAssertEqual(byId[u(3)]?.staleReason, .guessed, "the survivor's identity was guessed")
        let state = everyOrder([mint(), both])
        XCTAssertEqual(render(state), ["It was late. Rain.", "Morning came."])
        XCTAssertEqual(state.guessedRemovals, [])
        XCTAssertEqual(state.guessedCopies, [])
    }

    // MARK: - A guessed removal's successor

    func test_aGuessedRemovalWithASuccessorCarriesItsNotes() throws {
        let onRain = note(2, on: "qqqq", captured: "Rain.")
        var state = everyOrder([mint(), onRain, fallbackRain(3)])
        XCTAssertEqual(render(state), ["It was late.", "Rain fell hard.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "ssss")
        XCTAssertEqual(state.homes.cause(of: "qqqq"), .guessed)
        XCTAssertEqual(state.guessedRemovals, [], "a successor stands")
        XCTAssertEqual(state.guessedCopies, [])
        var byId = notes([mint(), onRain, fallbackRain(3)])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "ssss", "the note follows the likely successor")
        XCTAssertEqual(byId[u(2)]?.staleReason, .guessed)
        XCTAssertEqual(byId[u(2)]?.status, .open)
        // Answered after the guess: still on the successor, the guess reason gone.
        byId = notes([mint(), onRain, fallbackRain(3), answer(4, .annotationStet, to: 2)])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "ssss")
        XCTAssertEqual(byId[u(2)]?.staleReason, .textChanged)
        // A note created on "Rain." after the guessing line (a device that had
        // not seen it) is moved by the guess all the same: stale for it.
        byId = notes([mint(), fallbackRain(3), note(4, on: "qqqq", captured: "Rain.")])
        XCTAssertEqual(byId[u(4)]?.paragraphId, "ssss")
        XCTAssertEqual(byId[u(4)]?.staleReason, .guessed)

        // The successor later leaves (the writer deletes it): the notes go
        // back to "Rain.", listed as taken out by a guess (Restore brings it
        // back with them).
        let deleteSuccessor = line(4, seq: ["pppp", "rrrr"], removed: [Op.Removal(paragraphId: "ssss", witness: u(3))])
        state = everyOrder([mint(), fallbackRain(3), deleteSuccessor])
        XCTAssertEqual(render(state), ["It was late.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")
        XCTAssertEqual(state.guessedRemovals, [GuessedRemoval(paragraphId: "qqqq", text: "Rain.", cause: u(3))])
        byId = notes([mint(), onRain, fallbackRain(3), deleteSuccessor])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "qqqq")

        // The successor joined into another paragraph: the notes follow on.
        let joinSuccessor = line(4, changes: [("pppp", "It was late.", "It was late. Rain fell hard.")],
                                 seq: ["pppp", "rrrr"],
                                 removed: [Op.Removal(paragraphId: "ssss", witness: u(3), into: "pppp")])
        state = everyOrder([mint(), fallbackRain(3), joinSuccessor])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp")
        XCTAssertEqual(state.guessedRemovals, [])
        byId = notes([mint(), onRain, fallbackRain(3), joinSuccessor])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "pppp")
        XCTAssertEqual(byId[u(2)]?.staleReason, .joined, "a join first")

        // The successor guessed away again on a later line: the chain goes on,
        // and an answer between the two guesses does not settle the second.
        let again = line(5, changes: [("tttt", nil, "Rain fell harder.")], seq: ["pppp", "tttt", "rrrr"],
                         removed: [guessRemoval("ssss", witness: 3, into: "tttt")], created: ["tttt"], guessed: ["tttt"])
        state = everyOrder([mint(), fallbackRain(3), again])
        XCTAssertEqual(render(state), ["It was late.", "Rain fell harder.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "tttt")
        XCTAssertEqual(state.homes.home(of: "ssss"), "tttt")
        byId = notes([mint(), onRain, fallbackRain(3), answer(4, .annotationStet, to: 2), again])
        XCTAssertEqual(byId[u(2)]?.paragraphId, "tttt")
        XCTAssertEqual(byId[u(2)]?.staleReason, .guessed, "answered before the second guess")
        byId = notes([mint(), onRain, fallbackRain(3), again, answer(6, .annotationStet, to: 2)])
        XCTAssertEqual(byId[u(2)]?.staleReason, .textChanged)

        // A guessed removal the other device's unseen edit undid (RULING-68)
        // moves nothing: "Rain." stands with its notes. Words that differ
        // raise no copy, named as the successor or not (fix round 1, I4).
        let unseen = line(4, device: "mac-b", changes: [("qqqq", "Rain.", "Rain, again.")])
        state = everyOrder([mint(), fallbackRain(3), unseen])
        XCTAssertEqual(render(state), ["It was late.", "Rain, again.", "Rain fell hard.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")
        XCTAssertNil(state.homes.cause(of: "qqqq"))
        XCTAssertEqual(state.guessedRemovals, [])
        XCTAssertEqual(state.guessedCopies, [])
        XCTAssertEqual(state.guessCrossings, ["qqqq"], "a crossing the memo watches")
        XCTAssertEqual(everyOrder([mint(), fallbackRain(3, into: nil), unseen]).guessedCopies, [])
    }

    func test_aGuessedRemovalIntoItselfOrInACycleMovesNothing() {
        // Two guessed removals into each other: neither stands, so neither
        // has a successor standing: both are listed (Restore each).
        let start = line(1, .bootstrap, changes: [("pppp", nil, "One."), ("qqqq", nil, "Two.")],
                         seq: ["pppp", "qqqq"], created: ["pppp", "qqqq"])
        let cross = line(2, seq: [], removed: [guessRemoval("pppp", witness: 1, into: "qqqq"),
                                               guessRemoval("qqqq", witness: 1, into: "pppp")])
        let state = everyOrder([start, cross])
        XCTAssertEqual(render(state), [])
        XCTAssertEqual(state.homes.home(of: "pppp"), "pppp")
        XCTAssertEqual(state.guessedRemovals, [GuessedRemoval(paragraphId: "pppp", text: "One.", cause: u(2)),
                                               GuessedRemoval(paragraphId: "qqqq", text: "Two.", cause: u(2))])
        let selfInto = line(2, seq: ["qqqq"], removed: [guessRemoval("pppp", witness: 1, into: "pppp")])
        XCTAssertEqual(everyOrder([start, selfInto]).guessedRemovals,
                       [GuessedRemoval(paragraphId: "pppp", text: "One.", cause: u(2))])
    }

    // MARK: - The crossing duplicate (M9-OL-058)

    /// "Alpha." | "Beta." | "Gamma." | "Delta.", minted at line 1.
    private func book() -> Op {
        line(1, .bootstrap,
             changes: [("aaaa", nil, "Alpha."), ("bbbb", nil, "Beta."), ("gggg", nil, "Gamma."), ("dddd", nil, "Delta.")],
             seq: ["aaaa", "bbbb", "gggg", "dddd"], created: ["aaaa", "bbbb", "gggg", "dddd"])
    }

    /// The ops of `CrossingIdenticalEditsTests`' control, with the marks:
    /// Mac A saves "Beta, again." through the door and later its Gamma edit;
    /// Mac C saves "Gamma, again." and then its Beta edit reaches the
    /// fallback, which cannot pair "Beta, again." (bigram margin) and so
    /// removes Beta's id (a guess, witnessed by the bootstrap) and mints
    /// "bbb2" (guessed). `aFirst`: A's Beta line sorts before C's fallback.
    private func crossing(aFirst: Bool, into: String? = nil) -> (a: [Op], c: [Op]) {
        let (aBeta, cGamma, cFallback, aGamma) = aFirst ? (2, 3, 4, 5) : (4, 2, 3, 5)
        let a = [line(aBeta, changes: [("bbbb", "Beta.", "Beta, again.")]),
                 line(aGamma, changes: [("gggg", "Gamma.", "Gamma, again.")])]
        let c = [line(cGamma, device: "mac-c", changes: [("gggg", "Gamma.", "Gamma, again.")]),
                 line(cFallback, device: "mac-c", changes: [("bbb2", nil, "Beta, again.")],
                      seq: ["aaaa", "bbb2", "gggg", "dddd"],
                      removed: [guessRemoval("bbbb", witness: 1, into: into)], created: ["bbb2"], guessed: ["bbb2"])]
        return (a, c)
    }

    func test_theCrossingDuplicateThroughTheFallbackSaysMayAppearTwice() throws {
        for aFirst in [true, false] {
            for into in [nil, "bbb2"] {
                let (a, c) = crossing(aFirst: aFirst, into: into)
                let ops = [book()] + a + c
                let fallback = c[1].opId
                let state = everyOrder(ops)
                XCTAssertEqual(render(state), ["Alpha.", "Beta, again.", "Beta, again.", "Gamma, again.", "Delta."],
                               "shown twice before dropping (RULING-69), aFirst \(aFirst) into \(String(describing: into))")
                XCTAssertEqual(state.guessedCopies, [UnmatchedCopy(paragraphId: "bbb2", reMintOpId: fallback)])
                XCTAssertEqual(state.guessCrossings, [], "A's change gave Beta those words: typing in it ends nothing")
                XCTAssertEqual(state.guessPairs, ["bbbb", "bbb2"], "removing either ends the copy")
                XCTAssertEqual(state.guessCoverWords, ["bbbb": ["Beta."]], "typing Beta back to these takes it out")
                XCTAssertEqual(state.guessedRemovals, [], "the guessed removal did not cover")
                XCTAssertEqual(state.homes.home(of: "bbbb"), "bbbb", "nothing moves")
                let notes = maughamNotes(ops)
                XCTAssertEqual(notes.count, 1)
                let note = try XCTUnwrap(notes.first)
                XCTAssertEqual(note.paragraphId, "bbb2")
                XCTAssertEqual(note.kind, .possibleDuplicate(MaughamNote.PossibleDuplicate(
                    text: "Beta, again.", reMintOpId: fallback)))
                XCTAssertEqual(note.id, MaughamNotes.duplicateId(docId: "d_test", paragraphId: "bbb2", reMint: fallback))
                XCTAssertEqual(note.status, .open)

                // Only C's lines have arrived: the guess covered, the page shows
                // the paragraph once, and nothing is a copy.
                let onlyC = everyOrder([book()] + c)
                XCTAssertEqual(render(onlyC), ["Alpha.", "Beta, again.", "Gamma, again.", "Delta."])
                XCTAssertEqual(onlyC.guessedCopies, [])
                XCTAssertEqual(onlyC.guessCrossings, [], "the guess covered: no crossing")
                if into == nil {
                    XCTAssertEqual(onlyC.guessedRemovals,
                                   [GuessedRemoval(paragraphId: "bbbb", text: "Beta.", cause: fallback)],
                                   "no successor named: listed")
                } else {
                    XCTAssertEqual(onlyC.guessedRemovals, [])
                    XCTAssertEqual(onlyC.homes.home(of: "bbbb"), "bbb2")
                }
                // Only A's lines: nothing guessed.
                let onlyA = everyOrder([book()] + a)
                XCTAssertEqual(render(onlyA), ["Alpha.", "Beta, again.", "Gamma, again.", "Delta."])
                XCTAssertEqual(onlyA.guessedCopies, [])
                XCTAssertEqual(onlyA.guessedRemovals, [])
                XCTAssertEqual(onlyA.guessCrossings, [])
            }
        }
    }

    func test_theCrossingNoteStaysUntilAnswered() throws {
        let (a, c) = crossing(aFirst: true)
        let fallback = c[1].opId
        let noteId = MaughamNotes.duplicateId(docId: "d_test", paragraphId: "bbb2", reMint: fallback)
        let base = [book()] + a + c

        // The writer types on in the copy: the note stays, as an unmatched
        // copy's does (R-G).
        let typedOn = line(6, device: "mac-c", changes: [("bbb2", "Beta, again.", "Beta, again!")])
        XCTAssertEqual(everyOrder(base + [typedOn]).guessedCopies,
                       [UnmatchedCopy(paragraphId: "bbb2", reMintOpId: fallback)])
        // Or in the original.
        let typedInOriginal = line(6, changes: [("bbbb", "Beta, again.", "Beta, once more.")])
        XCTAssertEqual(everyOrder(base + [typedInOriginal]).guessedCopies,
                       [UnmatchedCopy(paragraphId: "bbb2", reMintOpId: fallback)])

        // Keep Both settles it.
        let keepBoth = Op(opId: u(6), docId: "d_test", at: Date(timeIntervalSince1970: 6), device: "mac-a",
                          session: "s", kind: .annotationStet, changes: [],
                          provenance: Op.Provenance(sourceAnnotationId: noteId))
        XCTAssertEqual(maughamNotes(base + [keepBoth]).first?.status, .settled)

        // Remove This One takes the copy alone; the page shows it once and
        // nothing is listed.
        let removeThisOne = line(6, seq: ["aaaa", "bbbb", "gggg", "dddd"],
                                 removed: [Op.Removal(paragraphId: "bbb2", witness: fallback, exact: true)])
        let removed = everyOrder(base + [removeThisOne])
        XCTAssertEqual(render(removed), ["Alpha.", "Beta, again.", "Gamma, again.", "Delta."])
        XCTAssertEqual(removed.guessedCopies, [])
        XCTAssertEqual(removed.guessedRemovals, [])
        XCTAssertEqual(maughamNotes(base + [removeThisOne]), [])

        // The original removed by the writer, having seen it: no copy left.
        let removeOriginal = line(6, seq: ["aaaa", "bbb2", "gggg", "dddd"],
                                  removed: [Op.Removal(paragraphId: "bbbb", witness: a[0].opId)])
        let gone = everyOrder(base + [removeOriginal])
        XCTAssertEqual(render(gone), ["Alpha.", "Beta, again.", "Gamma, again.", "Delta."])
        XCTAssertEqual(gone.guessedCopies, [])
        XCTAssertEqual(gone.guessedRemovals, [], "the writer's removal, not a guess")
    }

    func test_aMintedGuessWithOtherWordsIsNoCopy() {
        // The same line also minted an unrelated paragraph by guess: only the
        // one whose words the removed paragraph came back with is a copy.
        let fallback = line(4, device: "mac-c", changes: [("bbb2", nil, "Beta, again."), ("eeee", nil, "Epsilon.")],
                            seq: ["aaaa", "bbb2", "eeee", "gggg", "dddd"],
                            removed: [guessRemoval("bbbb", witness: 1)], created: ["bbb2", "eeee"],
                            guessed: ["bbb2", "eeee"])
        let state = everyOrder([book(), line(2, changes: [("bbbb", "Beta.", "Beta, again.")]), fallback])
        XCTAssertEqual(state.guessedCopies, [UnmatchedCopy(paragraphId: "bbb2", reMintOpId: u(4))])
        // A minted id the line did not mark a guess is no copy (no mark, no rule).
        let unmarked = line(4, device: "mac-c", changes: [("bbb2", nil, "Beta, again.")],
                            seq: ["aaaa", "bbb2", "gggg", "dddd"],
                            removed: [guessRemoval("bbbb", witness: 1)], created: ["bbb2"])
        XCTAssertEqual(everyOrder([book(), line(2, changes: [("bbbb", "Beta.", "Beta, again.")]), unmarked])
                        .guessedCopies, [])
    }

    func test_aNamedSuccessorWithOtherWordsIsNoCopy() throws {
        // The laptop typed "Beta, yes."; the desktop's fallback, unseen, took
        // "Beta." out (a guess) and minted "Beta, again." as its likely
        // successor, beside an unrelated guessed mint "Epsilon.". Both orders.
        // Fix round 1, I4 (the lead's ruling, until Denver answers): `into`
        // alone makes no copy; plainly different words stand, unnoted.
        for (edit, fallbackAt) in [(2, 3), (3, 2)] {
            func fallback(into: String?, guessed: [String] = ["bbb2", "eeee"]) -> Op {
                line(fallbackAt, device: "mac-c", changes: [("bbb2", nil, "Beta, again."), ("eeee", nil, "Epsilon.")],
                     seq: ["aaaa", "bbb2", "eeee", "gggg", "dddd"],
                     removed: [guessRemoval("bbbb", witness: 1, into: into)], created: ["bbb2", "eeee"],
                     guessed: guessed)
            }
            let laptop = line(edit, changes: [("bbbb", "Beta.", "Beta, yes.")])
            let ops = [book(), laptop, fallback(into: "bbb2")]
            let state = everyOrder(ops)
            XCTAssertEqual(render(state), ["Alpha.", "Beta, yes.", "Beta, again.", "Epsilon.", "Gamma.", "Delta."],
                           "edit at \(edit)")
            XCTAssertEqual(state.guessedCopies, [], "different words, named or not: no note")
            XCTAssertEqual(state.guessCrossings, ["bbbb"])
            XCTAssertEqual(maughamNotes(ops), [])
            XCTAssertEqual(everyOrder([book(), laptop, fallback(into: nil)]).guessedCopies, [])

            // The same words: the named successor is a copy even unmarked; the
            // unrelated mint on the same line is not.
            let same = line(edit, changes: [("bbbb", "Beta.", "Beta, again.")])
            let named = everyOrder([book(), same, fallback(into: "bbb2", guessed: ["eeee"])])
            XCTAssertEqual(named.guessedCopies, [UnmatchedCopy(paragraphId: "bbb2", reMintOpId: u(fallbackAt))])
            XCTAssertEqual(maughamNotes([book(), same, fallback(into: "bbb2", guessed: ["eeee"])]).map(\.paragraphId),
                           ["bbb2"])

            // A successor named that the line did not mint (it paired "Gamma."
            // by likeness): no copy. That paragraph had its own identity
            // before the line; its notes are stale for the guess already.
            let likeness = line(fallbackAt, device: "mac-c", changes: [("gggg", "Gamma.", "Gamma, Beta again.")],
                                seq: ["aaaa", "gggg", "dddd"],
                                removed: [guessRemoval("bbbb", witness: 1, into: "gggg")], guessed: ["gggg"])
            let paired = everyOrder([book(), laptop, likeness])
            XCTAssertEqual(render(paired), ["Alpha.", "Beta, yes.", "Gamma, Beta again.", "Delta."])
            XCTAssertEqual(paired.guessedCopies, [])
            XCTAssertEqual(paired.guessedRemovals, [], "it did not cover")
            XCTAssertEqual(paired.guessCrossings, [], "the line minted nothing")
        }
    }

    func test_aCopyNeedsItsGuessedRemovalJudged() throws {
        // Fix round 1, I1. A changes "Beta." to "Beta two." (line 2); C saw it,
        // and C's fallback (line 3) took Beta out witnessed by line 2 and
        // minted "bbb2" with Beta's old words back ("Beta."), named.
        let w = line(2, changes: [("bbbb", "Beta.", "Beta two.")])
        let c = line(3, device: "mac-c", changes: [("bbb2", nil, "Beta.")], seq: ["aaaa", "bbb2", "gggg", "dddd"],
                     removed: [guessRemoval("bbbb", witness: 2, into: "bbb2")], created: ["bbb2"], guessed: ["bbb2"])
        // A device holding C's line but not the witness: both stand (keep,
        // never lose), but the removal was never judged: no copy, no note.
        let subset = everyOrder([book(), c])
        XCTAssertEqual(render(subset), ["Alpha.", "Beta.", "Beta.", "Gamma.", "Delta."])
        XCTAssertEqual(subset.guessedCopies, [])
        XCTAssertEqual(maughamNotes([book(), c]), [])
        XCTAssertEqual(subset.guessCrossings, [], "never judged: X's words make nothing")
        // The witness lands: the guess covers; once, nothing a copy.
        let whole = everyOrder([book(), w, c])
        XCTAssertEqual(render(whole), ["Alpha.", "Beta.", "Gamma.", "Delta."])
        XCTAssertEqual(whole.guessedCopies, [])
        XCTAssertEqual(whole.homes.home(of: "bbbb"), "bbb2")

        // Restored after the guess with the copy's words: a copy.
        let restore = line(4, changes: [("bbbb", "Beta two.", "Beta.")], seq: ["aaaa", "bbbb", "bbb2", "gggg", "dddd"],
                           restored: ["bbbb"])
        let restored = everyOrder([book(), w, c, restore])
        XCTAssertEqual(render(restored), ["Alpha.", "Beta.", "Beta.", "Gamma.", "Delta."])
        XCTAssertEqual(restored.guessedCopies, [UnmatchedCopy(paragraphId: "bbb2", reMintOpId: u(3))])
        XCTAssertEqual(restored.guessCrossings, [], "the restore's change gave Beta the words")

        // C minted Beta's witnessed words, and the writer restored Beta with
        // no change: a copy of Beta's words now, which a change to Beta can
        // end, so Beta is a crossing.
        let same = line(3, device: "mac-c", changes: [("bbb2", nil, "Beta two.")], seq: ["aaaa", "bbb2", "gggg", "dddd"],
                        removed: [guessRemoval("bbbb", witness: 2, into: "bbb2")], created: ["bbb2"], guessed: ["bbb2"])
        let bare = line(4, seq: ["aaaa", "bbbb", "bbb2", "gggg", "dddd"], restored: ["bbbb"])
        let back = everyOrder([book(), w, same, bare])
        XCTAssertEqual(render(back), ["Alpha.", "Beta two.", "Beta two.", "Gamma.", "Delta."])
        XCTAssertEqual(back.guessedCopies, [UnmatchedCopy(paragraphId: "bbb2", reMintOpId: u(3))])
        XCTAssertEqual(back.guessCrossings, ["bbbb"])
        let retyped = line(5, changes: [("bbbb", "Beta two.", "Beta three.")])
        XCTAssertEqual(everyOrder([book(), w, same, bare, retyped]).guessedCopies, [])
    }

    func test_aLongChainOfGuessesDerivesInLinearSteps() throws {
        // Fix round 1, M4: a paragraph guessed away 2,000 times, each guess
        // naming the next minted paragraph its successor; a note on the first
        // follows to the last.
        let n = 2_000
        func id(_ k: Int) -> String { String(format: "g%03x", k) }
        var ops = [line(1, .bootstrap, changes: [(id(0), nil, "w0.")], seq: [id(0)], created: [id(0)]),
                   note(2, on: id(0), captured: "w0.")]
        for k in 1...n {
            ops.append(line(2 + k, changes: [(id(k), nil, "w\(k).")], seq: [id(k)],
                            removed: [guessRemoval(id(k - 1), witness: k == 1 ? 1 : 1 + k, into: id(k))],
                            created: [id(k)], guessed: [id(k)]))
        }
        let (state, cost) = Deriver.deriveWithSequenceFallbackCounting(ops: ops)
        XCTAssertEqual(state.sequence, [id(n)], "premise: the chain holds")
        XCTAssertEqual(state.homes.home(of: id(0)), id(n))
        XCTAssertLessThanOrEqual(cost.homeSteps, 8 * n, "guess chain")
        let onFirst = AnnotationDeriver.derive(ops: ops, paragraphs: state.paragraphs, homes: state.homes)
        XCTAssertEqual(onFirst.first?.paragraphId, id(n))
        XCTAssertEqual(onFirst.first?.staleReason, .guessed)
        XCTAssertEqual(state.homes.guess(of: id(0), noteCreatedBy: u(2)), u(2 + n), "the newest guess on the way")
    }

    func test_aGuessedCopyBesideAnUnmatchedCopyIsOneNote() throws {
        // "bbb2" is a words-only re-mint's unmatched copy AND minted guessed by
        // a fallback whose removal of "bbbb" did not cover: one note.
        let reMint = line(3, .bootstrap, device: "mac-c",
                          changes: [("aaaa", nil, "Alpha."), ("bbb2", nil, "Beta two.")],
                          seq: ["aaaa", "bbb2"], created: ["bbb2"])
        let fallback = line(4, device: "mac-c", changes: [("bbb2", "Beta two.", "Beta, again.")],
                            seq: ["aaaa", "bbb2", "gggg", "dddd"],
                            removed: [guessRemoval("bbbb", witness: 1)], created: ["bbb2"], guessed: ["bbb2"])
        let ops = [book(), line(2, changes: [("bbbb", "Beta.", "Beta, again.")]), reMint, fallback]
        let state = everyOrder(ops)
        XCTAssertEqual(state.unmatchedCopies.map(\.paragraphId), ["bbb2"], "premise: an unmatched copy")
        XCTAssertEqual(state.guessedCopies, [], "already told as the re-mint's copy")
        let notes = maughamNotes(ops)
        XCTAssertEqual(notes.filter { $0.paragraphId == "bbb2" }.count, 1)
    }

    // MARK: - A guessed removal with no successor

    func test_aGuessedRemovalThatCoversWithNoSuccessorIsListed() {
        let noSuccessor = fallbackRain(2, into: nil)
        var state = everyOrder([mint(), noSuccessor])
        XCTAssertEqual(render(state), ["It was late.", "Rain fell hard.", "Morning came."])
        XCTAssertEqual(state.guessedRemovals, [GuessedRemoval(paragraphId: "qqqq", text: "Rain.", cause: u(2))])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")

        // A successor named but not on the page (never handed): listed.
        let elsewhere = line(2, seq: ["pppp", "rrrr"], removed: [guessRemoval("qqqq", witness: 1, into: "zzzz")])
        state = everyOrder([mint(), elsewhere])
        XCTAssertEqual(state.guessedRemovals, [GuessedRemoval(paragraphId: "qqqq", text: "Rain.", cause: u(2))])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")

        // Restore brings it back: no longer listed.
        let restore = line(3, changes: [("qqqq", "Rain.", "Rain.")], seq: ["pppp", "qqqq", "ssss", "rrrr"],
                           restored: ["qqqq"])
        state = everyOrder([mint(), noSuccessor, restore])
        XCTAssertEqual(render(state), ["It was late.", "Rain.", "Rain fell hard.", "Morning came."])
        XCTAssertEqual(state.guessedRemovals, [])

        // The writer's own removal of it too: the writer's act, not listed.
        let writer = line(3, device: "mac-b", seq: ["pppp", "rrrr"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(1))])
        XCTAssertEqual(everyOrder([mint(), noSuccessor, writer]).guessedRemovals, [])

        // The other device's unseen edit brought it back: not listed (it stands).
        let unseen = line(3, device: "mac-b", changes: [("qqqq", "Rain.", "Rain, again.")])
        state = everyOrder([mint(), noSuccessor, unseen])
        XCTAssertEqual(state.guessedRemovals, [])
        XCTAssertTrue(state.sequence.contains("qqqq"))

        // A join that holds wins over a guess of the same paragraph.
        let joinLater = line(3, changes: [("pppp", "It was late.", "It was late. Rain.")], seq: ["pppp", "ssss", "rrrr"],
                             removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "pppp")])
        state = everyOrder([mint(), noSuccessor, joinLater])
        XCTAssertEqual(state.guessedRemovals, [])
        XCTAssertEqual(state.homes.cause(of: "qqqq"), .joined)

        // A guess mark below rule 5 is no mark: a plain removal, unlisted.
        let old = line(2, changes: [("ssss", nil, "Rain fell hard.")], seq: ["pppp", "ssss", "rrrr"],
                       removed: [guessRemoval("qqqq", witness: 1)], created: ["ssss"], guessed: ["ssss"],
                       rule: Op.wordsOnlyReMintRule)
        XCTAssertEqual(everyOrder([mint(), old]).guessedRemovals, [])
    }

    // MARK: - No mark, no change

    func test_unmarkedFallbackLinesFoldAsBefore() {
        var rng = JoinFoldRNG(seed: 0x2a_7300)
        var logs: [[Op]] = []
        for _ in 0..<300 { logs.append(randomLog(&rng)) }
        // This file's shapes with every mark below rule 5.
        let (a, c) = crossing(aFirst: true, into: "bbb2")
        logs.append(([book()] + a + c).map(atRule4))
        logs.append([mint(), note(2, on: "qqqq", captured: "Rain."), fallbackRain(3)].map(atRule4))

        for (i, log) in logs.enumerated() {
            let bare = log.map { atRule4(stripped($0)) }
            for derive in both {
                let got = derive(log)
                XCTAssertEqual(got, derive(bare), "log \(i)")
                XCTAssertEqual(got.guessedCopies, [], "log \(i)")
                XCTAssertEqual(got.guessedRemovals, [], "log \(i)")
                XCTAssertEqual(got.homes, ParagraphHomes(aliases: got.aliases), "log \(i)")
            }
            let state = Deriver.deriveWithSequenceFallback(ops: log)
            let notes = AnnotationDeriver.derive(ops: log, paragraphs: state.paragraphs, homes: state.homes)
            let bareState = Deriver.deriveWithSequenceFallback(ops: bare)
            XCTAssertEqual(notes, AnnotationDeriver.derive(ops: bare, paragraphs: bareState.paragraphs,
                                                           homes: bareState.homes), "log \(i)")
            XCTAssertFalse(notes.contains { $0.staleReason == .guessed }, "log \(i)")
            XCTAssertEqual(MaughamNotes.derive(ops: log, state: state, docId: "d_test"),
                           MaughamNotes.derive(ops: bare, state: bareState, docId: "d_test"), "log \(i)")
        }
    }

    private func atRule4(_ op: Op) -> Op {
        Op(opId: op.opId, docId: op.docId, at: op.at, device: op.device, session: op.session, kind: op.kind,
           changes: op.changes, sequence: op.sequence, provenance: op.provenance, removed: op.removed,
           orderRule: op.orderRule.map { min($0, Op.wordsOnlyReMintRule) },
           created: op.created, restored: op.restored, guessed: op.guessed)
    }

    private func stripped(_ op: Op) -> Op {
        Op(opId: op.opId, docId: op.docId, at: op.at, device: op.device, session: op.session, kind: op.kind,
           changes: op.changes, sequence: op.sequence, provenance: op.provenance,
           removed: op.removed?.map { Op.Removal(paragraphId: $0.paragraphId, witness: $0.witness, exact: $0.isExact) },
           orderRule: op.orderRule, created: op.created, restored: op.restored)
    }

    /// A seeded log over five paragraphs at rules 3, 4 or 5 (or old): edits,
    /// mints, removals (some naming a survivor below rule 5), restores,
    /// orders, notes and answers. Guess marks (`guessed`, `guess`) only below
    /// rule 5, where they are no mark; a rule-5 line carries none (the phone's
    /// and Bootstrap's rule-5 lines, written today with no record field).
    private func randomLog(_ rng: inout JoinFoldRNG) -> [Op] {
        let pool = ["aaaa", "bbbb", "cccc", "dddd", "eeee"]
        let words = ["One.", "Two.", "Three.", "Four, four.", "Five", ""]
        var ops = [line(1, .bootstrap, changes: pool.prefix(3).map { ($0, nil, words[rng.next(5)]) },
                        seq: Array(pool.prefix(3)), created: Array(pool.prefix(3)),
                        rule: rng.next(4) == 0 ? nil : Op.toldOrderRule + rng.next(3))]
        var noteLines: [Int] = []
        let count = 2 + rng.next(7)
        for n in 2...(count + 1) {
            let rule: Int? = rng.next(5) == 0 ? nil : Op.toldOrderRule + rng.next(3)
            let marks = !((rule ?? 0) >= Op.recordedOrderRule)
            let device = ["mac-a", "mac-b", "mac-c"][rng.next(3)]
            switch rng.next(6) {
            case 0:
                let pid = pool[rng.next(5)]
                ops.append(Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
                              device: device, session: "s", kind: .claudeComment,
                              changes: [Op.ParagraphChange(paragraphId: pid,
                                                           prior: rng.next(2) == 0 ? nil : words[rng.next(6)],
                                                           next: "")],
                              provenance: Op.Provenance(annotationBody: "n")))
                noteLines.append(n)
            case 1 where !noteLines.isEmpty:
                ops.append(answer(n, [.claudeArchive, .annotationStet, .annotationReopen][rng.next(3)],
                                  to: noteLines[rng.next(noteLines.count)]))
            case 1, 2:
                let pid = pool[rng.next(5)]
                let into = pool[rng.next(5)]
                let mintId = pool[rng.next(5)]
                ops.append(line(n, device: device,
                                changes: rng.next(2) == 0 ? [(mintId, nil, words[rng.next(6)])] : [],
                                seq: rng.next(2) == 0 ? nil : pool.shuffled(using: &rng),
                                removed: [Op.Removal(paragraphId: pid, witness: u(1 + rng.next(n - 1)),
                                                     into: marks && rng.next(2) == 0 ? into : nil,
                                                     guess: marks && rng.next(2) == 0)],
                                created: rng.next(2) == 0 ? [mintId] : nil,
                                restored: rng.next(4) == 0 ? [pool[rng.next(5)]] : nil,
                                guessed: marks && rng.next(2) == 0 ? [mintId] : nil, rule: rule))
            default:
                let a = pool[rng.next(5)], b = pool[rng.next(5)]
                ops.append(line(n, rng.next(6) == 0 ? .claudeAccept : .typingBurst, device: device,
                                changes: [(a, rng.next(2) == 0 ? nil : words[rng.next(6)], words[rng.next(6)]),
                                          (b, nil, words[rng.next(6)])],
                                seq: rng.next(3) == 0 ? pool.shuffled(using: &rng) : nil,
                                created: rng.next(2) == 0 ? [b] : nil,
                                guessed: marks && rng.next(2) == 0 ? [a, b] : nil,
                                rule: rule))
            }
        }
        return ops
    }
}
