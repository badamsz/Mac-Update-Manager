# Mac Update Manager — Architecture

Mac Update Manager finds the installed apps on a Mac, asks several sources for each app's newest version, decides which answer to trust, and installs updates safely. This document describes how the code is organised and how a check and an install flow through it. The [README](../README.md) covers usage.

## 1. Layout

```
MacUpdateManager/            SwiftUI app (macOS 14+)
Packages/UpdateKit/          Swift package: everything that isn't UI
  Sources/UpdateKit/
    Models/                  InstalledApp, VersionCandidate, CheckResult, Preferences
    Versioning/              AppVersion: parsing and comparing version strings
    Inventory/               InventoryScanner (apps on disk), CodeSignature
    Networking/              HTTPFetching, URLSessionFetcher, CachedFetcher, SimpleYAML
    Providers/               one file per update source (see §3)
    Resolution/              Resolver (picks the answer), UpdateChecker (runs a check)
    Install/                 planner, verification, install engine, history, permissions, self-update
    Background/              notification, quiet-hours and auto-install policy
    Uninstall/               LeftoverFinder, Uninstaller, PackageCleanup (installer package receipts)
    System/                  ProcessRunner, Trash and Shell, JSONCoding, Log, RelaunchHelper, PrivilegedRunner
    Library/                 what the app shows: WorkQueue, ResultList (sections, search, counts)
  Sources/mum/               the `mum` command-line tool
  Tests/UpdateKitTests/      XCTest, with real-world fixtures in Fixtures/
Config/                      xcconfig files, winget-go.ref (helper commit)
scripts/                     build-winget-go.sh, make-icon.sh, ci/package.sh
Design/AppIcon.svg           icon source (scripts/make-icon.sh renders the asset catalog)
project.yml                  XcodeGen project (the .xcodeproj is generated, not committed)
```

**UpdateKit is Foundation-only** and builds on Linux, so all matching and resolution logic is tested without a Mac. Code that needs AppKit, Security or CryptoKit is wrapped in `#if os(macOS)` / `#if canImport(...)`: the install engine, code-signature checks, Ed25519/SHA verification and the App Management probe.

The app and `mum` are thin front ends over the same UpdateKit types and read the same preferences and history files.

## 2. A check, end to end

```
InventoryScanner ──► [InstalledApp] ──► UpdateChecker ──► providers (concurrently, per app)
                                              │                 │
                                              │       [VersionCandidate] per app
                                              │                 ▼
                                              │            Resolver ──► AppCheckResult
                                              ▼
                                       fallback providers (winget) for apps
                                       nothing else recognised
                                              ▼
                                         CheckRun (results + source issues)
```

1. **Inventory.** `InventoryScanner` walks `/Applications` and `~/Applications` (not into app bundles), reads each `Info.plist` (name, bundle ID, versions, `SUFeedURL`, `SUPublicEDKey`, minimum macOS), App Store receipts, Electron `app-update.yml`, and the Team ID from the code signature. It also lists Homebrew's Caskroom so it knows which casks are installed and which apps they own. Invisible characters and shim prefixes in names are cleaned up.
2. **Providers.** `UpdateChecker.standard(preferences:)` builds the provider list. Each provider gets the whole inventory and returns candidates keyed by app. Network responses go through `CachedFetcher` (ETag/Last-Modified, on-disk cache in `~/Library/Caches/com.badamsz.MacUpdateManager`).
3. **Fallback.** Apps whose candidates are all weaker than a name match, or only stale, are offered to the fallback providers (the bundled winget-go helper).
4. **Resolution.** `Resolver` turns each app's candidates into one `AppCheckResult`: status, best candidate, confidence and a one-line explanation (§4).

Problems reaching a source are collected as `SourceIssue`s instead of failing the check.

## 3. Update sources

