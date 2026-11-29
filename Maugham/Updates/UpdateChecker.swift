// Maugham/Updates/UpdateChecker.swift
import Foundation
import MaughamCore
import AppKit
import SwiftUI

/// Tier 1.5 updater. Polls GitHub Releases; downloads a newer `.zip` (or `.dmg`) silently;
/// surfaces via @Published state. See spec §3.2.
@MainActor
public final class UpdateChecker: ObservableObject {
    public enum Trigger {
        case background
        case manual
    }

    @Published public private(set) var state: UpdateState = .idle

    /// The last launch's install that did not complete (#67 Task 5), read from
    /// the helper's `install-status` at this launch. Held APART from `state`
    /// so no check replaces it: it stays until the writer dismisses it
    /// (`dismissInstallNotice`). Not persisted — the file is already gone, and
    /// one launch is enough.
    @Published public private(set) var installNotice: InstallStatus?
    /// True when `installNotice` is a refusal that reached
    /// `InstallRefusalMemory.backgroundLimit`: the background poll will not
    /// download that version again, so the banner says to check by hand.
    @Published public private(set) var installNoticeWaitsForManualCheck = false

    public static let shared: UpdateChecker = UpdateChecker(
        currentVersionString: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0-dev",
        fetchLatest: { try await GitHubReleasesAPI.fetchLatestRelease() },
        downloadAsset: UpdateChecker.defaultDownload,
        stageAndVerify: UpdateChecker.defaultStageAndVerify)

    private let currentVersionString: String
    /// Set by the app at launch (never in a test host): deletes every old
    /// update but the given version. Nil for any other checker.
    var sweepAfterStage: ((String) -> Void)?
    var runningVersionString: String { currentVersionString }
    private let fetchLatest: () async throws -> GitHubRelease
    private let downloadAsset: (GitHubRelease.Asset, String, @escaping @MainActor (Double) -> Void) async throws -> URL
    private let stageAndVerify: (URL, String) async throws -> URL
    private let systemVersion: MinimumSystemVersion
    /// Where the install-time refusals are remembered (#67 final review):
    /// `.standard` in the app, a private suite in tests.
    private let refusalDefaults: UserDefaults

    public init(
        currentVersionString: String,
        fetchLatest: @escaping () async throws -> GitHubRelease,
        downloadAsset: @escaping (GitHubRelease.Asset, String, @escaping @MainActor (Double) -> Void) async throws -> URL,
        stageAndVerify: @escaping (URL, String) async throws -> URL,
        systemVersion: MinimumSystemVersion = .runningSystem,
        refusalDefaults: UserDefaults = .standard
    ) {
        self.currentVersionString = currentVersionString
        self.fetchLatest = fetchLatest
        self.downloadAsset = downloadAsset
        self.stageAndVerify = stageAndVerify
        self.systemVersion = systemVersion
        self.refusalDefaults = refusalDefaults
    }

