import Foundation
import MaughamCore

/// **Test-only: a derive over a log with no re-mint aliases.** Production
/// passes `aliases:` to `AnnotationDeriver.derive` (required, so no caller can
/// forget a re-mint; plan 5 Task 5 fix round 1); the fixtures here hold no
/// re-mint, so they read through none.
extension AnnotationDeriver {
    static func derive(
        ops: [Op],
        paragraphs: [String: String],
        amendments: AnnotationAmendments = .honourEverything,
        figureTable: FigureTable? = nil
    ) -> [Annotation] {
        derive(ops: ops, paragraphs: paragraphs, amendments: amendments,
               figureTable: figureTable, aliases: [:])
    }
}
