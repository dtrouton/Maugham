import Foundation
@testable import Maugham

/// A Word file built in memory from invented text: the parts a test names, and
/// the package around them.
struct WordFixture {
    struct Link { let id, type, target: String; var external = false }

    /// What goes inside `w:body`.
    var body: String
    var styles: String?
    var numbering: String?
    var footnotes: String?
    var endnotes: String?
    var comments: String?
    var commentsExtended: String?
    /// Whole parts by path, and their bytes.
    var media: [String: Data] = [:]
    /// From the document, besides the ones its parts need.
    var links: [Link] = []
    var documentPath = "word/document.xml"

    init(_ body: String) { self.body = body }

    static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let names = """
    xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="\(office)" \
    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
    xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" \
    xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math" \
    xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
    xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape" \
    xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" \
    xmlns:w15="http://schemas.microsoft.com/office/word/2012/wordml" \
    xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office"
    """

    static func part(_ root: String, _ inside: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><\(root) \(names)>\(inside)</\(root)>"
    }

    static func relationships(_ links: [Link]) -> String {
        "<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + links.map {
                "<Relationship Id=\"\($0.id)\" Type=\"\(office)/\($0.type)\" Target=\"\($0.target)\""
                    + ($0.external ? " TargetMode=\"External\"/>" : "/>")
            }.joined() + "</Relationships>"
    }

    /// The package's parts, in order. A test may change one before zipping it.
    var parts: [(path: String, data: Data)] {
        let folder = (documentPath as NSString).deletingLastPathComponent
        let own: [(name: String, root: String, inside: String?)] = [
            ("styles", "w:styles", styles), ("numbering", "w:numbering", numbering),
            ("footnotes", "w:footnotes", footnotes), ("endnotes", "w:endnotes", endnotes),
            ("comments", "w:comments", comments), ("commentsExtended", "w15:commentsEx", commentsExtended),
        ]
        let present = own.filter { $0.inside != nil }
        let all = present.map { Link(id: "own-\($0.name)", type: $0.name, target: "\($0.name).xml") } + links
        var out: [(String, Data)] = [
            ("[Content_Types].xml", Data("<Types/>".utf8)),
            ("_rels/.rels", Data(Self.relationships(
                [Link(id: "rId1", type: "officeDocument", target: documentPath)]).utf8)),
            (documentPath, Data(Self.part("w:document", "<w:body>\(body)</w:body>").utf8)),
            ("\(folder)/_rels/\((documentPath as NSString).lastPathComponent).rels", Data(Self.relationships(all).utf8)),
        ]
        out += present.map { ("\(folder)/\($0.name).xml", Data(Self.part($0.root, $0.inside!).utf8)) }
        out += media.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        return out
    }

    func data() throws -> Data { try Self.zip(parts) }

    static func zip(_ parts: [(path: String, data: Data)]) throws -> Data {
        Data(try ZipArchive.encode(parts.map { .init(path: $0.path, data: $0.data, compress: true) }))
    }

    func read(_ limits: WordPackage.Limits = .init()) throws -> ImportedDocument { try WordReader.read(data(), limits: limits) }

    // MARK: - Word's own shapes

    static func p(_ inside: String, _ properties: String = "") -> String {
        "<w:p>" + (properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>") + inside + "</w:p>"
    }

    static func styled(_ style: String, _ text: String) -> String { p(r(text), "<w:pStyle w:val=\"\(style)\"/>") }

    static func t(_ text: String) -> String { "<w:t xml:space=\"preserve\">\(text)</w:t>" }

    static func r(_ text: String, _ properties: String = "") -> String { raw(t(text), properties) }

    static func raw(_ inside: String, _ properties: String = "") -> String {
        "<w:r>" + (properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>") + inside + "</w:r>"
    }

    static func ins(_ inside: String, by author: String = "Ada Quill", at date: String = "2026-03-01T09:00:00Z") -> String {
        "<w:ins w:id=\"1\" w:author=\"\(author)\" w:date=\"\(date)\">\(inside)</w:ins>"
    }

    static func del(_ text: String, by author: String = "Ada Quill", at date: String = "2026-03-01T09:00:00Z") -> String {
        "<w:del w:id=\"1\" w:author=\"\(author)\" w:date=\"\(date)\"><w:r><w:delText xml:space=\"preserve\">\(text)</w:delText></w:r></w:del>"
    }

    /// Paragraph properties of one whose own mark is inserted or deleted.
    static func mark(_ kind: String, by author: String = "Ada Quill") -> String {
        "<w:rPr><w:\(kind) w:id=\"1\" w:author=\"\(author)\" w:date=\"2026-03-01T09:00:00Z\"/></w:rPr>"
    }

    static func style(_ id: String, _ name: String, basedOn: String? = nil, type: String = "paragraph",
                      _ inside: String = "") -> String {
        "<w:style w:type=\"\(type)\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>"
            + (basedOn.map { "<w:basedOn w:val=\"\($0)\"/>" } ?? "") + inside + "</w:style>"
    }

    static func table(_ rows: [[String]]) -> String {
        "<w:tbl><w:tblPr/>" + rows.map { row in
            "<w:tr>" + row.map { "<w:tc><w:tcPr/>\($0)</w:tc>" }.joined() + "</w:tr>"
        }.joined() + "</w:tbl>"
    }

    static func picture(_ id: String, attribute: String = "r:embed") -> String {
        "<w:drawing><a:graphic><a:graphicData><a:blip \(attribute)=\"\(id)\"/></a:graphicData></a:graphic></w:drawing>"
    }

    static func textBox(_ paragraphs: String) -> String {
        "<w:drawing><a:graphic><a:graphicData><wps:wsp><wps:txbx><w:txbxContent>\(paragraphs)</w:txbxContent></wps:txbx></wps:wsp></a:graphicData></a:graphic></w:drawing>"
    }

    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])

    // MARK: - Google Docs' shapes

    /// Every paragraph and run carries its whole look, most of it turned off.
    static func google(_ runs: String, _ properties: String = "") -> String {
        """
        <w:p w:rsidR="00000000" w14:paraId="00000001"><w:pPr>\(properties)<w:keepNext w:val="0"/>\
        <w:pageBreakBefore w:val="0"/><w:pBdr><w:top w:space="0" w:sz="0" w:val="nil"/>\
        <w:bottom w:space="0" w:sz="0" w:val="nil"/></w:pBdr><w:shd w:fill="auto" w:val="clear"/>\
        <w:rPr/></w:pPr>\(runs)</w:p>
        """
    }

    static func googleRun(_ text: String, _ properties: String = "") -> String {
        "<w:r w:rsidR=\"00000000\"><w:rPr>\(properties)<w:rtl w:val=\"0\"/></w:rPr>\(t(text))</w:r>"
    }

    /// The last paragraph of a tab: the next one starts a section.
    static let googleTabEnd = google("", "<w:sectPr><w:type w:val=\"nextPage\"/><w:pgSz w:h=\"16834\" w:w=\"11909\"/></w:sectPr>")
}
