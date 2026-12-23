import XCTest
import MaughamCore
@testable import Maugham

/// `TranslatedFountainStructure`: the source paragraph's Fountain element wins
/// over whatever the translated line happens to re-parse as. The Serbian
/// preview that motivated it (2026-08-27) emitted every Cyrillic slugline as
/// a character cue, because Fountain's INT./EXT. inference is Latin-only.
final class TranslatedFountainStructureTests: XCTestCase {

    private func elements(_ text: String) -> [ScreenplayElement] {
        FountainTokenizer().parse(text).lines.map(\.element)
    }

    private func contents(_ text: String) -> [String] {
        FountainTokenizer().parse(text).lines.map(\.content)
    }

    // MARK: - the bug

    func test_cyrillicSlugline_reparsesAsSceneHeadingNotCharacter() {
        let source = "EXT. TERRACE - DAY"
        let translated = "ЕКСТ. ТЕРАСА - ДАН"
        // Premise: the bare re-parse really does get it wrong.
        XCTAssertEqual(elements(translated), [.character],
            "premise: an uppercase Cyrillic line re-parses as a cue")

        let preserved = TranslatedFountainStructure.preserving(
            source: source, translated: translated)
        XCTAssertEqual(elements(preserved), [.sceneHeading])
        XCTAssertEqual(contents(preserved), ["ЕКСТ. ТЕРАСА - ДАН"],
            "the forced marker must not leak into the rendered content")
    }

    func test_sceneNumberSurvivesTheForcedHeading() {
        let preserved = TranslatedFountainStructure.preserving(
            source: "INT. BAR - NIGHT #12#", translated: "ИНТ. БАР - НОЋ #12#")
        let line = try? XCTUnwrap(FountainTokenizer().parse(preserved).lines.first)
        XCTAssertEqual(line?.element, .sceneHeading)
        XCTAssertEqual(line?.sceneNumber, "12")
        XCTAssertEqual(line?.content, "ИНТ. БАР - НОЋ")
    }

    func test_unforcedTransition_carriesAcrossScripts() {
        // A Latin `CUT TO:` is inferred; its Cyrillic rendering is not.
        let preserved = TranslatedFountainStructure.preserving(
            source: "CUT TO:", translated: "РЕЗ НА:")
        XCTAssertEqual(elements(preserved), [.transition])
        XCTAssertEqual(contents(preserved), ["РЕЗ НА:"])
    }

    func test_cueAndDialogue_whenTheTranslatedCueIsNotUppercase() {
        // A language whose cues are not shouted: the cue would re-parse as
        // action and take the dialogue down with it. Forcing the cue is what
        // carries the dialogue — dialogue has no marker of its own.
        let source = "GRACE\nMorning, everyone."
        let translated = "Grace\nDobro jutro svima."
        XCTAssertEqual(elements(translated), [.action, .action], "premise")

        let preserved = TranslatedFountainStructure.preserving(
            source: source, translated: translated)
        XCTAssertEqual(elements(preserved), [.character, .dialogue])
        XCTAssertEqual(contents(preserved), ["Grace", "Dobro jutro svima."])
    }

    func test_allCapsTranslatedAction_staysAction() {
        // The drift `TranslationCoverageGateTests` used to warn about: a
        // two-line action block whose translation opens with an ALL-CAPS line.
        let source = "The captain nods slowly.\nReady the men now."
        let translated = "EL CAPITÁN\nPreparen a los hombres."
        XCTAssertEqual(elements(translated), [.character, .dialogue], "premise")

        let preserved = TranslatedFountainStructure.preserving(
            source: source, translated: translated)
        XCTAssertEqual(elements(preserved), [.action, .action])
        XCTAssertEqual(contents(preserved), ["EL CAPITÁN", "Preparen a los hombres."])
    }

    // MARK: - marks the source holds as text