    /// Single check + (if needed) download. Trigger drives error visibility.
    public func performCheck(trigger: Trigger) async {
        // Dev placeholder: don't try to "update" a local build to anything.
        // What a background check that learns nothing puts back (#137): the
        // state it began from, payload included, so "ready to install" or a
        // sheet's error survives a poll that fails or declines. A manual
        // check says what went wrong instead. An in-flight state is never
        // restored (it would never finish), though no caller reaches that.
        let began = state
        let restored: UpdateState
        switch began {
        case .checking, .downloading: restored = .idle
        case .idle, .readyToInstall, .installing, .error, .upToDate, .newerBuildNeedsNewerSystem:
            restored = began
        }
        let declined: UpdateState = trigger == .background ? restored : .idle
        guard SemanticVersion(currentVersionString) != nil else {
            state = declined
            return
        }
        state = .checking
        UpdateSchedule.recordAttempt(at: Date(), defaults: refusalDefaults)
        do {
            let release = try await fetchLatest()
            UpdateSchedule.recordCompleted(at: Date(), defaults: refusalDefaults)
            guard let newVersion = release.semanticVersion,
                  let currentVersion = SemanticVersion(currentVersionString) else {
                state = trigger == .manual
                    ? .error("Couldn't parse version from release")
                    : declined
                return
            }
            guard newVersion > currentVersion else {
                // The running version has reached whatever was refused.
                InstallRefusalMemory.clear(defaults: refusalDefaults)
                state = .upToDate(currentVersion: currentVersionString)
                return
            }
            // A different (newer) version on offer forgets the old refusals.
            InstallRefusalMemory.forgetUnless(version: newVersion.string, defaults: refusalDefaults)
            // A newer Maugham this Mac cannot launch is not an update. Decided
            // BEFORE the asset guard and before any byte is fetched: the whole
            // point is that nothing is downloaded. A release carrying no
            // minimum-macOS fact (everything before 0.40.0) is offered as
            // before — absence is not a refusal.
            if let required = MinimumSystemVersion.parse(releaseBody: release.body),
               !required.isSatisfied(by: systemVersion) {
                state = .newerBuildNeedsNewerSystem(
                    currentVersion: currentVersionString,
                    newerVersion: newVersion.string,
                    requiredSystem: required.displayString)
                return
            }
            // Already staged and waiting for a quit: nothing to fetch, and
            // re-staging would delete and re-unzip `staged-<v>` while
            // `pendingQuitInstall` points at it — a quit in that window hands
            // the helper a missing or half-written bundle.
            if let pending = pendingQuitInstall,
               pending.version == newVersion.string,
               FileManager.default.fileExists(atPath: pending.bundleURL.path) {
                state = .readyToInstall(
                    bundleURL: pending.bundleURL,
                    version: pending.version,
                    releaseNotes: MinimumSystemVersion.strippingMarker(from: release.body))
                return
            }
            // A version the helper refused twice at install time is not staged
            // again by the background poll — each refusal deleted the files, so
            // each retry is a full download and a refusal on every quit. A
            // manual Check for Updates still tries. (Asked after the pending
            // reuse above, so a manual stage of it stays ready.)
            if trigger == .background,
               InstallRefusalMemory.refusals(for: newVersion.string, defaults: refusalDefaults)
                   >= InstallRefusalMemory.backgroundLimit {
                state = declined
                return
            }
            guard let asset = release.zipAsset ?? release.dmgAsset else {
                state = trigger == .manual
                    ? .error(GitHubReleasesAPI.Error.noInstallableAsset.localizedDescription)
                    : declined
                return
            }
            // Only this repo's own release URL for this tag and asset is ever
            // requested — refused like a release with no asset.
            guard GitHubReleasesAPI.isTrustedAssetURL(
                asset.browserDownloadURL, for: asset, tag: release.tagName) else {
                state = trigger == .manual
                    ? .error(GitHubReleasesAPI.Error.untrustedAssetURL.localizedDescription)
                    : declined
                return
            }
            // A release declaring more than the cap is refused before a byte
            // is fetched (the download also counts what actually arrives).
            guard !UpdateDownload.exceedsCap(receivedBytes: 0, expectedBytes: Int64(asset.size)) else {
                state = trigger == .manual
                    ? .error(UpdateDownloadError.tooLarge(
                        bytes: Int64(asset.size),
                        limit: UpdateLimits.standard.maxDownloadBytes).localizedDescription)
                    : declined
                return
            }
            let versionString = newVersion.string
            state = .downloading(version: versionString, progress: 0)
            let downloaded = try await downloadAsset(asset, versionString) { [weak self] progress in
                self?.state = .downloading(version: versionString, progress: progress)
            }
            let stagedBundle = try await stageAndVerify(downloaded, newVersion.string)
            state = .readyToInstall(
                bundleURL: stagedBundle,
                version: newVersion.string,
                // The sheet renders these as plain Text — the machine line
                // release.yml appends must not show as literal markup.
                releaseNotes: MinimumSystemVersion.strippingMarker(from: release.body))
            if stagedBundle.pathExtension == "app" {
                pendingQuitInstall = (stagedBundle, newVersion.string)
                // Keep only the version now waiting to install (#67 Task 6).
                sweepAfterStage?(newVersion.string)
            }
        } catch {
            state = trigger == .manual
                ? .error(error.localizedDescription)
                : declined
        }
    }

