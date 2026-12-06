# Changelog

All notable changes to Mac Update Manager are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

The release workflow publishes the section for each tag as its GitHub release notes, followed by the download links, and the app shows it in **What's New…**, so write each section for people installing the app, one line per paragraph or bullet.

## [Unreleased]

### Changed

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

[Unreleased]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.1...HEAD
[0.1.1]: https://github.com/badamsz/Mac-Update-Manager/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/badamsz/Mac-Update-Manager/releases/tag/v0.1.0
