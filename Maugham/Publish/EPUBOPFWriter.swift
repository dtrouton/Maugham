import Foundation

public enum EPUBOPFWriter {

    public static func opfXML(for pkg: EPUBPackage) -> String {
        let m = pkg.metadata
        var lines: [String] = []
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"book-id\" prefix=\"maugham: https://maugham.app/ns/\">")

        // metadata
        lines.append("  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">")
        lines.append("    <dc:identifier id=\"book-id\">\(XHTMLEscape.escape(m.identifier))</dc:identifier>")
        lines.append("    <dc:title>\(XHTMLEscape.escape(m.title))</dc:title>")
        lines.append("    <dc:creator>\(XHTMLEscape.escape(m.author))</dc:creator>")
        if let s = m.subject {
            lines.append("    <dc:subject>\(XHTMLEscape.escape(s))</dc:subject>")
        }
        // One per rendered body, in order (P2). `pkg.languages` is `[m.language]`
        // for a single body, so a one-language book emits exactly the line it
        // always did.
        for tag in pkg.languages {
            lines.append("    <dc:language>\(XHTMLEscape.escape(tag))</dc:language>")
        }
        if let p = m.publisher {
            lines.append("    <dc:publisher>\(XHTMLEscape.escape(p))</dc:publisher>")
        }
        for k in m.keywords {
            lines.append("    <dc:subject>\(XHTMLEscape.escape(k))</dc:subject>")
        }
        if let year = m.publishedYear {
            lines.append("    <dc:date>\(year)</dc:date>")
        }

        lines.append("    <meta property=\"dcterms:modified\">\(XHTMLEscape.escape(m.compiledAtISO8601))</meta>")
        lines.append("    <meta property=\"maugham:version\">\(XHTMLEscape.escape(m.version))</meta>")
        if let label = m.label {
            lines.append("    <meta property=\"maugham:label\">\(XHTMLEscape.escape(label))</meta>")
        }
        lines.append("    <meta property=\"maugham:checkpoint_id\">\(XHTMLEscape.escape(m.checkpointID))</meta>")
        lines.append("    <meta property=\"maugham:compiled_at\">\(XHTMLEscape.escape(m.compiledAtISO8601))</meta>")

        if pkg.cover != nil {
            lines.append("    <meta name=\"cover\" content=\"cover-image\"/>")
        }
        lines.append("  </metadata>")

        // manifest
        lines.append("  <manifest>")
        lines.append("    <item id=\"styles\" href=\"styles.css\" media-type=\"text/css\"/>")
        lines.append("    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>")
        for s in pkg.sections {
            lines.append("    <item id=\"\(XHTMLEscape.attribute(s.id))\" href=\"\(XHTMLEscape.attribute(s.filename))\" media-type=\"application/xhtml+xml\"/>")
        }
        // Figure images: manifest items, never spine entries (R-P2-7).
        for image in pkg.images {
            lines.append("    <item id=\"img-\(XHTMLEscape.attribute(image.filename))\" href=\"\(XHTMLEscape.attribute(image.href))\" media-type=\"\(XHTMLEscape.attribute(image.mediaType))\"/>")
        }
        if let cover = pkg.cover {
            lines.append("    <item id=\"cover-image\" href=\"\(XHTMLEscape.attribute(cover.filename))\" media-type=\"\(XHTMLEscape.attribute(cover.mediaType))\" properties=\"cover-image\"/>")
        }
        lines.append("  </manifest>")

        // spine
        lines.append("  <spine>")
        lines.append("    <itemref idref=\"nav\"/>")
        for s in pkg.sections {
            lines.append("    <itemref idref=\"\(XHTMLEscape.attribute(s.id))\"/>")
        }
        lines.append("  </spine>")

        lines.append("</package>")
        return lines.joined(separator: "\n")
    }

