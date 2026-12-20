import SwiftUI
import AVFoundation
import MaughamCore

/// Right-pane triage surface for captures synced from MaughamPhone
/// (`.maugham/inbox/`). Shows `.new` entries newest-first; each row carries a
/// context menu to promote into research, edit a transcript, or trash. Audio
/// rows get an inline play/pause control so the writer can verify a transcript
/// against the recording without leaving the pane.
///
/// Deferred (noted) to a later follow-up: Attach-to-current-document (routes
/// images through ImagePasteHandler and text through the editor-typing path —
/// editor coupling, tripwire 6/7 territory).
struct InboxPane: View {
    @Bindable var store: InboxStore
    let projectStore: ProjectStore
    /// True when local transcription is available (Apple Silicon). Gates the
    /// "Transcribe Again" affordance — there's no transcriber on Intel.
    let canTranscribe: Bool
    /// Re-arm + kick transcription for an entry (DocumentStore.retranscribe).
    let retranscribe: (InboxEntry) -> Void
    /// **Why Transcribe… is drawn disabled** (Claude off, another notebook
    /// being read; handwritten pages plan 2, D12, D14), or nil.
    var transcribeRefusal: String? = nil
    /// **What Transcribe… does once its notebook is filed**: the window shows
    /// it and Scribe reads it. Nil offers no Transcribe….
    var transcribeFiled: ((ResearchItem) -> Void)? = nil

    /// Local transcription exists only on Apple Silicon (see
    /// DocumentStore.makeTranscriber) — one answer for both mounts, the right
    /// column's pane and the centre's.
    static var localTranscriptionAvailable: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    @State private var editing: InboxEntry?
    /// How many set-aside CAPTURES this device has not yet told the writer
    /// about, **under each reason they were set aside for** (P3b Task 8's C1),
    /// and the names of every record whether acknowledged or not
    /// (signed op log P2a, D2). Resolved on the pane's `.task` from
    /// `store.setAsideRecords` and held, because both resolutions read the
    /// quarantine directory and a read from `body` would do file I/O on every
    /// evaluation. A capture already in the pane is not counted: the record is
    /// evidence forever, and *set aside* stopped being true of that row the
    /// moment the writer admitted the device that wrote it (P2 smoke, find 7).
    @State private var setAsideChangesByReason: [String: Int] = [:]
    @State private var setAsideRecordNames: [String] = []
    @State private var audio = InboxAudioPlayer()
    @State private var promoteError: String?
    /// What the last **Send to Canvas** did, shown in the pane until it ages out.
    ///
    /// **The command's landing place is off-screen by construction**, so §8A.4's
    /// amendment rules that it may not be silent: *"a capture that leaves the
    /// inbox and appears nowhere the writer is looking is the failure this route
    /// exists to remove."* The other half of telling them is
    /// `CanvasCapture.show`, which moves the camera to the card — now if the
    /// canvas is on screen, on its next appearance otherwise.
    ///
    /// **In the pane and NOT a fourth transient banner.** Three
    /// `.overlay(alignment: .top)` banners already share this window and two on
    /// screen at once draw over each other; Task 11 declined to add a fourth and
    /// used an `.alert`, and the one-banner-host fix is its own slice. A window
    /// overlay would also be the wrong place for this one: the writer's eyes are
    /// on the row they just acted on, which is here.
    @State private var sentToCanvas: String?
    @State private var showingTrash = false
    @State private var promotePicking: InboxEntry?
    @State private var palettePicking: InboxEntry?
    @State private var palettePickingPages: InboxPagesRow?
    @State private var notebookPicking: InboxPagesRow?
    /// The set or photograph Transcribe… is choosing a home for.
    @State private var transcribePicking: TranscribeSource?

    /// What Transcribe… files: a set of pages, or one photograph as a
    /// notebook of one page.
    enum TranscribeSource: Identifiable {
        case pages(InboxPagesRow)
        case photo(InboxEntry)

        var id: String {
            switch self {
            case .pages(let pages): return "pages:\(pages.id)"
            case .photo(let entry): return "photo:\(entry.id)"
            }
        }
    }

    static let transcribeTitle = "Transcribe\u{2026}"
    static let transcribePickerTitle = "Transcribe into Research for\u{2026}"

