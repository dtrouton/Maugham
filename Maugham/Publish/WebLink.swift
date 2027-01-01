import Foundation

/// **An address a published link may open**: `http`, `https` or `mailto`, and
/// nothing else. Every emitter's link is built from one of these, so the
/// allow-list is asked once, here, and a value of this type is proof it was.
///
/// `url` is the typed address as a URI (RFC 3986): ASCII only, every character
/// a URI may not hold percent-encoded (a space, `\`, `{`, `}`, quotes, `<`,
/// `>`, `^`, `|`, a backtick, non-Latin letters), a `%` that starts no escape
/// spelt `%25`, a non-Latin host in its `xn--` form. An address already
/// written as a URI is unchanged. Each format still escapes what its own
/// syntax gives a meaning (`LaTeXBodyEmitter.address`, `XHTMLEscape.attribute`,
/// `OOXMLEscape.text`).
public struct WebAddress: Equatable, Sendable {
    public let url: String

    /// Nil for anything that is not a web or mail address: the text it came
    /// from then prints as it was typed.
    public init?(_ typed: String) {
        guard let colon = typed.firstIndex(of: ":") else { return nil }
        let scheme = String(typed[..<colon])
        let rest = typed[typed.index(after: colon)...].unicodeScalars
        guard !rest.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        switch scheme.lowercased() {
        case "http", "https":
            guard rest.starts(with: "//".unicodeScalars) else { return nil }
            let body = rest.dropFirst(2)
            let end = body.firstIndex { "/?#".unicodeScalars.contains($0) } ?? body.endIndex
            guard let authority = Self.authority(body[..<end]) else { return nil }
            url = scheme + "://" + authority + Self.encoded(body[end...])
        case "mailto":
            let to = rest.prefix { $0 != "?" }
            guard let at = to.firstIndex(of: "@"), at != to.startIndex,
                  to.index(after: at) != to.endIndex else { return nil }
            url = scheme + ":" + Self.encoded(rest)
        default:
            return nil
        }
    }

    /// `user@host:port`. A character that has no place in a host refuses the
    /// address rather than being encoded: `https://good.com\@bad.com` must not
    /// become a link to somewhere its reader would not expect.
    private static func authority(_ typed: Substring.UnicodeScalarView.SubSequence) -> String? {
        guard !typed.contains(where: { $0.properties.isWhitespace || "\\\"<>{}|^`%".unicodeScalars.contains($0) })
        else { return nil }
        let at = typed.lastIndex(of: "@")
        let user = at.map { encoded(typed[..<$0]) + "@" } ?? ""
        let hostAndPort = at.map { typed[typed.index(after: $0)...] } ?? typed
        if hostAndPort.first == "[" {   // an IPv6 literal
            let literal = String(hostAndPort)
            return literal.range(of: #"^\[[0-9A-Fa-f:.]+\](:[0-9]*)?$"#, options: .regularExpression) == nil
                ? nil : user + literal
        }
        let colon = hostAndPort.firstIndex(of: ":")
        let host = String(colon.map { hostAndPort[..<$0] } ?? hostAndPort)
        let port = String(colon.map { hostAndPort[$0...] } ?? hostAndPort[hostAndPort.endIndex...])
        guard !host.isEmpty, port.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }),
              !host.contains("["), !host.contains("]") else { return nil }
        if host.unicodeScalars.allSatisfy(\.isASCII) { return user + host + port }
        guard let encodedHost = URLComponents(string: "https://\(host)/")?.encodedHost,
              !encodedHost.isEmpty, encodedHost.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        return user + encodedHost + port
    }

    /// Everything a URI may hold after its host, as it is; the rest as
    /// UTF-8 percent escapes. The first `#` opens the fragment, a later one is
    /// a character in it.
    private static func encoded(_ typed: some Sequence<Unicode.Scalar>) -> String {
        let scalars = Array(typed)
        var out = ""
        var inFragment = false
        for (i, scalar) in scalars.enumerated() {
            switch scalar {
            case "#" where !inFragment:
                inFragment = true
                out += "#"
            case "%" where i + 2 < scalars.count && isHex(scalars[i + 1]) && isHex(scalars[i + 2]):
                out += "%"
            case _ where isURICharacter(scalar):
                out.unicodeScalars.append(scalar)
            default:
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            }
        }
        return out
    }

    private static func isHex(_ s: Unicode.Scalar) -> Bool { s.properties.isASCIIHexDigit }

    /// RFC 3986's unreserved characters, `:` `/` `?` `@`, and the sub-delimiters.
    private static func isURICharacter(_ s: Unicode.Scalar) -> Bool {
        switch s {
        case "a"..."z", "A"..."Z", "0"..."9": return true
        default: return "-._~:/?@!$&'()*+,;=".unicodeScalars.contains(s)
        }
    }
}

