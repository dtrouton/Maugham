// Maugham/Updates/UpdateInstaller.swift
import Foundation
import Security
import Darwin

/// The result of inspecting a staged bundle's code signature.
public struct VerificationVerdict: Equatable {
    public let codesignValid: Bool
    public let notarized: Bool
    public let teamID: String?
    public init(codesignValid: Bool, notarized: Bool, teamID: String?) {
        self.codesignValid = codesignValid
        self.notarized = notarized
        self.teamID = teamID
    }
}

/// What to do with a staged bundle after verification.
public enum InstallDecision: Equatable {
    case accept
    case reject(reason: String)
}

public enum InstallMode: Equatable {
    case inPlace        // swap /Applications/Maugham.app via the helper
    case finderFallback // reveal the .dmg in Finder (current behavior)
}

/// Persisted across a quit when the quit-time in-place install couldn't be
/// launched (`launchSwapHelper` returned false — the install location went
/// unwritable or its volume cannot swap atomically, the swap tool is missing
/// or not executable, the running app has no team to re-check the update
/// against, or the script couldn't be written, between staging and quit). The app is already tearing down at that point, so
/// unlike `installNow`'s live Finder-fallback (`MaughamApp.swift`'s
/// `performInstall`), the reveal is deferred to next launch rather than
/// attempted mid-teardown.
///
/// Not `BuildVariant`-scoped by name: dev and stable run under distinct
/// bundle identifiers, so `UserDefaults.standard` is already a separate
/// preferences domain per variant (see `BuildVariant.swift`; mirrors
/// `UserPreferences`'s unscoped `"maugham.*"` key convention).
public enum PendingUpdateReveal {
    static let defaultsKey = "maugham.revealPendingUpdateOnNextLaunch"

    /// Record a staged bundle to reveal in Finder on next launch.
    public static func markPending(bundleURL: URL, defaults: UserDefaults = .standard) {
        defaults.set(bundleURL.path, forKey: defaultsKey)
    }

    /// Consume (clear) any pending reveal, returning the bundle URL to show
    /// if one was recorded. Clears eagerly so a crash-loop can't re-show the
    /// same stale reveal forever.
    @discardableResult
    public static func consumePending(defaults: UserDefaults = .standard) -> URL? {
        guard let path = defaults.string(forKey: defaultsKey) else { return nil }
        defaults.removeObject(forKey: defaultsKey)
        return URL(fileURLWithPath: path)
    }
}

public enum UpdateInstaller {
    /// Pure decision: a staged bundle is trustworthy iff its signature is valid,
    /// it is notarized, and its Team ID matches the running app's Team ID.
    /// Checks are ordered most-fundamental-first so the reason is the root cause.
    public static func decide(verdict: VerificationVerdict, expectedTeamID: String) -> InstallDecision {
        guard verdict.codesignValid else { return .reject(reason: "Invalid code signature") }
        guard verdict.notarized else { return .reject(reason: "Not notarized") }
        guard verdict.teamID == expectedTeamID else { return .reject(reason: "Team ID mismatch") }
        return .accept
    }

    /// Pure decision on WHICH app a staged bundle is, read from its
    /// `Contents/Info.plist` (nil when there is none or it cannot be read):
    /// the running app's own bundle identifier, at exactly the version being
    /// installed. The same certificate signs other apps, so a valid, notarized,
    /// same-team bundle is not enough — another app renamed `Maugham.app`, or
    /// an older signed Maugham inside a newer tag, would pass `decide`.
    public static func decideIdentity(stagedInfo: [String: Any]?, expectedBundleIdentifier: String,
                                      expectedVersion: String) -> InstallDecision {
        guard let info = stagedInfo else { return .reject(reason: "Missing Info.plist") }
        guard !expectedBundleIdentifier.isEmpty,
              info["CFBundleIdentifier"] as? String == expectedBundleIdentifier else {
            return .reject(reason: "Bundle identifier mismatch")
        }
        guard info["CFBundleShortVersionString"] as? String == expectedVersion else {
            return .reject(reason: "Version mismatch")
        }
        return .accept
    }

    /// The absolute paths of the system tools the helper runs. They are the
    /// only values interpolated into the script, and they are constants: a
    /// test passes stubs (`codesign`/`spctl` that exit 0 or 1), production
    /// passes `.system`. Each must match `^[A-Za-z0-9/._-]+$`, so nothing in
    /// one can be live inside bash double quotes.
    struct HelperTools: Equatable {
        let codesign: String
        let spctl: String
        let ditto: String
        let open: String
        /// Reads the `.inflight` copy's `CFBundleShortVersionString` back at
        /// install time, so a copy swapped for another version is refused.
        let plistBuddy: String

