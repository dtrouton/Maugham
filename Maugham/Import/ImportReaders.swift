import Foundation
import MaughamCore

/// The one place a file is matched to a reader: by its first bytes, then by its
/// extension. Answers a document or throws an `ImportRefusal`.
enum ImportReaders {

    /// The most characters written in one piece: a paragraph, a table's cell or
    /// a footnote. Measured 2026-12-22, release build: `MarkdownWriter` peaks at
    /// 0.8 GB for one of this length, and at under 0.1 GB for as much text in a
    /// table's many cells or a list's many items. A novel of 600,000 words with
    /// no paragraph in it is shorter.
    static let longestParagraph = 4_000_000

    static func read(_ file: ImportFile, longestParagraph: Int = longestParagraph) throws -> ImportedDocument {
        let document = try document(file)
        func isTooLong(_ runs: [ImportedRun]) -> Bool {
            runs.reduce(0) { $0 + $1.text.unicodeScalars.count } > longestParagraph
        }
        for paragraph in document.paragraphs {
            if isTooLong(paragraph.runs) { throw ImportRefusal.tooLarge }
            if case .table(let rows) = paragraph.role, rows.joined().contains(where: isTooLong) { throw ImportRefusal.tooLarge }
        }
        if document.footnotes.values.contains(where: isTooLong) { throw ImportRefusal.tooLarge }
        return document
    }

    /// The words of a file that stays as it is, for whoever reads it outside an
    /// import, and what of it is not among them. Bounded as an import is.
    static func words(of name: String, _ data: Data) throws -> (text: String, lost: [String]) {
        let document = try read(ImportFile(name: name, modified: nil, data: data, topLevel: URL(fileURLWithPath: name)))
        let written = MarkdownWriter.write(document)
        return (written.text, (document.losses.all + written.losses.all).filter { $0.weight == .words }.map { $0.sentence() })
    }

    private static func document(_ file: ImportFile) throws -> ImportedDocument {
        let ext = (file.name as NSString).pathExtension.lowercased()
        // Said from the name: a `.pages` folder has no bytes.
        if ext == "pages" { throw ImportRefusal.pagesDocument }

        let data = file.data
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return try WordReader.read(data) }
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) { return try AttributedReader.doc(data) }
        if isRTF(data) { return try AttributedReader.rtf(data) }
        if FinalDraftBinary.isOne(data) { return try FinalDraftBinary.read(data) }
        if isFinalDraftXML(data) { return try FinalDraftXML.read(data) }
        // The name says what it is and the bytes do not: that reader says why not.
        if ext == "docx" { return try WordReader.read(data) }
        if ext == "rtf" { throw ImportRefusal.damaged }
        if ext == "fdr" { return try FinalDraftBinary.read(data) }
        if ext == "fdx" || ext == "fdxt" { return try FinalDraftXML.read(data) }
        if let format = DocumentFormat(fileExtension: ext == "markdown" ? "md" : ext) {
            return try PlainTextReader.passingThrough(data, format: format)
        }
        return try PlainTextReader.read(data)
    }

    private static func isRTF(_ data: Data) -> Bool {
        var head = data.prefix(64)
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { head = head.dropFirst(3) }
        return head.drop { [0x20, 0x09, 0x0A, 0x0D].contains($0) }.starts(with: Array("{\\rtf".utf8))
    }

    private static func isFinalDraftXML(_ data: Data) -> Bool {
        // Without the bytes a UTF-16 file has besides, whichever way round it is.
        var start = data.prefix(8_192)
        if start.starts(with: [0xFF, 0xFE]) || start.starts(with: [0xFE, 0xFF]) { start = start.dropFirst(2) }
        let head = String(decoding: start.lazy.filter { $0 != 0 }, as: UTF8.self).drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        // Text that only speaks of one starts with something else.
        return head.hasPrefix("<FinalDraft") || (head.hasPrefix("<?xml") && head.contains("<FinalDraft"))
    }
}
