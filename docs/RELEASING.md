# Releasing Maugham

Stable releases are tag-triggered via GitHub Actions. The recipe:

1. Write release notes: `docs/release-notes/v0.X.Y.md` (template at `docs/release-notes/_template.md`).
2. Commit them on `main`.
3. `./scripts/cut-release.sh 0.X.Y` — verifies notes exist, tree is clean,
   **verifies every GitHub Action pin resolves to the tag in its `# vX` comment**
   (needs network + `gh` auth), **checks that this exact commit has a successful `CI` run**,
   runs tests, then creates the `v0.X.Y` tag and prints the push command. So push `main`
   first and let CI finish green on the commit you will tag. Pass `--skip-tests` only if
   you know why; pass `--skip-pin-check` / `--skip-ci-check` only for a genuinely offline cut.
4. `git push origin v0.X.Y` — the ONE tag, by name, never `git push --tags`: GitHub creates no
   push event when more than three tags land in one push, so a stale local tag riding along
   means `release.yml` silently never starts (v0.36.0, 2026-09-06 — fixed by deleting and
   re-pushing the tag alone). Workflow at `.github/workflows/release.yml` requires a green
   CI run for the tagged commit, builds Release config, signs, notarizes, packages the `.dmg`,
   and creates the GitHub Release with the notes file as body
   **plus one machine line naming the build's minimum macOS** (see below).
5. ~10 minutes later, the stable app's next check picks it up. Menu title goes to
   "Install Update…"; clicking reveals the `.dmg` in Finder.

**One-off, before the signed-op-log P3 release only.** Run
`scripts/census-load-bursts.sh <project folder>…` **from this Mac** (the one
with the checkout and the toolchain) **against each Mac's folders** — every
Mac that has opened a book, its folders reached from here over a file-sharing
mount or as a copy; the other Macs need no checkout — and report hits to Denver (handoff ruling 3,
`docs/superpowers/notes/2026-09-17-signed-op-log-p3-handoff.md`). It is
read-only: it decodes tails and `.mzseg` segments and prints every load-emitted
`typingBurst` that a released build v0.37–v0.40 may have signed under a
non-author actor key — lines that stay refused, and are recovered per line by
hand rather than by changing a rule. **It does not walk hidden directories**, so
a project folder inside one has to be named directly. This developer's Mac:
29 projects, 203 files, 5 segments, zero hits.

**The release workflow runs no tests; CI on `main` is the test gate** (since 2026-11-12). It
used to re-run the whole Mac suite — 23 of a release's 33 minutes — in Debug, on a second build,
never on the signed app it ships: the same tests, for the same commit, on the same image CI had
already run. Its "Require a green CI run for this commit" step asks the GitHub API for a
**successful** `CI` run on the tagged commit and stops a stable release without one. A cancelled
run does not count (a newer push to `main` cancels the older run — don't merge anything while the
run you are waiting for is in flight), and a `[skip ci]` commit has none, so tag a commit CI ran.
A dry-run tag (patch ≥ 90) only warns. If the gate stops a release: let CI go green on that
commit, then delete the remote tag and push it again by name.

**Version is tag-derived.** `project.yml`'s `CFBundleShortVersionString` stays at the placeholder
`"0.0.0-dev"` for local builds; CI rewrites it from the tag at build time. Don't bump it in
`project.yml` — bump it via the tag. `CFBundleVersion` (the build number) is
`git rev-list --count HEAD` — deterministic, tied to git history, and strictly monotonic across
releases (same mechanism as the phone pipeline; replaced `github.run_number`). This needs the full
history, so the release checkout uses `fetch-depth: 0`. The Mac and phone targets share
byte-identical placeholders in `project.yml`, so the release workflow's rewrite is **scoped to the
`Maugham:` target block** — it must not touch the `MaughamPhone:` placeholders.

**The release body carries the build's minimum macOS, and the updater reads it.** The workflow's
"Compose the release body" step reads `LSMinimumSystemVersion` out of the **built app's own**
`Info.plist` and appends `<!-- maugham-minimum-macos: <n> -->` to the notes. It is invisible on
the GitHub release page, costs the updater no second request (the release body already arrives
with the release list), and `MinimumSystemVersion.strippingMarker` keeps it out of the update
sheet. `UpdateChecker` treats a release whose minimum is above this Mac's macOS as **no update** —
nothing is downloaded, and the sheet says in one sentence what the newer Maugham needs. This
exists because the deployment target moved to macOS 27 at 0.40.0: without it a Mac still on 26
would install a binary that cannot launch. A release carrying no such line (everything before
0.40.0) is offered exactly as before — a missing fact is never a refusal. If the built app ever
lacks `LSMinimumSystemVersion`, the step fails the release rather than publishing a body that
lies by omission.