        static let system = HelperTools(codesign: "/usr/bin/codesign",
                                        spctl: "/usr/sbin/spctl",
                                        ditto: "/usr/bin/ditto",
                                        open: "/usr/bin/open",
                                        plistBuddy: "/usr/libexec/PlistBuddy")

        /// Absolute, and nothing but letters, digits, `/`, `.`, `_` and `-`.
        static func isSafePath(_ path: String) -> Bool {
            guard path.hasPrefix("/") else { return false }
            return path.unicodeScalars.allSatisfy { c in
                ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c)
                    || c == "/" || c == "." || c == "_" || c == "-"
            }
        }
    }

    /// The step a failed install names in `Updates/install-status`
    /// (`failed <version> <step>`). A refused install-time check is the other
    /// line, `refused <version>`. Next launch reads the file (#67 Task 5).
    enum HelperFailureStep: String, CaseIterable {
        /// Copying the staged bundle to `<installed>.inflight` failed.
        case ditto
        /// The swap tool exited non-zero (other than `swapUnsupportedExitCode`),
        /// so nothing was swapped.
        case swap
        /// The install volume cannot swap two entries atomically (the swap
        /// tool's `swapUnsupportedExitCode`). Nothing was swapped, and the next
        /// install on that volume takes the Finder fallback
        /// (`NoSwapVolumeMemory`).
        case swapUnsupported = "swap-unsupported"
        /// A process is running the installed bundle's executable (the writer
        /// relaunched Maugham during the quit). Nothing was copied or swapped.
        case busy
    }

    /// Steps an OLDER installed build's helper may have written, which this
    /// build no longer names. Read as a plain failure (`InstallStatus.parse`),
    /// never as garbage: the python3 swap was retired for the compiled tool.
    static let legacyFailureSteps: Set<String> = ["python3"]

    /// Where the compiled swap tool (`maugham-swap/` at the repo root) sits
    /// inside the app bundle, in every configuration (`project.yml`).
    static let swapToolRelativePath = "Contents/Helpers/maugham-swap"

    /// The swap tool's exit status when the volume does not support swap
    /// renaming (`ENOTSUP`, never `EINVAL`). The helper records it as
    /// `HelperFailureStep.swapUnsupported`.
    static let swapUnsupportedExitCode: Int32 = 3

    /// The status file's name inside the Updates folder.
    static let installStatusFileName = "install-status"
    /// A waiting helper's lock, a directory `install-lock-<app pid>` in the
    /// Updates folder: one helper per running app.
    static let installLockPrefix = "install-lock-"

    /// Shell script run **detached** after the app quits. Fixed text: every
    /// path, the pid, the team, the version and the bundle identifier arrive as ARGUMENTS
    /// (`helperArguments`), so a bundle path containing `"`, `$(…)` or a
    /// backtick is data, never code (#67 F13). Only `tools`' constant paths and
    /// constant status words are interpolated.
    ///
    /// It polls until our PID is gone, copies the staged bundle to the
    /// `.inflight` sibling, **re-checks that copy** — `codesign --verify --deep
    /// --strict` against a requirement naming the running app's bundle
    /// identifier and team, then
    /// `spctl -a -t exec`, then its `CFBundleShortVersionString` against the
    /// version being installed — and only then atomically swaps it into the install
    /// location using `renamex_np(RENAME_SWAP)` so /Applications/Maugham.app is
    /// NEVER absent (#67 F12). The re-check runs on the exact bytes the swap
    /// moves, after the app has exited, so the download-time verdict is never
    /// trusted across the hours or days the staged copy waits. A refused copy is
    /// removed and `refused <version>` written to `Updates/install-status`; any
    /// other failure after the guard writes `failed <version> <step>`. Success
    /// writes nothing.
    ///
    /// The swap is ONE call made by the compiled swap tool
    /// (`swapToolRelativePath`) of the running, currently installed app — never
    /// the incoming one's — whose path arrives as the eighth argument and is
    /// validated before anything is touched (absolute, a regular executable
    /// file). Both paths must be on the **same volume** (guaranteed: `.inflight`
    /// is a same-directory sibling of the installed bundle). Atomic or Finder,
    /// nothing in between: a volume that cannot swap makes the tool exit
    /// `swapUnsupportedExitCode` having moved nothing, and the helper records
    /// `swapUnsupported`. Any other tool failure records `swap` and leaves
    /// `.inflight`. After a swap `.inflight` holds the old bundle and is
    /// removed last; a crash before the swap leaves the installed app intact,
    /// a crash after it leaves stale garbage beside the new app. In neither
    /// case is the install location empty.
    static func helperScript(tools: HelperTools = .system) -> String {
        precondition(HelperTools.isSafePath(tools.codesign)
                     && HelperTools.isSafePath(tools.spctl)
                     && HelperTools.isSafePath(tools.ditto)
                     && HelperTools.isSafePath(tools.open)
                     && HelperTools.isSafePath(tools.plistBuddy),
                     "helper tool paths are constants and must be plain absolute paths")
        // Built line by line — NOT a Swift multi-line literal — so every line
        // lands at column 0.
        let lines: [String] = [
            "#!/bin/bash",
            "set -e",
            // Arguments: see UpdateInstaller.helperArguments. Nothing below
            // ever lets one be parsed as code: every use is double-quoted.
            #"[ "$#" -eq 9 ] || exit 2"#,
            #"PID="$1""#,
            #"STAGED="$2""#,
            #"INSTALLED="$3""#,
            #"TEAM="$4""#,
            #"RELAUNCH="$5""#,
            #"VERSION="$6""#,
            #"UPDATES="$7""#,
            #"SWAP_TOOL="$8""#,
            #"IDENTIFIER="$9""#,
            #"INFLIGHT="$INSTALLED.inflight""#,
            #"STATUS="$UPDATES/\#(installStatusFileName)""#,
            // Re-validate what Swift validated. Explicit character lists, not
            // ranges, so no locale's collation can widen a match.
            #"case "$PID" in ''|*[!0123456789]*) exit 2;; esac"#,
            #"case "$TEAM" in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789]*) exit 2;; esac"#,
            #"[ "${#TEAM}" -eq 10 ] || exit 2"#,
            #"case "$RELAUNCH" in 0|1) ;; *) exit 2;; esac"#,
            #"case "$VERSION" in ''|*[!0123456789.]*) exit 2;; esac"#,
            // Reverse-DNS characters only (it is quoted inside the code
            // requirement); the hyphen last, so it is literal.
            #"case "$IDENTIFIER" in ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-]*) exit 2;; esac"#,
            // Absolute paths, the swap tool included. (Tested by stripping the
            // leading slash rather than a case pattern: a slash-star in this
            // file would open a block comment for TripwireGrepTests' source scan.)
            #"for p in "$STAGED" "$INSTALLED" "$UPDATES" "$SWAP_TOOL"; do [ "${p#/}" != "$p" ] || exit 2; done"#,
            #"case "$INSTALLED" in *.app) ;; *) exit 2;; esac"#,
            // The swap tool is run, so it must be a regular executable file —
            // checked before the wait, while nothing has been touched.
            #"[ -f "$SWAP_TOOL" ] && [ -x "$SWAP_TOOL" ] || exit 2"#,
            // One line, overwritten (never appended), via a temp file and mv
            // so a reader never sees half of it. Its own failure changes nothing.
            #"record() { printf '%s\n' "$1" > "$STATUS.tmp" && mv -f "$STATUS.tmp" "$STATUS"; }"#,
            // "Restart & Update" quit the app expecting it back: reopen
            // whatever is at the install location — the new app after a swap,
            // the untouched old one after any failure — so the writer is never
            // left with no Maugham running. Its own failure changes nothing.
            #"reopen() { if [ "$RELAUNCH" = 1 ]; then "\#(tools.open)" "$INSTALLED" || true; fi; }"#,
            // One helper per running app. Two that wait on the same pid
            // both swap: the second puts the old app back and nothing is
            // recorded, or one deletes the other's half-made copy and a good
            // download is recorded as refused (0.46.0 to 0.47.0). mkdir is
            // atomic; the loser leaves. A mkdir that fails for any other
            // reason installs without the lock rather than not at all.
            #"LOCK="$UPDATES/\#(installLockPrefix)$PID""#,
            #"if mkdir "$LOCK" 2>/dev/null; then trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT; elif [ -d "$LOCK" ]; then exit 0; fi"#,
            "# Wait for the running Maugham to fully exit.",
            #"while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done"#,
            // The writer may have relaunched Maugham while the quit was still
            // closing books; the old pid is gone but the installed bundle is
            // running again. Never swap a bundle out from under a live app.
            // Only the app's OWN executable counts: maugham-mcp sits in the
            // same MacOS folder and Claude Desktop keeps it running across the
            // quit. The pattern is anchored (^, then a space or the end), so a
            // second copy of the path elsewhere never matches, and its
            // metacharacters are escaped. The helper's own argv is
            // /bin/bash <script> ..., so it cannot match itself.
            "# Never swap the bundle out from under a process running it.",
            #"EXE="$("\#(tools.plistBuddy)" -c 'Print :CFBundleExecutable' "$INSTALLED/Contents/Info.plist" 2>/dev/null)" || EXE="""#,
            #"if [ -z "$EXE" ]; then EXE="${INSTALLED##*/}"; EXE="${EXE%.app}"; fi"#,
            // pgrep: 0 running, 1 none, anything else an error. An error (or
            // an escape that failed) FAILS OPEN into the swap, unrecorded: a
            // broken probe must not stop every update for good, and the swap
            // itself is atomic.
            "BUSY_RC=1",
            #"if BUSY_PATTERN="$(printf '%s' "$INSTALLED/Contents/MacOS/$EXE" | /usr/bin/sed 's/[][\\.*^$()+?{|]/\\&/g')"; then"#,
            #"  BUSY_RC=0; /usr/bin/pgrep -f -- "^$BUSY_PATTERN( |\$)" >/dev/null 2>&1 || BUSY_RC=$?"#,
            "fi",
            #"if [ "$BUSY_RC" -eq 0 ]; then"#,
            #"  record "failed $VERSION \#(HelperFailureStep.busy.rawValue)" || true"#,
            "  reopen",
            "  exit 1",
            "fi",
            "# Copy the new bundle to a same-volume sibling (.inflight).",
            #"if ! { rm -rf "$INFLIGHT" && "\#(tools.ditto)" "$STAGED" "$INFLIGHT"; }; then"#,
            #"  rm -rf "$INFLIGHT" || true"#,
            #"  record "failed $VERSION \#(HelperFailureStep.ditto.rawValue)" || true"#,
            "  reopen",
            "  exit 1",
            "fi",
            "# Re-check the exact bytes about to be swapped in: this app, signed by our",
            "# team (one codesign call checks validity, identifier AND team), notarized,",
            "# and at exactly the version being installed (no silent downgrade).",
            #"if ! "\#(tools.codesign)" --verify --deep --strict --test-requirement="=identifier \"$IDENTIFIER\" and anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\"" "$INFLIGHT" \"#,
            #"  || ! "\#(tools.spctl)" -a -t exec "$INFLIGHT" \"#,
            #"  || [ "$("\#(tools.plistBuddy)" -c 'Print :CFBundleShortVersionString' "$INFLIGHT/Contents/Info.plist" 2>/dev/null)" != "$VERSION" ]; then"#,
            #"  rm -rf "$INFLIGHT" || true"#,
            #"  record "refused $VERSION" || true"#,
            "  reopen",
            "  exit 1",
            "fi",
            "# Atomically exchange .inflight <-> installed so the install location is",
            "# NEVER absent: the swap tool makes one renamex_np(RENAME_SWAP) call.",
            #"SWAP_EXIT=0"#,
            #""$SWAP_TOOL" "$INFLIGHT" "$INSTALLED" || SWAP_EXIT=$?"#,
            "# A volume that cannot swap: nothing moved. Atomic or Finder, nothing in",
            "# between; .inflight is only a copy of the staged bundle, so it goes.",
            #"if [ "$SWAP_EXIT" -eq \#(swapUnsupportedExitCode) ]; then"#,
            #"  rm -rf "$INFLIGHT" || true"#,
            #"  record "failed $VERSION \#(HelperFailureStep.swapUnsupported.rawValue)" || true"#,
            "  reopen",
            "  exit 1",
            "fi",
            "# Any other failure also moved nothing; .inflight is kept for the next try.",
            #"if [ "$SWAP_EXIT" -ne 0 ]; then"#,
            #"  record "failed $VERSION \#(HelperFailureStep.swap.rawValue)" || true"#,
            "  reopen",
            "  exit 1",
            "fi",
            "# .inflight now holds the old bundle. Removing it may fail harmlessly:",
            "# the next update clears it.",
            #"rm -rf "$INFLIGHT" || true"#,
            "reopen",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// The helper's argv, in the order `helperScript` reads it:
    /// `[script, pid, staged, installed, team, relaunch (1/0), version, updatesDir, swapTool, bundleIdentifier]`.
    static func helperArguments(scriptPath: String, pid: Int32, stagedBundle: String,
                                installedBundle: String, expectedTeamID: String,
                                relaunch: Bool, version: String, updatesDirectory: String,
                                swapTool: String, bundleIdentifier: String) -> [String] {
        [scriptPath, String(pid), stagedBundle, installedBundle, expectedTeamID,
         relaunch ? "1" : "0", version, updatesDirectory, swapTool, bundleIdentifier]
    }

    /// A bundle identifier in reverse-DNS characters only (`^[A-Za-z0-9.-]+$`).
    /// The helper quotes it inside a code requirement, so nothing else passes.
    static func isWellFormedBundleIdentifier(_ identifier: String) -> Bool {
        !identifier.isEmpty && identifier.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
                || $0 == "." || $0 == "-"
        }
    }

    /// A team ID as Apple issues them: ten upper-case letters or digits. The
    /// helper interpolates it into a code requirement, so nothing else passes.
    static func isWellFormedTeamID(_ team: String) -> Bool {
        team.count == 10 && team.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }

    /// `X.Y.Z`, digits and dots only — the status line the helper writes
    /// carries it, and the helper refuses anything else.
    static func isWellFormedVersion(_ version: String) -> Bool {
        // The character check is not redundant: `Int("-1")` parses, so
        // `SemanticVersion` alone would admit `-1.0.0`.
        version.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || $0 == "." }
            && SemanticVersion(version)?.string == version
    }
}

