# Mac Update Manager

macOS app (SwiftUI) that finds and installs updates for installed apps and Homebrew tools, plus the `mum` command-line tool. See `docs/ARCHITECTURE.md` for the design and `README.md` for usage.

## Rules

- Keep `docs/ARCHITECTURE.md` in sync: any change to the layout, check or install flow, update sources, resolution rules, safety checks, permissions, background agent, app or `mum` commands, file locations, CI or Renovate must update the matching section in the same change. User-visible behaviour also goes in `README.md` and the in-app Help (`MacUpdateManager/HelpView.swift`).
- `Packages/UpdateKit` must build and test on Linux. Code that needs AppKit, Security, CryptoKit, UserNotifications or FSEvents goes behind `#if os(macOS)` / `#if canImport(...)`; keep the decision logic (planning, matching, scheduling) outside those blocks so it can be tested.
- Tests stay offline: use `StubFetcher` and the files in `Tests/UpdateKitTests/Fixtures` (see `PhaseTwoTests.swift`). Add a fixture rather than calling a real server.
- Use the shared helpers instead of re-implementing them: `Homebrew` for every brew call, `ProcessRunner` for other tools, `Trash` / `Shell.quote` / `PrivilegedRunner.move` for removals and admin commands, `JSONCoding` for JSON files, `UpdateHistory.append` for history, and `Log` (not a bare `try?`) for failures that shouldn't stop the work.
- Never weaken an install safety check (checksum/signature, code signature, Team ID, bundle ID, newer version, ask before quitting apps, old version to the Trash) without the user asking.
- Don't hand-edit the generated Xcode project; change `project.yml`.
- Before finishing: `swift build` and `swift test --package-path Packages/UpdateKit` must pass. The app target only builds on macOS, so push and check that CI (Tests and Release build) is green.
- Add user-visible changes to `CHANGELOG.md` under **[Unreleased]**, written for people installing the app (one line per paragraph or bullet); it becomes the GitHub release notes and the in-app What's New.
- Commit messages: a short summary line, then what changed and why.