**Workflow fails before publish if `docs/release-notes/v0.X.Y.md` is missing.** Tag pattern
`v[0-9]+.[0-9]+.[0-9]+` triggers the release workflow; milestone tags (`milestone-*`) don't.

**Dev builds don't auto-update.** `BuildVariant.dev` (set by `-DMAUGHAM_DEV_BUILD` in Debug config)
disables the updater. Stable lives at bundle id `com.maugham.Maugham` in `/Applications`; dev at
`com.maugham.Maugham.dev` from Xcode. They have separate MCP socket paths and separate Claude
Desktop config entries (`maugham` vs `maugham-dev`) — see `Maugham/BuildVariant.swift`.

**Builds are signed + notarized.** Release config uses a Developer ID Application
cert + hardened runtime; CI notarizes and staples, so downloaded `.dmg`/`.zip`
launch Gatekeeper-clean (no right-click → Open). Dev builds stay ad-hoc
(`com.maugham.Maugham.dev`, updater disabled). One-time secret setup:
`docs/release-notes/SETUP-mac-signing.md`. Mac secrets: `DEVELOPER_ID_CERT`,
`DEVELOPER_ID_CERT_PASSWORD` and `MAC_PROVISIONING_PROFILE`; notarytool reuses the
phone's ASC API key. The Mac entitlements file is `Maugham/Maugham.entitlements`,
Release-only, and it carries ONE entitlement: `keychain-access-groups` =
`FF3XH4ZJ45.com.maugham.person`, the person key's iCloud Keychain group, spelled
literally (no WhisperKit keys — the notarization dry runs never needed any).