extension UpdateInstaller {
    /// The swap tool inside the bundle at `bundleURL`, or nil unless it is
    /// there as an executable file. With the default this is the running app's
    /// own tool: the helper swaps with the trusted, installed version's tool,
    /// never the incoming one's.
    static func swapToolURL(in bundleURL: URL = Bundle.main.bundleURL) -> URL? {
        let url = bundleURL.appendingPathComponent(swapToolRelativePath) // local-path: a constant inside our own app bundle
        return isRunnableTool(url) ? url : nil
    }

    /// An absolute path to a regular file this user may execute — what the
    /// helper script itself checks (`-f` and `-x`) before it runs the tool.
    static func isRunnableTool(_ url: URL) -> Bool {
        let path = url.path
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/")
            && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    /// Whether the volume holding `folder` can swap two entries atomically:
    /// its `volumeSupportsSwapRenaming` says so (unknown is no), and no earlier
    /// install there failed for that reason (`NoSwapVolumeMemory`).
    static func volumeSupportsSwapRenaming(at folder: URL, defaults: UserDefaults = .standard) -> Bool {
        guard !NoSwapVolumeMemory.remembers(folder: folder, defaults: defaults) else { return false }
        let values = try? folder.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey])
        return values?.volumeSupportsSwapRenaming == true
    }

    /// Decide how to install. In place only when the installed bundle AND the
    /// folder holding it are writable by the current user (the helper creates
    /// `<installed>.inflight` beside the bundle and swaps the two entries, both
    /// of which need the folder, #67 New-4), the running app's swap tool is
    /// there and executable, and the install volume can swap atomically.
    /// Atomic or Finder, nothing in between. Every input is injectable.
    static func installMode(
        installedBundlePath: String,
        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) },
        swapTool: () -> URL? = { UpdateInstaller.swapToolURL() },
        volumeSupportsSwap: (URL) -> Bool = { UpdateInstaller.volumeSupportsSwapRenaming(at: $0) }
    ) -> InstallMode {
        let parent = (installedBundlePath as NSString).deletingLastPathComponent
        guard isWritable(installedBundlePath), isWritable(parent) else { return .finderFallback }
        guard let tool = swapTool(), isRunnableTool(tool) else { return .finderFallback }
        guard volumeSupportsSwap(URL(fileURLWithPath: parent, isDirectory: true)) else { return .finderFallback }
        return .inPlace
    }
}