| Provider | Data | Recognises an app by | Notes |
|---|---|---|---|
| `SparkleProvider` | the app's own appcast (`SUFeedURL`) | feed inside the app (*embedded*) | Sparkle-like User-Agent; channels (stable by default, opt-in beta); `minimumSystemVersion` filtering; compares builds as Sparkle does; carries the Ed25519 signature |
| `AppStoreProvider` | iTunes lookup API | App Store receipt (*embedded*) | two passes: Mac software, then universal apps whose devices include Mac; only source that decides App Store apps |
| `ElectronProvider` | `app-update.yml` → `latest-mac.yml` | feed inside the app (*embedded*) | carries SHA-512; retries with a browser User-Agent on 403 |
| `HomebrewCaskProvider` | `formulae.brew.sh/api/cask.json` (`CaskCatalogStore`, ETag) | bundle ID / Team ID from artifacts and zap paths (*verified*), Caskroom ownership, or name | carries SHA-256 and download URL; marks deprecated/disabled casks *stale* (a floor, not an answer) |
| `GitHubProvider` | `releases.atom`; newest release from the API (with a token) or the `releases/latest` redirect | repository named by a cask, an app's feed URL, winget, or the user | tag prefixes for repos with several products; works without a token |
| `WingetProvider` | bundled `winget-go lookup --details` | exact name (*hint*) | fallback only; Windows versions, never enough for "update available" alone; may name a GitHub repository |
| `HomebrewFormulae` | local `brew info --json=v2 --installed` | — | command-line tools, shown separately (§9) |

**GitHub token (optional).** `GitHubToken` reads `MUM_GITHUB_TOKEN` / `GITHUB_TOKEN` or the login Keychain (service `com.badamsz.MacUpdateManager.github`); it is sent only to `api.github.com`. With it, newest-release lookups use `GET /repos/{repo}/releases/latest` (5,000 requests/hour instead of 60), and `GitHubAssets.release` lists assets through `GET /repos/{repo}/releases/tags/{tag}`, whose `digest` (`sha256:…`) becomes the download's SHA-256. Without it, assets come from the public `expanded_assets` page with no digest. `GitHubToken.verify` checks a token against `/rate_limit` and `/user`.

`UpdateProvider` is the protocol all of them implement. `HTTPFetching` is injected everywhere so tests run offline against fixtures (`StubFetcher`).

## 4. Resolution rules

A `VersionCandidate` has a `source`, `version`/`build`, and a **match strength**: `hint < name < verified < embedded`. The resolver:

- Drops candidates the user rejected; treats confirmed ones as *verified* (`Preferences.confirmedMatches`/`rejectedMatches`, keyed by `source:identifier`).
- **Ignoring** (applied in `UpdateChecker.resolve`): an app can be ignored for good (`ignored`) or until a date (`ignoredUntil`), and single versions skipped for good or until a date (`skippedVersions: [VersionSkip]`, matched with version-spelling tolerance). Ignored apps and skipped versions get status `ignored` with the reason in the explanation. `Preferences.prune(using:)` runs after every check (app and `mum`) and drops snoozes and skips whose date has passed, and any skipped version once a newer release than it is available.
- Picks the strongest match; ties go by **trust rank** (vendor feed > App Store > GitHub > Homebrew > winget).
- App Store apps are decided by the App Store alone; others' answers are shown as notes ("Homebrew lists X outside the App Store").
- Compares with `AppVersion` (handles `v1.2`, `1.2.3,456`, `2.0b3`, `6.0.2 (6020)`, pre-releases), Sparkle builds, build-number schemes, and "short.build" forms.
- Treats stale casks as a floor; a hint on an older major version is a different product.
- **Replacement apps:** a cask that quits or installs other bundle IDs and only names this app's ID among the files it cleans up (`Cask.isSuccessor` — RealVNC Connect Viewer listing the old VNC Viewer's preferences) is a different app that replaces this one. Its candidate is a hint with `replacement` set: the result is *possibly newer* with an explanation, confirming it doesn't make it installable, and it's never installed over the old app.
- **Homebrew's record:** for a cask Homebrew has installed, the inventory reads its Caskroom version (`Inventory.installedCaskVersions`, newest `Caskroom/<token>/<version>` folder) and the candidate carries it (`installedCaskVersion`). When that is at least the catalog's version and the app's own version agrees as far as it goes (`Resolver.agrees`: 7.50 agrees with 7.50.3, 7.40 doesn't), the app is up to date even if its version string is shorter.
- **Confidence:** high for embedded/verified, medium for name, low for hints; up a step when another source agrees, down when a verified source disagrees. A hint alone yields at most *possibly newer*.