    /// What was NOT applied from the inbox's manifests: rows something other
    /// than Maugham wrote into a capture stream. They are kept as forensics and
    /// there is nothing to bring back, so this notice carries no Retry — the
    /// same contract, and the same words, as `HistoryPane.setAsideChangesNotice`
    /// gives a document.
    ///
    /// **Reason-aware since P3b Task 8** (carry C1). It used to say *written to
    /// the inbox by something that is not Maugham* about every refusal there
    /// is — which was true of the only cause P1 had, and is false of every one
    /// P2b and P3 added. A writer who revokes their own old laptop, or whose
    /// phone's permit will not let it write here, was being told a stranger had
    /// tampered with their capture file.
    ///
    /// The composition is `SetAsideDoor.notice`'s, which History's twin also
    /// calls, so the two panes cannot describe one event differently. What is
    /// supplied here is only what the INBOX's refusal costs the writer: a
    /// capture, and that it is not shown.
    ///
    /// Pure over the counts, so the copy pins without a window and without
    /// disk. The counts are taken over `InboxStore.setAsideRecords`, which is
    /// the half that has to read files.
    static func setAsideNotice(byReason: [String: Int]) -> String? {
        func captures(_ count: Int) -> String {
            count == 1 ? "1 capture" : "\(count) captures"
        }
        return SetAsideDoor.notice(
            byReason: byReason, subject: captures, clause: captures,
            ending: "kept in backup, not shown")
    }