    /// `~/Library/Application Support/<variant>/Updates`: downloads, staged
    /// bundles, and the swap helper's `install-status` line all live here.
    nonisolated static var updatesDirectory: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Application Support")
            .appendingPathComponent(BuildVariant.current.supportFolderName)
            .appendingPathComponent("Updates")
    }

    /// Default download implementation: `UpdateDownload` (a download task,
    /// one retry on a transient network error, capped at
    /// `UpdateLimits.maxDownloadBytes`) into a `.download` temp file in the
    /// updates folder under Application Support, then moved into place as
    /// `Maugham-<ver>.<ext>` — so a failure never leaves a partial file at the
    /// final path. A complete file already at that path is reused. Progress is
    /// a fraction (0...1) as bytes arrive, or -1 once when the server omits
    /// Content-Length (UpdateSheet draws an indeterminate spinner), and 1.0
    /// when the file is complete.
    private static func defaultDownload(
        asset: GitHubRelease.Asset,
        version: String,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws -> URL {
        let stagingDir = updatesDirectory
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let ext = UpdateDownload.fileExtension(forAssetNamed: asset.name)
        let target = stagingDir.appendingPathComponent("Maugham-\(version).\(ext)")
        if FileManager.default.fileExists(atPath: target.path) {
            progress(1.0)
            return target
        }

        let tmpURL = stagingDir.appendingPathComponent("Maugham-\(version).\(ext).download")
        try? FileManager.default.removeItem(at: tmpURL)
        do {
            // The delegate reports off the main thread; the main queue is FIFO,
            // so the fractions arrive in the order they were measured.
            try await UpdateDownload.download(from: asset.browserDownloadURL, to: tmpURL) { fraction in
                DispatchQueue.main.async { progress(fraction) }
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }

        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: tmpURL, to: target)
        progress(1.0)
        return target
    }

    /// Real staging: unzip + verify a `.zip` payload; a `.dmg` (zip-less fallback
    /// release) passes through unchanged (it can't be swapped in place — the
    /// installer's Finder fallback handles it).
    private static func defaultStageAndVerify(_ downloaded: URL, _ version: String) async throws -> URL {
        if downloaded.pathExtension == "dmg" { return downloaded }
        return try await UpdateInstaller.stageAndVerify(zip: downloaded, version: version)
    }

    /// Read and remove the swap helper's `install-status` line from the last
    /// install (#67 Task 5), and hold it as `installNotice` for the banner. Called once
    /// at launch, before the background poll starts.
    ///
    /// - `refused`: the staged copy failed the install-time check, so this
    ///   version's `Maugham-<v>.zip` and `staged-<v>` are deleted —
    ///   `defaultDownload` reuses a zip already at that path, and "Maugham
    ///   will download it again" must be true. Nothing else in the folder is
    ///   touched. (`pendingQuitInstall` is in-memory and starts nil at launch,
    ///   so nothing else would reuse the refused bundle.)
    /// - `failed`: the staged files are KEPT. The step that broke (`ditto`,
    ///   `swap`, `swap-unsupported`, or an older build's `python3`) is about
    ///   this Mac at that moment, not the bytes, so the next check re-stages
    ///   them without a download and the next install tries again.
    ///   `swap-unsupported` also remembers the install volume
    ///   (`NoSwapVolumeMemory`, in `refusalDefaults`), so the next install
    ///   there takes the Finder fallback instead of failing the same way.
    ///
    /// A line naming a version this app already is (or is newer than) is stale
    /// — that update arrived after all — and says nothing; it is removed all
    /// the same, as is a line that does not parse.
    @discardableResult
    func reportInstallStatus(in updatesDirectory: URL,
                             installedBundlePath: String = Bundle.main.bundlePath) -> InstallStatus? {
        guard let status = InstallStatus.consume(in: updatesDirectory) else { return nil }
        if case .failed(_, UpdateInstaller.HelperFailureStep.swapUnsupported.rawValue) = status {
            NoSwapVolumeMemory.remember(
                folder: URL(fileURLWithPath: installedBundlePath).deletingLastPathComponent(),
                defaults: refusalDefaults)
        }
        if case .refused(let version) = status {
            InstallRefusalMemory.recordRefusal(version: version, defaults: refusalDefaults)
            UpdateInstaller.discardRefusedArchive(
                zip: updatesDirectory.appendingPathComponent("Maugham-\(version).zip"),
                stageDir: updatesDirectory.appendingPathComponent("staged-\(version)", isDirectory: true))
        }
        guard let reported = SemanticVersion(status.version),
              let current = SemanticVersion(currentVersionString),
              reported > current else { return nil }
        installNotice = status
        if case .refused(let version) = status {
            installNoticeWaitsForManualCheck =
                InstallRefusalMemory.refusals(for: version, defaults: refusalDefaults)
                    >= InstallRefusalMemory.backgroundLimit
        } else {
            installNoticeWaitsForManualCheck = false
        }
        return status
    }

    /// The banner's Dismiss for the install notice. Touches no check state.
    public func dismissInstallNotice() {
        installNotice = nil
        installNoticeWaitsForManualCheck = false
    }

    /// Set when a verified .app update is staged but the user dismissed the
    /// toast. On ordinary quit we apply it silently (no relaunch). See MaughamApp.
    public var pendingQuitInstall: (bundleURL: URL, version: String)?

    /// Apply a verified staged update: set state, then run the injected installer
    /// side-effect (set in Task 8). `relaunch` defaults true (explicit install).
    public func installNow(bundleURL: URL, version: String, relaunch: Bool = true) async {
        let hadPendingQuitInstall = pendingQuitInstall != nil
        pendingQuitInstall = nil
        // The payload the sheet showed, kept so a launcher that fails (the
        // Finder fallback, U6) can put the state back exactly as it was.
        var releaseNotes = ""
        if case .readyToInstall(_, _, let notes) = state { releaseNotes = notes }
        state = .installing(version: version)
        let launched = await UpdateChecker.performInstall?(bundleURL, version, relaunch) ?? true
        if !launched, case .installing(let v) = state, v == version {
            state = .readyToInstall(bundleURL: bundleURL, version: version, releaseNotes: releaseNotes)
            if hadPendingQuitInstall, bundleURL.pathExtension == "app" {
                pendingQuitInstall = (bundleURL, version)
            }
        }
    }

    /// Injected real installer side-effect (set in Task 8). Nil in tests.
    /// Set once at app startup (MaughamApp's Window .task runs once per window
    /// appearance). Production-only; unit tests reset it to nil in setUp/tearDown.
    /// Arguments: the staged bundle, its version, and whether to relaunch.
    /// Returns whether the swap helper launched; false means the Finder
    /// fallback ran and `installNow` returns to `.readyToInstall`.
    @MainActor public static var performInstall: ((URL, String, Bool) async -> Bool)?

    private var backgroundTask: Task<Void, Never>?
    private var observerTokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private static let initialDelaySeconds: UInt64 = 60
    private static let tickSeconds: UInt64 = 30 * 60

    /// Start the background schedule: a check 60 s after launch, then on a
    /// 30-minute tick, on wake and on app activation, each only when
    /// `UpdateSchedule.isDue`. Idempotent. Only starts when the current build
    /// variant has the updater enabled. The centers are injectable so a test
    /// posts to its own; the defaults are the app's.
    public func startBackgroundLoop(
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        appCenter: NotificationCenter = .default,
        enabled: Bool = BuildVariant.current.updaterEnabled
    ) {
        guard enabled else { return }
        guard backgroundTask == nil else { return }
        backgroundTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.initialDelaySeconds * 1_000_000_000)
            while !Task.isCancelled {
                await self?.checkInBackgroundIfDue()
                try? await Task.sleep(nanoseconds: Self.tickSeconds * 1_000_000_000)
            }
        }
        let triggers: [(NotificationCenter, Notification.Name)] = [
            (workspaceCenter, NSWorkspace.didWakeNotification),
            (appCenter, NSApplication.didBecomeActiveNotification),
        ]
        for (center, name) in triggers {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.checkInBackgroundIfDue() }
            }
            observerTokens.append((center, token))
        }
    }

    /// Stop the schedule and drop its observers. Production never calls it
    /// (the loop lives as long as the app); it is the tests' teardown.
    public func stopBackgroundLoop() {
        backgroundTask?.cancel()
        backgroundTask = nil
        for (center, token) in observerTokens { center.removeObserver(token) }
        observerTokens = []
    }

    /// A background trigger: checks only when due. It skips while a check or
    /// download is in flight, and while an update is ready or installing: a
    /// poll has nothing to add there, and re-staging a pending version would
    /// delete the folder a quit may hand to the helper.
    func checkInBackgroundIfDue(now: Date = Date()) async {
        switch state {
        case .checking, .downloading, .readyToInstall, .installing:
            return
        case .idle, .upToDate, .error, .newerBuildNeedsNewerSystem:
            break
        }
        guard UpdateSchedule.isDue(
            lastCompleted: UpdateSchedule.lastCompleted(defaults: refusalDefaults),
            lastAttempt: UpdateSchedule.lastAttempt(defaults: refusalDefaults),
            now: now) else { return }
        await performCheck(trigger: .background)
    }

    /// Force a check now (e.g. from the menu item). Bypasses `isDue`; its
    /// times are recorded like any other check's.
    public func checkNow() async {
        await performCheck(trigger: .manual)
    }
}

