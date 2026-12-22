import Foundation
import MaughamCore

/// What the people a file names are called in a project. A name in a file is
/// only what somebody typed. One that could be taken for the writer, for
/// somebody admitted to the book, or for Claude or anyone Maugham casts says it
/// comes from the file. Only the writer's own display name, letter for letter,
/// is the writer's (`AnnotationOwnership.isOwn`).
struct ImportNames: Sendable {
    static let mark = " (in the file)"
    static let unnamed = "Unnamed"
    private static let longest = 60
    /// Those Maugham itself signs with, whatever the project calls its cast.
    static let maughams = ["Claude", "Maugham", "Scribe"] + (ReviewPass.presets + [ReviewPass.coachPreset]).map(\.effectiveEditorName)
        + ["es", "fr", "de", "ja", "sr"].flatMap {
            [ProductionRole.defaultTranslatorName(language: $0), ProductionRole.defaultReaderName(language: $0),
             ProductionRole.defaultCollatorName(language: $0)].compactMap { $0 }
        }

    private let own: String
    private let taken: [Set<String>]
    /// What no name may begin with, however it is spaced or numbered.
    private let starts: [String]
    /// Whether everybody admitted to the book is among `taken`.
    private let knowsEverybody: Bool

    /// `admitted` is nil where the book's people could not be read; then every
    /// name but the writer's own says it comes from the file.
    init(own: String, cast manifest: ProjectManifest, admitted: [String]?) {
        self.own = own
        knowsEverybody = admitted != nil
        let cast = manifest.effectiveReviewPasses.map(\.effectiveEditorName) + manifest.effectiveProductionRoles.map(\.effectiveName)
            + [manifest.firstReaderName ?? ""]
        taken = ([own] + Self.maughams + cast + (admitted ?? [])).map(Self.words).filter { !$0.isEmpty }
        starts = ["Claude", "Maugham", own].map(Self.runTogether).filter { !$0.isEmpty }
    }

    func name(for author: String) -> String {
        if !own.isEmpty, author == own { return own }
        let name = Self.cleaned(author)
        let words = Self.words(name)
        let isTakenFor = !knowsEverybody || words.isEmpty || name == Self.unnamed || Self.mixesAlphabets(name)
            || taken.contains { $0.isSubset(of: words) || words.isSubset(of: $0) }
            || starts.contains(where: Self.runTogether(name).hasPrefix)
        return isTakenFor ? name + Self.mark : name
    }

    /// One short line with nothing hidden in it.
    static func cleaned(_ author: String) -> String {
        var name = ImportNotes.plain(String(author.unicodeScalars.prefix(1_000))).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // So that no file can write the mark, or go without it by writing it.
        while let mark = name.range(of: self.mark.trimmingCharacters(in: .whitespaces), options: .caseInsensitive) { name.removeSubrange(mark) }
        name = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0 != "\u{200C}" && $0 != "\u{200D}" }.prefix(longest)))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return name.isEmpty ? unnamed : name
    }

    /// A name as it reads, whatever its case, accents or width.
    private static func folded(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func words(_ name: String) -> Set<String> {
        Set(folded(name).split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    /// Its letters alone, with nothing between them.
    private static func runTogether(_ name: String) -> String { String(folded(name).filter(\.isLetter)) }

    /// Whether a word in it has letters of Latin and of an alphabet with letters
    /// that look the same.
    private static func mixesAlphabets(_ name: String) -> Bool {
        name.split(whereSeparator: \.isWhitespace).contains { word in
            let letters = word.unicodeScalars.filter(\.properties.isAlphabetic)
            return letters.contains { $0.value < 0x250 } && letters.contains { (0x370...0x58F).contains($0.value) || (0x13A0...0x13FF).contains($0.value) }
        }
    }
}
