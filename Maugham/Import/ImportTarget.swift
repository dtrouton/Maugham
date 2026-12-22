import Foundation
import MaughamCore

/// An open project, as far as the plan has to know it. A value, so the plan
/// needs no store.
struct ImportProject: Sendable, Equatable, Identifiable {
    /// Where it is: `ProjectSessionRegistry.key(for:)` of its folder, by which
    /// `ImportLanding` borrows the open project again.
    let id: String
    let name: String
    let type: ProjectType
    /// Why no piece may be started in it, in words the writer reads; nil when
    /// one may.
    let refusal: String?
    private let titles: Set<String>

    init(id: String, name: String, type: ProjectType, titles: [String], refusal: String?) {
        self.id = id
        self.name = name
        self.type = type
        self.refusal = refusal
        self.titles = Set(titles.map(Self.evened))
    }

    func hasPiece(titled title: String) -> Bool { titles.contains(Self.evened(title)) }

    private static func evened(_ title: String) -> String { title.lowercased().precomposedStringWithCanonicalMapping }

    /// Why nothing can be added to its manuscript; nil when it can. A project
    /// that is one script in one file has it already.
    var whyNoPieces: String? {
        if let refusal { return refusal }
        guard !holds.several else { return nil }
        return "“\(name)” is a \(ProjectKindName.of(type)), which is one \(PieceNoun.script.singular) in one file. It takes research only."
    }

    var takesPieces: Bool { refusal == nil && ImportHolding(type).several }

    var holds: ImportHolding { ImportHolding(type) }
}

/// What a project's manuscript can hold.
struct ImportHolding: Sendable, Equatable {
    let prose: Bool
    let scripts: Bool
    /// More than one piece. A project that is one script is one file.
    let several: Bool

    init(_ type: ProjectType) {
        scripts = type.holdsPieces || type.primaryFormat.isScreenplay
        prose = !type.primaryFormat.isScreenplay
        several = prose
    }

    init(_ choice: NewProjectChoice) {
        switch choice {
        case .kind(let type): self.init(type)
        // It sits on a novel's structure, or a story's.
        case .report: self.init(ProjectType.novel)
        }
    }
}