/// One `[words](address)` in a block of prose, as UTF-16 ranges.
struct WebLinkSpan: Equatable {
    /// The whole of it, `[` to `)`.
    let range: NSRange
    /// The words, between the brackets.
    let label: NSRange
    let address: WebAddress
    /// The backslashes in the words that only escape a bracket.
    let escapes: [Int]

    /// `](address)`: all that follows the words.
    var tail: NSRange {
        NSRange(location: NSMaxRange(label), length: NSMaxRange(range) - NSMaxRange(label))
    }
}

/// Finds the inline links of CommonMark's shape in one block of prose:
/// balanced brackets in the words and in the address, a backslash before a
/// bracket, `<…>` around an address with a space, a title after it (read, and
/// printed nowhere). Straight and curly quotes both open a title, since
/// Maugham curls the ones a writer types.
///
/// Left as typed: an image, a link around an image or another link, no words,
/// and any address `WebAddress` refuses.
enum WebLinkScanner {

    /// - Parameters:
    ///   - solid: spans already read as something else (code, a wiki link, a
    ///     hard break): never entered, and an address that meets one is none.
    ///   - markers: footnote marks, citations and cross-references: never
    ///     entered from the words, but an address may hold one's spelling.
    static func scan(_ ns: NSString, solid: [NSRange], markers: [NSRange]) -> [WebLinkSpan] {
        var steps = 0
        return scan(ns, solid: solid, markers: markers, titleSteps: &steps)
    }

    /// `titleSteps` is how many characters were gone through for titles' ends.
    static func scan(_ ns: NSString, solid: [NSRange], markers: [NSRange], titleSteps: inout Int) -> [WebLinkSpan] {
        guard ns.range(of: "](", options: .literal).location != NSNotFound else { return [] }
        let u = Array((ns as String).utf16)
        var jump: [Int: Int] = [:]
        for r in solid + markers { jump[r.location] = NSMaxRange(r) }

        var out: [WebLinkSpan] = []
        var openers: [(at: Int, isImage: Bool)] = []
        var escapes: [Int] = []
        /// Openers before this one can no longer make a link: one closed after them.
        var spent = 0
        var titleEnds = TitleEnds()
        defer { titleSteps = titleEnds.steps }
        var i = 0
        while i < u.count {
            if let end = jump[i] { i = end; continue }
            switch u[i] {
            case backslash where i + 1 < u.count && isBracketOrBackslash(u[i + 1]):
                if u[i + 1] != backslash { escapes.append(i) }
                i += 2
            case openBracket:
                openers.append((i, i > 0 && u[i - 1] == bang))
                i += 1
            case closeBracket:
                let close = i
                i += 1
                guard let opener = openers.popLast(), openers.count >= spent,
                      i < u.count, u[i] == openParen, let target = destination(u, from: i + 1, &titleEnds) else {
                    spent = min(spent, openers.count)
                    continue
                }
                let tail = NSRange(location: close, length: target.end - close)
                guard !solid.contains(where: { NSIntersectionRange($0, tail).length > 0 }),
                      !markers.contains(where: { crosses($0, tail) }) else { continue }
                spent = openers.count
                i = target.end
                let label = NSRange(location: opener.at + 1, length: close - opener.at - 1)
                guard !opener.isImage, let address = WebAddress(target.typed),
                      !ns.substring(with: label).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { continue }
                out.append(WebLinkSpan(range: NSRange(location: opener.at, length: target.end - opener.at),
                                       label: label, address: address,
                                       escapes: escapes.filter { NSLocationInRange($0, label) }))
            default:
                i += 1
            }
        }
        return out
    }

