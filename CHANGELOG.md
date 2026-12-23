# Changelog

All notable changes to Mac Update Manager are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

The release workflow publishes the section for each tag as its GitHub release notes, followed by the download links, and the app shows it in **What's New…**, so write each section for people installing the app, one line per paragraph or bullet.

## [Unreleased]

## [0.1.9] - 2026-12-23

### Fixed

- **Clearer Open at login errors.** Turning on **Open at login** could fail with just "The operation couldn't be completed. Operation not permitted". Now it says why: macOS has Mac Update Manager turned off under System Settings › General › Login Items & Extensions (with a button that opens it), or this copy isn't the one in your Applications folder. The switch updates when you come back from System Settings.
- **Apps installed by a hidden installer package update again.** Jump Desktop Connect failed with "The download does not contain the app." Its disk image holds only a hidden installer package; Mac Update Manager now finds the package Homebrew names and opens it in Installer, and no longer says the app will then be managed by Homebrew.

## [0.1.8] - 2026-12-18

Fixes Homebrew updates of apps that keep their old version number, such as iStat Menus: they could end up in the Trash, and kept showing the same update. Please update — if you're on 0.1.3 or later, this arrives through self-update.

### Fixed

- **Homebrew updates could move the new app to the Trash.** Some apps keep their old version number after an update — iStat Menus 7.50.3 still says 7.50 (2395). Mac Update Manager took that to mean Homebrew had done nothing, reinstalled, and then moved what it thought was a stale copy to the Trash: the app Homebrew had just installed. It now also checks the version Homebrew records, and only treats a copy as stale when Homebrew says it installs an app with a different name. If this happened to you, put the app back from the Trash, or run `brew reinstall --cask` for it.
- **Apps updated by Homebrew no longer keep showing the same update.** When Homebrew has an app's latest version installed and the app's own version agrees as far as it goes (7.50 against 7.50.3), it shows as up to date.

## [0.1.7] - 2026-12-18

Updates no longer stop at apps whose helpers won't quit: you can now force quit them, including background services macOS keeps running, such as iStat Menus' daemon. If you're on 0.1.3 or later, this update arrives through self-update.

### Added

- **Force Quit.** When an app or one of its background processes doesn't quit when asked — like iStat Menus' daemon, which stopped its update with "com.bjango.istatmenus.daemon did not quit" — you're now offered **Force Quit**. Mac Update Manager stops the background service behind it (otherwise macOS would start it again straight away), stops the process, and starts the service again after the update; one that belongs to the system asks for your password. Turn on **Force quit what doesn't quit when asked** in Settings › General to skip the question, or use `mum update --force-quit`. Automatic updates never force quit.

## [0.1.6] - 2026-12-17

Homebrew updates that need your administrator password, such as Google Chrome's, now ask for it with the macOS password dialog instead of failing. If you're on 0.1.3 or later, this update arrives through self-update.

### Fixed

- **Homebrew updates that need your password.** Some Homebrew updates need an administrator password — Google Chrome once its own updater has made the app owned by the system, or casks that run an installer package. They failed with "Homebrew needs an administrator password… Run it in Terminal". Now macOS shows its password dialog and the update carries on; the password goes straight to Homebrew's `sudo`, not through Mac Update Manager.

## [0.1.5] - 2026-12-10

Fixes updating apps whose download holds more than one app, such as PreForm. If you're on 0.1.3 or later, this update arrives through self-update.

### Fixed

- **Disk images with more than one app.** When a download held several apps — PreForm's disk image has Formlabs' FormWashCureUpdater beside PreForm — the first one was picked, and the update failed with "The download contains com.formlabs.FormWashCureUpdater, not com.formlabs.PreForm". The app being updated is now picked by its bundle ID (or name).

## [0.1.4] - 2026-12-10

Uninstalling now cleans up what an app's installer package left behind, and MacPorts users get their ports alongside their apps. If you're on 0.1.3, this update arrives through self-update.

### Added

- **MacPorts.** If MacPorts is installed, a new **Ports** section lists your ports, outdated ones first, with their variants and whether each came in as a dependency. Upgrade one, several or all, or uninstall one — each asks for your password once, since MacPorts runs as an administrator. MacPorts only sees new versions after its ports tree is synced, so the section shows when that last happened and offers **Sync Ports Tree**. Apps MacPorts installed in /Applications/MacPorts now show as **Updated by MacPorts** and are left to MacPorts, instead of being offered other downloads. `mum ports` lists, upgrades, uninstalls and syncs from the terminal.
- **Cleaner removal of apps from installer packages.** When an installer package put an app in place, Uninstall now reads the package's receipt and lists what it added outside the app — background services, helper tools, command-line tools, plug-ins and support folders — along with background jobs its setup script added. They're removed with the app by default, with one password prompt: background services are stopped first, everything goes to the Trash, and the package's receipt is removed once nothing it lists is left. Files another package also uses, and system extensions, are shown but left alone. If the developer ships its own uninstaller, you're offered that first — or, when it's a script, the Terminal command to run it. `mum uninstall` lists the same items and takes `--package`.

