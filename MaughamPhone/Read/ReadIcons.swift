import Foundation
import MaughamCore

/// Pure SF-Symbol mapping for the Read-tab navigation (E.3). Kept out of the
/// view bodies so it's trivially unit-testable and the same icon vocabulary is
/// reused across the projects list, the binder, and research rows.
enum ReadIcons {

    /// Icon for a binder structure node. Groups are folders; documents take an
    /// extension-derived icon (screenplay pages get the film clapper). An
    /// unreadable/path-less document falls back to a generic page.
    static func structureSymbol(_ item: StructureItem) -> String {
        guard item.type == .document else { return "folder" }
        guard let url = BinderRouting.isReadableDocument(item)
            ? URL(fileURLWithPath: item.path ?? "")
            : nil
        else { return "doc" }
        return DocumentFormat(url: url)?.symbolName ?? "doc"
    }

    /// Icon for a research asset, keyed by its declared kind. nil kind → page.
    static func researchSymbol(_ kind: ResearchItem.AssetKind?) -> String {
        switch kind {
        case .image: return "photo"
        case .document: return "doc.text"
        case .pdf: return "doc.richtext"
        case .audio: return "waveform"
        case .link: return "link"
        case .table: return "tablecells"
        case nil: return "doc"
        }
    }

    /// Generic icon for a Palette section row. Kept generic ON PURPOSE: a card's
    /// `kind` lives inside the file, not the manifest, so keying the row icon on
    /// kind would force a per-row file parse (tripwire 4). The kind-specific icon
    /// appears in the card detail view instead, where the file is already parsed.
    static let paletteRowSymbol = "paintpalette"

    /// Kind-specific icon for the palette CARD DETAIL (the file is parsed there).
    /// Mirrors the Mac's palette kind vocabulary.
    static func paletteKindSymbol(_ kind: PaletteCard.Kind) -> String {
        switch kind {
        case .location: return "mappin.and.ellipse"
        case .character: return "person"
        case .motif: return "sparkles"
        case .other: return "square.grid.2x2"
        }
    }

    /// Sense-group icon for the card detail. Phone-local twin of the Mac's
    /// `PaletteCardReadView.senseSymbol` (app-target static, not reusable
    /// across modules).
    static func senseSymbol(_ sense: PaletteCard.Sense) -> String {
        switch sense {
        case .sight: return "eye"
        case .sound: return "ear"
        case .smell: return "nose"
        case .touch: return "hand.raised"
        case .taste: return "mouth"
        }
    }

    /// Whether a research asset is openable in the reader: only text-like
    /// documents (`.document`/nil kind with a real path). Images, PDFs, audio
    /// and links are listed but disabled — the reader renders text, not media.
    /// The path must sit inside a research root (`ResearchRoots`, the one
    /// spelling both apps share): a synced manifest's `.document` naming a
    /// manuscript or a `.maugham/` file is not Research and is not listed.
    static func isReadableResearch(_ item: ResearchItem, structure: [StructureItem]) -> Bool {
        guard item.type == .asset else { return false }
        guard let path = item.path, !path.isEmpty,
              ResearchRoots.isInsideAResearchRoot(path, structure: structure) else { return false }
        switch item.kind {
        case .document, .none: return true
        case .image, .pdf, .audio, .link, .table: return false
        }
    }
}