**The Release app needs its Developer ID provisioning profile, and the workflow
fails without it.** The keychain group is a restricted entitlement: a signed
Release build stops with *"Maugham" requires a provisioning profile* unless one
granting it is installed, and an app signed with the group but no embedded
profile still passes `codesign --verify` — then ships reading the keychain as
unavailable. So `release.yml` checks it explicitly: *Install the Mac provisioning
profile* decodes `MAC_PROVISIONING_PROFILE` (a missing or empty secret fails the
job naming the secret), checks it with `scripts/verify-mac-signing.sh profile`
(this team, `com.maugham.Maugham`, a Developer ID profile rather than a
development one, unexpired, grants the group), installs it and hands its name to
the build through `MAUGHAM_MAC_PROFILE_SPECIFIER` (which `project.yml` routes to
the Maugham target alone); *Embed the provisioning profile* copies it into
`Contents/embedded.provisionprofile` if Xcode did not, before the outer re-sign;
the re-sign keeps the entitlements Xcode signed with (the file plus the
application identifier the profile needs to match) minus the
`com.apple.security.get-task-allow` Xcode's `build` action injects, which
notarization would reject (`verify-mac-signing.sh resign-entitlements`); and *Verify the app carries
its provisioning profile* runs `verify-mac-signing.sh app` after signing and
again after stapling, which also holds the nested executables named in
`MAC_NESTED_EXECUTABLES` (`maugham-mcp` and the updater's `maugham-swap`) to the
team, the hardened runtime and no `get-task-allow`; *Re-sign nested executables*
re-signs both, inside-out, before the app, and fails if `maugham-swap` is missing. `scripts/tests/verify-mac-signing.test.sh` pins every arm
(it needs the person-key probe's Developer ID profile installed, and skips
without it; CI does not run it). **`cut-release.sh` gains no such check** — it
builds unsigned (`CODE_SIGNING_ALLOWED=NO`) on your Mac, where no profile is
involved; the profile is checked only where the app is signed, in CI. Profile
setup and renewal: `docs/release-notes/SETUP-mac-signing.md` §4.

**Auto-update is in-place — for the `.zip` path only.** The updater downloads the
notarized `.zip`, verifies it in-app (codesign + our Team ID via
`UpdateInstaller.runningAppTeamID` + notarization, and that its `CFBundleIdentifier` is
the running app's and its `CFBundleShortVersionString` is the tag's version without the
`v` — which "Sync version into project.yml" guarantees), and swaps the running app via a
detached helper — "Restart & Update" relaunches; dismissing applies the staged
update on next ordinary quit (`UpdateChecker.pendingQuitInstall`). The swap itself is
one `renamex_np(RENAME_SWAP)` call made by `maugham-swap`, a tiny tool target embedded
at `Maugham.app/Contents/Helpers/` in every configuration (no python3, no Command Line
Tools needed). The helper checks
the update again at install time, after the app has quit: it re-runs `codesign`
(against a requirement naming the running app's bundle identifier and our Team ID) and `spctl` on the copy it is about to swap in, and a copy that
fails is not installed (the reason is left in `Updates/install-status`, which the next
launch reads, removes and states once in the update banner; a refused version's
download is deleted so the next check fetches it afresh). A build with
no Team ID of its own (ad-hoc, unsigned) never swaps in place. If
`/Applications` (the running app's location) is unwritable, its volume cannot swap
atomically, or the running app's swap tool is missing, it falls back to
revealing the `.dmg` in Finder instead — that fallback path is **not** in-app
verified; the `.dmg` is Gatekeeper-verified on launch, the same as any downloaded
app, not by `UpdateInstaller`. The verify/stage Process work runs off the main
actor. The updater requests an archive only from this repo's own release URL
(`https://github.com/dtrouton/Maugham/releases/download/<tag>/<asset>`, so asset names
and tags must stay as `release.yml` publishes them) and refuses a non-https redirect; a
zip that fails to unpack or verify is deleted, so the next check downloads it afresh.
See `Maugham/Updates/AREA.md` (which supersedes
`docs/superpowers/specs/2026-06-01-mac-auto-update-design.md`).

**Release configuration — After any change to `ProjectWindow.body` (or any large SwiftUI `body`),
run a local Release build before tagging:**

```
xcodebuild -project Maugham.xcodeproj -scheme Maugham -configuration Release build CODE_SIGNING_ALLOWED=NO
```

The Release config's stricter type-check budget can reject a `body` that the Debug config accepts —
this is how a green local test run shipped a broken Release build to CI on the v0.8.0 tag.

## Pinned toolchain + action-pin preflight

**The toolchain is pinned, not floating.** All three workflows (`ci.yml`,
`release.yml`, `phone-release.yml`) now pin the same toolchain so CI and the two
release pipelines build identically and can't drift between releases:

- **Xcode `27.3`** via `maxim-lobanov/setup-xcode` (was `latest-stable` in the
  release workflows). 27.3 (27C47) is the developer machine's Xcode, and
  every job in all three workflows (the Mac, core, claims and concurrency jobs,
  the phone tests, both releases) runs on the **`xcode-27`** runner, which has
  that exact build installed (its default is older, so the pin is load-bearing)
  — so what CI gates and what release ships are built with the toolchain the
  code was written against.
  This is the same rule that moved the pin to `macos-26` / `26.6` on 2026-08-04
  and off a `macos-15` / `26.3` ceiling before that (commit `a20e0da`, both now
  superseded): a runner behind the only machine anyone develops on makes
  mounted-view tests fail on CI and nowhere else — or, as in 2026-09-15's
  four-day gap, locally and nowhere else. `xcode-27` is a **public-preview**
  image and there is no `macos-27` label; `macos-latest` is still 26, so the
  label cannot be softened to it. If GitHub updates the image and 27.3
  disappears, the setup step fails loudly for both apps at once; bump all
  files together.
  **There is no phone exception** (#165). The phone used to sit on `macos-15` /
  `26.3` because it builds only the iOS app, but App Store Connect requires the
  iOS 27 SDK (Xcode 27+) for uploads from April 2027, and two pins drift. The
  phone's simulator, `iPhone 17`, is on the image. **A check keeps it one pin:**
  `scripts/check-toolchain-pin.sh` reads every `runs-on:` and `xcode-version:`
  in the workflows and fails, naming file and line, if more than one macOS
  label or Xcode version appears (`ubuntu-*` exempt). The `action-pins` job in
  `ci.yml` runs it, after its own test `scripts/tests/check-toolchain-pin.test.sh`.
  To bump the toolchain, change every `xcode-version` (and the label, if it
  moves) in one commit.
- **xcodegen pinned to a specific released binary** (xcodegen 2.45.4) instead of
  the floating `brew install xcodegen`. Each workflow downloads the official
  `xcodegen.zip` release asset, verifies its `sha256`
  (`090ec29491aad50aec10631bf6e62253fed733c50f3aab0f5ffc86bc170bdbef`), and
  installs the `bin/` + `share/` layout (the binary resolves its `SettingPresets`
  from `../share`). The asset is a **universal (x86_64 + arm64)** binary, so it
  runs on any macos-runner architecture. **To bump xcodegen:** change
  `XCODEGEN_VERSION` and `XCODEGEN_SHA256` (the sha256 of `xcodegen.zip` from that
  GitHub release) in all three workflows.
  - **Why not Homebrew?** `brew install xcodegen` floats to the tap's current
    version, and there is no supported way to pin it: `brew install --formula
    <raw-formula-url>` was **removed years ago** — modern Homebrew treats the URL
    as a formula *name* and errors ("No available formula"). A direct
    checksum-verified download is the least-moving-parts way to freeze the version.

**Action pins are verified on every CI run and again at cut time.** Every `uses: owner/repo@<sha> # vX`
across `.github/workflows/*.yml` is SHA-pinned (supply-chain hygiene), but a SHA
is opaque — nothing structurally guarantees it's the commit its `# vX` comment
claims. `cut-release.sh` (and `cut-phone-release.sh`) now dereference each tag via
the GitHub API and abort the cut on any mismatch or any unpinned action. This is
the fabricated-SHA guard (PR #1 history). Logic lives in
`scripts/lib/verify-action-pins.sh`; unit-tested offline with a stubbed `gh` in
`scripts/tests/verify-action-pins.test.sh` (`bash scripts/tests/verify-action-pins.test.sh`).
CI's `action-pins` job (`.github/workflows/ci.yml`) runs the same unit test and
`scan_and_verify_pins` on every push and PR, alongside the other jobs (#67 F15), so a
bad pin turns a PR red before release. It gates a merge only if branch protection marks
it required, and a PR that edits `ci.yml` can remove it, so review the workflow diff.
Use `--skip-pin-check` only for an offline cut where you already trust the pins.

> **The dry run IS the integration test for all of the above.** The pinned Xcode
> version, the pinned xcodegen formula, the `git rev-list` build number + its
> `fetch-depth: 0` requirement, and the target-scoped `sed` only fully exercise
> on a real GitHub runner — they cannot be validated on the developer machine
> (whose Xcode/xcodegen differ from the runner's). Before the next real Mac
> release, cut a throwaway **dry-run tag in the reserved patch ≥ 90 band** (e.g.
> `v0.X.90`, published as a prerelease so installed users never see it) and
> confirm the run is green end-to-end. Only then cut the real tag. A step that
> passes locally here can still fail on the runner.

## Phone releases

Phone releases use `scripts/cut-phone-release.sh` (mirrors the Mac cut script, `phone-v*` tags).
Pipeline: `.github/workflows/phone-release.yml` (`xcode-27` / Xcode 27.3, the same pin as the Mac, version-from-tag,
build-number = `git rev-list --count HEAD`, archive → `-exportArchive` with `destination=upload`
+ ASC API key — **altool-free on purpose**: it's deprecated and silently broken on Xcode 26).

**The dry run IS the integration test.** Cert/profile/API-key/upload + Apple's bundle validation
can ONLY be checked by pushing a real signed build to App Store Connect. Cut throwaway
`phone-v0.0.x` tags to prove a fix on device, then cut the real tag; delete throwaways after.

**The phone's release bundle id is `com.Maugham.MaughamPhone` — capital "M", deliberately.**
The Apple App ID was registered with a capital M, and Apple namespaces App IDs
case-insensitively, so the lowercase form can't be re-registered without deleting the existing
App ID + App Store Connect record (an ASC record's bundle id is immutable). Codesign matches the
bundle id case-sensitively, so `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml`
(Debug `com.Maugham.MaughamPhone.dev` / Release `com.Maugham.MaughamPhone`) and the
`provisioningProfiles` key in the workflow's generated `ExportOptions.plist` MUST stay capital-M
and in sync, or the export/sign step fails. If you ever regenerate the App ID you can switch to
lowercase — but then change both project.yml ids + the ExportOptions key together.

One-time Apple setup (6 GitHub secrets, ASC record): `docs/release-notes/phone/SETUP.md`.
The Release phone build carries one entitlement, `keychain-access-groups` for the person key
(`MaughamPhone/MaughamPhone.entitlements`, `$(AppIdentifierPrefix)com.maugham.person`), which the
App Store profile must grant — the existing *Maugham Phone App Store* profile grants
`FF3XH4ZJ45.*`; SETUP.md §1 shows how to check. A TestFlight dry run is the only proof.
M+¶ app icon: editable SVG sources + `render.sh` in `scripts/phone-icon/`.

**Four release-phase bugs (TestFlight dry runs found these; unit tests / debug builds can't):**

1. Bundle-id casing — see capital-M note above.
2. `TARGETED_DEVICE_FAMILY` must be `"1"` (iPhone-only) or ASC rejects portrait-only as needing all 4 iPad orientations.
3. `ProjectsRoot.pick` must `startAccessing` BEFORE `makeBookmark` (else the iOS sandbox reports the iCloud folder "doesn't exist" — a debug build worked by luck).
4. Screenplay rendering — the Fountain reader must strip `<!-- ¶id -->`/`<!--t-->` anchors via the shared `MarkdownDisplayFilter` like the markdown path (a target-local skip leaked anchors as body text AND broke title-page detection), and `.titlePage` lines must be `hidden` in `FountainStyler` since `FountainSemanticRenderer.titlePageBlock` already renders `script.titlePage` (else the title page double-renders).

Reference: `docs/superpowers/notes/2026-05-30-phase-g-handoff.md`, `docs/superpowers/notes/2026-05-31-phone-testflight-status.md`, `memory/project_milestone_iphone_companion_phase_g.md`.
