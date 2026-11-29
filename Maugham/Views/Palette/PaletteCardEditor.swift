import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MaughamCore

/// Visual editor for one palette card — replaces raw-markdown editing. Every
/// control mutates a single local `draft: PaletteCard?`; a single debounced task
/// persists it through `store.updatePaletteCard` (the model owns the file). We do
/// NOT wholesale re-seed from `store.manifest.modified` while mounted — our own
/// save bumps it and a full re-seed would clobber in-flight typing (tripwires
/// 3/6). The draft is re-seeded only when `cardId` changes; after each save the
/// fresh `imagePaths` flow back (the assets folder may have moved).
///
/// The one exception is the title. Because we seed once per `cardId`, an external
/// rename (via the research tree — same id, new title/path) leaves the draft's
/// title stale, and a naive save would treat that stale title as a rename intent
/// and revert the file to the old slug (finding E2). Two guards prevent this: the
/// persist path treats the draft title as intent only when it diverged from a
/// `baselineTitle` captured at seed (`reconciledTitle`), so the store's current
/// title wins otherwise; and a narrow title-only `.onChange` on the store item's
/// title re-syncs the field when the user has no in-editor title edit pending.
///
/// **The draft is saved through the note door's pending edit, exactly as a
/// note's typing is** (`DocumentStore.scheduleNoteSave`): the card's text,
/// rendered with the card's current title, waits in the door's per-item
/// `pending` and saves on its debounce, so a writer that settles the card
/// (`settleResearchNoteEdits`), the door's own flush, ⌘S, the typed mover
/// and the store's close all save it first. A changed TITLE is a rename and
/// goes on its own debounce through `ProjectStore.renamePaletteCard`, which
/// settles the card and writes what is on disk then under the new title.
///
/// **Text written behind the editor** (a version restored from the card's
/// inspector, a canvas Rewrite, an inbox promotion, a rename's link sweep,
/// Replace) moves the card's reload signal (`researchNoteReloadCount`): with
/// no edit pending in the door the editor re-seeds from the file, as the note
/// editor does; a reload that lands during the editor's own rename is
/// applied when the rename ends. With no window store (a load-only context)
/// the draft is persisted whole on a debounce (`persistDraft`).
struct PaletteCardEditor: View {
    let store: ProjectStore
    let cardId: String

    @State private var draft: PaletteCard?
    /// The card this editor last read (`seed`). Until it is `cardId` — a
    /// hand-over still settling, or the first read not yet made — the editor
    /// is loading, never "unavailable" (shell p3 final wave).
    @State private var seededCardId: String?
    /// The title the draft was last in sync with the store at (seed / last
    /// persist). `persist` treats the draft title as a *rename intent* only when
    /// it has diverged from this baseline — see `reconciledTitle` (finding E2).
    @State private var baselineTitle: String?
    @State private var thumbnails: [String: NSImage] = [:]
    @State private var saveTask: Task<Void, Never>?
    @State private var saveGeneration = 0
    /// The editor's own rename (or, with no window store, its whole-draft
    /// persist) is under way: a reload arriving now is applied when it ends.
    @State private var saveInFlight = false
    /// A reload arrived while `saveInFlight`.
    @State private var reloadMissed = false
    @State private var newSwatchColor: Color = .gray
    @State private var newNoteText = ""
    @State private var isDropTargeted = false
    /// Why the last drop did not land, or nil.
    ///
    /// **Cleared in `seed()`, and that is not housekeeping.** This view is NOT
    /// keyed on `cardId` — `ProjectWindow` mounts it without `.id()` and it
    /// reseeds through `.task(id: cardId)` — so `@State` survives a card switch.
    /// A refusal left behind is then a sentence about a file the writer dropped
    /// on a different card, sitting under a well it was never about.
    @State private var dropMessage: String?

    // MARK: - Tested surface (pure hex helpers)

    /// Clamp components to `0...1` and format uppercase `#RRGGBB`.
    nonisolated static func hexString(r: Double, g: Double, b: Double) -> String {
        func channel(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(r), channel(g), channel(b))
    }

