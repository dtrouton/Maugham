import Foundation
import MaughamCore

/// Rewrites `[[Title]]` wiki-link occurrences in a document body when the
/// referenced document is renamed. Match is case-insensitive and trims
/// whitespace inside the brackets (matching the resolver in
/// `WikiLinkProject`); replacement uses the new title's exact casing
/// without any padding whitespace.
public enum WikiLinkRewriter {

    /// Returns a rewritten body with every `[[oldTitle]]` replaced by
    /// `[[newTitle]]`. Returns nil when no replacements were made — the
    /// caller can use that signal to skip the disk write.
    public static func rewrite(
        body: String,
        oldTitle: String,
        newTitle: String
    ) -> String? {
        rewriteReporting(body: body, oldTitle: oldTitle, newTitle: newTitle)?.text
    }

    /// `rewrite`, and each link it replaced as an edit for the identity door,
    /// in the order made (back to front, so each is against the text before
    /// it). `.inPlace`: a link rewritten inside its line moves no paragraph
    /// boundary (a title holding a line break would, and the door then
    /// falls back on the changed count).
    static func rewriteReporting(
        body: String,
        oldTitle: String,
        newTitle: String
    ) -> (text: String, edits: [CommittedEdit])? {
        let normalizedOld = oldTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalizedOld.isEmpty else { return nil }

        let nsBody = body as NSString
        guard let regex = try? NSRegularExpression(
            pattern: #"\[\[([^\[\]\n]+?)\]\]"#) else {
            return nil
        }

        let fullRange = NSRange(location: 0, length: nsBody.length)
        let matches = regex.matches(in: body, range: fullRange)
        guard !matches.isEmpty else { return nil }

        // Build the rewrite back-to-front so earlier ranges stay valid.
        var output = body
        var edits: [CommittedEdit] = []
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2,
                  let outerRange = Range(match.range, in: output),
                  let innerRange = Range(match.range(at: 1), in: output) else {
                continue
            }
            let inner = String(output[innerRange])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard inner == normalizedOld else { continue }
            let link = "[[\(newTitle)]]"
            output.replaceSubrange(outerRange, with: link)
            edits.append(CommittedEdit(range: match.range.location..<NSMaxRange(match.range),
                                       replacement: link, act: .inPlace))
        }

        return edits.isEmpty ? nil : (output, edits)
    }

    /// Every pair applied in order; nil when none replaced anything — the same
    /// skip-the-write signal `rewrite` gives for one pair.
    public static func rewriteAll(
        body: String, pairs: [(old: String, new: String)]
    ) -> String? {
        rewriteAllReporting(body: body, pairs: pairs)?.text
    }

    /// `rewriteAll`, and every link it replaced as an edit for the identity
    /// door, pair after pair, each against the text before it.
    static func rewriteAllReporting(
        body: String, pairs: [(old: String, new: String)]
    ) -> (text: String, edits: [CommittedEdit])? {
        var out = body
        var edits: [CommittedEdit] = []
        for pair in pairs {
            if let r = rewriteReporting(body: out, oldTitle: pair.old, newTitle: pair.new) {
                out = r.text
                edits += r.edits
            }
        }
        return edits.isEmpty ? nil : (out, edits)
    }
}