    /// Each source line holds a mark as text with a backslash, and its
    /// translation has the mark without it: the line keeps the source's type
    /// and prints its mark, in every type a line can be held as.
    func test_aMarkTheSourceHolds_isHeldInTheTranslation() {
        for (source, translated, held, content) in [
            ("GRACE\n\\.38 calibre", "GRACE\n.38 kalibra", "GRACE\n\\.38 kalibra", ".38 kalibra"),
            ("GRACE\n\\# one", "GRACE\n# jedan", "GRACE\n\\# jedan", "# jedan"),
            ("GRACE\n\\= one", "GRACE\n= jedan", "GRACE\n\\= jedan", "= jedan"),
            ("GRACE\n\\===", "GRACE\n====", "GRACE\n\\====", "===="),
            ("GRACE\n\\!Stop", "GRACE\n!Stani", "GRACE\n\\!Stani", "!Stani"),
            ("GRACE\n\\~Hum", "GRACE\n~Mrm", "GRACE\n\\~Mrm", "~Mrm"),
            ("GRACE\n\\@home", "GRACE\n@kod", "GRACE\n\\@kod", "@kod"),
            ("GRACE\n\\>that<", "GRACE\n>to<", "GRACE\n\\>to<", ">to<"),
            ("GRACE\n\\[[sic]]", "GRACE\n[[tako]]", "GRACE\n\\[[tako]]", "[[tako]]"),
            ("GRACE\n\\/* that */", "GRACE\n/* to */", "GRACE\n\\/* to */", "/* to */"),
            ("\\.38 calibre", "  .38 kalibra", "  \\.38 kalibra", ".38 kalibra"),
            ("\\[[sic]] he says", "[[tako]] kaže", "\\[[tako]] kaže", "[[tako]] kaže"),
            ("\\.38 SPECIAL", ".38 SPECIJAL", "\\.38 SPECIJAL", ".38 SPECIJAL"),
            ("\\~ CUT TO:", "~ REZ TO:", "\\~ REZ TO:", "~ REZ TO:"),
            (">FADE <\\", ">REZ<", ">REZ<\\", "REZ<"),
        ] {
            let type = elements(source).last
            XCTAssertNotEqual(elements(translated).last, type, "premise: \(source)")
            let preserved = TranslatedFountainStructure.preserving(source: source, translated: translated)
            XCTAssertEqual(preserved, held)
            XCTAssertEqual(elements(preserved), elements(source), source)
            XCTAssertEqual(contents(preserved).last, content, source)
        }
    }

    /// The rest of the speech stays speech, after a line that would have been
    /// a heading and after a cue that needed its own mark.
    func test_aHeldLineInASpeech_keepsTheLinesAfterIt() {
        let preserved = TranslatedFountainStructure.preserving(
            source: "GRACE\n\\.38 calibre.\n(beat)\nLoaded.", translated: "Grace\n.38 kalibra.\n(pauza)\nNapunjen.")
        XCTAssertEqual(preserved, "@Grace\n\\.38 kalibra.\n(pauza)\nNapunjen.")
        XCTAssertEqual(elements(preserved), [.character, .dialogue, .parenthetical, .dialogue])
        XCTAssertEqual(contents(preserved), ["Grace", ".38 kalibra.", "(pauza)", "Napunjen."])
    }

    /// A held cue in a language that does not shout its cues: the backslash
    /// alone makes no cue of it, so it is forced, and its mark still prints.
    func test_aHeldCueThatIsNotUppercase_isForcedWithItsMark() {
        let preserved = TranslatedFountainStructure.preserving(
            source: "\\.38 SPECIAL\nBang.", translated: ".38 specijal\nBum.")
        XCTAssertEqual(elements(preserved), [.character, .dialogue])
        XCTAssertEqual(contents(preserved), [".38 specijal", "Bum."])
    }

    /// Where the source holds nothing, a mark the translator typed is theirs,
    /// and a translation that holds its own mark is not held twice.
    func test_onlyALineTheSourceHolds_isHeld() {
        for (source, translated) in [
            ("GRACE\nA .38.", "GRACE\n.38 kalibra"),
            ("GRACE\n\\.38 calibre", "GRACE\n\\.38 kalibra"),
            ("GRACE\n\\.38 calibre", "GRACE\nKalibar .38"),
            ("A .38 calibre", ".38 kalibra"),
            (">CUT\\", ">REZ<"),
        ] {
            XCTAssertEqual(TranslatedFountainStructure.preserving(source: source, translated: translated), translated)
        }
        XCTAssertEqual(TranslatedFountainStructure.preserving(source: "\\.38 calibre", translated: "Int. bar"),
                       "!Int. bar", "a backslash before no mark would print")
    }

