import Foundation
import MaughamCore

/// The one place a file is matched to a reader: by its first bytes, then by its
/// extension. Answers a document or throws an `ImportRefusal`.
enum ImportReaders {

    static func read(_ file: ImportFile) throws -> ImportedDocument {
        let ext = (file.name as NSString).pathExtension.lowercased()
        // Said from the name: a `.pages` folder has no bytes, and a Final Draft
        // file would otherwise pass for text or for noise.
        if ext == "pages" { throw ImportRefusal.pagesDocument }
        if ext == "fdr" || ext == "fdx" { throw ImportRefusal.finalDraft }

        let data = file.data
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return try WordReader.read(data) }
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) { return try AttributedReader.doc(data) }
        if isRTF(data) { return try AttributedReader.rtf(data) }
        if ext == "docx" { return try WordReader.read(data) }
        if ext == "rtf" { throw ImportRefusal.damaged }
        if isFinalDraftXML(data) { throw ImportRefusal.finalDraft }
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
        let head = String(decoding: data.prefix(512), as: UTF8.self)
        return head.contains("<?xml") && head.contains("<FinalDraft")
    }
}