/// When a background check is due, on the wall clock (the uptime clock pauses
/// in sleep). Times persist in the checker's injected defaults.
enum UpdateSchedule {
    static let completedKey = "updateLastCompletedCheck"
    static let attemptKey = "updateLastAttemptedCheck"
    /// A completed check this old is stale.
    static let staleAfter: TimeInterval = 6 * 60 * 60
    /// An attempt newer than this blocks another, so offline activations
    /// don't hammer the API.
    static let attemptCooldown: TimeInterval = 15 * 60

    /// A last-completed time in the future (clock moved back) counts as due;
    /// a last-attempt in the future is ignored.
    static func isDue(lastCompleted: Date?, lastAttempt: Date?, now: Date) -> Bool {
        if let attempt = lastAttempt {
            let since = now.timeIntervalSince(attempt)
            if since >= 0, since < attemptCooldown { return false }
        }
        guard let completed = lastCompleted else { return true }
        let since = now.timeIntervalSince(completed)
        return since < 0 || since >= staleAfter
    }

    static func lastCompleted(defaults: UserDefaults) -> Date? {
        defaults.object(forKey: completedKey) as? Date
    }
    static func lastAttempt(defaults: UserDefaults) -> Date? {
        defaults.object(forKey: attemptKey) as? Date
    }
    static func recordAttempt(at date: Date, defaults: UserDefaults) {
        defaults.set(date, forKey: attemptKey)
    }
    static func recordCompleted(at date: Date, defaults: UserDefaults) {
        defaults.set(date, forKey: completedKey)
    }
}