/// Install volumes on which the helper's swap tool answered that the volume
/// cannot swap atomically (`HelperFailureStep.swapUnsupported`), so the next
/// attempt there takes the Finder fallback instead of quitting into the same
/// failure: `volumeSupportsSwapRenaming` said yes and was wrong once already.
/// Keyed by the volume's UUID (its mount path when it has none). Never
/// forgotten: a volume does not learn to swap. Unscoped key by the same
/// reasoning as `PendingUpdateReveal`.
enum NoSwapVolumeMemory {
    static let defaultsKey = "maugham.updateNoSwapVolumes"

    static func volumeKey(for folder: URL) -> String? {
        let values = try? folder.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey])
        return values?.volumeUUIDString ?? values?.volume?.path
    }

    static func remember(folder: URL, defaults: UserDefaults) {
        guard let key = volumeKey(for: folder) else { return }
        var known = defaults.stringArray(forKey: defaultsKey) ?? []
        guard !known.contains(key) else { return }
        known.append(key)
        defaults.set(known, forKey: defaultsKey)
    }

    static func remembers(folder: URL, defaults: UserDefaults) -> Bool {
        guard let key = volumeKey(for: folder),
              let known = defaults.stringArray(forKey: defaultsKey) else { return false }
        return known.contains(key)
    }
}