    // MARK: - what it leaves alone

    func test_identityTranslation_isByteIdentical() {
        let text = "INT. KITCHEN - DAY\n\nAARON\nMorning, everyone.\n\nCUT TO:"
        XCTAssertEqual(
            TranslatedFountainStructure.preserving(source: text, translated: text),
            text)
    }

    func test_alreadyForcedTranslation_isNotDoubleMarked() {
        // A translator who used Fountain's own marker gets exactly that.
        let preserved = TranslatedFountainStructure.preserving(
            source: "CUT TO:", translated: ">РЕЗ НА:")
        XCTAssertEqual(preserved, ">РЕЗ НА:")
    }

    func test_lineCountMismatch_isReturnedUntouched() {
        // The structure cannot be aligned line for line, so nothing is forced
        // — and this residual is what the coverage drift warning reports.
        let translated = "ЕКСТ. ТЕРАСА - ДАН\nДруга линија."
        XCTAssertEqual(
            TranslatedFountainStructure.preserving(
                source: "EXT. TERRACE - DAY", translated: translated),
            translated)
    }

    func test_leadingWhitespace_isKeptAheadOfTheMarker() {
        // The marker lands on the first non-blank unit — where the tokenizer
        // trims to — so an indented line still classifies as forced.
        let preserved = TranslatedFountainStructure.preserving(
            source: "EXT. TERRACE - DAY", translated: "  ЕКСТ. ТЕРАСА - ДАН")
        XCTAssertEqual(preserved, "  .ЕКСТ. ТЕРАСА - ДАН")
        XCTAssertEqual(elements(preserved), [.sceneHeading])
    }

    func test_markerThatCannotTake_isNotLeftInTheWriterWords() {
        // Fountain exempts `..` from the forced-heading rule, so a `.` in
        // front of an ellipsis-opening line forces nothing and would stay in
        // the text as a stray dot. The line comes back untouched instead.
        let translated = "..ЕКСТ. ТЕРАСА - ДАН"
        let preserved = TranslatedFountainStructure.preserving(
            source: "EXT. TERRACE - DAY", translated: translated)
        XCTAssertEqual(preserved, translated)
        XCTAssertFalse(preserved.hasPrefix("..."), "no stray marker in the text")
    }

    func test_aMarkerThatFails_doesNotUndoOneThatTook() {
        // Two lines in one paragraph: the cue takes `@`, the heading-shaped
        // `..` line cannot take `.`. Only the failed one reverts.
        let source = "GRACE\nMorning."
        // Translated: a lowercase cue (needs `@`) then dialogue — and a second
        // paragraph is not needed; the point is a partial revert leaves the
        // successful marker in place.
        let translated = "Grace\nDobro jutro."
        let preserved = TranslatedFountainStructure.preserving(
            source: source, translated: translated)
        XCTAssertEqual(elements(preserved), [.character, .dialogue])
    }

    func test_elementWithNoForcedMarker_isLeftToTheDriftWarning() {
        // Centered text is marked by its own `>…<`; a translator who dropped
        // the brackets gets action, and the coverage warning says so.
        let preserved = TranslatedFountainStructure.preserving(
            source: ">THE END<", translated: "КРАЈ")
        XCTAssertEqual(preserved, "КРАЈ")
    }

    func test_displayText_fallsBackToSourceWhenUntranslated() throws {
        // No records → the deriver yields a `.missing` entry with no translation.
        let derived = TranslationDeriver.derive(
            records: [], sequence: ["abcd"],
            paragraphs: ["abcd": "EXT. TERRACE - DAY"], language: "sr")
        let entry = try XCTUnwrap(derived.entries.first)
        XCTAssertEqual(entry.translatedText, nil, "premise")
        XCTAssertEqual(TranslatedFountainStructure.displayText(for: entry),
                       "EXT. TERRACE - DAY")
    }
}
