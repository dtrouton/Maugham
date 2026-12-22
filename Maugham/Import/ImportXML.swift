import Foundation

/// An XML part of a file somebody else made, as a tree of values.
///
/// Read with `XMLParser` and not `XMLDocument`, which hides a text node that is
/// only spaces (the space between two italic words), ends the process on deep
/// nesting, and expands entities before anyone can look. Here nesting past
/// `maxDepth` is refused, so building, walking and freeing a tree all fit the
/// 512 KB stack of a background thread; a file with a DTD, which is where an
/// entity is declared, is refused before it is parsed; and nothing outside the
/// data is ever loaded.
enum ImportXML {

    struct Node: Sendable {
        /// `prefix:local`, with the prefix `parse` was given for the element's
        /// namespace, whatever the file calls it; `local` alone for any other.
        let name: String
        /// Pairs, not a dictionary, which costs twice the memory.
        fileprivate(set) var attributes: [(name: String, value: String)] = []
        var children: [Node] = []
        /// The characters directly inside it.
        var text = ""
        /// Whether `xml:space` asks for the spaces at its ends to be kept.
        var preservesSpace = false

        subscript(_ attribute: String) -> String? { attributes.first { $0.name == attribute }?.value }

        func child(_ name: String) -> Node? { children.first { $0.name == name } }
    }

    static let maxDepth = 128

    /// What one file may cost, shared by everything read from it. An element is
    /// three units, each of its attributes one, four bytes of
    /// text one, and 64 bytes of a part one:
    /// a tree takes far more memory than the bytes it is written in, so those
    /// alone are no limit. Whoever reads the tree spends more where a little of
    /// the file makes a lot of the document.
    final class Budget {
        private(set) var left: Int
        /// How often a reader went on to spend when there was none: what it did for
        /// nothing, which a test can count.
        private(set) var refused = 0

        init(units: Int) { left = units }

        var isSpent: Bool { left < 0 }

        /// False once more is spent than there was.
        @discardableResult
        func spend(_ units: Int) -> Bool {
            if left >= 0 { left -= min(max(units, 0), left + 1) } else { refused += 1 }
            return !isSpent
        }
    }

    /// `prefixes` gives the prefix to use for each namespace. Throws an
    /// `ImportRefusal`: a tree is whole or there is none.
    static func parse(_ data: Data, prefixes: [String: String], budget: Budget) throws -> Node {
        guard budget.spend(data.count / 64) else { throw ImportRefusal.tooLarge }
        guard isPlain(data) else { throw ImportRefusal.damaged }
        let builder = Builder(prefixes: prefixes, budget: budget)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = builder
        let parsed = parser.parse()
        if let refusal = builder.refusal { throw refusal }
        guard parsed, let root = builder.root else { throw ImportRefusal.damaged }
        return root
    }

    /// No DTD, in an encoding where one would be seen. The bytes are asked, since
    /// `XMLParser` says nothing of some declarations and then drops the text
    /// after the entity. No office file has one, and `<` is never bare in text.
    private static func isPlain(_ data: Data) -> Bool {
        let mark = Array("<!DOCTYPE".utf8)
        for width in [1, 2, 4] {
            let wide = Data(mark.dropLast().flatMap { [$0] + Array(repeating: 0, count: width - 1) } + [mark[mark.count - 1]])
            if data.range(of: wide) != nil { return false }
        }
        let head = data.prefix(400).filter { $0 != 0 && $0 < 0x80 }
        guard let start = head.first, start == UInt8(ascii: "<") || start <= 0x20 else { return false }
        let declaration = String(decoding: head, as: UTF8.self).prefix { $0 != ">" }.lowercased()
        guard declaration.hasPrefix("<?xml"), let named = declaration.range(of: "encoding") else { return true }
        let name = declaration[named.upperBound...].drop { " =\"'\t\r\n".contains($0) }.prefix { !"\"' ?".contains($0) }
        return ["utf-8", "utf8", "utf-16", "utf-16le", "utf-16be", "us-ascii", "ascii", "iso-8859-1", "windows-1252"].contains(String(name))
    }

    private final class Builder: NSObject, XMLParserDelegate {
        let prefixes: [String: String]
        let budget: Budget
        var open: [Node] = []
        var root: Node?
        var refusal: ImportRefusal?
        /// The namespaces in force for each of the file's own prefixes.
        private var mappings: [String: [String]] = [:]
        private var attributeNames: [String: String] = [:]

        init(prefixes: [String: String], budget: Budget) {
            self.prefixes = prefixes
            self.budget = budget
        }

        private func refuse(_ reason: ImportRefusal, _ parser: XMLParser) {
            refusal = refusal ?? reason
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI uri: String) {
            mappings[prefix, default: []].append(uri)
            attributeNames = [:]
        }

        func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
            _ = mappings[prefix]?.popLast()
            attributeNames = [:]
        }

        private func attributeName(_ written: String) -> String {
            if let known = attributeNames[written] { return known }
            var name = written
            if let colon = written.firstIndex(of: ":"), let uri = mappings[String(written[..<colon])]?.last,
               let prefix = prefixes[uri] {
                name = prefix + written[colon...]
            }
            attributeNames[written] = name
            return name
        }

        func parser(_ parser: XMLParser, didStartElement local: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            guard refusal == nil else { return }
            guard open.count < ImportXML.maxDepth else { return refuse(.tooDeep, parser) }
            guard budget.spend(3 + attributes.count) else { return refuse(.tooLarge, parser) }
            var node = Node(name: namespaceURI.flatMap { prefixes[$0] }.map { "\($0):\(local)" } ?? local)
            node.attributes = attributes.map { (attributeName($0.key), $0.value) }
            node.preservesSpace = node["xml:space"].map { $0 == "preserve" } ?? open.last?.preservesSpace ?? false
            open.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement local: String, namespaceURI: String?, qualifiedName: String?) {
            guard refusal == nil, let node = open.popLast() else { return }
            if open.isEmpty { root = node } else { open[open.count - 1].children.append(node) }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard refusal == nil, !open.isEmpty else { return }
            guard budget.spend(string.utf8.count / 4) else { return refuse(.tooLarge, parser) }
            open[open.count - 1].text += string
        }

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            self.parser(parser, foundCharacters: String(decoding: block, as: UTF8.self))
        }
    }
}