    /// sRGB-convert an `NSColor` to `#RRGGBB`; nil if the colorspace conversion fails.
    nonisolated static func hexString(from nsColor: NSColor) -> String? {
        guard let c = nsColor.usingColorSpace(.sRGB) else { return nil }
        return hexString(
            r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
    }

    // MARK: - Body

    var body: some View {
        Group {
            if draft != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        titleSection
                        kindSection
                        swatchesSection
                        imagesSection
                        notesSection
                        bodySection
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if Self.isLoading(seededCardId: seededCardId, cardId: cardId) {
                ProgressView("Loading\u{2026}")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Card unavailable",
                    systemImage: "paintpalette",
                    description: Text("This palette card could not be loaded."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // **A hand-over settles first** (shell p3 Task 7 fix 2): when another
        // editor of this card has just let it go — the palette wall releasing
        // it to the card pulled up beside, or the reverse — its edit may still
        // be waiting in the note door. The file is read only after that edit
        // has landed, or this editor would seed stale and its next save write
        // over the other's last words.
        .task(id: cardId) {
            if let documentStore = store.documentStore,
               documentStore.researchNoteHasPendingSave(itemId: cardId) {
                draft = nil   // never the last card's draft under this id meanwhile
                seededCardId = nil   // loading meanwhile, not "unavailable"
                await documentStore.settleResearchNoteEdits(itemId: cardId)
                if Task.isCancelled { return }
            }
            seed()
        }
        // Shown here: the door hears an outside change to this card only
        // while an editor holds it (let go on a switch or on disappearing).
        .task(id: cardId) { await store.documentStore?.holdResearchNoteOpen(itemId: cardId) }
        .task(id: draft?.imagePaths) { loadThumbnails() }
        // A write behind the editor: re-seed, schedule nothing. Observes this
        // card's count only.
        .onChange(of: Self.reloadCount(cardId, in: store)) { _, _ in
            reloadWrittenBehind()
        }
        .onChange(of: store.paletteCardItems().first(where: { $0.id == cardId })?.title) {
            _, newTitle in
            // An external rename (research tree) changed the card's title beneath
            // the mounted editor. Adopt it into the field ONLY when the user has no
            // in-editor title edit pending (draft title still equals the last
            // synced baseline) — this narrow title-only sync can't clobber body
            // typing (we touch only the title) or a rename the user is typing.
            guard let newTitle, draft != nil, draft?.title == baselineTitle else { return }
            // The rename moved the assets folder and rewrote the refs on disk
            // (the door flushed any pending edit first): the draft's image
            // paths follow, or the next save writes the old folder back.
            let fresh = store.loadPaletteCards().first { $0.researchItemId == cardId }
            mutate { $0.with(title: newTitle, imagePaths: fresh?.imagePaths) }
            baselineTitle = newTitle
        }
    }

    // MARK: - Sections

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Title").font(.caption).foregroundStyle(.secondary)
            TextField("Untitled", text: titleBinding)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
        }
    }

    private var kindSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Kind").font(.caption).foregroundStyle(.secondary)
            // **Segments where they fit, a menu where they do not.** The
            // segmented control cannot compress: it asked about 336pt of a
            // 200pt column and widened the whole pulled-up pane past the
            // window's edge (`PulledUpFitsTheColumnTests`).
            ViewThatFits(in: .horizontal) {
                kindPicker.pickerStyle(.segmented)
                kindPicker.pickerStyle(.menu).fixedSize()
            }
        }
    }

    private var kindPicker: some View {
        Picker("Kind", selection: kindBinding) {
            ForEach(PaletteCard.Kind.allCases, id: \.self) { kind in
                Label(kind.rawValue.capitalized,
                      systemImage: PaletteCardTile.kindSymbol(for: kind))
                    .tag(kind)
            }
        }
        .labelsHidden()
    }

