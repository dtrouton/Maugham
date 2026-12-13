import Foundation
import MaughamCore

/// **Test-only: a derive over a log with no re-mint aliases, joins or
/// splits.** Production passes `homes:` to `AnnotationDeriver.derive`
/// (required, so no caller can forget a re-mint or a join; plan 5 Task 5 fix
/// round 1); the fixtures here hold none, so they read through `.none`.
extension AnnotationDeriver {
    static func derive(
        ops: [Op],
        paragraphs: [String: String],
        amendments: AnnotationAmendments = .honourEverything,
        figure: FigureState? = nil
    ) -> [Annotation] {
        derive(ops: ops, paragraphs: paragraphs, amendments: amendments,
               figure: figure, homes: .none)
    }
}
