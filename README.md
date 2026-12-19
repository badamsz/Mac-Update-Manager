# Mac Update Manager

A macOS app that finds the software on your Mac and tells you what has an update, using several sources at once instead of one per app.

Where [Latest](https://github.com/mangerlahn/Latest) only knows Mac App Store and Sparkle apps, Mac Update Manager checks each app against every source that recognises it. A resolver then picks the most trustworthy answer and says how sure it is.

| Source | How an app is recognised |
| --- | --- |
| Mac App Store | App Store receipt in the bundle, looked up by bundle ID |
| Sparkle | `SUFeedURL` in the app's `Info.plist` |
| Homebrew casks | Bundle ID or `.app` name in the cask catalog, or installed by Homebrew |
| Homebrew formulae | `brew info --installed` (command-line tools) |
| MacPorts ports | `port installed` / `port outdated`, when MacPorts is installed |
| Electron updater | `app-update.yml` in the bundle; reads the feed's `latest-mac.yml` |
| GitHub Releases | Repo from your mapping, the Electron config or the cask (Mac Update Manager itself uses its own repository); read from the repo's releases Atom feed (no token, no rate limit) |
| winget catalog | Bundled [winget-go](https://github.com/badamsz/winget-go) helper (`winget-go lookup`), only for apps nothing else recognises; exact-name matches, shown as Windows versions and never enough for "update available" on their own. A GitHub repository named in the winget manifest is checked too. |

Apps matched only by name are listed under **Needs Review**. In the inspector you can confirm or reject each source's match, ignore an app, follow its beta channel, or point it at a GitHub repository or Homebrew cask. These choices are saved in `~/Library/Application Support/com.badamsz.MacUpdateManager/preferences.json`, which `mum` reads too.

## Installing updates

**Update** in the inspector, **Update All** in the toolbar, or `mum update`. Updates install one at a time, each in the most trustworthy way available:

1. Apps their vendor's updater manages (Microsoft AutoUpdate, Adobe, JetBrains Toolbox) are left to it; the App Store updates App Store apps (with `mas` when installed).
2. Apps Homebrew installed: `brew upgrade --cask`. When Homebrew needs `sudo` (an app owned by root, like Google Chrome, or a cask with an installer package), macOS shows its password dialog instead of the update failing; the password goes straight to `sudo`.
3. Otherwise the new version is downloaded, preferring a Sparkle feed (Ed25519 signature), then an Electron feed (SHA-512), then Homebrew's download (SHA-256), then the GitHub release. Updates that only winget suggests are never installed.

Before anything is replaced, the new app must have a valid code signature from the **same developer (Team ID)** with the **same bundle ID** and a **newer version**. Before an app is replaced (or upgraded by Homebrew), you're asked to quit it **and the background processes running from it** — menu bar helpers, updaters, XPC services — with **Quit and Update**, **Always Quit Without Asking** or **Cancel**; turn on **Quit apps and their background processes without asking** in Settings › General to skip the question. Each is asked to quit normally, so an app with unsaved work can still ask you to save it, and the app reopens afterwards. If something still hasn't quit — often a background service macOS keeps running, like iStat Menus' daemon — you're offered **Force Quit**: its launchd service is stopped (or macOS would restart it), the process is killed, and the service is started again after the update; one password prompt when it belongs to the system. **Force quit what doesn't quit when asked** in Settings › General skips that question; `mum update --force-quit` does the same in the terminal. Automatic updates leave open apps alone unless that setting is on. Downloads show their progress (percent and size) in the list, the inspector and the menu bar when the server sends a length. The old version goes to the Trash and can be put back from **History** (or `mum restore`). Folders that need an administrator get the standard password prompt. Installer packages are signature-checked and then opened in Installer for you to finish. A package signed by a different developer than the installed app (VeraCrypt's is signed by its author, the app by IDRIX) is refused unless its checksum or Sparkle signature also matched and Apple notarized it; then you're shown who signed it and can open it once or always trust that signer for that app (listed, with Forget, in the app's settings). An app updated from Homebrew's download is then adopted into Homebrew (`brew install --cask --adopt`), so later updates go through `brew`; restoring that update removes Homebrew's record again (without touching the app). When Homebrew already lists the newest version but the app on disk is older, the update uses `brew reinstall --cask`.

**App Management.** macOS (Ventura and later) only lets an updater replace other developers' apps once it's turned on in System Settings › Privacy & Security › App Management, and there is no way to ask for it ahead of time. Mac Update Manager tests it after the first check, and before Update All, by creating and deleting an empty file inside one of your apps — which makes macOS show its prompt then rather than mid-update. While it's off, a banner links to the setting; the app menu has **Check App Management Permission** and **Open App Management Settings…**. `mum` runs under your terminal app, so it needs the terminal turned on instead (`mum permissions` tests it).

History is kept in `~/Library/Application Support/com.badamsz.MacUpdateManager/history.json`.

## Uninstalling