    /// XHTML nav document with a table of contents derived from section titles.
    public static func navXHTML(for pkg: EPUBPackage) -> String {
        var lines: [String] = []
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<!DOCTYPE html>")
        lines.append("<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">")
        lines.append("<head><meta charset=\"utf-8\"/><title>\(XHTMLEscape.escape(pkg.metadata.title))</title></head>")
        lines.append("<body>")
        lines.append("<nav epub:type=\"toc\" id=\"toc\">")
        lines.append("  <h1>Contents</h1>")

        func item(_ s: EPUBPackage.Section) -> String {
            "    <li><a href=\"\(XHTMLEscape.attribute(s.filename))\">\(XHTMLEscape.escape(s.title))</a></li>"
        }

        if pkg.languages.count <= 1 || pkg.sections.isEmpty {
            // One body: one flat list, byte-identical to the nav a
            // single-language book has always shipped.
            lines.append("  <ol>")
            for s in pkg.sections { lines.append(item(s)) }
            lines.append("  </ol>")
        } else {
            // Several: a heading per body, then that body's own list. Grouped
            // by RUNS rather than by looking each language's sections up, so
            // the nav follows the order the sections are actually in — the
            // same order the spine reads them.
            var current: String? = nil
            for s in pkg.sections {
                if s.language != current {
                    if current != nil { lines.append("  </ol>") }
                    lines.append("  <h2>\(XHTMLEscape.escape(s.language))</h2>")
                    lines.append("  <ol>")
                    current = s.language
                }
                lines.append(item(s))
            }
            if current != nil { lines.append("  </ol>") }
        }
        lines.append("</nav>")
        // R-P2-6: the lists of figures and tables, each only when it has an
        // entry, so a book without them ships the nav it always did.
        lines += listNav(type: "loi", heading: pkg.listOfFiguresHeading, entries: pkg.listOfFigures)
        lines += listNav(type: "lot", heading: pkg.listOfTablesHeading, entries: pkg.listOfTables)
        lines.append("</body></html>")
        return lines.joined(separator: "\n")
    }

    private static func listNav(type: String, heading: String,
                                entries: [EPUBPackage.ListEntry]) -> [String] {
        guard !entries.isEmpty else { return [] }
        return ["<nav epub:type=\"\(type)\" id=\"\(type)\">",
                "  <h1>\(XHTMLEscape.escape(heading))</h1>",
                "  <ol>"]
            + entries.map {
                "    <li><a href=\"\(XHTMLEscape.attribute($0.href))\">\(XHTMLEscape.escape($0.title))</a></li>"
            }
            + ["  </ol>", "</nav>"]
    }

    /// Wraps a section's body XHTML in a full XHTML 5 document.
    ///
    /// The `<html>` element declares the SECTION's own language, not the
    /// publication's — which is the difference between a bilingual book that
    /// hyphenates and is spoken correctly in both halves and one that reads
    /// its translation in the source language. This is a byte change for a
    /// single-body book too, and deliberately so: a section that does not say
    /// what language it is in is the defect, not the divergence.
    ///
    /// It declares `xmlns:epub` (report foundations plan 2): a footnote's
    /// `epub:type="noteref"` and `epub:type="footnote"` are not well-formed
    /// XML without it, and a document that never uses the prefix is unharmed.
    ///
    /// A file with a web link says, ahead of the book's stylesheet, that the
    /// link looks like the text around it: reading systems colour and
    /// underline one otherwise, and an existing project's `styles.css` has
    /// never heard of it. The book's own `a.web-link` rule comes later and wins.
    public static func sectionXHTML(for section: EPUBPackage.Section) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(XHTMLEscape.attribute(section.language))" lang="\(XHTMLEscape.attribute(section.language))">
        <head>
          <meta charset="utf-8"/>
          <title>\(XHTMLEscape.escape(section.title))</title>\(quietLinks(in: section.xhtmlBody))
          <link rel="stylesheet" type="text/css" href="styles.css"/>
        </head>
        <body>
        \(section.xhtmlBody)
        </body>
        </html>
        """
    }

    private static func quietLinks(in body: String) -> String {
        guard XHTMLBodyEmitter.hasWebLink(body) else { return "" }
        return "\n  <style type=\"text/css\">a.web-link { color: inherit; text-decoration: none; }</style>"
    }
}
