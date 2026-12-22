import Foundation

/// A Final Draft file built in memory from invented text: the script's
/// paragraphs, and whatever else of the file a test names.
struct FinalDraftXMLFixture {
    /// What goes inside `Content`.
    var content: String
    /// What goes inside `TitlePage/Content`.
    var titlePage: String?
    /// Whole elements beside them.
    var rest = ""
    var attributes = "DocumentType=\"Script\" Template=\"No\" Version=\"6\""

    init(_ content: String, titlePage: String? = nil, rest: String = "") {
        (self.content, self.titlePage, self.rest) = (content, titlePage, rest)
    }

    var text: String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"no\" ?>\n<FinalDraft \(attributes)>\n  <Content>\n\(content)\n  </Content>\n"
            + (titlePage.map { "  <TitlePage>\n    <Content>\n\($0)\n    </Content>\n  </TitlePage>\n" } ?? "") + rest + "\n</FinalDraft>\n"
    }

    var data: Data { Data(text.utf8) }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func text(_ text: String, _ attributes: String = "") -> String { "<Text \(attributes)>\(escaped(text))</Text>" }

    /// A paragraph of one plain run, and `inside` it before that.
    static func line(_ type: String, _ text: String, _ attributes: String = "", inside: String = "") -> String {
        "    <Paragraph Type=\"\(type)\" \(attributes)>\n      \(inside)\(self.text(text))\n    </Paragraph>\n"
    }

    static func paragraph(_ type: String, _ inside: String, _ attributes: String = "") -> String {
        "    <Paragraph Type=\"\(type)\" \(attributes)>\(inside)</Paragraph>\n"
    }

    static func centred(_ text: String, _ style: String = "") -> String {
        "<Paragraph Alignment=\"Center\"><Text Style=\"\(style)\">\(escaped(text))</Text></Paragraph>"
    }
    static func foot(_ text: String) -> String { "<Paragraph Alignment=\"Full\"><Text>\(escaped(text))</Text></Paragraph>" }
    static let gap = "<Paragraph Alignment=\"Center\"><Text></Text></Paragraph>"

    static func note(_ text: String, _ attributes: String = "") -> String {
        "<ScriptNote \(attributes)>\n        <Paragraph>\n          <Text>\(escaped(text))</Text>\n        </Paragraph>\n      </ScriptNote>"
    }
    static func notes(_ notes: String...) -> String { "  <ScriptNotes>\(notes.joined(separator: "\n"))</ScriptNotes>\n" }

    static func settings(_ type: String, style: String = "", alignment: String = "Left", paginateAs: String? = nil) -> String {
        "  <ElementSettings Type=\"\(type)\"><FontSpec Style=\"\(style)\"/><ParagraphSpec Alignment=\"\(alignment)\"/>"
            + (paginateAs.map { "<Behavior PaginateAs=\"\($0)\" ReturnKey=\"Action\"/>" } ?? "") + "</ElementSettings>\n"
    }
}
