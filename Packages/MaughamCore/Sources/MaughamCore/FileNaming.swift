import Foundation

/// Computes filenames for new structure items: `NN-slug.ext` for documents,
/// `NN-slug` for group folders. NN is monotonically increasing within a
/// parent folder; slug collisions get a numeric suffix. NN is two digits or
/// more: a hundredth sibling is `100-slug.ext`.
public enum FileNaming {

    /// `siblingFilenames` is the list of existing files/folders in the parent.
    /// Returns a name guaranteed not to collide.
    public static func nextDocumentFilename(
        title: String,
        extension ext: String,
        siblingFilenames: [String]
    ) -> String {
        let base = Slugifier.slug(from: title)
        let nn = nextNN(in: siblingFilenames)
        let slug = uniqueSlug(base: base, ext: ext, isFolder: false,
                              siblings: siblingFilenames)
        return "\(nn)-\(slug).\(ext)"
    }

    public static func nextGroupFolderName(
        title: String,
        siblingFilenames: [String]
    ) -> String {
        let base = Slugifier.slug(from: title)
        let nn = nextNN(in: siblingFilenames)
        let slug = uniqueSlug(base: base, ext: nil, isFolder: true,
                              siblings: siblingFilenames)
        return "\(nn)-\(slug)"
    }

    /// A name's number, as its digits, and what follows the dash; nil for a
    /// name without one. The one reading of `NN-`: never count characters.
    public static func numbered(_ name: String) -> (digits: String, rest: String)? {
        let digits = name.prefix { $0.isASCII && $0.isNumber }
        // Nine digits are always an Int that one more can be added to.
        guard (2...9).contains(digits.count), name.dropFirst(digits.count).first == "-" else { return nil }
        return (String(digits), String(name.dropFirst(digits.count + 1)))
    }

    /// A name without its number; as it is where it has none.
    public static func withoutNumber(_ name: String) -> String { numbered(name)?.rest ?? name }

    // MARK: - Helpers

    /// One more than the highest number among the siblings. Names without one
    /// are ignored.
    private static func nextNN(in siblings: [String]) -> String {
        String(format: "%02d", (siblings.compactMap { numbered($0).flatMap { Int($0.digits) } }.max() ?? 0) + 1)
    }

    private static func uniqueSlug(
        base: String,
        ext: String?,
        isFolder: Bool,
        siblings: [String]
    ) -> String {
        // Extract the post-NN slug part of each sibling (with same extension or folder type).
        // Two sets are built:
        //   • fullSlugs  — the complete extracted slug (e.g. "chapter-1-2")
        //   • baseSlugs  — the slug with any trailing collision suffix stripped
        //                  (e.g. "chapter-1-2" → "chapter-1"; "chapter-1" stays "chapter-1"
        //                   because trailing "-1" uses suffix ≥ 2 rule, see below)
        // Collision detection uses baseSlugs; suffix selection uses fullSlugs.
        let regex = try? NSRegularExpression(pattern: #"^\d{2,9}-(.+?)(\.[^.]+)?$"#)
        // Matches a trailing collision suffix: dash followed by an integer ≥ 2.
        let suffixRegex = try? NSRegularExpression(pattern: #"-(\d+)$"#)

        var fullSlugs = Set<String>()
        var baseSlugs = Set<String>()

        for name in siblings {
            let range = NSRange(name.startIndex..., in: name)
            guard let regex,
                  let match = regex.firstMatch(in: name, range: range),
                  let slugRange = Range(match.range(at: 1), in: name) else { continue }
            // Match if extension matches (for documents) or no extension (for folders)
            let extPart = match.range(at: 2).location != NSNotFound
                ? Range(match.range(at: 2), in: name).map { String(name[$0]) }
                : nil
            let shouldInclude: Bool
            if isFolder {
                shouldInclude = extPart == nil
            } else if let ext {
                shouldInclude = extPart == ".\(ext)"
            } else {
                shouldInclude = false
            }
            guard shouldInclude else { continue }

            let slug = String(name[slugRange])
            fullSlugs.insert(slug)

            // Strip trailing "-N" (N ≥ 2) to get the canonical base slug.
            let stripped: String
            let slugNSRange = NSRange(slug.startIndex..., in: slug)
            if let suffixRegex,
               let suffixMatch = suffixRegex.firstMatch(in: slug, range: slugNSRange),
               let nRange = Range(suffixMatch.range(at: 1), in: slug),
               let n = Int(slug[nRange]),
               n >= 2 {
                stripped = String(slug[slug.startIndex ..< slug.index(slug.endIndex, offsetBy: -suffixMatch.range(at: 0).length)])
            } else {
                stripped = slug
            }
            baseSlugs.insert(stripped)
        }

        // If the base slug doesn't appear among canonical (stripped) slugs, no collision.
        if !baseSlugs.contains(base) {
            return base
        }
        // Find lowest suffix N ≥ 2 not already taken (checked against full slugs).
        var n = 2
        while fullSlugs.contains("\(base)-\(n)") {
            n += 1
        }
        return "\(base)-\(n)"
    }
}