Statuses: `updateAvailable`, `possiblyNewer`, `upToDate`, `unknown`, `unsupported`, `system` (Apple apps), `managed` (apps in `/Applications/MacPorts`: decided before any candidate, never planned or uninstalled directly), `ignored`.

## 5. Installing

```
AppCheckResult ──► UpdatePlanner ──► UpdatePlan ──► UpdateEngine ──► InstallOutcome + HistoryEntry
```

**`UpdatePlanner`** (cross-platform, unit-tested) chooses an `UpdateMethod`:

1. `manual` — vendor-managed apps (Microsoft AutoUpdate, Adobe, JetBrains Toolbox) or no download for the target version.
2. `appStore` — App Store installs (`mas upgrade` when installed, otherwise the App Store page).
3. `homebrewCask` — the cask is installed and has the target version.
4. `download(DownloadSpec)` — ranked Sparkle (Ed25519) > Electron (SHA-512) > Homebrew URL (SHA-256) > GitHub. The plan names a cask to **adopt** afterwards when a verified cask describes the app (not for installer packages).
5. `githubRelease` — a GitHub version without a direct URL; assets are listed from the release's `expanded_assets` page and the Mac one is picked (`GitHubAssets`).

**`UpdateEngine`** (macOS only) carries it out:

- **Download** with the source's User-Agent and progress: `DownloadObserver` (a `URLSessionTaskDelegate`) watches the task's byte counts — holding no lock while it calls `observe`, whose `.initial` report arrives at once on the same thread — and hands them to `TransferReporter`, which reports `TransferProgress` through `install(_:progress:transfer:)`, throttled to whole percents a few times a second (`TransferProgress.Throttle`); `WorkQueue.transfers` keeps it while the job is downloading. Homebrew and the App Store report no progress (GitHub assets carry GitHub's SHA-256 digest when a token is set); **verify** with `DownloadVerifier` (Ed25519 via CryptoKit Curve25519, SHA-512 base64/hex, SHA-256 hex); **sniff** the archive type from magic bytes.
- **Unpack**: `hdiutil attach -nobrowse -readonly` (answers licence prompts), `ditto -x -k`, `tar -xf`. A disk image holding a package goes to the package path. When the Homebrew cask names the package it runs (`pkg` artifact, carried as `DownloadSpec.packageNames`), `AppPicker.package` takes only that one, even when it is hidden (Jump Desktop Connect's `.jdc.sparkle_guided.pkg`); otherwise the first visible package. AppleDouble `._` files are always skipped. Plans for packages, including ones inside a disk image, never adopt the cask, and their summary says they open in Installer. When a download holds several apps (PreForm's disk image also has FormWashCureUpdater.app), `AppPicker` takes the one with the installed app's bundle ID, then its file name, then the only app; from a disk image the first app is copied only when none matches, so the bundle ID check reports the mismatch.
- **Check the new bundle** (`checkReplacement`): valid code signature (`SecStaticCodeCheckValidity`, strict, all architectures, nested code), same Team ID, same bundle ID, newer version (or newer build at the same version). With no Team ID on the installed app, a download without a checksum is refused. A download that holds the installed version reports that the vendor still serves it.
- **Quit** (`quitBlocking`, also before `brew upgrade --cask` and before uninstalling): `ProcessMatcher` lists apps (NSWorkspace, foreground or background) and plain processes (`proc_listallpids`/`proc_pidpath`) and keeps those whose executable or bundle is inside the app's bundle, except this process. `confirmQuit` gets a `QuitRequest` and answers quit or cancel (cancel throws `leftRunning`); nil quits. Apps get a normal terminate (they can ask to save), then remaining helpers SIGTERM — nothing is forced without a Force Quit answer; whatever is still running after the timeout is offered for force quitting: a second `QuitRequest` with `isForce` (cancel fails the install as before; `confirmQuit` nil never forces). Force quit (`ForceQuit`, `Install/ForceQuit.swift`) finds the launchd jobs whose program runs from the bundle — plists in the app's `Contents/Library/LaunchDaemons|LaunchAgents` (SMAppService, `BundleProgram`) and in `/Library/LaunchDaemons`, `/Library/LaunchAgents`, `~/Library/LaunchAgents` — and runs `launchctl bootout` for them (or launchd would restart a KeepAlive process at once), then `kill -9`, as one administrator command when a job is a daemon or a process isn't the user's. If anything comes back within 5 s the install fails. After the update (or a failure), jobs whose plist is outside the app are bootstrapped again; jobs inside it come back when the app reopens and registers them; an uninstall discards them. The app asks with Force Quit / Always Force Quit Without Asking / Cancel unless Settings › General › force quit without asking is on; unattended installs never force. `mum` asks on a terminal or forces with `--force-quit` (or the app's `forceQuitWithoutAsking`); `--yes` alone never forces. The app reopens if the app itself (not just a helper) was running. The app asks with an alert (Quit and Update / Always Quit Without Asking / Cancel) unless Settings › General › quit without asking is on; the background agent's installs (`unattendedInstalls`) don't ask and leave open apps alone. `mum` asks on a terminal, quits with `--yes` or the app's setting (`quitAppsWithoutAsking` in the app's defaults), and leaves apps running when it can't ask.
- **Swap**: move the old bundle to the Trash, move the new one into place — under the new bundle name when the old name contains its version. Falls back to an administrator prompt (AppleScript) when the folder needs it, and restores the old bundle if the move fails. Relaunches the app if it was running.
- **Adopt** into Homebrew: `brew install --cask --adopt <token>`.
- **Handed off**: installer packages and App Store pages are finished by the user, so `InstallOutcome.handedOff` is set and the app shows "Finish in Installer" rather than "Updated"; the next check confirms the result.
- **Installer packages**: `pkgutil --check-signature` must show an Apple-issued certificate whose Team ID matches the app; otherwise the package is refused unless it is a notarized Developer ID Installer package (`spctl --assess --type install`), the download matched a checksum/signature, and the user approves the signer (once, or always for that app — `Preferences.trustedPackageSigners`). Then it opens in Installer.
- **Homebrew casks**: `brew upgrade --cask`. It worked when the bundle changed or Homebrew's Caskroom version did (`BrewCheck.updated`): an app's own version can stay put (iStat Menus 7.50.3 still says 7.50 (2395)). Otherwise (Homebrew already listed the new version) `brew reinstall --cask`; the copy at the app's path is trashed as stale only when `brew info --cask --json=v2` names the cask's apps and none has its name (`BrewCheck.isStaleCopy`) — unknown keeps it, so the app Homebrew just installed is never trashed. Every `brew` call that changes something runs with `SUDO_ASKPASS` pointing at a helper from `AskPass` (`System/AskPass.swift`): a script in a private (0700) temporary folder, removed when brew ends, that shows the macOS password dialog via `osascript` (the reason passed as an argument, not written into the AppleScript). Homebrew passes `-A` to `sudo` when the variable is set, so an app owned by root (Google Chrome after its own updater ran) or a cask's package installer asks with a dialog instead of failing for want of a terminal; the password goes from the dialog to sudo and never through the app. If it's cancelled, the error says so and gives the Terminal command. `Homebrew(asksForPassword: false)` turns it off.

**`UpdateHistory`** (`history.json`, newest first, 200 entries) records each install: versions, method, notes, trashed path, previous path, adopted cask. **Restore** moves the trashed bundle back (administrator prompt if needed), trashes the newer one, and moves the adopted cask's Caskroom record to the Trash so Homebrew stops claiming it — `brew uninstall` would delete the restored app.

### Updating itself

`SelfUpdate` (`Install/SelfUpdate.swift`) reads `api.github.com/repos/badamsz/Mac-Update-Manager/releases` (token optional) and keeps non-draft releases with a `MacUpdateManager-<version>.zip` asset under that repository's `releases/download/` path, with GitHub's SHA-256 digest. `SelfUpdate.newest` picks the newest release above the running version — the full version from Info.plist `MUMReleaseVersion` (CI sets it from the tag, since `CFBundleShortVersionString` drops `-beta.1`), else `CFBundleShortVersionString` — leaving out pre-releases unless betas are on (someone on a beta still gets the final release) and versions you skipped (background checks only). In the normal check, `GitHubProvider` recognizes Mac Update Manager by its bundle ID and looks at `SelfUpdate.repository` (verified strength), so its own row is up to date or has an update instead of Unsupported; updating it from that row takes the same path. `SelfUpdate.plan` makes a normal `.download` plan for the running bundle, so it goes through the install queue and every check (digest, code signature, Team ID, bundle ID, newer version). When the plan's app is the running bundle, `UpdateEngine` skips quitting it, swaps the bundle (old copy to the Trash, recorded in History) and returns `InstallOutcome.relaunchPath`; when the queue is done, `RelaunchHelper` starts `/bin/sh` that waits for this process to exit and `open`s the new copy, and the app quits. A copy running from App Translocation or a disk image is refused (it can't be replaced).

In the app (`AppModel+SelfUpdate`, `AppUpdateViews`): background checks call `checkForAppUpdate` (Settings › General: on by default, betas off) and announce a version once (`app-update` notification, same delivery rules as updates); the main window shows `AppUpdateBanner`, the menu bar menu a row, and `AppUpdateSheet` the release notes with Install and Relaunch / Skip This Version / Later. The app menu has **Check for a New Version of Mac Update Manager…**.

### Uninstalling

`Uninstaller.plan` works out what removing an app involves: the installed Homebrew cask that owns it (`UninstallPlan.cask`, from the check's candidates or the catalog), the package receipt (`pkgutil --file-info`), and leftovers from `LeftoverFinder` — items in `~/Library` (Application Support, Caches, Preferences, Containers, Saved Application State, HTTPStorages, WebKit, Logs, Cookies, Application Scripts, LaunchAgents) named after the bundle ID (`id` or `id.*`), a few folders named after the app, and the cask's `zap`/`uninstall` paths (only under the home folder; a glob only in the last component). Shared group containers are only included when the cask names them, Apple apps never.

`Uninstaller.uninstall` quits the app and its background processes (`quitBlocking`, asking first), then runs `brew uninstall --cask` for Homebrew-owned apps or moves the bundle to the Trash (administrator prompt if needed), moves the chosen leftovers to the Trash, removes the chosen package items (below), and records a History entry (`isUninstall`, `toVersion` "Uninstalled"). Restore puts a trashed bundle back (not package items); Homebrew-deleted apps can't be restored.

**Installer packages** (`Uninstall/PackageCleanup.swift`): for apps not owned by a cask (Homebrew handles a cask's package itself), `PackageInspector` asks `pkgutil --file-info` which receipts list the app (`com.apple.*` excluded), then `--pkg-info` (volume, location, version, install time) and `--only-files --files`. `PackageCleanup.itemRoot` turns each listed file into an item: the vendor's folder inside a shared folder (`vendorFolders`: Application Support, Frameworks, LaunchDaemons, plug-in folders, `/opt`…), else the outermost bundle, else the file itself; never anything inside the app, a folder holding the app, or `protectedPrefixes` (`/System`, `/usr/bin`, `/usr/lib`, `/Users`…). Items that no longer exist are dropped; each item's `--file-info` owners other than these receipts mark it shared, and shared items and kernel/system extensions are kept (shown with the reason). launchd plists in `/Library/LaunchDaemons`, `/Library/LaunchAgents` and `~/Library/LaunchAgents` give listed plists their labels and add jobs a postinstall script wrote whose program runs from the app or an item. Vendor uninstallers (apps or `.sh`/`.command`/`.tool` scripts named "uninstall" or "remove", in the package, in the app's Resources, or beside the app in its own folder; `._` metadata files never count) are offered first: apps are opened, scripts get a copyable `sudo /bin/sh '…'` command (`uninstallCommand`). Removal is one administrator command (`removalScript`): `launchctl bootout` (system or `gui/<uid>`) for chosen jobs, `mv` of each item into the Trash under a unique name, `pkgutil --forget` for receipts whose removable items were all chosen, then `true`; what still exists afterwards is reported as not removed. The app removes them by default; `mum uninstall --package` (or its question) does the same. Formulae are removed with `brew uninstall --formula` (Homebrew refuses when others depend on them).

**Homebrew.** Every `brew` call goes through the `Homebrew` client (`Providers/Homebrew.swift`): it locates brew, validates names, runs read-only calls with `HOMEBREW_NO_AUTO_UPDATE` and calls that change things (upgrade, reinstall, adopt, uninstall) without it, so Homebrew refreshes its catalogue first and agrees with the versions found (a stale local catalogue made `--adopt` fail). Failures become `Homebrew.Failure` with brew's `Error:` lines as the summary. `HomebrewFormulae.parse` reads `brew info --json=v2`.

**Shared helpers (`System/`).** `ProcessRunner` runs every other tool (hdiutil, ditto, tar, pkgutil, spctl, softwareupdate, winget-go) with a timeout, optional input and error capture, and finds tools in the Homebrew folders. `Trash` moves items to the Trash (`move`) and names them uniquely (`uniqueURL`); `Shell.quote` and `PrivilegedRunner.move`/`moveToTrash` are the only way administrator shell commands are built. `JSONCoding` is the one encoder/decoder setup (pretty, sorted keys, ISO 8601 dates; reads older numeric dates). `Log` writes to the unified log (subsystem `com.badamsz.MacUpdateManager`; categories checks, install, storage, background) on macOS and to standard error with `MUM_DEBUG` elsewhere. `DownloadSpec.verification` is a `Verification` enum; `HistoryEntry.kind` (`appUpdate`, `formulaUpgrade`, `uninstall`) replaces the older `isUninstall` flag and `brew:` path prefix, which are still read. `UpdateHistory.append`/`markRestored` are the only writers of history.

## 6. Permissions

- **App Management** (macOS 13+) is required to replace other developers' apps. There is no API to request or read it, so `AppManagementPermission.probe` creates and deletes an empty file inside an installed app from another developer that the user owns; `EPERM` means denied, and the attempt makes macOS show its prompt. The app probes after the first check, before Update All when the batch replaces bundles, and from the menu; `mum permissions` probes for the terminal.
- **Administrator rights** are requested per operation through the standard AppleScript prompt (`PrivilegedRunner`), only when a plain move fails. There is no privileged helper (planned).
- The app is **not sandboxed** (it must read and replace apps and run `brew`, `hdiutil`, `pkgutil`) and uses the hardened runtime.

## 7. Background agent

The app is also a menu-bar agent; there is no separate daemon.

- **Menu bar item** (`MenuBarExtra`, `MenuBarView.swift`): the number of updates (`ResultList.Counts.pending`); the popover lists updates with Update / Update All, outdated formulae with Upgrade All, and macOS updates for information with a link to Software Update. Its label view starts the agent and gives the model a way to open the main window.
- **`BackgroundAgent`** (`BackgroundAgent.swift`): an `NSBackgroundActivityScheduler` repeats every *N* hours (Settings; default 6, tolerance a quarter of that), so macOS defers checks on battery or under load; a check also runs at launch. `AppFolderWatcher` (FSEvents on `/Applications` and `~/Applications`) reports changed bundles; after 10 s of quiet, `AppModel.rescan` re-checks only those, skipping events caused by our own installs.
- **`AppModel.backgroundCheck`**: full check (finished installs stay visible), App Management probe on first launch, `softwareupdate --list` (`MacOSUpdate`), then:
  - **Notifications** — `NotificationPlanner.newUpdates` keeps updates not announced before (`appID@version` keys in UserDefaults), not muted, not ignored, not guesses; `notice(for:formulae:)` groups them into one alert. Posted through `NotificationHandler` (UserNotifications, category with Update All / Show; a newer alert replaces the previous one). Nothing is posted while the app is active (marked as seen) or during quiet hours (not marked, so the next check announces it); `NotificationPlanner.delivery` makes that choice.
  - **Automatic installs** — `AutoInstallPolicy` returns plans only for apps with `autoInstall` set and methods that finish unattended (Homebrew cask, download that isn't a package, GitHub release); they go through the normal install queue and checks. Optionally `brew upgrade` for outdated formulae.
- **App-wide settings** (`AppSettings`, UserDefaults; the GitHub token is in the Keychain): interval, notifications, quiet hours (`QuietHours`, may cross midnight), automatic formula upgrades, menu bar item, hide Dock icon, open at login (`SMAppService.mainApp`; a failure is explained by `AppLocation.loginItemAdvice` — run from outside Applications, or "Operation not permitted" because it's off under Login Items & Extensions, with a button to that pane — and the status is re-read when the app becomes active). `AppLocation` also decides whether self-update can replace this copy. Per-app `muted` and `autoInstall` live in `preferences.json`.
- **Lifecycle** (`AppDelegate`): the app keeps running after the window closes while the menu bar item is shown; closing the window switches to the accessory activation policy (no Dock icon) if chosen. Launched as a login item (detected from the launch Apple event), the main window is dismissed at once.

## 8. The app

- `AppModel` (`@Observable`, main actor) holds the last `CheckRun`, preferences, app-wide settings, history, the job queues, macOS updates, the App Management status, pending signer questions and the background agent. It is split by concern: `AppModel.swift` (state, checking, per-app decisions), `AppModel+Installing` (install queue, restore, signer questions, App Management), `+Uninstalling`, `+Tools` (formula upgrades and uninstalls) and `+Background` (agent checks, FSEvents re-checks, macOS updates, window and Dock). `GitHubTokenModel` backs Settings › GitHub. Checks run detached.
- **Decisions live in UpdateKit (`Library/`) with tests**, so the model only wires them up: `WorkQueue`/`WorkState` (one job at a time, results kept until the next check you start, late progress can't overwrite a result; `begin` for uninstalls that run outside the queue) is used for app installs (keyed by app ID) and formula upgrades (keyed by name); `LibrarySection` and `ResultList` give each sidebar section's rows, the search, the menu bar list and the badge counts; `CheckRun.merging` applies a partial re-check; `UpdatePlan.replacesBundle` says whether App Management is needed; `UpdateStatus.rank`/`AppCheckResult.statusRank` is the sort order in the app and `mum check`.
- `ContentView`: sidebar sections (Updates, Needs Review, All Apps, Unsupported, Ignored, History, Command-Line Tools, and Ports when MacPorts is installed — `PortsView`), the table, the inspector (`AppDetailView` / `HistoryDetailView`), toolbar (Update All, Check, Help, Inspector) and alerts.
- `InstallViews`: install section, state labels, History table and detail. `HelpView`: the Help window (⌘?). `SettingsView`: the Settings window (⌘,). `MenuBarView`: the menu bar item. `CommandLineTool`: links `mum` into `/usr/local/bin`.
- Apps updated since the last check you started stay in the Updates list so their result can be read.

## 9. Homebrew command-line tools

`HomebrewFormulae.installed()` reads `brew info --json=v2 --installed` (no auto-update, no analytics). `upgrade(_:)` runs `brew upgrade --formula <names>` after validating names; the app upgrades one formula at a time for per-row status, `mum brew upgrade` runs brew in the foreground. Pinned formulae are skipped. Upgrades are recorded in History (not restorable).

### MacPorts

`Providers/MacPorts.swift`: `MacPorts.locate()` finds `/opt/local/bin/port` (nothing MacPorts-related shows without it). `ports()` runs `port -q installed active`, `installed requested` and `outdated` (no root) and merges them into `PortResult`s (version_revision, `+variants`, requested or dependency, latest from `outdated` — a platform-mismatch rebuild counts as outdated). `lastSync()` is the newest `PortIndex` under `/opt/local/var/macports/sources`, since `outdated` only knows the local tree. `upgrade`, `uninstall` and `sync` (`port -N … 2>&1`, names validated and shell-quoted) run as root through `ProcessPrivilegedRunner` (`System/PrivilegedRunner.swift`): `osascript … with administrator privileges` in its own process, so hour-long builds don't block the main thread the way `AppleScriptPrivilegedRunner` would; failures report the end of MacPorts' output. The app (`AppModel+Ports`) upgrades the chosen ports in one command (one prompt), then reloads and marks ports still outdated as failed; upgrades go to History (`.portUpgrade`). `mum ports` runs `sudo port …` in the terminal instead.

## 10. The `mum` command

`Sources/mum/` uses Apple's [swift-argument-parser](https://github.com/apple/swift-argument-parser) (the package's only dependency, pinned in `Package.resolved`): each subcommand is a `ParsableCommand` type that declares its arguments, so help, validation (exit code 64 with usage) and shell completion (`mum --generate-completion-script zsh`) come from the library.

| File | Commands |
|---|---|
| `MUM.swift` | the root command; `scan`, `check`, `history`, `restore`, `macos`, `permissions`; `ScanOptions` (`--root`) |
| `UpdateCommand.swift` | `update` (alias `upgrade`), `uninstall` |
| `PreferenceCommands.swift` | `ignore`, `unignore`, `github-token status|set|remove` |
| `BrewCommand.swift` | `brew` (`list` by default), `brew upgrade`, `brew uninstall` |
| `PortsCommand.swift` | `ports` (`list` by default, `--all`), `ports upgrade`, `ports uninstall`, `ports sync` — `sudo port …` in the foreground |
| `Support.swift` | output (`table`, `printJSON`, `fail`), `confirm`, app matching, preferences, check-and-prune, `quitConfirmer`, `InstallPrinter` (stages one per line, download progress updated in place on a terminal) |

It's built as the `mum` target, embedded at `Contents/Helpers/mum`, and linked into `/usr/local/bin` from the app menu.

## 11. winget-go helper

The winget catalog is reached through [winget-go](https://github.com/badamsz/winget-go), bundled at `Contents/Helpers/winget-go`. `scripts/build-winget-go.sh` builds it (arm64 + amd64, `CGO_ENABLED=0`, `lipo`) at the commit in `Config/winget-go.ref`; the app's post-build script embeds and signs it. `WingetProvider` runs `winget-go lookup --details` with the portable backend and a timeout.

## 12. Files

| What | Where |
|---|---|
| GitHub token (optional) | login Keychain, service `com.badamsz.MacUpdateManager.github` |
| Preferences (per-app choices, ignores and skipped versions, trusted signers) | `~/Library/Application Support/com.badamsz.MacUpdateManager/preferences.json` |
| History | `…/com.badamsz.MacUpdateManager/history.json` |
| App-wide settings, announced updates, self-update choices (`checkAppUpdates`, `appUpdateBetas`, `skippedAppVersions`), `quitAppsWithoutAsking` (read by `mum` too) | UserDefaults (`com.badamsz.MacUpdateManager`) |
| Diagnostics | unified log, subsystem `com.badamsz.MacUpdateManager` (Console.app) |
| HTTP cache, cask catalog, install work folders | `~/Library/Caches/com.badamsz.MacUpdateManager/` |
| `mum` link | `/usr/local/bin/mum` → `Mac Update Manager.app/Contents/Helpers/mum` |

## 13. Build, CI and dependencies

- **Local:** `scripts/build-winget-go.sh`, `xcodegen generate`, build in Xcode. `Config/Local.xcconfig` (from the example) sets a signing identity; otherwise ad-hoc.
- **Tests** (`.github/workflows/tests.yml`): `swift test` for UpdateKit on macOS and in a Linux `swift:6.2` container. Tests are offline (fixtures + `StubFetcher`).
- **Release build** (`.github/workflows/release.yml`): every push builds an unsigned app artifact; tags `v*` and manual runs sign with Developer ID, notarize (`scripts/ci/package.sh`, which signs the helpers first) and, for tags, publish a GitHub Release (the zip is what self-update installs; the tag's full version goes into `MUMReleaseVersion`). The release notes are the tag's `CHANGELOG.md` section plus download links, made by `scripts/ci/release-notes.sh` (GitHub's generated notes if the section is missing); re-running a tag's workflow refreshes them. `SelfUpdate.parse` drops the download block, and `ReleaseNotesView` shows the rest in What's New. Secrets are the same as KVM-Console's.
- **Renovate** (`renovate.json`): GitHub Actions grouped weekly and pinned to digests; majors need dashboard approval; a custom manager follows winget-go's `main` for `Config/winget-go.ref`.

## 14. Roadmap

- **Phases 1–4 (done):** inventory and sources, accuracy and review, installing, background agent.
- **Phase 5:** privileged helper (no repeated password prompts), Sparkle self-update for Mac Update Manager.