    /// **What this book is holding, and from whom** (signed op log P2, spec
    /// §6's Inbox line, ruled on in Task 9's review).
    ///
    /// A pending capture is HELD: it is neither applied nor refused, so it is
    /// not a row here and never will be until the writer admits the device that
    /// wrote it. That is exactly why it needs a banner — a phone syncing
    /// captures into a book that shows none of them, with nothing said, is the
    /// writer waiting on an admission nobody has asked them for.
    ///
    /// Pure over the counts and the names, so the copy pins with no window and
    /// no disk. Both come from `InboxStore`'s own refresh.
    static func pendingNotice(
        counts: [String: Int], names: [String: String]
    ) -> String? {
        let total = counts.values.reduce(0, +)
        guard total > 0 else { return nil }
        let captures = total == 1 ? "1 capture" : "\(total) captures"
        let verb = total == 1 ? "is" : "are"
        let devices = counts.keys.sorted()
        let from: String
        if devices.count == 1, let only = devices.first {
            from = names[only] ?? DeviceCode.short(only)
        } else {
            from = "\(devices.count) devices"
        }
        return "\(captures) from \(from) \(verb) waiting for admission."
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let pending = Self.pendingNotice(
                counts: store.pendingByDevice, names: store.pendingDeviceNames) {
                // The one banner in this pane that carries a control, because
                // it is the one that asks the writer a question rather than
                // reporting a refusal. The sheet belongs to the WINDOW — a pane
                // is not a presenter, and only the window knows which device is
                // waiting on it now — so the button posts and the window asks.
                HStack(spacing: 8) {
                    Label(pending, systemImage: "person.badge.clock")
                        .font(.caption)
                    Spacer(minLength: 4)
                    Button("Admit\u{2026}") {
                        MaughamEvent.postAdmissionRequested(
                            projectURL: projectStore.url, forced: true)
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            // **And the captures no admission would release** (P3b Task 7).
            // No control beside them, unlike the banner above: a permit this
            // build cannot read wants a newer build, and a Mac that signs
            // nothing it writes has no device to admit at all — its words come
            // back through this very pane, which is Task 8's door and which
            // the sentence already names.
            ForEach(store.heldNotices, id: \.self) { notice in
                Label(notice, systemImage: "clock.badge.questionmark")
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("inbox-held-notice")
                Divider()
            }
            if let registryNotice = store.unreadableRegistry {
                // A registry record, not a capture. Its own sentence, because
                // wrapping it in "some captures can't be read" would name a
                // file that holds none of the writer's words and say the wrong
                // thing about what is missing and why (RULING-54's wording
                // lives on `ReadError.FileKind`).
                Label(registryNotice, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            if !store.unreadableManifests.isEmpty {
                // RULING-7 (M8-IN-012): an unreadable device manifest used to
                // read as EMPTY — every capture from that device silently gone
                // from this pane. The rows are intact in the file; say so.
                Label(
                    "Some captures can’t be read (\(store.unreadableManifests.joined(separator: ", "))). "
                    + "They are still in the file — check permissions or iCloud sync.",
                    systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            if let notice = Self.setAsideNotice(byReason: setAsideChangesByReason) {
                // The other half of the one new refusal in the tree (signed op
                // log P1): a `.lines` record never returns, and until now the
                // inbox's were written and shown to nobody — `HistoryPane` only
                // reads a DOCUMENT's records, and these are filed under the
                // manifest stream's own id.
                //
                // Acknowledge is P2a's D2, and it is the History pane's button
                // to the letter: the record names go into THIS device's UI
                // state, the archives are not touched, and a capture written by
                // something else tomorrow brings the sentence back counting
                // only itself.
                HStack(spacing: 8) {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer(minLength: 4)
                    Button("Acknowledge", action: acknowledgeSetAside)
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            if let sentToCanvas {
                sentStrip(sentToCanvas)
                Divider()
            }
            if showingTrash {
                trashList
            } else if store.entries.isEmpty {
                emptyState
            } else {
                List(store.rows) { inboxRow in
                    switch inboxRow {
                    case .single(let entry): row(entry)
                    case .pages(let pages): pagesRow(pages)
                    }
                }
                .listStyle(.inset)
                // No fill of its own: the right column's panes share one
                // background (#122).
                .scrollContentBackground(.hidden)
            }
        }
        // Tripwire #15: empty-state panes need BOTH the inner ContentUnavailableView
        // frame and this outer frame, or the toolbar floats to vertical center.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task {
            await store.refresh()
        }
        // **The recount follows the REFRESH, not this pane's first read**
        // (whole-branch review, Minor 2). Every promote, trash, restore and
        // retranscribe refreshes the store, and so does an admission that
        // brings a held capture in — each of which can move what is still set
        // aside. Keyed on `store.refreshes`, this runs once at mount and again
        // after every one of them; counting beside the `refresh()` above
        // instead left the sentence frozen at the first reading.
        .task(id: store.refreshes) {
            await reloadSetAside()
        }
        // Six seconds, as `CanvasPromotionModifier`'s confirmation gives the
        // promotion sentence — and restarted by every send, because the value
        // changes on each one.
        .animation(.easeInOut(duration: 0.2), value: sentToCanvas)
        .task(id: sentToCanvas) {
            guard sentToCanvas != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            sentToCanvas = nil
        }
        .onDisappear { audio.stop() }
        .sheet(item: $editing) { entry in
            // Seed the editor from the entry at sheet-init time (a self-contained
            // subview) so it always opens with the existing transcript — a single
            // imperative @State set just before presenting `.sheet(item:)` doesn't
            // reliably propagate before the sheet's first render.
            EditTranscriptSheet(initialText: entry.transcript ?? "",
                                errorNote: entry.transcriptionError) { newText in
                // A manual edit makes the writer the owner: mark .userEdited so the
                // transcription worker never overwrites it with a later Whisper result.
                Task {
                    do {
                        try await store.updateTranscriptThrowing(
                            id: entry.id, text: newText, state: .userEdited)
                    } catch { promoteError = Self.alertText(for: error) }
                }
            }
        }
        .alert("Couldn’t promote", isPresented: Binding(
            get: { promoteError != nil }, set: { if !$0 { promoteError = nil } })
        ) {
            Button("OK", role: .cancel) { promoteError = nil }
        } message: {
            Text(promoteError ?? "")
        }
        .sheet(item: $promotePicking) { entry in
            PromoteTargetPickerSheet(store: projectStore) { docId in
                promote(entry, scope: .document(docId))
            }
        }
        .sheet(item: $palettePicking) { entry in
            PalettePickerSheet(store: projectStore, subject: entry.paletteSubject) { cardId in
                promoteToPalette(entry, cardId: cardId)
            } onCreateCard: { title in
                promoteToPaletteNewCard(entry, title: title)
            }
        }
        .sheet(item: $notebookPicking) { pages in
            PromoteTargetPickerSheet(store: projectStore) { docId in
                file(pages, scope: .document(docId), role: .notebook)
            }
        }
        .sheet(item: $transcribePicking) { source in
            PromoteTargetPickerSheet(
                store: projectStore, title: Self.transcribePickerTitle,
                wholeBook: { transcribe(source, scope: .shared) }
            ) { docId in
                transcribe(source, scope: .document(docId))
            }
        }
        .sheet(item: $palettePickingPages) { pages in
            PalettePickerSheet(store: projectStore, subject: nil) { cardId in
                promoteToPalette(pages, cardId: cardId)
            } onCreateCard: { title in
                promoteToPaletteNewCard(pages, title: title)
            }
        }
    }

    /// Resolve the set-aside sentence's two numbers from what the refresh
    /// found: the count is of the records this device has NOT yet told the
    /// writer about, the names are of all of them. `SetAsideAcknowledgement` is
    /// the one predicate — the History pane asks it the same question of a
    /// document's records, and a second spelling here would be a second answer.
    ///
    /// **C16 reaches this pane too** (P3b Task 10; Task 8's review, M4). The
    /// correction — a revocation whose record now keeps NOTHING, so the frozen
    /// reason on an old archive understates it — was resolved in History and
    /// left to the parameter's default here, which meant one pane could name a
    /// gentle revocation while the other named the harsh one about the same
    /// record on the same afternoon. `HistoryPane.keepsNothingNow` is the one
    /// resolution (it reads the single trust table, off the main actor, and a
    /// book that has revoked nobody opens no folder at all), so this asks it
    /// rather than growing a second body.
    private func reloadSetAside() async {
        let records = store.setAsideRecords
        let projectURL = projectStore.url
        setAsideRecordNames = records.map {
            SetAsideAcknowledgement.name(for: $0, in: projectURL)
        }
        let keepsNothing = await HistoryPane.keepsNothingNow(records, in: projectURL)
        // `applied` is every manifest row the refresh merged, whatever its
        // status — a capture that was set aside and is now in the inbox (or has
        // since been promoted or trashed) is one the writer HAS.
        setAsideChangesByReason = SetAsideDoor.changesByReason(
            records: SetAsideAcknowledgement.unacknowledged(
                records: records,
                acknowledged: projectStore.documentStore?.uiState
                    .acknowledgedSetAsideRecords ?? [],
                in: projectURL),
            in: projectURL,
            applied: store.appliedManifestIDs,
            nowKeepsNothing: { keepsNothing[SetAsideDoor.identity(of: $0)] ?? nil })
    }

    /// Put the sentence down: every record it could be about is recorded as
    /// seen in this device's UI state, and the recount leaves the sentence
    /// standing only if something arrived that the writer has not seen.
    private func acknowledgeSetAside() {
        projectStore.documentStore?
            .acknowledgeSetAsideRecords(Set(setAsideRecordNames))
        Task { await reloadSetAside() }
    }

    private var header: some View {
        HStack {
            if showingTrash {
                Button { showingTrash = false } label: {
                    Label("Inbox", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .help("Back to the inbox")
                Text("Trash").font(.headline)
                Spacer()
                if !store.trashedEntries.isEmpty {
                    Text("\(store.trashedEntries.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                Label("Inbox", systemImage: "tray").font(.headline)
                Spacer()
                if !store.rows.isEmpty {
                    Text("\(store.rows.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if !store.trashedEntries.isEmpty {
                    Button { showingTrash = true } label: {
                        Label("\(store.trashedEntries.count)", systemImage: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("View trashed captures (restore from here)")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// **Told, and told where.** The sentence names the capture and the canvas
    /// it went to, because the card itself lands clear of the writer's
    /// work — which on any non-empty canvas is outside their viewport.
    private func sentStrip(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "checkmark.circle")
            Text(message).font(.caption)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .transition(.opacity)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "Nothing in the inbox",
            systemImage: "tray",
            description: Text("Capture from MaughamPhone — text, photo, or voice — appears here."))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Days until RULING-53's 30-day sweep disposes this capture, floored at 0.
    private func daysUntilSweep(_ entry: InboxEntry) -> Int {
        let basis = entry.resolvedAt ?? entry.writtenAt ?? entry.createdAt
        let elapsed = Date().timeIntervalSince(basis)
        return max(0, 30 - Int(elapsed / 86_400))
    }

    @ViewBuilder
    private var trashList: some View {
        if store.trashedEntries.isEmpty {
            ContentUnavailableView(
                "Trash is empty",
                systemImage: "trash",
                description: Text("Trashed captures can be restored from here."))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(store.trashedEntries) { entry in
                HStack(alignment: .top, spacing: 10) {
                    leading(entry)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(for: entry)).lineLimit(2)
                        // RULING-53: the same clock the project trash shows —
                        // the writer sees the window they were given.
                        Text("sweeps in \(daysUntilSweep(entry)) days")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                    Button("Restore") {
                        Task {
                            do { try await store.restoreThrowing(id: entry.id) }
                            catch { promoteError = Self.alertText(for: error) }
                        }
                    }
                        .buttonStyle(.borderless)
                }
                .padding(.vertical, 2)
                .contextMenu {
                    Button("Restore") {
                        Task {
                            do { try await store.restoreThrowing(id: entry.id) }
                            catch { promoteError = Self.alertText(for: error) }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private func row(_ entry: InboxEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if entry.kind == .audio, let url = store.assetURL(for: entry) {
                Button {
                    audio.toggle(id: entry.id, url: url)
                } label: {
                    Image(systemName: audio.isPlaying(entry.id) ? "pause.circle.fill" : "play.circle")
                }
                .buttonStyle(.borderless)
                .help(audio.isPlaying(entry.id) ? "Pause" : "Play recording")
                .frame(width: RowThumbnail.inboxSide)
            } else {
                leading(entry)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title(for: entry)).lineLimit(2)
                if let subtitle = subtitle(for: entry) {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(entry.transcriptionState == .failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
                // **Who this capture is from** (spec §6). A line of its own
                // rather than a clause of the subtitle: what it says about a
                // device the Mac has not admitted — that the capture is
                // waiting on the writer, not lost — is not a timestamp's
                // business, and the subtitle already carries the transcription
                // failure in its own colour. Absent for this Mac's own
                // captures and for a book on no chain, where there is nothing
                // to say (`InboxByline`).
                if let byline = store.bylines[entry.deviceId] {
                    Text(byline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        // **An inbox row is draggable onto the canvas** (spec §8A.4's amendment):
        // wherever a canvas is on screen to drop onto (another window's, since
        // the Inbox is a centre of its own), the capture lands where it is
        // dropped. Send to Canvas is the way there from this window.
        //
        // **PREFIXED, unlike every other `.draggable` in the app.** `ResearchRow`
        // sends `item.id` bare and each existing drop target reads one id space;
        // the canvas is the first that reads two, and an inbox ULID is not
        // tellable apart from a research id. Built through `CanvasDrop`, so the
        // sender and the router cannot disagree about the spelling.
        //
        // **`.contentShape` first, which is `ResearchRow`'s shape and not a
        // flourish**: without it the draggable area is the drawn glyphs only, so
        // a row whose title is short would refuse to start a drag from most of
        // its own width — the row is a `Spacer`-padded `HStack`.
        //
        // **The audio play/pause Button stays INSIDE this subtree, and the two
        // house notes about that only look like they disagree.** `ResearchRow`
        // records that ".draggable on the container intercepts pointer/keyboard
        // input on child controls" and lifts its rename `TextField` out;
        // the Tasks pane records the opposite outcome for `TaskRow`, which ships a
        // leading `Toggle(.checkbox)` and a borderless `Button` inside a
        // `.draggable` subtree in this same list style — "row-internal
        // interactive controls capture pointer events in their immediate area;
        // the writer initiates drag from the body-text region or the row
        // padding". The reconciling fact is the CONTROL CLASS: `ResearchRow`'s
        // case is a `TextField` that needs keyboard focus (`@FocusState`, Return
        // to commit), and this is a tap-activated control, which is `TaskRow`'s
        // case exactly. So the cost here is the Tasks pane's stated one — a drag
        // cannot be started from the play button itself — and not a button that
        // stops working. **Smoke it anyway**: playback in place is a shipped
        // feature, and losing it would be a regression rather than a missing new
        // affordance.
        .contentShape(Rectangle())
        .draggable(CanvasDrop.inboxPayload(for: entry.id)) {
            Text(title(for: entry))
                .padding(6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
        }
        .contextMenu {
            Button("Promote to \(FigureResearchDestination.wholeBookTitle)") { promote(entry, scope: .shared) }
            Button("Promote to Research for…") { promotePicking = entry }
            Divider()
            if let card = matchingPaletteCard(for: entry) {
                Button("Promote to Palette: “\(card.title)”") {
                    promoteToPalette(entry, cardId: card.id)
                }
            }
            Button("Promote to Palette Card…") { palettePicking = entry }
            // **Beside Promote to Palette, and not redundant with the drag**
            // (spec §8A.4's amendment): a drag is unreachable from the keyboard,
            // unreachable to VoiceOver, and unavailable when the Inbox is the
            // centre with no canvas on screen to drop onto.
            Button("Send to Canvas") { sendToCanvas(entry) }
            if entry.kind == .image, transcribeFiled != nil {
                Button(Self.transcribeTitle) { transcribePicking = .photo(entry) }
                    .disabled(transcribeRefusal != nil)
                    .help(transcribeRefusal ?? "")
            }
            if entry.kind == .audio {
                Button("Edit Transcript…") { editing = entry }
                // Offer manual (re)transcription for any audio capture except one
                // the writer has hand-edited (we don't clobber `.userEdited`). This
                // covers entries stuck at `.none`/`.onDeviceDraft` that the worker
                // never finished — not just `.failed`/`.whisperFinal` — so a blank
                // capture always has an escape hatch. Re-running picks up the
                // current Settings model.
                if canTranscribe, entry.transcriptionState != .userEdited {
                    Button(transcribeActionLabel(for: entry)) {
                        audio.stop()
                        retranscribe(entry)
                    }
                }
            }
            Divider()
            Button("Trash", role: .destructive) {
                Task {
                    do { try await store.trashThrowing(id: entry.id) }
                    catch { promoteError = Self.alertText(for: error) }
                }
            }
        }
    }

    /// **A set of handwritten pages as one row** (`InboxPagesRow`): "Pages · N"
    /// for the pages present, the byline once, what is late or taken out, and
    /// a strip of the first pages. The acts that need every page's photograph
    /// are off, with the reason as their help, until each one is here.
    /// Separate Pages is always offered. No drag: a set has no one payload,
    /// and Send to Canvas in the menu sends every page.
    @ViewBuilder
    private func pagesRow(_ pages: InboxPagesRow) -> some View {
        let refusal = pages.filingRefusal
        let filing = store.filingBatchIds.contains(pages.id)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "rectangle.stack")
                .foregroundStyle(.secondary)
                .frame(width: RowThumbnail.inboxSide)
            VStack(alignment: .leading, spacing: 4) {
                Text(pages.title).lineLimit(1)
                if let first = pages.pages.first {
                    Text([pages.statusLine(filing: filing), subtitle(for: first)]
                        .compactMap { $0 }.joined(separator: " \u{00B7} "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let byline = store.bylines[first.deviceId] {
                        Text(byline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 4) {
                    ForEach(pages.thumbnails, id: \.self) { source in
                        RowThumbnail(source: source, glyph: icon(for: .image),
                                     side: RowThumbnail.inboxSide, glyphScale: .medium)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .contextMenu {
            Group {
                Group {
                    if transcribeFiled != nil {
                        // The set's own refusal (pages still arriving) first.
                        Button(Self.transcribeTitle) { transcribePicking = .pages(pages) }
                            .disabled(transcribeRefusal != nil)
                            .help(refusal ?? transcribeRefusal ?? "")
                    }
                    Button("File as Notebook") { file(pages, scope: .shared, role: .notebook) }
                    Button("File as Notebook for\u{2026}") { notebookPicking = pages }
                    Button("Keep as Photographs") { file(pages, scope: .shared, role: nil) }
                    Divider()
                    Button("Send to Canvas") { sendToCanvas(pages) }
                    Button("Promote to Palette Card\u{2026}") { palettePickingPages = pages }
                }
                .disabled(refusal != nil)
                .help(refusal ?? "")
                Button("Separate Pages") {
                    Task {
                        do { try await store.separatePages(pages.pageSet) }
                        catch { promoteError = Self.alertText(for: error) }
                    }
                }
                Divider()
                Button("Trash", role: .destructive) {
                    Task {
                        do {
                            try await store.whileFiling(pages.id) {
                                try await store.trashThrowing(ids: pages.pages.map(\.id))
                            }
                        } catch { promoteError = Self.alertText(for: error) }
                    }
                }
            }
            // While an act on the set is in flight, nothing else is offered.
            .disabled(filing)
        }
    }

    // MARK: - Actions

    private func promote(_ entry: InboxEntry, scope: ResearchScope) {
        audio.stop()
        Task {
            do {
                try await store.promoteToResearch(
                    entry, projectStore: projectStore, scope: scope)
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    /// The "Couldn't promote" alert's text for `error`; nil (no alert) for
    /// a refusal the note door has already said in its notice.
    private static func alertText(for error: Error) -> String? {
        if case InboxStore.InboxError.alreadyFiling = error { return nil }
        return ResearchTextRefusedAndSaid.wasSaid(error) ? nil : error.localizedDescription
    }

    private func promoteToPalette(_ entry: InboxEntry, cardId: String) {
        audio.stop()
        Task {
            do {
                try await store.promoteToPaletteCard(
                    entry, projectStore: projectStore, cardId: cardId)
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    /// **Send to Canvas** (spec §8A.4). `.loose` and never `.dropped`: the command
    /// has no drop point, so it takes the one stated fallback — clear of the
    /// writer's existing work, and **never in a region**. Adding a `joinTarget`
    /// here for symmetry with the drag is that ruling broken, not a tidy-up.
    ///
    /// The `Task { do … catch { promoteError = … } }` shape is this file's, and
    /// the alert it feeds says "Couldn't promote" — the right frame for every
    /// refusal this can produce. Most are shared with the palette sibling: a
    /// capture with nothing in it, an asset that has gone missing, and (M1A
    /// Task 12) an asset that is not a picture — the last reads well in the
    /// alert because `ImagePasteHandler.ImagePasteError` is a `LocalizedError`
    /// and names the file. **One is not shared** (issue #33):
    /// `CanvasStore.SidecarRefused` is a hazard unique to this route — the
    /// palette sibling never touches `.maugham/canvas.json` — and it too is a
    /// `LocalizedError`, whose description is the reason's own sentence (a newer
    /// version's layout, or a damaged one), the same words the canvas's notice
    /// says. Raised whether or not the canvas is open (#44), before the copy and
    /// the flip, so the row stays in the inbox. **Read the throwing calls rather
    /// than counting here.**
    private func sendToCanvas(_ entry: InboxEntry) {
        audio.stop()
        Task {
            do {
                let node = try await store.sendToCanvas(
                    entry, projectStore: projectStore, placement: .loose)
                // The other half of "told, and told WHERE": select it and move the
                // camera to it — now if the canvas is on screen, on its next
                // appearance otherwise.
                CanvasCapture.show(node, in: projectStore)
                sentToCanvas = "Sent “\(title(for: entry))” to the canvas. "
                    + "Open the Canvas in the binder to see it."
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    /// File as Notebook (`role: .notebook`) or Keep as Photographs (`nil`):
    /// one store verb; a failure is the alert's, the set stays in the inbox.
    private func file(_ pages: InboxPagesRow, scope: ResearchScope, role: ResearchRole?) {
        Task {
            do {
                _ = try await store.fileAsNotebook(
                    pages.pageSet, projectStore: projectStore, scope: scope, role: role)
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    /// **Transcribe…, one act to the writer** (plan 2, D12): the set (or the
    /// photograph, as a notebook of one page) filed as a notebook, then read.
    /// A filing that fails is today's alert and nothing is read.
    private func transcribe(_ source: TranscribeSource, scope: ResearchScope) {
        audio.stop()
        Task {
            do {
                let notebook: ResearchItem
                switch source {
                case .pages(let pages):
                    notebook = try await store.fileAsNotebook(
                        pages.pageSet, projectStore: projectStore, scope: scope, role: .notebook)
                case .photo(let entry):
                    notebook = try await store.fileAsNotebook(
                        photo: entry, projectStore: projectStore, scope: scope)
                }
                transcribeFiled?(notebook)
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    /// A set's Send to Canvas: each page in order, the camera moved to the
    /// last. A page that fails stops the rest and says why; the pages already
    /// sent have left the inbox.
    private func sendToCanvas(_ set: InboxPagesRow) {
        let pages = set.pages
        Task {
            do {
                let last = try await store.whileFiling(set.id) { () async throws -> CanvasNodeID? in
                    var last: CanvasNodeID?
                    for page in pages {
                        last = try await store.sendToCanvas(
                            page, projectStore: projectStore, placement: .loose)
                    }
                    return last
                }
                if let last { CanvasCapture.show(last, in: projectStore) }
                sentToCanvas = "Sent \(pages.count) pages to the canvas. "
                    + "Open the Canvas in the binder to see them."
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    /// A set's Promote to Palette: each page's photograph into the card, in
    /// order.
    private func promoteToPalette(_ set: InboxPagesRow, cardId: String) {
        Task {
            do {
                try await store.whileFiling(set.id) {
                    for page in set.pages {
                        try await store.promoteToPaletteCard(
                            page, projectStore: projectStore, cardId: cardId)
                    }
                }
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    private func promoteToPaletteNewCard(_ set: InboxPagesRow, title: String) {
        Task {
            do {
                try await store.whileFiling(set.id) {
                    let card = try await projectStore.addPaletteCard(title: title, kind: .other)
                    for page in set.pages {
                        try await store.promoteToPaletteCard(
                            page, projectStore: projectStore, cardId: card.id)
                    }
                }
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    private func promoteToPaletteNewCard(_ entry: InboxEntry, title: String) {
        audio.stop()
        Task {
            do {
                let card = try await projectStore.addPaletteCard(title: title, kind: .other)
                try await store.promoteToPaletteCard(
                    entry, projectStore: projectStore, cardId: card.id)
            } catch { promoteError = Self.alertText(for: error) }
        }
    }

    /// The palette card whose title case-insensitively equals the entry's aimed
    /// `paletteSubject`, if one exists — backs the direct "Promote to Palette:
    /// <title>" menu item.
    private func matchingPaletteCard(for entry: InboxEntry) -> ResearchItem? {
        guard let subject = entry.paletteSubject, !subject.isEmpty else { return nil }
        return projectStore.paletteCardItems().first {
            $0.title.caseInsensitiveCompare(subject) == .orderedSame
        }
    }

    // MARK: - Row presentation

    /// A row's leading column: a photo's thumbnail (its glyph until the
    /// picture arrives), or the kind's glyph — one width for every row, so
    /// the titles line up whichever the row is.
    @ViewBuilder
    private func leading(_ entry: InboxEntry) -> some View {
        if let source = store.thumbnailSource(for: entry) {
            RowThumbnail(source: source, glyph: icon(for: entry.kind),
                         side: RowThumbnail.inboxSide, glyphScale: .medium)
        } else {
            Image(systemName: icon(for: entry.kind))
                .foregroundStyle(.secondary)
                .frame(width: RowThumbnail.inboxSide)
        }
    }

    private func icon(for kind: InboxEntry.Kind) -> String {
        switch kind {
        case .text:  return "square.and.pencil"
        case .image: return "photo"
        case .audio: return "mic"
        }
    }

    private func title(for entry: InboxEntry) -> String {
        if let t = entry.title, !t.isEmpty { return t }
        let body = entry.inlineText ?? entry.transcript ?? ""
        if !body.isEmpty { return String(body.prefix(60)) }
        switch entry.kind {
        case .image: return "Photo capture"
        case .audio: return "Voice capture"
        case .text:  return "Text capture"
        }
    }

    private func subtitle(for entry: InboxEntry) -> String? {
        let relative = Self.relativeFormatter.localizedString(
            for: entry.createdAt, relativeTo: Date())
        if entry.transcriptionState == .failed {
            if let err = entry.transcriptionError, !err.isEmpty {
                return "Failed · \(err)"
            }
            return "Failed · \(relative)"
        }
        if entry.kind == .audio, entry.transcriptionState == .onDeviceDraft {
            return "Draft · \(relative)"
        }
        return relative
    }

    /// "Transcribe" for a capture that has never produced a transcript (`.none`),
    /// "Transcribe Again" once there's a draft/result/failure to replace.
    private func transcribeActionLabel(for entry: InboxEntry) -> String {
        entry.transcriptionState == .none ? "Transcribe" : "Transcribe Again"
    }
}

/// Self-contained transcript editor. Seeds its TextEditor from `initialText` at
/// construction (via `State(initialValue:)`), so the sheet always opens with the
/// existing transcript regardless of `.sheet(item:)` presentation timing.
private struct EditTranscriptSheet: View {
    @State private var text: String
    let errorNote: String?
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(initialText: String, errorNote: String? = nil, onSave: @escaping (String) -> Void) {
        _text = State(initialValue: initialText)
        self.errorNote = errorNote
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Transcript").font(.headline)
            if let errorNote, !errorNote.isEmpty {
                Label(errorNote, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(minWidth: 360, minHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { onSave(text); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}

/// Minimal single-track player for inbox audio rows: only one row plays at a
/// time; tapping the playing row pauses it. Resets to the start on finish.
@MainActor
@Observable
final class InboxAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private(set) var playingId: String?

    func isPlaying(_ id: String) -> Bool { playingId == id && player?.isPlaying == true }

    func toggle(id: String, url: URL) {
        if playingId == id { stop(); return }
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.delegate = self
        p.play()
        player = p
        playingId = id
    }

    func stop() {
        player?.stop()
        player = nil
        playingId = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}