/// How many times the install-time check refused one version (#67 final
/// review). One version at a time: offering any other version, or the running
/// app reaching it, forgets it. Unscoped key by the same reasoning as
/// `PendingUpdateReveal` — dev and stable are separate preferences domains.
enum InstallRefusalMemory {
    static let defaultsKey = "maugham.updateInstallRefusals"
    /// Refusals at which the background poll stops re-staging that version.
    static let backgroundLimit = 2

    static func refusals(for version: String, defaults: UserDefaults) -> Int {
        guard let stored = defaults.dictionary(forKey: defaultsKey),
              stored["version"] as? String == version else { return 0 }
        return stored["count"] as? Int ?? 0
    }

    static func recordRefusal(version: String, defaults: UserDefaults) {
        let count = refusals(for: version, defaults: defaults) + 1
        defaults.set(["version": version, "count": count], forKey: defaultsKey)
    }

    static func forgetUnless(version: String, defaults: UserDefaults) {
        guard let stored = defaults.dictionary(forKey: defaultsKey),
              stored["version"] as? String != version else { return }
        clear(defaults: defaults)
    }

    static func clear(defaults: UserDefaults) {
        guard defaults.object(forKey: defaultsKey) != nil else { return }
        defaults.removeObject(forKey: defaultsKey)
    }
}