    @ViewBuilder
    private var swatchesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Swatches").font(.caption).foregroundStyle(.secondary)
            // Wraps: a card's swatches are as many as the writer keeps.
            FlowLayout(spacing: 6) {
                if let swatches = draft?.swatches {
                    ForEach(Array(swatches.enumerated()), id: \.offset) { index, hex in
                        swatchChip(hex: hex, index: index)
                    }
                }
                ColorPicker("", selection: $newSwatchColor, supportsOpacity: false)
                    .labelsHidden()
                    .frame(height: 28)
                    .onChange(of: newSwatchColor) { _, color in
                        if let hex = Self.hexString(from: NSColor(color)) { appendSwatch(hex) }
                    }
                Button {
                    NSColorSampler().show { picked in
                        guard let picked, let hex = Self.hexString(from: picked) else { return }
                        appendSwatch(hex)
                    }
                } label: {
                    Image(systemName: "eyedropper")
                }
                .buttonStyle(.plain)
                .help("Sample a colour from the screen")
                // The well is 28pt; the picker and the dropper sit on its line.
                .frame(height: 28)
            }
        }
    }

    private func swatchChip(hex: String, index: Int) -> some View {
        let rgb = PaletteCard.color(fromHex: hex)
        return RoundedRectangle(cornerRadius: 4)
            .fill(rgb.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? .clear)
            .frame(width: 28, height: 28)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
            .overlay(alignment: .topTrailing) {
                Button { removeSwatch(at: index) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .offset(x: 5, y: -5)
            }
            .help(hex)
    }

    @ViewBuilder
    private var imagesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Images").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { pasteFromClipboard() } label: {
                    Label("Paste", systemImage: "doc.on.clipboard").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Paste an image from the clipboard")
            }
            let paths = draft?.imagePaths ?? []
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
                    imageThumbnail(path: path)
                }
            }
            dropZone
            if let dropMessage {
                Text(dropMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func imageThumbnail(path: String) -> some View {
        ZStack(alignment: .topTrailing) {
            if let image = thumbnails[path] {
                Image(nsImage: image)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(height: 90).frame(maxWidth: .infinity).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                    .frame(height: 90)
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
            Button { removeImage(path: path) } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .padding(4)
        }
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
            .foregroundStyle(isDropTargeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator))
            .frame(height: 44)
            .overlay(
                Label("Drop or paste images here", systemImage: "square.and.arrow.down")
                    .font(.caption).foregroundStyle(.secondary))
            // `.focusable()` lets a click on the well take key focus so `⌘V`
            // routes here — without it `.onPasteCommand` never fires (the well
            // otherwise never becomes first responder). The explicit Paste button
            // above is the focus-independent path.
            .focusable()
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
                return true
            }
            .onPasteCommand(of: [.image]) { providers in
                importPasted(providers)
            }
    }

    @ViewBuilder
    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sensory notes").font(.caption).foregroundStyle(.secondary)
            if let notes = draft?.notes {
                ForEach(Array(notes.enumerated()), id: \.offset) { index, note in
                    HStack(spacing: 8) {
                        Image(systemName: note.sense.map(PaletteCardReadView.senseSymbol(for:)) ?? "ellipsis")
                            .foregroundStyle(.secondary).frame(width: 18)
                        Text(note.text)
                        Spacer()
                        Button { removeNote(at: index) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            TextField("Add a sensory note…", text: $newNoteText)
                .textFieldStyle(.roundedBorder)
                .onSubmit { addNote(sense: nil) }
            // Wraps: the six senses' words want more than a narrow column.
            FlowLayout(spacing: 6) {
                ForEach(PaletteCard.Sense.allCases, id: \.self) { sense in
                    Button { addNote(sense: sense) } label: {
                        Label(sense.rawValue.capitalized,
                              systemImage: PaletteCardReadView.senseSymbol(for: sense))
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                }
                Button { addNote(sense: nil) } label: {
                    Label("Untagged", systemImage: "ellipsis").font(.caption)
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(.secondary)
        }
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Notes").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: bodyBinding)
                .frame(minHeight: 120)
                .font(.body)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            Text("Anything else about this subject…")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: - Bindings

    private var titleBinding: Binding<String> {
        Binding(
            get: { draft?.title ?? "" },
            set: { newValue in mutate { $0.with(title: newValue) }; scheduleSave() })
    }

    private var kindBinding: Binding<PaletteCard.Kind> {
        Binding(
            get: { draft?.kind ?? .other },
            set: { newValue in mutate { $0.with(kind: newValue) }; scheduleSave() })
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { draft?.body ?? "" },
            set: { newValue in mutate { $0.with(body: newValue) }; scheduleSave() })
    }

    // MARK: - Mutation helpers

    /// Apply `transform` to the draft (no-op if unseeded), then persist on a debounce.
    private func mutate(_ transform: (PaletteCard) -> PaletteCard) {
        guard let current = draft else { return }
        draft = transform(current)
    }

    private func appendSwatch(_ hex: String) {
        guard PaletteCard.color(fromHex: hex) != nil else { return }
        mutate { $0.with(swatches: $0.swatches + [hex]) }
        scheduleSave()
    }

    private func removeSwatch(at index: Int) {
        mutate { card in
            var next = card.swatches
            guard next.indices.contains(index) else { return card }
            next.remove(at: index)
            return card.with(swatches: next)
        }
        scheduleSave()
    }

    private func removeImage(path: String) {
        mutate { $0.with(imagePaths: $0.imagePaths.filter { $0 != path }) }
        scheduleSave()
    }

    private func addNote(sense: PaletteCard.Sense?) {
        let text = newNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        mutate { $0.with(notes: $0.notes + [PaletteCard.SensoryNote(sense: sense, text: text)]) }
        newNoteText = ""
        scheduleSave()
    }

    private func removeNote(at index: Int) {
        mutate { card in
            var next = card.notes
            guard next.indices.contains(index) else { return card }
            next.remove(at: index)
            return card.with(notes: next)
        }
        scheduleSave()
    }

    // MARK: - Image import (drop / paste)

    /// Handle a drop of one or more providers. Finder drags carry a file URL
    /// (path/extension preserved); browser drags carry only rendered image data;
    /// remote-URL-only drags carry neither and are ignored (we never download).
    private func handleDrop(_ providers: [NSItemProvider]) {
        Task {
            for provider in providers {
                switch DropClassification.action(
                    hasFileURL: provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                    canLoadImage: provider.canLoadObject(ofClass: NSImage.self)) {
                case .fileURL:
                    // **`do`/`catch` rather than `try?`, because the saver can
                    // now refuse** (M1A Task 12). This well had no check of any
                    // kind: a `.txt` was copied into `<slug>_assets/`, appended
                    // to `imagePaths` and drawn as a grey photo placeholder. The
                    // refusal is only half a fix if it arrives at a `try?` — that
                    // is the same silence one layer down.
                    guard let url = await loadFileURL(provider: provider) else { continue }
                    do {
                        mergeImagePaths(
                            from: try await store.addImage(toPaletteCard: cardId, fileURL: url, typed: true))
                        dropMessage = nil
                    } catch {
                        dropMessage = ResearchTextRefusedAndSaid.wasSaid(error) ? nil : ImagePasteHandler.failureMessage(for: error)
                    }
                case .image:
                    guard let image = await loadImage(provider: provider) else { continue }
                    await add(image)
                case .ignore:
                    continue
                }
            }
        }
    }

    /// Paste an image directly off the general pasteboard — the focus-independent
    /// path (a click never has to land in the well first).
    private func pasteFromClipboard() {
        guard let image = NSImage(pasteboard: .general) else { return }
        Task { await add(image) }
    }

    /// Put a pasted or dropped bitmap on the card, or say why it did not land.
    ///
    /// **The bitmap arms speak too**, and that is consistency rather than scope:
    /// the file arm beside them now reports a refusal, and one arm that goes
    /// quiet next to one that does not is worse than either alone. A bitmap
    /// cannot be *refused* — it is already an image — so what this reports is
    /// always the generic sentence, which is the honest one.
    private func add(_ image: NSImage) async {
        do {
            mergeImagePaths(from: try await store.addImage(toPaletteCard: cardId, image: image, typed: true))
            dropMessage = nil
        } catch {
            dropMessage = ResearchTextRefusedAndSaid.wasSaid(error) ? nil : ImagePasteHandler.failureMessage(for: error)
        }
    }

    private func loadFileURL(provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            _ = provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                switch item {
                case let url as URL where url.isFileURL:
                    cont.resume(returning: url)
                case let data as Data:
                    let url = URL(dataRepresentation: data, relativeTo: nil)
                    cont.resume(returning: url?.isFileURL == true ? url : nil)
                default:
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private func importPasted(_ providers: [NSItemProvider]) {
        Task {
            for provider in providers where provider.canLoadObject(ofClass: NSImage.self) {
                guard let image = await loadImage(provider: provider) else { continue }
                await add(image)
            }
        }
    }

    private func loadImage(provider: NSItemProvider) async -> NSImage? {
        await withCheckedContinuation { (cont: CheckedContinuation<NSImage?, Never>) in
            _ = provider.loadObject(ofClass: NSImage.self) { obj, _ in
                cont.resume(returning: obj as? NSImage)
            }
        }
    }

    /// Merge ONLY the store's imagePaths into the draft (the user may have unsaved
    /// text edits in flight — don't wholesale replace), then re-persist so the
    /// pending typing-save can't clobber the freshly added image.
    private func mergeImagePaths(from updated: PaletteCard) {
        mutate { $0.with(imagePaths: updated.imagePaths) }
        scheduleSave()
    }

    // MARK: - Seed / persist / thumbnails

    /// **Loading, not unavailable**, until this card has been read: a
    /// hand-over settles the other editor's last edit before the read, and
    /// "Card unavailable" over that wait was the wrong words. Pure.
    static func isLoading(seededCardId: String?, cardId: String) -> Bool {
        seededCardId != cardId
    }

    private func seed() {
        let card = store.loadPaletteCards().first { $0.researchItemId == cardId }
        seededCardId = cardId
        draft = card
        baselineTitle = card?.title
        Self.markRead(cardId, in: store)
        // See `dropMessage`: this view is reused across cards, so a refusal that
        // is not cleared here follows the writer to the next one.
        dropMessage = nil
    }

    /// **The door wrote this card for someone else.** As the note editor:
    /// an edit still pending in the door stands (its save keeps what was
    /// written behind it); otherwise the card is read again. During the
    /// editor's own rename the reload waits for it to end. A title the
    /// writer is still typing is kept over the re-seed.
    private func reloadWrittenBehind() {
        if let documentStore = store.documentStore,
           documentStore.researchNoteHasPendingSave(itemId: cardId) { return }
        guard !saveInFlight else { reloadMissed = true; return }
        let typingTitle = draft.flatMap { $0.title != baselineTitle ? $0.title : nil }
        seed()
        if let typingTitle { mutate { $0.with(title: typingTitle) } }
    }

    /// The card's text for the door: the draft rendered under the card's
    /// CURRENT title and in its current folder (a rename is its own act);
    /// nil when the card is gone.
    @MainActor
    static func cardText(_ draft: PaletteCard, in store: ProjectStore) -> String? {
        guard let item = store.findResearchItem(id: draft.researchItemId, in: store.manifest.research),
              let path = item.path else { return nil }
        let card = PaletteCard(
            researchItemId: draft.researchItemId, title: item.title, kind: draft.kind,
            swatches: draft.swatches, notes: draft.notes, imagePaths: draft.imagePaths, body: draft.body)
        return PaletteCardRenderer.render(card, cardDirectory: (path as NSString).deletingLastPathComponent)
    }

    /// Card `cardId`'s reload count in the note door, 0 with no window store.
    @MainActor
    static func reloadCount(_ cardId: String, in store: ProjectStore) -> Int {
        store.documentStore?.researchNoteReloadCount(itemId: cardId) ?? 0
    }

    /// The bytes the editor seeded from, told to the door: the writer's next
    /// typed save is over bytes it has read (the editing run's rule).
    @MainActor
    static func markRead(_ cardId: String, in store: ProjectStore) {
        guard let documentStore = store.documentStore,
              let path = store.findResearchItem(id: cardId, in: store.manifest.research)?.path,
              let url = try? store.resolvedProjectPath(path),
              let bytes = try? Data(contentsOf: url) // adr-0018-ok: a palette card's bytes, told to the note door; not manuscript
        else { return }
        documentStore.researchNoteWasRead(itemId: cardId, bytes: bytes)
    }

    private func loadThumbnails() {
        guard let paths = draft?.imagePaths else { thumbnails = [:]; return }
        var loaded: [String: NSImage] = [:]
        for p in paths where thumbnails[p] == nil {
            if let img = NSImage(contentsOf: store.url.appendingPathComponent(p)) { loaded[p] = img }
        }
        // Keep already-loaded thumbnails; drop any whose path is gone.
        thumbnails = paths.reduce(into: [String: NSImage]()) { acc, p in
            acc[p] = loaded[p] ?? thumbnails[p]
        }
    }

    private func scheduleSave() {
        guard let snapshot = draft else { return }
        if let documentStore = store.documentStore {
            // The writer's typing, through the door's pending edit.
            if let text = Self.cardText(snapshot, in: store) {
                documentStore.scheduleNoteSave(itemId: cardId, text: text)
            }
            if snapshot.title != baselineTitle { scheduleRename() }
            return
        }
        scheduleWholeDraft(snapshot)
    }

    /// A title the writer typed: renamed on its own debounce.
    /// The card, the typed title and its baseline are captured NOW: a switch
    /// to another card inside the debounce must not drop this card's rename.
    private func scheduleRename() {
        guard let typed = draft?.title else { return }
        let renaming = cardId
        let baseline = baselineTitle
        saveTask?.cancel()
        saveGeneration += 1
        let generation = saveGeneration
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            await rename(renaming, typed: typed, baseline: baseline, generation: generation)
        }
    }

    private func rename(_ renaming: String, typed: String, baseline: String?, generation: Int) async {
        let onDisk = store.paletteCardItems().first { $0.id == renaming }?.title
        let title = Self.reconciledTitle(draftTitle: typed, baselineTitle: baseline, onDiskTitle: onDisk)
        saveInFlight = true
        let renamed: Bool
        do { try await store.renamePaletteCard(renaming, to: title); renamed = true } catch { renamed = false }
        saveInFlight = false
        // The editor may be on another card now: only this card's draft moves.
        if renamed, renaming == cardId, let fresh = store.loadPaletteCards().first(where: { $0.researchItemId == renaming }) {
            if generation == saveGeneration {
                baselineTitle = title
                mutate { $0.with(title: title, imagePaths: fresh.imagePaths) }
            } else {
                // Typed on during the rename: the title stays the writer's,
                // but the assets folder moved, so the image paths follow
                // whatever the generation — and an edit the door holds was
                // rendered from the old folder, so it is scheduled again.
                if baselineTitle == baseline { baselineTitle = title }
                mutate { $0.with(imagePaths: fresh.imagePaths) }
                if let documentStore = store.documentStore,
                   documentStore.researchNoteHasPendingSave(itemId: renaming),
                   let draft, let text = Self.cardText(draft, in: store) {
                    documentStore.scheduleNoteSave(itemId: renaming, text: text)
                }
            }
        }
        if reloadMissed, renaming == cardId { reloadMissed = false; reloadWrittenBehind() }
    }

    /// No window store (a load-only context): the whole draft, debounced.
    private func scheduleWholeDraft(_ snapshot: PaletteCard) {
        saveTask?.cancel()
        saveGeneration += 1
        let generation = saveGeneration
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            await persist(snapshot, generation: generation)
        }
    }

    private func persist(_ card: PaletteCard, generation: Int) async {
        saveInFlight = true
        let saved = await Self.persistDraft(card, baselineTitle: baselineTitle, in: store)
        saveInFlight = false
        defer { if reloadMissed { reloadMissed = false; reloadWrittenBehind() } }
        guard let newBaseline = saved else { return }
        // Only the LATEST save reconciles local @State. Two persists can overlap:
        // a superseded one, already past its cancellation checkpoint, can resume
        // after `store.updatePaletteCard`'s await and land AFTER a newer save. Gate
        // the baseline write on generation too (not just the re-pull below) — else
        // a stale `newBaseline` overwrites a fresher one. Bounded (a stale baseline
        // falls toward the safe draft-wins branch → redundant write, not a revert),
        // but it must obey the same generation discipline as the re-pull.
        guard generation == saveGeneration else { return }
        baselineTitle = newBaseline
        // Re-pull imagePaths from the persisted store state on EVERY successful save,
        // not just title-changing ones: a rename remaps the sibling `_assets/` folder
        // and only the store knows the post-rename paths. Pulling them back each time
        // stops a rename that raced a mid-await keystroke from leaving stale pre-rename
        // paths in the draft that a later save would write back after the folder moved.
        // We touch ONLY title/imagePaths, and only while this is still the latest save
        // (a superseded save's successor re-pulls when it settles).
        if let fresh = store.loadPaletteCards().first(where: { $0.researchItemId == cardId }) {
            // Pull the fresh title too: when this save adopted an external rename
            // (draft title stale), the field must show the store's title, not the
            // seed. Guarded by the generation check above so we never overwrite a
            // title the user is actively typing (each keystroke advances it).
            mutate { $0.with(title: fresh.title, imagePaths: fresh.imagePaths) }
        }
    }

    // MARK: - Persist core (testable — no @State, no UI)

    /// The title the outgoing card should carry on persist. The draft title is an
    /// *intent*, not a value (finding E2): the editor seeds once on `cardId` and
    /// never re-seeds while mounted, so an external rename (via the research tree)
    /// leaves the draft's title stale. Honour the draft title only when the user
    /// actually changed it in-editor (`draftTitle != baselineTitle`), falling back
    /// to the on-disk title when the field was cleared (keep the slug valid);
    /// otherwise the store's CURRENT title wins, so an external rename survives a
    /// body/swatch/note save instead of being silently reverted to the stale seed.
    nonisolated static func reconciledTitle(
        draftTitle: String, baselineTitle: String?, onDiskTitle: String?
    ) -> String {
        let userRenamedInEditor = draftTitle != baselineTitle
        if userRenamedInEditor {
            if draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let onDiskTitle {
                return onDiskTitle
            }
            return draftTitle
        }
        return onDiskTitle ?? draftTitle
    }

    /// Reconcile `draft`'s title against the store's current title and persist.
    /// Returns the title now in sync with the store (the caller's new baseline),
    /// or nil if the write failed. The testable core of the debounced save.
    /// The writer's typing: `typed: true`, one version per editing run.
    @MainActor
    static func persistDraft(
        _ draft: PaletteCard, baselineTitle: String?, in store: ProjectStore
    ) async -> String? {
        let onDiskTitle = store.paletteCardItems()
            .first { $0.id == draft.researchItemId }?.title
        let title = reconciledTitle(
            draftTitle: draft.title, baselineTitle: baselineTitle, onDiskTitle: onDiskTitle)
        do { try await store.updatePaletteCard(draft.with(title: title), typed: true) }
        catch { return nil }
        return title
    }
}

private extension PaletteCard {
    /// Copy with selected fields replaced (the model is immutable `let`s).
    func with(
        title: String? = nil, kind: Kind? = nil, swatches: [String]? = nil,
        notes: [SensoryNote]? = nil, imagePaths: [String]? = nil, body: String? = nil
    ) -> PaletteCard {
        PaletteCard(
            researchItemId: researchItemId,
            title: title ?? self.title,
            kind: kind ?? self.kind,
            swatches: swatches ?? self.swatches,
            notes: notes ?? self.notes,
            imagePaths: imagePaths ?? self.imagePaths,
            body: body ?? self.body)
    }
}
