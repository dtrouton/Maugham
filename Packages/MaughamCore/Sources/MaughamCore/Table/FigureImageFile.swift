import Foundation

/// **An image figure's picture file: one answer for the Mac and the phone**
/// (#157 G4, tripwire 19). The picture is the one the figure's OP LOG names,
/// a plain file inside the book's `figures/` (`FigureState.image.filename`).
/// It is never `FigureRecord.path`, the registry's synced hint, which can name
/// a file anywhere in the project and so could show a different picture from
/// the one the op log holds. The path reaches the disk through
/// `SafeRelativePath.resolveFile` (tripwire 58).
public enum FigureImageFile {
    /// The picture's URL, or nil for a figure whose log names no image or one
    /// whose name is not one plain file in `figures/`. The file need not exist.
    public static func url(of state: FigureState, under projectURL: URL) -> URL? {
        guard let image = state.image else { return nil }
        return try? SafeRelativePath.resolveFile(
            named: image.filename, in: FigurePathRule.figuresFolder, under: projectURL)
    }
}