### Fixed

- **Settings and data are counted once.** When uninstalling, a folder inside another listed folder (for example a cache inside an app's cache folder) was listed separately and its size counted twice.

## [0.1.3] - 2026-12-09

Fixes updates getting stuck at "Downloading" in 0.1.2. If you're on 0.1.2, download this version from this page once — 0.1.2 can't update itself to it — and quit 0.1.2 first if a download is stuck.

### Fixed

- **Downloads no longer hang.** In 0.1.2 every update that Mac Update Manager downloads itself (from Sparkle, GitHub, Electron or a Homebrew cask's download link) stopped at "Downloading" and never finished, because of a mistake in the new download progress. Updates run by `brew upgrade` and the App Store weren't affected. Because self-update downloads the same way, 0.1.2 can't update itself to this version: download it from the release page once.

## [0.1.2] - 2026-12-09

Updates now show their download progress, and open apps — including the helpers they leave running in the background — are quit only after you say so. This is the first version you can get through self-update: on 0.1.1, choose **Check Now** in Settings › General.

### Added

- **Download progress.** Updates that are downloaded show how far they've got — a progress bar with percent and size — in the list, the inspector and the menu bar, and `mum update` shows it in the terminal. (Homebrew and App Store updates don't report progress.)
- **Quits background processes too.** Before an app is replaced or removed, Mac Update Manager now finds the helpers running from it — menu bar agents, updaters, XPC services — as well as the app, and asks you to quit them all: **Quit and Update**, **Always Quit Without Asking** or **Cancel**. They're asked to quit normally, never forced, so unsaved work can still be saved. Apps upgraded with Homebrew are quit first too, and reopened afterwards.
- **Quit without asking.** Turn on **Quit apps and their background processes without asking** in Settings › General to skip the question. Automatic updates leave open apps alone unless it's on. `mum update` and `mum uninstall` ask in the terminal, and `--yes` (or that setting) quits without asking.

### Changed

- **Mac Update Manager recognizes itself.** Its own row now shows whether it's up to date, from its GitHub releases, instead of appearing as Unsupported.
- **Clearer What's New.** Release notes in the self-update window show headings and bullet points instead of raw Markdown, and leave out the download links meant for the GitHub page.

## [0.1.1] - 2026-12-06

Mac Update Manager can now update itself. This is the last version you need to install by hand: from here on, new versions arrive in the app.

**Requires macOS 14 or later.** Version 0.1.0 can't update itself, so download this release once and replace 0.1.0 in Applications.

### Added

- **Self-update from GitHub.** Background checks look for new releases of Mac Update Manager. A new version shows above the list, in the menu bar menu and as a notification. **What's New…** shows the release notes with **Install and Relaunch**, **Skip This Version** and **Later**.
- **Same safety checks as every other update.** The new version is verified against GitHub's SHA-256 checksum, its code signature, the developer (Team ID), the bundle ID and a newer version number. The current copy goes to the Trash and is listed in History, so **Restore** can bring it back.
- **Check on demand.** Choose **Mac Update Manager › Check for a New Version of Mac Update Manager…**, or **Check Now** in Settings › General.
- **Beta versions are opt-in.** Turn on **Include beta versions** in Settings › General to be offered pre-releases. If you're on a beta, you're always offered the final release. Settings › General also shows the running version and lets you turn self-update checks off.

### Changed

- **winget-go 1.1.0.** The bundled helper used for winget suggestions is updated. Its new features are for Windows; suggestions on the Mac work as before.
- Internal clean-up: the app's checking, installing and background code was reorganized and more of it is covered by tests. Nothing should behave differently.

### Notes

- Run Mac Update Manager from your Applications folder. A copy opened straight from Downloads or a disk image runs from a read-only location that can't be replaced, and the app will ask you to move it first.

## [0.1.0] - 2026-12-05

The first release of Mac Update Manager: find updates for your Mac apps and Homebrew tools in one place, and install eligible app updates with safety checks.

**Requires macOS 14 or later.**

### Highlights

- **Check across multiple sources:** Mac App Store, Sparkle, Homebrew, Electron, and GitHub Releases. Apps matched by name are flagged for review; winget results are suggestions, not installable updates.
- **Install with safeguards:** downloaded apps are checked for a valid signature, matching developer and bundle ID, and a newer version. The previous app goes to the Trash, so you can restore it from History.
- **Manage Homebrew updates:** update casks and formulae from the app, including from the menu bar.
- **Use the bundled `mum` command-line tool** to check, update, inspect history, restore, or uninstall from Terminal.
- **Stay informed:** optional background checks, menu-bar status, notifications, and automatic updates for eligible apps.
- **Review and control matches:** confirm or reject matches, ignore apps or versions, follow beta channels, and set GitHub or Homebrew sources.

[Unreleased]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.9...HEAD
[0.1.9]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.8...v0.1.9
[0.1.8]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.7...v0.1.8
[0.1.7]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.6...v0.1.7
[0.1.6]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/badamsz/Mac-Update-Manager/releases/tag/v0.1.0
