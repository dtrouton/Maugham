import Foundation
import Observation

/// **One `ProjectSession` per project, borrowed by every window on it**
/// (foundations plan 3, Task 3).
///
/// `ProjectSession.open` is not idempotent: `DocumentStore.open` declares this
/// Mac in the register, runs recognition, sweeps and rotates seals (rotation
/// DELETES) and starts transcription, and installs a file presenter. Two
/// windows on one project each running it would put two presenters and two
/// open-time sweeps on one folder. So the app holds this one registry and a
/// window ASKS it for the project's session: the first `acquire` opens it,
/// every later one borrows the same object, and the last `release` closes it.
///
/// The session carries its roster, so a second window on a project shares the
/// first one's warm `claude` services rather than starting its own.
///
/// Four rules make the count trustworthy:
/// - **one open in flight per project** — concurrent `acquire`s for one URL
///   all await the SAME unstructured `Task`, which a caller's cancellation
///   does not reach, so a window that goes away mid-open cannot fail the open
///   for the others;
/// - **a failed open registers nothing**, so the next `acquire` retries;
/// - **a close in flight is waited out** — an `acquire` arriving while the
///   last borrow's close is still running waits for it and then opens fresh,
///   never borrowing a session that is being torn down and never opening
///   alongside a close of the same folder;
/// - **a project still being imported is waited out** (`reserve`).
///
/// **Two kinds of borrow** (Task 3b). A `.window` borrow ATTACHES its window
/// (`ProjectSession.attachWindow` — the canvas seam, the flash, the services),
/// and the newest window wins; giving it back detaches it
/// (`ProjectSession.detachWindow`), handing the attachment to the newest
/// window still open, or — if none is — detaching every service, so no warm
/// `claude` session outlives the last window on a project. MCP registration
/// follows the window borrows too: registered while one is out, unregistered
/// when the last goes back. A `.reader` borrow holds only the stores. The
/// LAST borrow of either kind closes the session.
@MainActor @Observable
final class ProjectSessionRegistry {
    /// What a borrower is to the session.
    enum Borrow {
        /// A project window: `attach` attaches it to the session (in
        /// production, `ProjectSession.attachWindow` with the window's canvas
        /// and flash) and answers the attachment. Kept for the life of the
        /// borrow, because when a newer window goes back first the attachment
        /// returns to this one. `isLive` answers whether the window is still
        /// open: a borrow that leaked (its window gone, its release never
        /// made) must never be handed the attachment back — that would make
        /// a closed window's canvas the live one and keep the services warm
        /// for nobody. A window not yet known (no `NSWindow` in hand) answers
        /// live, so a window still appearing is never dropped.
        case window(attach: @MainActor (ProjectSession) -> ProjectSession.WindowAttachment,
                    isLive: @MainActor () -> Bool)
        /// Anything that only reads the stores (the Statistics window).
        case reader
    }

    /// One borrow, owed one `release`. Releasing it twice is a no-op.
    struct Lease {
        let session: ProjectSession
        fileprivate let key: String
        fileprivate let serial: Int
    }

    private struct WindowBorrow {
        let serial: Int
        let attach: @MainActor (ProjectSession) -> ProjectSession.WindowAttachment
        let isLive: @MainActor () -> Bool
        var attachment: ProjectSession.WindowAttachment
    }

    private struct Entry {
        let session: ProjectSession
        /// Oldest first; the LAST is the attached window.
        var windows: [WindowBorrow] = []
        var readers: Set<Int> = []
        var isEmpty: Bool { windows.isEmpty && readers.isEmpty }
    }

    /// Keyed by `key(for:)`, never by a raw URL.
    private var entries: [String: Entry] = [:]
    @ObservationIgnored private var opening: [String: Task<ProjectSession, Error>] = [:]
    @ObservationIgnored private var closing: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var reserved: [String: (token: UUID, waiting: [CheckedContinuation<Void, Never>])] = [:]
    @ObservationIgnored private var borrowSerial = 0
    /// Where a project with a window open is announced to MCP. `nil` in a
    /// test that does not care.
    @ObservationIgnored private let mcp: ProjectRegistry?

    /// Whether the app is quitting (`QuitCoordinator.hasBegun`); while it is,
    /// `acquire` refuses (#152 Q7). Set by the app after it builds the
    /// coordinator; the quit's own work never goes through `acquire`.
    @ObservationIgnored var isQuitting: @MainActor () -> Bool = { false }

    /// Why an `acquire` was refused.
    enum AcquireError: LocalizedError, Equatable {
        case quitting
        var errorDescription: String? { "Maugham is quitting." }
    }