    /// Overlaps `tail` without lying inside it.
    private static func crosses(_ marker: NSRange, _ tail: NSRange) -> Bool {
        let shared = NSIntersectionRange(marker, tail).length
        return shared > 0 && shared < marker.length
    }

    /// Where a title's closing mark was last found, by the mark, so that a
    /// paragraph of `](a (` is gone over once and not from each of them. A search
    /// from any later title, up to where the last one ended, ends there too: it
    /// starts after an opening mark, never between a backslash and what it escapes.
    private struct TitleEnds {
        private var known: [UInt16: (from: Int, end: Int?)] = [:]
        private(set) var steps = 0

        /// Starts are asked in the paragraph's order.
        mutating func end(of close: UInt16, _ u: [UInt16], from start: Int) -> Int? {
            if let known = known[close], start >= known.from, start <= known.end ?? .max { return known.end }
            var i = start
            while i < u.count, u[i] != close { i += u[i] == backslash ? 2 : 1; steps += 1 }
            let end = i < u.count ? i : nil
            known[close] = (start, end)
            return end
        }
    }

    /// What follows `](`, up to and including its `)`: the address with its
    /// escapes taken off (possibly empty), and where it ends. Nil when the
    /// shape is no link's.
    private static func destination(_ u: [UInt16], from start: Int, _ titleEnds: inout TitleEnds) -> (typed: String, end: Int)? {
        var i = skipSpaces(u, start)
        var typed: [UInt16] = []
        /// An escaped character, taken as itself.
        func escaped() -> UInt16? {
            i + 1 < u.count && u[i] == backslash && isPunctuation(u[i + 1]) ? u[i + 1] : nil
        }
        if i < u.count, u[i] == lessThan {
            i += 1
            while true {
                guard i < u.count, u[i] != newline, u[i] != lessThan else { return nil }
                if u[i] == greaterThan { i += 1; break }
                if let c = escaped() { typed.append(c); i += 2 } else { typed.append(u[i]); i += 1 }
            }
        } else {
            var depth = 0
            while i < u.count, !isSpace(u[i]) {
                if let c = escaped() { typed.append(c); i += 2; continue }
                if u[i] == openParen {
                    depth += 1
                    // No address nests this deep; a run of `(` must not be read
                    // to the paragraph's end from every bracket before it.
                    guard depth <= 32 else { return nil }
                }
                if u[i] == closeParen {
                    if depth == 0 { break }
                    depth -= 1
                }
                typed.append(u[i])
                i += 1
            }
            guard depth == 0 else { return nil }
        }
        let afterAddress = i
        i = skipSpaces(u, i)
        if i > afterAddress, i < u.count, let close = titleClose[u[i]] {
            guard let end = titleEnds.end(of: close, u, from: i + 1) else { return nil }
            i = skipSpaces(u, end + 1)
        }
        guard i < u.count, u[i] == closeParen else { return nil }
        return (String(decoding: typed, as: UTF16.self), i + 1)
    }

    // MARK: - characters

    private static let backslash: UInt16 = 92, openBracket: UInt16 = 91, closeBracket: UInt16 = 93
    private static let openParen: UInt16 = 40, closeParen: UInt16 = 41
    private static let lessThan: UInt16 = 60, greaterThan: UInt16 = 62
    private static let bang: UInt16 = 33, newline: UInt16 = 10

    /// A title's opening mark and the mark that closes it.
    private static let titleClose: [UInt16: UInt16] = [
        34: 34, 39: 39, openParen: closeParen, 0x201C: 0x201D, 0x2018: 0x2019,
    ]

    private static func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == newline || c == 13 }

    private static func skipSpaces(_ u: [UInt16], _ start: Int) -> Int {
        var i = start
        while i < u.count, u[i] == 32 || u[i] == 9 { i += 1 }
        return i
    }

    private static func isBracketOrBackslash(_ c: UInt16) -> Bool {
        c == openBracket || c == closeBracket || c == backslash
    }

    /// ASCII punctuation, which a backslash takes as itself.
    private static func isPunctuation(_ c: UInt16) -> Bool {
        (33...47).contains(c) || (58...64).contains(c) || (91...96).contains(c) || (123...126).contains(c)
    }
}