**Uninstall…** (in the inspector, or right-click an app) removes an app. Apps Homebrew installed are removed with `brew uninstall --cask`; others go to the Trash, so **Restore** in History can put them back. Optionally, their settings and data in `~/Library` (found by bundle ID and from the Homebrew cask's list) go to the Trash too — you pick which. For apps an installer package put in place, Mac Update Manager reads the package's receipt (`pkgutil`) and lists what it added outside the app — background services (launch daemons and agents), privileged helper tools, command-line tools, plug-ins and support folders — plus launch jobs a setup script added that run the app's code. They're removed with it by default, with one password prompt: background services are stopped first, everything goes to the Trash, and the receipt is forgotten once nothing it lists is left. Files another package also installed, and system extensions, are shown but left alone, and if the developer ships an uninstaller you're offered that first. Restore in History puts back only the app. Homebrew formulae can be uninstalled from Command-Line Tools. From the command line: `mum uninstall APP [--zap] [--package]`, `mum brew uninstall FORMULA`.

## Ignoring apps and versions

Right-click an app, or use its settings in the inspector, to **ignore** it permanently or for a day, a week or a month — or to **skip** just the version on offer. A skipped version stays hidden (for good or for a while) and the skip is cleared automatically as soon as a newer release comes out. Snoozes end on their own. Ignored apps and skipped versions are listed under **Ignored**, with the reason. From the command line: `mum ignore VLC --for 7d`, `mum ignore VLC --version 3.0.24`, `mum unignore VLC`.

## GitHub token (optional)

Settings › GitHub takes a personal access token (fine-grained, public repositories read-only, no other permissions). With it, GitHub releases are looked up through the API — far more lookups an hour — and GitHub downloads are checked against the SHA-256 GitHub publishes for each file. It's kept in your login Keychain; `mum github-token set` saves one from the terminal, and `MUM_GITHUB_TOKEN` or `GITHUB_TOKEN` work too.

## Updating Mac Update Manager

Mac Update Manager updates itself from this repository's GitHub releases. Each background check asks the GitHub API for the newest release (betas only if you turn on **Include beta versions** in Settings › General); a new version shows above the list, in the menu bar menu and as a notification, with its release notes, **Install and Relaunch**, **Skip This Version** and **Later**. **Mac Update Manager › Check for a New Version of Mac Update Manager…** checks right away. The `MacUpdateManager-<version>.zip` asset is checked against GitHub's SHA-256, then the code signature, Team ID, bundle ID and version, like any other update; the old copy goes to the Trash (and can be restored from History) and the app relaunches. Run it from Applications — a copy opened straight from Downloads or a disk image can't replace itself.

## MacPorts

If MacPorts is installed (`/opt/local/bin/port`), a **Ports** section lists your ports, outdated ones first, with their variants and whether you asked for them or they came in as dependencies. **Upgrade** a row, several from the right-click menu, or **Upgrade All**; **Uninstall** is in the right-click menu (MacPorts refuses if other ports depend on it). MacPorts runs as root, so each of these asks for your password once, and an upgrade can take a while when MacPorts builds from source. `port outdated` only knows versions the local ports tree has, so the section shows when the tree was last synced and offers **Sync Ports Tree** (`port selfupdate`). Apps MacPorts installed in `/Applications/MacPorts` show as **Updated by MacPorts** and are never updated or removed any other way, so MacPorts' records stay right. From the command line: `mum ports`, `mum ports upgrade --all`, `mum ports uninstall PORT`, `mum ports sync`.

## Menu bar and background checks

Mac Update Manager lives in the menu bar: the icon shows how many updates are waiting, and its menu lists them with **Update** buttons, outdated Homebrew formulae, and macOS updates (for information — install those from Software Update). It checks every 6 hours (Settings › General; macOS may delay a check on battery or when the Mac is busy) and re-checks an app within seconds of it being installed or changed.

New updates are announced once, in a single notification per check with **Update All** and **Show**. Nothing is announced while you're using the app or during quiet hours (Settings › Notifications), and you can mute single apps. You can let chosen apps install their updates automatically (only updates that can finish without you), and have Homebrew formulae upgraded automatically (Settings › Automatic Updates). Turn on **Open at login** to start in the menu bar; closing the window keeps it running there.

**Command-line tools.** The Command-Line Tools section lists your Homebrew formulae; **Upgrade** a row, several from the right-click menu, or **Upgrade All** (pinned formulae are left alone).

**Help** is in the Help menu (⌘?) and the toolbar. How the code fits together is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## How it decides

1. **Match.** Each source reports how it recognised the app: from a feed or receipt *in the app*, by *bundle ID* (or because Homebrew installed it), by *app name*, or by a *name guess*.
2. **Rank.** The strongest match wins. Between equally strong matches, a vendor's own feed beats the App Store, which beats GitHub, then Homebrew, then winget.
3. **Compare.** Versions are parsed (`v1.2`, `1.2.3,456`, `2.0b3`, `6.0.2 (6020)`) and compared numerically, with pre-releases before releases. Sparkle apps compare build numbers, as Sparkle does.
4. **Confidence.** High for in-app and bundle-ID matches, medium for app-name matches, low for guesses. It goes up a step when another source agrees, and down a step when a verified source disagrees. A guess alone is only ever "possibly newer".

Apple's own apps (Safari, Utilities) are marked "Updated with macOS".

## Layout

| Path | What it is |
| --- | --- |
| `Packages/UpdateKit` | Everything except UI: scanner, sources, version parsing, resolver. Plain Foundation; builds and tests on macOS and Linux. |
| `Packages/UpdateKit/Sources/mum` | `mum`, a command-line front end for the same checks, built into the app at `Contents/Helpers/mum`. |
| `MacUpdateManager/` | The SwiftUI app (macOS 14+). |
| `project.yml` | XcodeGen project definition. |
| `Design/AppIcon.svg` | The app icon. `scripts/make-icon.sh` renders it into the asset catalog. |

## Building

Requirements: Xcode 16 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig   # optional: set your team ID
xcodegen generate
open MacUpdateManager.xcodeproj
```

Without `Local.xcconfig` the app is signed ad hoc, which is fine for running it on your own Mac.

To include the winget source, build the helper first (needs Go: `brew install go`). The commit it is built from is pinned in `Config/winget-go.ref`:

```sh
scripts/build-winget-go.sh      # writes build/helpers/winget-go; the Xcode build embeds it
```

### Command line

The app ships a command-line tool, `mum`, at `Mac Update Manager.app/Contents/Helpers/mum`. To put it on your PATH, move the app to Applications and choose **Mac Update Manager > Install Command-Line Tool…**; that links it into `/usr/local/bin` (asking for an administrator password if needed). Then:

```sh
mum check          # apps with updates or problems
mum check --all    # every app
mum check --json   # everything, as JSON
mum scan           # just the inventory
mum brew           # outdated Homebrew formulae
mum update --all --dry-run   # how each update would be installed
mum update Firefox VLC       # install some (asks first, and before quitting open apps; --yes to skip both)
mum update --all             # install every update it can
mum history                  # past updates
mum restore 1                # put back the version before update 1
mum brew upgrade --all       # upgrade outdated Homebrew formulae (or name them)
mum ports                    # outdated MacPorts ports (--all for every port)
mum ports sync               # sudo port selfupdate, so new versions show
mum ports upgrade --all      # sudo port upgrade, in the terminal
mum uninstall Foo --zap      # remove an app and its settings (to the Trash)
mum uninstall Foo --dry-run  # what it and its installer package would remove
mum permissions              # is App Management on for this terminal?
mum help update              # every command has --help; mum --generate-completion-script zsh for completions
mum macos                    # macOS updates from Software Update (information only)
```

From a clone of the repo, without the app:

```sh
swift run --package-path Packages/UpdateKit mum check          # apps with updates or problems
swift run --package-path Packages/UpdateKit mum check --all    # every app
swift run --package-path Packages/UpdateKit mum check --json   # everything, as JSON
swift run --package-path Packages/UpdateKit mum scan           # just the inventory
swift run --package-path Packages/UpdateKit mum brew           # outdated formulae
```

### Tests

```sh
swift test --package-path Packages/UpdateKit
```

## Release builds

`.github/workflows/release.yml` builds Release on GitHub's macOS runners.

- Every pull request and push to `main` produces an ad-hoc signed build, attached to the workflow run as an artifact.
- A tag such as `v0.1.0` (or a manual run) signs with Developer ID and notarizes when the secrets below exist; a tag also publishes a GitHub Release. A tag with a hyphen (`v0.2.0-beta.1`) becomes a pre-release.
- Release notes come from `CHANGELOG.md`: add changes under **[Unreleased]** as you go, and rename it to the version (`## [0.1.2] - <date>`) before tagging. The workflow publishes that section plus download links; without one it falls back to GitHub's generated notes. The app shows the same notes in **What's New…**.
- Self-update reads those releases: keep the `MacUpdateManager-<version>.zip` asset name, and bump `MARKETING_VERSION` in `project.yml` with each release. The full tag version (with any `-beta.1`) is stored in Info.plist as `MUMReleaseVersion`.

Secrets (Settings > Secrets and variables > Actions), the same ones KVM Console uses:

| Secret | What it is |
| --- | --- |
| `APPLE_TEAM_ID` | 10-character team ID. |
| `MACOS_CERTIFICATE_P12_BASE64` | Developer ID Application certificate and key, exported as `.p12`, base64. |
| `MACOS_CERTIFICATE_PASSWORD` | Password of that `.p12`. |
| `NOTARY_API_KEY_P8_BASE64` | App Store Connect API key (`.p8`) for notarization, base64. |
| `NOTARY_API_KEY_ID` | That key's ID. |
| `NOTARY_API_ISSUER_ID` | The issuer ID shown above the keys list. |

## Data sources

- Homebrew cask catalog: `https://formulae.brew.sh/api/cask.json`, cached and revalidated with `ETag`.
- Mac App Store: `https://itunes.apple.com/lookup?bundleId=…`.
- Sparkle: each app's own appcast.

## License

MIT. Written from scratch; no code from Latest (GPL-3.0).
