import XCTest
@testable import Maugham

/// Runs the real swap helper (`UpdateInstaller.helperScript`) with `/bin/bash`,
/// synchronously, against fake bundles under `TestTemp.root` (#67 F12, F13).
/// `codesign` and `spctl` are stub scripts that log their arguments and exit
/// 0 or 1, so no signed app and no network is needed; `ditto` and the swap
/// tool (`maugham-swap`, the one the test host's own bundle embeds, found by
/// `UpdateInstaller.swapToolURL()`) are the real ones. The pid is one that
/// has already exited, so the quit-wait falls straight through.
///
/// What this cannot prove: that launchd adopts the helper when the app quits.
/// That is still the real-update smoke (`Maugham/Updates/AREA.md`).
final class UpdateSwapHelperEndToEndTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let staged: URL
        let installed: URL
        let updates: URL
        let codesignLog: URL
        let openLog: URL
        let tools: UpdateInstaller.HelperTools
        var swapTool: URL
        var status: URL { updates.appendingPathComponent(UpdateInstaller.installStatusFileName) }
        var inflight: URL { URL(fileURLWithPath: installed.path + ".inflight") }
        /// Each `open` call's arguments, one per line; nil if `open` never ran.
        var opened: [String]? {
            (try? String(contentsOf: openLog, encoding: .utf8))?
                .split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
        }
    }

    private let version = "0.43.0"
    private let team = "ABCDE12345"
    private let bundleIdentifier = "com.maugham.Maugham"

    /// The real built swap tool. Its absence FAILS the setup, never skips:
    /// every build embeds it, so a missing tool is a broken embed.
    private var realSwapTool: URL!

    override func setUpWithError() throws {
        realSwapTool = try XCTUnwrap(UpdateInstaller.swapToolURL(),
            "the test host must embed \(UpdateInstaller.swapToolRelativePath)")
    }

    private func write(_ text: String, to url: URL, executable: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    private func makeFixture(stagedParent: String = "staged", installedParent: String = "Applications",
                             codesignExit: Int, spctlExit: Int) throws -> Fixture {
        let root = TestTemp.root.appendingPathComponent("helper-e2e", isDirectory: true)
        let staged = root.appendingPathComponent(stagedParent).appendingPathComponent("Maugham.app")
        let installed = root.appendingPathComponent(installedParent).appendingPathComponent("Maugham.app")
        let updates = root.appendingPathComponent("Updates", isDirectory: true)
        try write("new", to: staged.appendingPathComponent("Contents/marker"))
        // The staged copy is this app at the version being installed; the
        // helper reads the version back off the copy it is about to swap in.
        XCTAssertTrue((["CFBundleIdentifier": bundleIdentifier, "CFBundleShortVersionString": version]
                       as NSDictionary).write(to: staged.appendingPathComponent("Contents/Info.plist"),
                                              atomically: true))
        try write("old", to: installed.appendingPathComponent("Contents/marker"))
        try FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
        let toolsDir = root.appendingPathComponent("tools", isDirectory: true)
        let codesignLog = toolsDir.appendingPathComponent("codesign.log")
        let codesign = toolsDir.appendingPathComponent("codesign")
        let spctl = toolsDir.appendingPathComponent("spctl")
        let openLog = toolsDir.appendingPathComponent("open.log")
        let open = toolsDir.appendingPathComponent("open")
        try write("#!/bin/bash\nprintf '%s\\n' \"$@\" >> \"\(openLog.path)\"\n",
                  to: open, executable: true)
        try write("#!/bin/bash\nprintf '%s\\n' \"$@\" > \"\(codesignLog.path)\"\nexit \(codesignExit)\n",
                  to: codesign, executable: true)
        try write("#!/bin/bash\nexit \(spctlExit)\n", to: spctl, executable: true)
        return Fixture(root: root, staged: staged, installed: installed, updates: updates,
                       codesignLog: codesignLog, openLog: openLog,
                       tools: .init(codesign: codesign.path, spctl: spctl.path, ditto: "/usr/bin/ditto",
                                    open: open.path, plistBuddy: "/usr/libexec/PlistBuddy"),
                       swapTool: realSwapTool)
    }

    private func exitedPid() throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run()
        guard Self.waitBounded(p, seconds: 10) else {
            kill(p.processIdentifier, SIGKILL)
            throw NSError(domain: "UpdateSwapHelperEndToEndTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "/usr/bin/true did not exit within 10 s"])
        }
        return p.processIdentifier
    }

    @discardableResult
    private func runHelper(_ f: Fixture, relaunch: Bool = false, team: String? = nil,
                           swapToolArgument: String? = nil, bundleIdentifier: String? = nil,
                           allowance: TimeInterval = helperAllowance) throws -> Int32 {
        let p = try launchHelper(f, relaunch: relaunch, team: team, swapToolArgument: swapToolArgument,
                                 bundleIdentifier: bundleIdentifier)
        // A reused pid would park the quit-wait, and a stuck step (ditto, a
        // stub, the swap) would park the helper; never hang the gate on either.
        return runBounded(p, allowance: allowance)
    }

    /// Starts the helper and returns at once; `runBounded` waits for it.
    private func launchHelper(_ f: Fixture, relaunch: Bool = false, team: String? = nil,
                              swapToolArgument: String? = nil, bundleIdentifier: String? = nil,
                              waitingOn pid: Int32? = nil) throws -> Process {
        let script = f.root.appendingPathComponent("helper.sh")
        try write(UpdateInstaller.helperScript(tools: f.tools), to: script)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = UpdateInstaller.helperArguments(
            scriptPath: script.path, pid: try pid ?? exitedPid(),
            stagedBundle: f.staged.path, installedBundle: f.installed.path,
            expectedTeamID: team ?? self.team, relaunch: relaunch, version: version,
            updatesDirectory: f.updates.path, swapTool: swapToolArgument ?? f.swapTool.path,
            bundleIdentifier: bundleIdentifier ?? self.bundleIdentifier)
        // A `$(touch PWNED)` that ran would land here, inside the test root.
        p.currentDirectoryURL = f.root
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    /// Polls (bounded, `seconds`) until a process whose command line ends with
    /// `suffix` is listed. The self-tests start their 1 s allowance only once
    /// the stuck step EXISTS, so a loaded machine slow to spawn it cannot
    /// make the failure message miss it.
    private func waitUntilListed(_ suffix: String, seconds: TimeInterval = 60) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if Self.processTable().contains(where: { $0.line.hasSuffix(suffix) }) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    /// Waits for a launched `p` at most `allowance`. Past it the process tree
    /// is captured first, so the failure names the stuck step, then the whole
    /// tree is SIGKILLed: a bash that ignores or traps SIGTERM keeps waiting
    /// on its foreground child, so a `terminate()` followed by an unbounded
    /// wait hangs as long as the child does. Every wait here is bounded.
    private func runBounded(_ p: Process, allowance: TimeInterval,
                            wait: (Process, TimeInterval) -> Bool = waitBounded) -> Int32 {
        if !wait(p, allowance) {
            let tree = Self.processTree(under: p.processIdentifier)
            Self.killTree(under: p.processIdentifier)
            let exited = wait(p, 5)
            XCTFail("the helper did not finish within \(Int(allowance)) s "
                    + "(was the exited pid reused?)\(exited ? "" : "; it survived SIGKILL for 5 s")"
                    + "\nprocess tree at the timeout:\n\(tree)")
            return exited ? p.terminationStatus : -1
        }
        return p.terminationStatus
    }

    /// How long one helper run may take before the harness stops it.
    private static let helperAllowance: TimeInterval = 10

    /// Poll until the process exits or the monotonic deadline passes.
    private static func waitBounded(_ p: Process, seconds: TimeInterval) -> Bool {
        pollForExit(seconds: seconds, isRunning: { p.isRunning },
                    now: { .now }, sleep: { Thread.sleep(forTimeInterval: $0) })
    }

    private static func pollForExit(seconds: TimeInterval, isRunning: () -> Bool,
                                    now: () -> ContinuousClock.Instant,
                                    sleep: (TimeInterval) -> Void) -> Bool {
        let deadline = now().advanced(by: .seconds(seconds))
        while isRunning() && now() < deadline { sleep(0.05) }
        return !isRunning()
    }

    /// Every process as `(pid, ppid, line)` from one bounded `ps` run. The
    /// output goes to a file, not a pipe, so a full pipe can never stall it.
    private static func processTable() -> [(pid: Int32, ppid: Int32, line: String)] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-A", "-o", "pid=,ppid=,stat=,etime=,command="]
        let out = TestTemp.root.appendingPathComponent("ps-\(UUID().uuidString).txt")
        guard FileManager.default.createFile(atPath: out.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: out) else { return [] }
        defer { try? handle.close() }
        ps.standardOutput = handle
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return [] }
        guard waitBounded(ps, seconds: 5) else {
            kill(ps.processIdentifier, SIGKILL)
            return []
        }
        guard let text = try? String(contentsOf: out, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { row in
            let fields = row.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count >= 2, let pid = Int32(fields[0]), let ppid = Int32(fields[1]) else { return nil }
            return (pid, ppid, String(row))
        }
    }

    /// `root` and its descendants, parents before children.
    private static func descendants(of root: Int32,
                                    in table: [(pid: Int32, ppid: Int32, line: String)]) -> [Int32] {
        var result = [root]
        var index = 0
        while index < result.count {
            let parent = result[index]
            result += table.filter { $0.ppid == parent && $0.pid != parent && !result.contains($0.pid) }
                .map(\.pid)
            index += 1
        }
        return result
    }

    /// `PID PPID STAT ELAPSED COMMAND` for `root` and every descendant.
    private static func processTree(under root: Int32) -> String {
        let table = processTable()
        let lines = descendants(of: root, in: table).compactMap { pid in table.first { $0.pid == pid }?.line }
        return lines.isEmpty
            ? "(ps gave nothing)"
            : "  PID  PPID STAT ELAPSED COMMAND\n" + lines.joined(separator: "\n")
    }

    /// SIGKILL the descendants, deepest first, then `root` itself.
    private static func killTree(under root: Int32) {
        for pid in descendants(of: root, in: processTable()).reversed() { kill(pid, SIGKILL) }
        kill(root, SIGKILL)
    }

    private func marker(_ bundle: URL) -> String? {
        try? String(contentsOf: bundle.appendingPathComponent("Contents/marker"), encoding: .utf8)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func test_anAcceptedCopyIsSwappedIn_andNothingIsRecorded() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        XCTAssertEqual(try runHelper(f), 0)
        XCTAssertEqual(marker(f.installed), "new")
        XCTAssertNil(f.opened, "relaunch 0 opens nothing")
        XCTAssertFalse(exists(f.inflight), "the old bundle left at .inflight is removed")
        XCTAssertFalse(exists(f.status), "success writes no status")
        XCTAssertEqual(marker(f.staged), "new", "the staged copy is copied, never moved")
        // codesign was asked about the .inflight copy: this app, from our team.
        let logged = try String(contentsOf: f.codesignLog, encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(logged, ["--verify", "--deep", "--strict",
                                "--test-requirement==identifier \"\(bundleIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"",
                                f.inflight.path])
    }

    /// **Two helpers waiting on one app install once** (0.46.0 → 0.47.0, the
    /// update that left 0.46.0 in place and said nothing): Restart & Update
    /// launched one helper, the quit launched a second, and both swapped —
    /// the second put the old app back, each removed `.inflight`, and neither
    /// recorded anything; or one deleted the other's half-made copy and a
    /// good download was recorded as refused. The second helper now finds the
    /// first's lock and leaves.
    func test_twoHelpersWaitingOnOneApp_installOnce_andRecordNothing() throws {
        for round in 1...6 {
            let f = try makeFixture(codesignExit: 0, spctlExit: 0)
            let app = Process()
            app.executableURL = URL(fileURLWithPath: "/bin/sleep")
            app.arguments = ["120"]
            try app.run()
            defer { if app.isRunning { kill(app.processIdentifier, SIGKILL) } }
            let first = try launchHelper(f, waitingOn: app.processIdentifier)
            let second = try launchHelper(f, waitingOn: app.processIdentifier)
            Thread.sleep(forTimeInterval: 0.5)
            kill(app.processIdentifier, SIGKILL)
            app.waitUntilExit()
            XCTAssertEqual(runBounded(first, allowance: Self.helperAllowance), 0, "round \(round)")
            XCTAssertEqual(runBounded(second, allowance: Self.helperAllowance), 0, "round \(round)")
            XCTAssertEqual(marker(f.installed), "new", "round \(round): the update is installed, not swapped back")
            XCTAssertFalse(exists(f.status), "round \(round): nothing is recorded")
            XCTAssertFalse(exists(f.inflight), "round \(round)")
            let left = try FileManager.default.contentsOfDirectory(atPath: f.updates.path)
            XCTAssertEqual(left, [], "round \(round): the lock is gone once the helper has finished")
            try FileManager.default.removeItem(at: f.root)
        }
    }

    func test_aCopyCodesignRefuses_isNeverSwappedIn_andTheRefusalIsRecorded() throws {
        let f = try makeFixture(codesignExit: 3, spctlExit: 0)
        let before = try Data(contentsOf: f.installed.appendingPathComponent("Contents/marker"))
        XCTAssertEqual(try runHelper(f, relaunch: true), 1)
        XCTAssertEqual(try Data(contentsOf: f.installed.appendingPathComponent("Contents/marker")), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.installed.path), ["Contents"])
        XCTAssertFalse(exists(f.inflight), "a refused copy is removed")
        XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "refused \(version)\n")
        // "Restart & Update" quit the app: the OLD app is reopened, by its path alone.
        XCTAssertEqual(f.opened, [f.installed.path])
    }

    func test_anAcceptedCopyWithRelaunch_opensTheInstalledPath() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        XCTAssertEqual(try runHelper(f, relaunch: true), 0)
        XCTAssertEqual(marker(f.installed), "new")
        XCTAssertEqual(f.opened, [f.installed.path])
    }

    func test_aCopySpctlRefuses_isNeverSwappedIn_andTheRefusalIsRecorded() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 1)
        XCTAssertEqual(try runHelper(f), 1)
        XCTAssertEqual(marker(f.installed), "old")
        XCTAssertNil(f.opened, "an ordinary quit is not reopened, refused or not")
        XCTAssertFalse(exists(f.inflight))
        XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "refused \(version)\n")
    }

    func test_aCopyThatFails_isRecordedWithItsStep_andOverwritesAnOlderLine() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        try write("refused 0.42.0\nstale second line\n", to: f.status)
        try FileManager.default.removeItem(at: f.staged)  // nothing to copy
        XCTAssertEqual(try runHelper(f, relaunch: true), 1)
        XCTAssertEqual(marker(f.installed), "old")
        XCTAssertEqual(f.opened, [f.installed.path], "the old app comes back")
        XCTAssertFalse(exists(f.inflight))
        XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "failed \(version) ditto\n")
        XCTAssertFalse(exists(f.updates.appendingPathComponent("install-status.tmp")))
    }

    /// The script re-validates the team Swift validated: one that would be
    /// live inside the requirement string stops it before anything is touched.
    func test_aMalformedTeam_stopsTheHelperBeforeAnyStep() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        for bad in ["ABCDE1234\"", "abcde12345", "ABCDE1234", "ABCDE\\(x)"] {
            XCTAssertEqual(try runHelper(f, team: bad), 2, bad)
            XCTAssertEqual(marker(f.installed), "old")
            XCTAssertFalse(exists(f.inflight))
            XCTAssertFalse(exists(f.status))
            XCTAssertFalse(exists(f.codesignLog), "codesign never ran")
            XCTAssertNil(f.opened)
        }
    }

    /// F13: a path carrying `"`, `$(…)` and a backtick is data. The swap
    /// happens, and nothing in the names runs.
    func test_hostileDirectoryNames_installAndExecuteNothing() throws {
        let f = try makeFixture(stagedParent: "Mau\"g$(touch PWNED)ham `touch PWNED`",
                                installedParent: "App \"$(touch PWNED)\" `touch PWNED` x",
                                codesignExit: 0, spctlExit: 0)
        XCTAssertEqual(try runHelper(f, relaunch: true), 0)
        XCTAssertEqual(marker(f.installed), "new")
        XCTAssertEqual(f.opened, [f.installed.path], "the hostile path reaches open as ONE argument")
        XCTAssertFalse(exists(f.inflight))
        XCTAssertFalse(exists(f.status))
        let all = FileManager.default.enumerator(atPath: TestTemp.root.path)?
            .compactMap { $0 as? String } ?? []
        XCTAssertFalse(all.contains { ($0 as NSString).lastPathComponent == "PWNED" }, "\(all)")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent("PWNED")))
    }

    // MARK: - The bundle identifier ($9)

    /// A codesign stub that answers as the real one would for the identifier
    /// clause: exit 3 (requirement not satisfied) unless the requirement names
    /// the identifier in the copy's own Info.plist.
    private func identifierCheckingCodesign(_ f: Fixture) throws {
        try write("""
            #!/bin/bash
            printf '%s\\n' "$@" > "\(f.codesignLog.path)"
            req=""; for a in "$@"; do case "$a" in --test-requirement=*) req="${a#--test-requirement=}";; esac; done
            target="${@: -1}"
            id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist" 2>/dev/null)"
            case "$req" in "=identifier \\"$id\\" and "*) [ -n "$id" ] && exit 0;; esac
            exit 3

            """, to: URL(fileURLWithPath: f.tools.codesign), executable: true)
    }

    private func setStagedIdentifier(_ id: String, in f: Fixture) throws {
        let plist = f.staged.appendingPathComponent("Contents/Info.plist")
        XCTAssertTrue((["CFBundleIdentifier": id, "CFBundleShortVersionString": version] as NSDictionary)
            .write(to: plist, atomically: true))
    }

    /// The same team signs another app: its copy fails the requirement's
    /// identifier clause, is never swapped in, and the refusal is recorded.
    func test_anotherAppFromTheSameTeam_isRefusedAtInstall() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        try identifierCheckingCodesign(f)
        try setStagedIdentifier("com.example.OtherApp", in: f)
        XCTAssertEqual(try runHelper(f, relaunch: true), 1)
        XCTAssertEqual(marker(f.installed), "old")
        XCTAssertFalse(exists(f.inflight))
        XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "refused \(version)\n")
        XCTAssertEqual(f.opened, [f.installed.path])
        let requirement = try String(contentsOf: f.codesignLog, encoding: .utf8)
        XCTAssertTrue(requirement.contains("=identifier \"\(bundleIdentifier)\" and anchor apple generic"), requirement)
    }

    /// Control for the stub: this app's own identifier passes it and installs.
    func test_thisAppsIdentifier_passesTheSameStub() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        try identifierCheckingCodesign(f)
        try setStagedIdentifier(bundleIdentifier, in: f)
        XCTAssertEqual(try runHelper(f), 0)
        XCTAssertEqual(marker(f.installed), "new")
        XCTAssertFalse(exists(f.status))
    }

    /// The identifier is re-validated like the team: one that could be live
    /// inside the requirement stops the helper with exit 2 before anything.
    func test_aMalformedBundleIdentifier_stopsTheHelperBeforeAnyStep() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        for bad in ["", "com.maugham.Maugham\"", "com.$(touch PWNED)", "com maugham", "com.x`id`", "com.é",
                    "com.maugham.Maugham\" or anchor apple"] {
            XCTAssertEqual(try runHelper(f, relaunch: true, bundleIdentifier: bad), 2, bad)
            XCTAssertEqual(marker(f.installed), "old", bad)
            XCTAssertFalse(exists(f.inflight), bad)
            XCTAssertFalse(exists(f.status), bad)
            XCTAssertFalse(exists(f.codesignLog), "codesign never ran: \(bad)")
            XCTAssertNil(f.opened, bad)
        }
        XCTAssertFalse(allNamesUnderTheTestRoot().contains("PWNED"))
    }

    // MARK: - The version, re-read at install time

    /// The staged copy waited in a user-writable folder: an older signed,
    /// notarized Maugham put there passes codesign, spctl and the identifier
    /// and team requirement — the version read off the copy refuses it, so
    /// there is no silent downgrade.
    func test_aCopyAtAnotherVersion_isRefusedAtInstall_andTheAppIsUntouched() throws {
        for other in ["0.42.0", "0.43.1", "0.43.0.1", ""] {
            let f = try makeFixture(codesignExit: 0, spctlExit: 0)
            var info: [String: Any] = ["CFBundleIdentifier": bundleIdentifier]
            if !other.isEmpty { info["CFBundleShortVersionString"] = other }
            XCTAssertTrue((info as NSDictionary).write(
                to: f.staged.appendingPathComponent("Contents/Info.plist"), atomically: true))
            let before = try Data(contentsOf: f.installed.appendingPathComponent("Contents/marker"))
            XCTAssertEqual(try runHelper(f, relaunch: true), 1, other)
            XCTAssertEqual(try Data(contentsOf: f.installed.appendingPathComponent("Contents/marker")), before, other)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.installed.path), ["Contents"], other)
            XCTAssertFalse(exists(f.inflight), other)
            XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "refused \(version)\n", other)
            XCTAssertEqual(f.opened, [f.installed.path], "the old app comes back: \(other)")
            try FileManager.default.removeItem(at: f.root)
        }
    }

    /// A copy with no Info.plist at all is refused the same way.
    func test_aCopyWithNoInfoPlist_isRefusedAtInstall() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        try FileManager.default.removeItem(at: f.staged.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(try runHelper(f), 1)
        XCTAssertEqual(marker(f.installed), "old")
        XCTAssertFalse(exists(f.inflight))
        XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "refused \(version)\n")
    }

    // MARK: - The swap tool ($8)

    /// Every file name anywhere under `TestTemp.root`.
    private func allNamesUnderTheTestRoot() -> [String] {
        FileManager.default.enumerator(atPath: TestTemp.root.path)?
            .compactMap { $0 as? String }
            .map { ($0 as NSString).lastPathComponent } ?? []
    }

    /// As in production: the tool runs from the INSTALLED bundle, so its path
    /// carries whatever the install folder is called — quotes, spaces and
    /// `$(…)` are data — and the swap moves the bundle the tool lives in.
    func test_theInstalledBundlesOwnTool_swapsItself_throughAHostilePath() throws {
        var f = try makeFixture(installedParent: "My \"Apps\" $(touch PWNED)", codesignExit: 0, spctlExit: 0)
        let tool = f.installed.appendingPathComponent(UpdateInstaller.swapToolRelativePath)
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: realSwapTool, to: tool)
        f.swapTool = tool
        XCTAssertTrue(tool.path.contains("My \"Apps\" $(touch PWNED)/Maugham.app/Contents/Helpers/"))

        XCTAssertEqual(try runHelper(f, relaunch: true), 0)
        XCTAssertEqual(marker(f.installed), "new", "the staged bundle is swapped in")
        XCTAssertEqual(f.opened, [f.installed.path])
        XCTAssertFalse(exists(f.inflight), "the old bundle, tool and all, is removed after the swap")
        XCTAssertFalse(exists(f.status))
        XCTAssertFalse(allNamesUnderTheTestRoot().contains("PWNED"))
    }

    /// A stand-in for a running app: `exec -a` makes its argv[0] the bundle
    /// path, as the real executable's is, so `pgrep -f` sees what it would see.
    private func startStandIn(at exe: URL) throws -> Process {
        try write("#!/bin/bash\nexec -a \"\(exe.path)\" /bin/sleep 60\n", to: exe, executable: true)
        let p = Process()
        p.executableURL = exe
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if Self.processTable().contains(where: { $0.line.hasSuffix(exe.path + " 60") }) { return p }
            Thread.sleep(forTimeInterval: 0.1)
        }
        kill(p.processIdentifier, SIGKILL)
        XCTFail("the stand-in never showed in the process table")
        return p
    }

    private func installInfoPlist(_ f: Fixture) {
        XCTAssertTrue((["CFBundleIdentifier": bundleIdentifier, "CFBundleExecutable": "Maugham"]
                       as NSDictionary).write(to: f.installed.appendingPathComponent("Contents/Info.plist"),
                                              atomically: true))
    }

    /// U5 (#152): a writer who relaunched Maugham during the quit has a live
    /// process running the installed bundle's executable. The helper must not
    /// swap that bundle out from under it: it records `busy` and leaves it be.
    func test_aProcessRunningTheInstalledExecutable_isNotSwappedAway_andRecordsBusy() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        installInfoPlist(f)
        let running = try startStandIn(at: f.installed.appendingPathComponent("Contents/MacOS/Maugham"))
        defer { kill(running.processIdentifier, SIGKILL) }
        XCTAssertEqual(try runHelper(f, relaunch: false), 1)
        XCTAssertEqual(marker(f.installed), "old", "the running app's bundle is untouched")
        XCTAssertFalse(exists(f.inflight), "nothing was even copied")
        XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "failed \(version) busy\n")
    }

    /// C1: maugham-mcp lives in the same MacOS folder and Claude Desktop keeps
    /// it running across the quit. It is not the app; the swap proceeds.
    func test_aRunningMCPBridgeInTheSameFolder_isNotTheApp_andTheSwapProceeds() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        installInfoPlist(f)
        let bridge = try startStandIn(at: f.installed.appendingPathComponent("Contents/MacOS/maugham-mcp"))
        defer { kill(bridge.processIdentifier, SIGKILL) }
        XCTAssertEqual(try runHelper(f), 0)
        XCTAssertEqual(marker(f.installed), "new")
        XCTAssertFalse(exists(f.status))
    }

    /// I1: the pattern is anchored. The same executable under a path that
    /// merely ends in the installed one is another Maugham, not this one.
    func test_theSameAppUnderALongerPath_isNotThisBundle_andTheSwapProceeds() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        installInfoPlist(f)
        let other = f.root.appendingPathComponent("elsewhere" + f.installed.path)
            .appendingPathComponent("Contents/MacOS/Maugham")
        let running = try startStandIn(at: other)
        defer { kill(running.processIdentifier, SIGKILL) }
        XCTAssertEqual(try runHelper(f), 0)
        XCTAssertEqual(marker(f.installed), "new")
    }

    /// The control: nothing running the executable swaps as usual.
    func test_theSameInstalledBundle_withNothingRunningItsExecutable_stillSwaps() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        installInfoPlist(f)
        XCTAssertEqual(try runHelper(f), 0)
        XCTAssertEqual(marker(f.installed), "new")
        XCTAssertFalse(exists(f.status))
    }

    /// A swap tool that fails moved nothing: `failed <v> swap`, the installed
    /// app untouched and reopened, and `.inflight` — the verified new app — kept.
    func test_aSwapToolThatFails_recordsFailedSwap_andKeepsInflight() throws {
        var f = try makeFixture(codesignExit: 0, spctlExit: 0)
        let failing = f.root.appendingPathComponent("tools/failing-swap")
        try write("#!/bin/bash\necho 'maugham-swap: Operation not permitted' >&2\nexit 1\n",
                  to: failing, executable: true)
        f.swapTool = failing
        XCTAssertEqual(try runHelper(f, relaunch: true), 1)
        XCTAssertEqual(marker(f.installed), "old", "the installed app is untouched")
        XCTAssertEqual(marker(f.inflight), "new", "a failed swap keeps .inflight")
        XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "failed \(version) swap\n")
        XCTAssertEqual(f.opened, [f.installed.path], "the old app comes back")
    }

    /// Atomic or Finder: a volume that cannot swap (the tool's exit 3) is its
    /// own step, nothing in between is tried, the installed app is untouched,
    /// and the copy — only a copy of the staged bundle — is removed.
    func test_aVolumeThatCannotSwap_recordsItsOwnStep_andTriesNothingElse() throws {
        var f = try makeFixture(codesignExit: 0, spctlExit: 0)
        let unsupported = f.root.appendingPathComponent("tools/unsupported-swap")
        try write("#!/bin/bash\nexit \(UpdateInstaller.swapUnsupportedExitCode)\n", to: unsupported, executable: true)
        f.swapTool = unsupported
        XCTAssertEqual(try runHelper(f, relaunch: true), 1)
        XCTAssertEqual(marker(f.installed), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.installed.path), ["Contents"])
        XCTAssertFalse(exists(f.inflight))
        XCTAssertFalse(exists(URL(fileURLWithPath: f.installed.path + ".bak")), "no backup-rename fallback")
        XCTAssertEqual(try String(contentsOf: f.status, encoding: .utf8), "failed \(version) swap-unsupported\n")
        XCTAssertEqual(InstallStatus.parse("failed \(version) swap-unsupported"),
                       .failed(version: version, step: "swap-unsupported"))
        XCTAssertEqual(f.opened, [f.installed.path])
    }

    /// A swap tool argument that is not an absolute path to an executable
    /// regular file stops the helper with exit 2 before anything is touched.
    func test_aBadSwapToolArgument_stopsTheHelperBeforeAnythingIsTouched() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        let notExecutable = f.root.appendingPathComponent("tools/plain-file")
        try write("#!/bin/bash\nexit 0\n", to: notExecutable)  // 0644
        let directory = f.root.appendingPathComponent("tools", isDirectory: true)
        let missing = f.root.appendingPathComponent("tools/no-such-tool")
        let relative = "tools/codesign"  // executable from the helper's cwd, but not absolute
        let before = try Data(contentsOf: f.installed.appendingPathComponent("Contents/marker"))
        for argument in [notExecutable.path, directory.path, missing.path, relative, ""] {
            XCTAssertEqual(try runHelper(f, relaunch: true, swapToolArgument: argument), 2, argument)
            XCTAssertEqual(try Data(contentsOf: f.installed.appendingPathComponent("Contents/marker")),
                           before, argument)
            XCTAssertFalse(exists(f.inflight), argument)
            XCTAssertFalse(exists(f.status), argument)
            XCTAssertFalse(exists(f.codesignLog), "codesign never ran: \(argument)")
            XCTAssertNil(f.opened, "nothing reopened: \(argument)")
        }
    }

    // MARK: - The harness itself

    /// Even a process that survives the kill must stop being polled.
    /// Advance a clock by each requested sleep, with a finite process
    /// lifetime so a broken deadline fails this test without hanging it.
    func test_pollingStopsAtEachDeadlineWhileTheProcessIsStillRunning() {
        for seconds in [1.0, 5.0] {
            let start = ContinuousClock.now
            var time = start
            var polls = 0
            let exited = Self.pollForExit(seconds: seconds, isRunning: {
                polls += 1
                return polls < 200
            }, now: { time }, sleep: { time = time.advanced(by: .seconds($0)) })
            XCTAssertFalse(exited)
            XCTAssertEqual(start.duration(to: time), .seconds(seconds))
        }
    }

    /// Check both actual waits independently. The time spent taking two
    /// process snapshots or descheduled by a busy runner belongs to neither.
    /// A missing timeout, an unbounded replacement or a surviving process
    /// must all fail, even if the expected diagnostic was emitted.
    private func expectTimeout(_ p: Process, options: XCTExpectedFailure.Options,
                               file: StaticString = #filePath, line: UInt = #line) {
        var waits: [TimeInterval] = []
        XCTExpectFailure("the stuck process must be reported", options: options) {
            _ = runBounded(p, allowance: 1) { process, seconds in
                waits.append(seconds)
                return Self.waitBounded(process, seconds: seconds)
            }
        }
        XCTAssertEqual(waits, [1, 5], "allowance and bounded wait after kill", file: file, line: line)
        XCTAssertFalse(p.isRunning, "the helper itself was killed", file: file, line: line)
    }

    /// A helper that ignores SIGTERM while it waits on a child that never
    /// finishes is stopped within seconds of the allowance: SIGTERM alone
    /// would leave it (and the gate) waiting on the child.
    func test_aHelperThatIgnoresSIGTERM_isKilledWithinTheAllowance() throws {
        let marker = "\(Int.random(in: 100_000...999_999))"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        // The trailing `:` keeps bash the parent, waiting on the sleep.
        p.arguments = ["-c", "trap '' TERM; /bin/sleep 7\(marker); :"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        guard waitUntilListed("/bin/sleep 7\(marker)") else {
            Self.killTree(under: p.processIdentifier)
            return XCTFail("the stuck child never started")
        }

        var messages: [String] = []
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { issue in
            messages.append(issue.compactDescription)
            return issue.compactDescription.contains("did not finish within 1 s")
        }
        expectTimeout(p, options: options)
        XCTAssertEqual(messages.count, 1, "\(messages)")
        // A tree LINE that is the stuck process itself, not an argv quoting it.
        XCTAssertTrue(Self.namesProcess("/bin/sleep 7\(marker)", in: messages.first), messages.first ?? "")
        XCTAssertFalse(processStillListed("/bin/sleep 7\(marker)"), "its child was killed too")
    }

    /// Whether a failure message's process tree has a line for a process
    /// whose command line ends with `suffix`.
    private static func namesProcess(_ suffix: String, in message: String?) -> Bool {
        (message ?? "").split(separator: "\n").contains { $0.hasSuffix(suffix) }
    }

    /// Whether a process whose command line ends with `suffix` is still
    /// listed (or `ps` gives nothing), polling for up to 10 s while a
    /// SIGKILLed one is reaped (a loaded machine reaps slowly).
    private func processStillListed(_ suffix: String) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let table = Self.processTable()
            // An empty table is ps failing, not proof of absence.
            if !table.isEmpty, !table.contains(where: { $0.line.hasSuffix(suffix) }) { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    /// A step that never finishes, and ignores SIGTERM, fails the test within
    /// seconds of the allowance instead of hanging the suite; the failure
    /// carries the captured process tree, naming the stuck step; and the
    /// stuck step is killed, not left running.
    func test_aStuckStepThatIgnoresSIGTERM_failsWithinTheAllowance_andNamesTheStep() throws {
        let f = try makeFixture(codesignExit: 0, spctlExit: 0)
        // Unique, so the process-table search below finds only this run's.
        let marker = "\(Int.random(in: 100_000...999_999))"
        try write("#!/bin/bash\ntrap '' TERM\nexec /bin/sleep 6\(marker)\n",
                  to: URL(fileURLWithPath: f.tools.codesign), executable: true)

        var messages: [String] = []
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { issue in
            messages.append(issue.compactDescription)
            return issue.compactDescription.contains("did not finish within 1 s")
        }
        let p = try launchHelper(f)
        guard waitUntilListed("/bin/sleep 6\(marker)") else {
            Self.killTree(under: p.processIdentifier)
            return XCTFail("the helper never reached the stuck codesign stub")
        }
        expectTimeout(p, options: options)
        XCTAssertEqual(messages.count, 1, "\(messages)")
        // A tree LINE that is the stuck process itself, not an argv quoting it.
        XCTAssertTrue(Self.namesProcess("/bin/sleep 6\(marker)", in: messages.first), messages.first ?? "")
        XCTAssertFalse(processStillListed("/bin/sleep 6\(marker)"), "the stuck step survived the harness")
    }
}