    init(mcp: ProjectRegistry? = nil) {
        self.mcp = mcp
    }

    /// Test seam: how many sessions are open.
    var openCount: Int { entries.count }

    /// The one spelling of a project's identity here: standardised, symlinks
    /// resolved, and compared as a PATH, so `Book` and `Book/` (which `URL`
    /// equality tells apart) are one project.
    static func key(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The projects with a window open, by title, not borrowed: what the import
    /// sheet can send a text to.
    var projectsInWindows: [ProjectStore] {
        entries.values.filter { !$0.windows.isEmpty }.map(\.session.projectStore)
            .sorted { $0.manifest.title.localizedStandardCompare($1.manifest.title) == .orderedAscending }
    }

    /// The open session for `url` WITHOUT borrowing it, or nil — a figure
    /// window's lookup: it closes with its project and holds nothing open.
    func session(for url: URL) -> ProjectSession? {
        entries[Self.key(for: url)]?.session
    }

    /// A project being made, kept from everybody but whoever makes it.
    struct Reservation {
        fileprivate let key: String
        fileprivate let token = UUID()
    }

    /// **Nobody opens the project `name` in `folder` until it is given back**
    /// (#175 I3), but whoever passes the reservation to `acquire`: everybody
    /// else waits there, and then opens what stands, or finds nothing. Taken
    /// before the folder exists, so its key is made from the one it goes in:
    /// links in a path are followed only where there is something at its end.
    /// A name reserved already stays with whoever has it.
    func reserve(_ name: String, in folder: URL) -> Reservation {
        let reservation = Reservation(key: (Self.key(for: folder) as NSString).appendingPathComponent(name))
        if reserved[reservation.key] == nil { reserved[reservation.key] = (reservation.token, []) }
        return reservation
    }

    func giveBack(_ reservation: Reservation) {
        guard reserved[reservation.key]?.token == reservation.token,
              let held = reserved.removeValue(forKey: reservation.key) else { return }
        for waiting in held.waiting { waiting.resume() }
    }

    /// The open session for `url`, opening it through `open` if there is none
    /// — concurrent callers for one URL await the SAME open, never two — and
    /// borrowed `as` a window (attached, newest wins) or a reader. Each
    /// successful return is one borrow, owed one `release`.
    func acquire(
        _ url: URL,
        as borrow: Borrow,
        holding reservation: Reservation? = nil,
        open: @escaping @MainActor () async throws -> ProjectSession
    ) async throws -> Lease {
        let key = Self.key(for: url)
        while true {
            // Checked each turn: a quit may begin while a close is waited out.
            if isQuitting() { throw AcquireError.quitting }
            if let held = reserved[key], held.token != reservation?.token {
                await withCheckedContinuation { reserved[key]?.waiting.append($0) }
                continue
            }
            if let close = closing[key] {
                await close.value
                // Cleared here as well as by the release that started it:
                // awaiting a FINISHED task need not suspend, so until the
                // release has resumed to clear it this loop would find the
                // same finished close forever, holding the main actor the
                // release needs in order to resume (measured: a hang).
                if closing[key] == close { closing[key] = nil }
                continue   // the world changed while we waited; look again
            }
            if var entry = entries[key] {
                borrowSerial += 1
                let serial = borrowSerial
                switch borrow {
                case .reader:
                    entry.readers.insert(serial)
                case .window(let attach, let isLive):
                    if entry.windows.isEmpty {
                        mcp?.register(url: entry.session.url, store: entry.session.projectStore)
                    }
                    entry.windows.append(WindowBorrow(
                        serial: serial, attach: attach, isLive: isLive,
                        attachment: attach(entry.session)))
                }
                entries[key] = entry
                return Lease(session: entry.session, key: key, serial: serial)
            }
            let task: Task<ProjectSession, Error>
            if let inFlight = opening[key] {
                task = inFlight
            } else {
                task = Task { @MainActor in try await open() }
                opening[key] = task
            }
            let session: ProjectSession
            do {
                session = try await task.value
            } catch {
                // Nothing registered: the next acquire opens afresh.
                if opening[key] == task { opening[key] = nil }
                throw error
            }
            // Asked again at the install (#167 T7): a quit that began while
            // the open was building finds no entry, so no quit closer would
            // reach this session. The first caller to resume closes it,
            // unrotated; every caller is refused.
            if isQuitting() {
                if opening[key] == task {
                    opening[key] = nil
                    await session.closeForQuit()
                }
                throw AcquireError.quitting
            }
            // The first caller to resume installs the entry; the others find
            // it on the next turn of the loop and borrow it there.
            if opening[key] == task {
                opening[key] = nil
                session.isQuitting = { [weak self] in self?.isQuitting() ?? false }
                entries[key] = Entry(session: session)
            }
        }
    }

    /// Gives one borrow back. A window's release detaches it
    /// (`ProjectSession.detachWindow`): if it was the attached window, the
    /// NEWEST older borrow whose window is still live is attached again
    /// first, so the detach finds a newer attachment and changes nothing —
    /// and every newer borrow whose window is gone is dropped on the way,
    /// never reattached (a leaked borrow must not revive a closed window).
    /// If no live window is left, every service detaches and MCP forgets the
    /// project. The
    /// last release of ANY kind closes the session (`ProjectSession.close()`
    /// — the roster detaches, then the DocumentStore drains) and returns once
    /// that close has finished. A lease already given back does nothing.
    func release(_ lease: Lease) async {
        let key = lease.key
        guard var entry = entries[key], entry.session === lease.session else { return }
        let session = entry.session
        if let index = entry.windows.firstIndex(where: { $0.serial == lease.serial }) {
            let leaving = entry.windows.remove(at: index)
            if session.attachment == leaving.attachment {
                // Newest first; a dead borrow is dropped. Its attachment is
                // already stale (the leaving window's was the live one), so
                // nothing needs detaching for it, and its own late release,
                // if it ever comes, finds no borrow and does nothing.
                while var newest = entry.windows.popLast() {
                    guard newest.isLive() else { continue }
                    newest.attachment = newest.attach(session)
                    entry.windows.append(newest)
                    break
                }
            }
            session.detachWindow(leaving.attachment)
            if entry.windows.isEmpty {
                mcp?.unregister(url: session.url)
            }
        } else if entry.readers.remove(lease.serial) == nil {
            return
        }
        guard entry.isEmpty else {
            entries[key] = entry
            return
        }
        entries[key] = nil
        let close = Task { @MainActor in await session.close() }
        closing[key] = close
        await close.value
        if closing[key] == close { closing[key] = nil }
    }

    /// **App quit's closers** (`QuitCoordinator`): one for every open
    /// project together, and one per close already in flight (a window shut
    /// just before ⌘Q), which is waited for, never started again. Empty with
    /// no project open.
    ///
    /// **Two phases across projects** (#152 Q5): every open project's
    /// `flushForQuit` (figure windows, then every Document's burst and
    /// pending mirror) finishes before any project's `closeForQuit` begins,
    /// so no Document in any book seals while another book's last typing is
    /// only in memory. Projects run side by side within each phase, and
    /// `QuitCoordinator`'s bound covers both. A close already in flight is
    /// not a quit close and seals on its own schedule, but once the quit has
    /// begun it rotates nothing (`ProjectSession.close()`, #167 T6).
    func quitClosers() -> [QuitCoordinator.Closer] {
        let sessions = entries.values.map(\.session)
        let open: [QuitCoordinator.Closer] = sessions.isEmpty ? [] : [{
            await Self.flushForQuit(sessions)
            let closes = sessions.map { session in
                Task { @MainActor in await session.closeForQuit() }
            }
            for close in closes { await close.value }
        }]
        return open + closing.values.map { close in { await close.value } }
    }

    /// Everything typed in any open project, saved, with nothing closed: for a
    /// quit that has something to wait for before the closers run
    /// (`ImportDesk.quitClosers`), which flush again. A note's and a table's
    /// edits too, which the closers leave to the close.
    func flushForQuit() async {
        let sessions = entries.values.map(\.session)
        await Self.flushForQuit(sessions)
        for session in sessions { try? await session.documentStore.flushPendingSave(commitOpenEdits: true) }
    }

    private static func flushForQuit(_ sessions: [ProjectSession]) async {
        let flushes = sessions.map { session in
            Task { @MainActor in await session.flushForQuit() }
        }
        for flush in flushes { await flush.value }
    }

    /// App quit: ends every warm `claude` session of every open project —
    /// `AgentRoster.shutdownAll()` on each session's roster — whether or not
    /// a live window still holds it. The windows' own quit arms reach only
    /// the rosters a mounted window holds; a session a reader (or a leaked
    /// borrow) kept open would otherwise outlive the app as a billing
    /// process. Synchronous, because `willTerminate` gives nothing time to
    /// await. Borrows and stores are left alone: the process is ending.
    func shutdownAll() {
        for entry in entries.values {
            entry.session.roster.shutdownAll()
        }
    }
}