extension UpdateInstaller {
    /// The Team ID embedded in the *running* app's code signature, or nil if
    /// unsigned/ad-hoc (e.g. the test host). Self-anchoring: the staged update
    /// must be signed by the same team that signed us.
    public static func runningAppTeamID() -> String? {
        var codeRef: SecCode?
        guard SecCodeCopySelf([], &codeRef) == errSecSuccess, let code = codeRef else { return nil }
        var staticRef: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticRef) == errSecSuccess,
              let staticCode = staticRef else { return nil }
        var infoRef: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoRef) == errSecSuccess,
              let info = infoRef as NSDictionary? else { return nil }
        return info[kSecCodeInfoTeamIdentifier] as? String
    }
}

extension UpdateInstaller {
    enum InstallError: LocalizedError {
        case unzipFailed, verifyFailed(String), archiveTooLarge(String), archiveUnreadable
        var errorDescription: String? {
            switch self {
            case .unzipFailed: return "Couldn't unpack the update"
            case .verifyFailed(let r): return "Update failed verification: \(r)"
            case .archiveTooLarge(let r): return r
            case .archiveUnreadable: return "The downloaded update couldn't be read, so it wasn't installed."
            }
        }
    }

    // MARK: Size gate (#67 F16)

    /// Reads `zipinfo -t`'s totals line, e.g.
    /// `82 files, 92981635 bytes uncompressed, 30647535 bytes compressed:  67.0%`
    /// (singular `1 file`). Anything else is nil.
    static func parseZipinfoTotals(_ output: String) -> (files: Int, uncompressedBytes: Int64)? {
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ",")
            guard parts.count >= 2 else { continue }
            let head = parts[0].split(separator: " ")
            let second = parts[1].split(separator: " ")
            guard head.count == 2, head[1] == "file" || head[1] == "files",
                  let files = Int(head[0]),
                  second.count == 3, second[1] == "bytes", second[2] == "uncompressed",
                  let bytes = Int64(second[0]), files >= 0, bytes >= 0 else { continue }
            return (files, bytes)
        }
        return nil
    }

    /// What the zip's central directory declares, or nil if it can't be read.
    static func archiveTotals(zip: URL) -> (files: Int, uncompressedBytes: Int64)? {
        let (code, out) = run("/usr/bin/zipinfo", ["-t", zip.path])
        guard code == 0 else { return nil }
        return parseZipinfoTotals(out)
    }

    /// Pure: whether an archive declaring these totals may be unpacked on a
    /// volume with this much room. The reason is plain English; it reaches the
    /// update sheet on a manual check.
    static func extractionDecision(files: Int, uncompressedBytes: Int64, availableBytes: Int64?,
                                   limits: UpdateLimits = .standard) -> InstallDecision {
        if uncompressedBytes > limits.maxUncompressedBytes || files > limits.maxFiles {
            return .reject(reason: "The update is larger than expected, so it wasn't installed.")
        }
        guard let available = availableBytes else {
            return .reject(reason: "The free disk space couldn't be read, so the update wasn't installed.")
        }
        // Twice the unpacked size: the helper later copies it again beside the installed app.
        if available < uncompressedBytes * 2 + limits.freeSpaceMarginBytes {
            return .reject(reason: "There isn't enough free disk space to install the update.")
        }
        return .accept
    }

    static func availableBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Run a tool synchronously, return (exitCode, combined stdout+stderr).
    private static func run(_ launchPath: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "") }
        p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Inspect a staged bundle's signature via codesign + spctl.
    static func verify(bundlePath: String) -> VerificationVerdict {
        let (csCode, _) = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundlePath])
        let (_, dvOut) = run("/usr/bin/codesign", ["-dv", "--verbose=4", bundlePath])
        let teamID = dvOut.split(separator: "\n")
            .first { $0.hasPrefix("TeamIdentifier=") }
            .map { String($0.dropFirst("TeamIdentifier=".count)) }
            .flatMap { $0 == "not set" ? nil : $0 }
        // spctl assess: exit 0 == Gatekeeper would allow exec (our proxy for
        // "notarized + team-signed"). Caveat: if Gatekeeper is globally disabled
        // (spctl --master-disable) this returns 0 for unsigned apps too — the
        // codesign + Team-ID guards in decide() still protect against a tampered
        // or wrong-team bundle. spctl contacts Apple's OCSP servers; a network
        // timeout yields non-zero, which we conservatively treat as not-notarized.
        let (spctlCode, _) = run("/usr/sbin/spctl", ["-a", "-t", "exec", "-vv", bundlePath])
        return VerificationVerdict(codesignValid: csCode == 0,
                                   notarized: spctlCode == 0,
                                   teamID: teamID)
    }

    /// Unzip `zip` into a staging dir and return the contained Maugham.app URL,
    /// verifying it against the running app's Team ID. Throws on any failure.
    /// Runs off the calling actor — the codesign/spctl/ditto Process calls are
    /// synchronous and spctl can block for seconds on Apple's OCSP servers, so
    /// this must never run on the main actor.
    static func stageAndVerify(zip: URL, version: String) async throws -> URL {
        try await Task.detached(priority: .utility) {
            try stageAndVerifySync(zip: zip, version: version)
        }.value
    }

    /// Synchronous worker. MUST be called off the main actor (see stageAndVerify).
    ///
    /// Every refusal (`InstallError`) goes through `discardRefusedArchive`, which
    /// removes the staged folder AND the downloaded zip: the checker reuses a
    /// zip already at `Maugham-<ver>.zip`, so a bad one left there would be
    /// re-staged and re-refused on every later check, silently on a background
    /// poll, and that version could never install. A new kind of refusal joins
    /// as an `InstallError` case and gets the same cleanup.
    ///
    /// `verifyBundle`, `expectedTeamID` and `expectedBundleIdentifier` default
    /// to the real checks and the RUNNING app's own team and identifier (dev
    /// and stable differ, so neither is ever a literal); tests inject them.
    static func stageAndVerifySync(zip: URL, version: String,
                                   availableBytes: (URL) -> Int64? = UpdateInstaller.availableBytes(at:),
                                   verifyBundle: (String) -> VerificationVerdict = UpdateInstaller.verify(bundlePath:),
                                   expectedTeamID: () -> String? = UpdateInstaller.runningAppTeamID,
                                   expectedBundleIdentifier: String? = Bundle.main.bundleIdentifier) throws -> URL {
        let stageDir = zip.deletingLastPathComponent()
            .appendingPathComponent("staged-\(version)", isDirectory: true)
        do {
            return try stageAndVerifyUnchecked(zip: zip, stageDir: stageDir, version: version,
                                               availableBytes: availableBytes, verifyBundle: verifyBundle,
                                               expectedTeamID: expectedTeamID,
                                               expectedBundleIdentifier: expectedBundleIdentifier)
        } catch let refusal as InstallError {
            discardRefusedArchive(zip: zip, stageDir: stageDir)
            throw refusal
        }
    }

    private static func stageAndVerifyUnchecked(zip: URL, stageDir: URL, version: String,
                                                availableBytes: (URL) -> Int64?,
                                                verifyBundle: (String) -> VerificationVerdict,
                                                expectedTeamID: () -> String?,
                                                expectedBundleIdentifier: String?) throws -> URL {
        guard let totals = archiveTotals(zip: zip) else {
            throw InstallError.archiveUnreadable
        }
        guard let available = availableBytes(zip.deletingLastPathComponent()) else {
            throw InstallError.archiveUnreadable
        }
        if case .reject(let reason) = extractionDecision(
            files: totals.files, uncompressedBytes: totals.uncompressedBytes,
            availableBytes: available) {
            throw InstallError.archiveTooLarge(reason)
        }
        try? FileManager.default.removeItem(at: stageDir)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        let (code, _) = run("/usr/bin/ditto", ["-x", "-k", zip.path, stageDir.path])
        guard code == 0 else { throw InstallError.unzipFailed }
        let bundle = stageDir.appendingPathComponent("Maugham.app")
        guard FileManager.default.fileExists(atPath: bundle.path) else { throw InstallError.unzipFailed }
        // Strip quarantine so the swapped-in copy launches clean.
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", bundle.path])
        let verdict = verifyBundle(bundle.path)
        if case .reject(let reason) = decide(verdict: verdict, expectedTeamID: expectedTeamID() ?? "") {
            throw InstallError.verifyFailed(reason)
        }
        // Which app, at which version: the same team signs other apps.
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        if case .reject(let reason) = decideIdentity(stagedInfo: info,
                                                     expectedBundleIdentifier: expectedBundleIdentifier ?? "",
                                                     expectedVersion: version) {
            throw InstallError.verifyFailed(reason)
        }
        return bundle
    }

    /// The one cleanup for a refused archive: the staged folder and the zip it
    /// came from, so the next check downloads afresh.
    static func discardRefusedArchive(zip: URL, stageDir: URL) {
        try? FileManager.default.removeItem(at: stageDir)
        try? FileManager.default.removeItem(at: zip)
    }

    /// Launch the detached swap helper for a verified bundle. Returns false if it
    /// couldn't be launched (caller handles Finder fallback). `installedBundlePath`
    /// defaults to the running app's own location so we replace the right copy.
    /// `expectedTeamID` is the team the helper re-checks the copy against at
    /// install time; with none (an ad-hoc or unsigned build) or a malformed one
    /// there is nothing to check against, so nothing is swapped. `version` and
    /// `updatesDirectory` tell the helper where to write `install-status`.
    /// `expectedBundleIdentifier` is the running app's own, named in the
    /// helper's code requirement; without a well-formed one nothing is swapped.
    /// `swapTool` is the running app's own compiled swap tool; without it, or
    /// on a volume that cannot swap, `installMode` answers Finder.
    @discardableResult
    static func launchSwapHelper(stagedBundle: URL, version: String, updatesDirectory: URL,
                                 relaunch: Bool,
                                 installedBundlePath: String = Bundle.main.bundlePath,
                                 expectedTeamID: String? = UpdateInstaller.runningAppTeamID(),
                                 expectedBundleIdentifier: String? = Bundle.main.bundleIdentifier,
                                 swapTool: URL? = UpdateInstaller.swapToolURL()) -> Bool {
        // Refuse now, while the app is still alive, rather than quit into a
        // doomed helper: the caller takes the Finder-reveal fallback. The
        // helper script re-checks its arguments as a backstop.
        guard installMode(installedBundlePath: installedBundlePath, swapTool: { swapTool }) == .inPlace,
              let tool = swapTool else {
            return false
        }
        guard let team = expectedTeamID, isWellFormedTeamID(team) else { return false }
        guard let identifier = expectedBundleIdentifier, isWellFormedBundleIdentifier(identifier) else { return false }
        guard isWellFormedVersion(version) else { return false }
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("maugham-update-\(UUID().uuidString).sh")
        do { try helperScript().write(to: scriptURL, atomically: true, encoding: .utf8) }
        catch { return false }
        let p = Process()
        // Launch detached: the child reparents to launchd when we terminate and
        // keeps running (no controlling TTY → no SIGHUP). The script polls our
        // pid and only swaps after we've fully exited.
        // NOTE: on a normal Finder/Dock launch the orphaned child reparents to
        // launchd and survives our exit. When launched from Xcode/lldb, the
        // debugger kills the process group on app exit — so the in-place swap
        // won't apply in a debug session. Production launch only.
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = helperArguments(scriptPath: scriptURL.path,
                                      pid: ProcessInfo.processInfo.processIdentifier,
                                      stagedBundle: stagedBundle.path,
                                      installedBundle: installedBundlePath,
                                      expectedTeamID: team,
                                      relaunch: relaunch,
                                      version: version,
                                      updatesDirectory: updatesDirectory.path,
                                      swapTool: tool.path,
                                      bundleIdentifier: identifier)
        do { try p.run() } catch { return false }
        return true
    }
}
