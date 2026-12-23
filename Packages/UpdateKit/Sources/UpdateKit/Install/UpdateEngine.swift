#if os(macOS)
import AppKit
import Foundation
import Security

public struct InstallOutcome: Sendable {
    public var entry: HistoryEntry
    /// One line for the user: what happened.
    public var message: String
    /// Handed to another app to finish (Installer, the App Store), so the
    /// update isn't done yet.
    public var handedOff = false
    /// This app replaced itself; relaunch from here (`RelaunchHelper`).
    public var relaunchPath: String?
}

public enum InstallError: LocalizedError {
    case needsManual(String)
    case appStillRunning(String)
    /// You chose not to quit it (or nobody was there to ask).
    case leftRunning(String)
    case noAppInDownload
    case unknownArchive
    case noMacAsset(String)
    case commandFailed(String)
    case swapFailed(String)
    case sameVersionServed(host: String, version: String, listed: String, app: String, updatesItself: Bool)

    public var errorDescription: String? {
        switch self {
        case let .needsManual(reason): reason
        case let .appStillRunning(name): "\(name) did not quit. Save your work, quit it, and try again."
        case let .leftRunning(name): "\(name) is still open, so it was left as it is. Quit it and try again."
        case .noAppInDownload: "The download does not contain the app."
        case .unknownArchive: "The download is not a disk image, zip, tarball or installer package."
        case let .noMacAsset(repo): "The GitHub release of \(repo) has no download for this Mac."
        case let .commandFailed(message): message
        case let .sameVersionServed(host, version, listed, app, updatesItself):
            "\(host) still serves \(version), the version you have, although \(listed) is listed. The vendor may be rolling it out gradually; try again later."
                + (updatesItself ? " \(app) also updates itself, so opening it may get \(listed) sooner." : "")
        case let .swapFailed(message): "The new version could not be put in place: \(message). The previous version was left where it was."
        }
    }
}

/// The standard macOS password prompt, through AppleScript.
public struct AppleScriptPrivilegedRunner: PrivilegedRunner {
    public init() {}

    public func run(_ command: String, prompt: String) async throws {
        let source = ProcessPrivilegedRunner.appleScript(command, prompt: prompt)
        try await MainActor.run {
            var error: NSDictionary?
            guard let script = NSAppleScript(source: source) else { throw InstallError.commandFailed("Could not prepare the administrator prompt.") }
            script.executeAndReturnError(&error)
            if let error {
                if (error[NSAppleScript.errorNumber] as? Int) == -128 { throw InstallError.commandFailed("Cancelled.") }
                throw InstallError.commandFailed(error[NSAppleScript.errorMessage] as? String ?? "The administrator command failed.")
            }
        }
    }
}

/// Installs updates: downloads, verifies, swaps bundles, keeps history.
public struct UpdateEngine: Sendable {
    public var workDirectory: URL
    public var historyURL: URL
    public var privileged: any PrivilegedRunner
    public var fetcher: any HTTPFetching
    public var homebrew: Homebrew
    public var masPath: String?
    /// How long to wait for a running app to quit.
    public var quitTimeout: TimeInterval
    /// Asked when an installer package's signer differs from the app's
    /// developer but the download was verified another way. Nil refuses.
    public var confirmSigner: (@Sendable (SignerMismatch) async -> SignerDecision)?
    /// Asked before quitting the app and its background processes. Nil
    /// quits them (they can still ask to save).
    public var confirmQuit: (@Sendable (QuitRequest) async -> QuitDecision)?

    public init(
        workDirectory: URL = UpdateChecker.defaultCacheDirectory.appendingPathComponent("installs", isDirectory: true),
        historyURL: URL = UpdateHistory.defaultURL,
        privileged: any PrivilegedRunner = AppleScriptPrivilegedRunner(),
        fetcher: any HTTPFetching = URLSessionFetcher(),
        homebrew: Homebrew = Homebrew(),
        masPath: String? = ProcessRunner.find("mas"),
        quitTimeout: TimeInterval = 20,
        confirmSigner: (@Sendable (SignerMismatch) async -> SignerDecision)? = nil,
        confirmQuit: (@Sendable (QuitRequest) async -> QuitDecision)? = nil
    ) {
        self.confirmSigner = confirmSigner
        self.confirmQuit = confirmQuit
        self.workDirectory = workDirectory
        self.historyURL = historyURL
        self.privileged = privileged
        self.fetcher = fetcher
        self.homebrew = homebrew
        self.masPath = masPath
        self.quitTimeout = quitTimeout
    }

    // MARK: Install

    /// `transfer` gets download progress (a few times a second) when the
    /// update is a download; Homebrew and the App Store don't report any.
    public func install(_ plan: UpdatePlan, progress: @escaping @Sendable (InstallStage) -> Void = { _ in },
                        transfer: @escaping @Sendable (TransferProgress) -> Void = { _ in }) async throws -> InstallOutcome {
        progress(.preparing)
        var outcome: InstallOutcome
        do {
            switch plan.method {
            case let .manual(_, reason):
                throw InstallError.needsManual(reason)
            case let .appStore(trackID, page):
                outcome = try await updateFromAppStore(plan, trackID: trackID, page: page)
            case let .homebrewCask(token):
                // Homebrew replaces the bundle under a running app; quit it first.
                progress(.waitingToQuit)
                let wasRunning = try await quitBlocking(plan.app, reason: .update)
                progress(.runningHomebrew)
                outcome = try await brewUpgrade(plan, token: token)
                if wasRunning { await reopen(plan.app.path) }
            case let .githubRelease(repository, tag, version):
                let assets = try await GitHubAssets(fetcher: fetcher).release(repository: repository, tag: tag)
                guard let url = GitHubAssets.pick(assets.map(\.url)) else { throw InstallError.noMacAsset(repository) }
                // GitHub's published digest, when the API (token) was used.
                let digest = assets.first { $0.url == url }?.sha256
                let spec = DownloadSpec(url: url, source: .github, version: version, sha256: digest)
                outcome = try await downloadAndInstall(plan, spec: spec, progress: progress, transfer: transfer)
            case let .download(spec):
                outcome = try await downloadAndInstall(plan, spec: spec, progress: progress, transfer: transfer)
            }
        } catch {
            // A background service a force quit stopped is started again
            // whether or not the update worked.
            _ = await restoreStoppedJobs(for: plan.app)
            throw error
        }
        if let note = await restoreStoppedJobs(for: plan.app) { outcome.message += " " + note }
        UpdateHistory.append(outcome.entry, at: historyURL)
        progress(.done)
        return outcome
    }

    private func entry(_ plan: UpdatePlan, method: String, trashed: String? = nil, notes: [String] = []) -> HistoryEntry {
        HistoryEntry(appName: plan.app.name, bundleIdentifier: plan.app.bundleIdentifier, appPath: plan.app.path,
                     fromVersion: plan.app.displayVersion ?? "?", toVersion: plan.targetVersion, method: method,
                     trashedPath: trashed, notes: notes)
    }

    private func updateFromAppStore(_ plan: UpdatePlan, trackID: String?, page: URL?) async throws -> InstallOutcome {
        if let masPath, let trackID {
            _ = try await run(masPath, ["upgrade", trackID])
            return InstallOutcome(entry: entry(plan, method: "mas upgrade \(trackID)"), message: "Updated through the App Store.")
        }
        let url = trackID.flatMap { URL(string: "macappstore://apps.apple.com/app/id\($0)") } ?? page
        guard let url else { throw InstallError.needsManual("Open the App Store to update \(plan.app.name).") }
        await MainActor.run { _ = NSWorkspace.shared.open(url) }
        return InstallOutcome(entry: entry(plan, method: "App Store"), message: "Opened \(plan.app.name) in the App Store; click Update there.",
                              handedOff: true)
    }

    private func brewUpgrade(_ plan: UpdatePlan, token: String) async throws -> InstallOutcome {
        guard homebrew.isInstalled else { throw InstallError.needsManual("Homebrew is not installed.") }
        func brew(_ verb: String, _ action: () async throws -> Void) async throws {
            do {
                try await action()
            } catch let failure as Homebrew.Failure where failure.needsPassword {
                throw InstallError.commandFailed("Homebrew needed an administrator password for \(token) and didn't get one. Try again and enter it, or run `brew \(verb) --cask \(token)` in Terminal.")
            }
        }
        let before = InventoryScanner.installedCaskVersions()[token]
        try await brew("upgrade") { try await homebrew.upgrade(cask: token) }
        let after = InventoryScanner.installedCaskVersions()[token]
        if BrewCheck.updated(bundleUnchanged: Self.unchanged(plan.app), caskBefore: before, caskAfter: after) {
            var message = "Updated with Homebrew."
            if Self.unchanged(plan.app), let after {
                message += " Homebrew now has \(after); the app itself still reports \(plan.app.displayVersion ?? "its old version")."
            }
            return InstallOutcome(entry: entry(plan, method: "brew upgrade --cask \(token)"), message: message)
        }

        // Homebrew already lists the new version but the app on disk is the
        // old one (restored, or replaced by hand), so `upgrade` did nothing.
        try await brew("reinstall") { try await homebrew.reinstall(cask: token) }
        var notes = ["Homebrew already listed the new version, so it was reinstalled."]
        var trashed: String?
        if Self.unchanged(plan.app) {
            // Only a copy Homebrew doesn't install is stale. The app at this
            // path may be the one Homebrew just reinstalled, reporting the
            // same version (iStat Menus 7.50.3 says 7.50): never trash that.
            let caskApps = await homebrew.appNames(cask: token)
            if BrewCheck.isStaleCopy(appFileName: plan.app.fileName, caskApps: caskApps) {
                do {
                    trashed = try Trash.move(URL(fileURLWithPath: plan.app.path))?.path
                    notes.append("The old copy at \(plan.app.path) is in the Trash; Homebrew installed \(caskApps?.joined(separator: ", ") ?? "the app").")
                } catch {
                    notes.append("The old copy at \(plan.app.path) is still there; delete it once you've checked the new one.")
                }
            } else {
                notes.append("The app still reports \(plan.app.displayVersion ?? "the same version"); Homebrew has \(InventoryScanner.installedCaskVersions()[token] ?? plan.targetVersion).")
            }
        }
        var record = entry(plan, method: "brew reinstall --cask \(token)", notes: notes)
        // Not restorable: the new copy lives where Homebrew put it.
        record.notes += trashed.map { ["Previous version: \($0)"] } ?? []
        return InstallOutcome(entry: record, message: (["Reinstalled with Homebrew."] + notes.dropFirst()).joined(separator: " "))
    }

    /// True when the bundle at the app's path is still the version that was
    /// there before (or is gone).
    static func unchanged(_ app: InstalledApp) -> Bool {
        guard let now = InventoryScanner(searchRoots: [], caskroomRoots: [], readsTeamIdentifiers: false)
            .readApp(at: URL(fileURLWithPath: app.path)) else { return false }
        return now.shortVersion == app.shortVersion && now.buildVersion == app.buildVersion
    }

    // MARK: Download installs

    private func downloadAndInstall(_ plan: UpdatePlan, spec: DownloadSpec, progress: @escaping @Sendable (InstallStage) -> Void,
                                    transfer: @escaping @Sendable (TransferProgress) -> Void) async throws -> InstallOutcome {
        let fm = FileManager.default
        let work = workDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        var keepWork = false
        defer { if !keepWork { try? fm.removeItem(at: work) } }

        progress(.downloading)
        let file = try await download(spec, for: plan.app, into: work, transfer: transfer)

        progress(.verifying)
        try DownloadVerifier.verify(file, against: spec)
        guard let kind = spec.kind ?? DownloadVerifier.sniff(file) else { throw InstallError.unknownArchive }

        if kind == .pkg {
            keepWork = true
            return try await openPackage(file, plan: plan, spec: spec)
        }

        progress(.extracting)
        let staging = work.appendingPathComponent("staging", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let packageInImage = try await extract(file, kind: kind, into: staging, work: work, for: plan.app,
                                               packages: spec.packageNames ?? [])
        if let packageInImage {
            keepWork = true
            return try await openPackage(packageInImage, plan: plan, spec: spec)
        }
        guard let newApp = findApp(in: staging, matching: plan.app) else { throw InstallError.noAppInDownload }
        do {
            try checkReplacement(newApp, for: plan.app, spec: spec)
        } catch let VerificationError.olderVersion(installed, found) where found == installed {
            throw InstallError.sameVersionServed(host: spec.url.host ?? "the vendor", version: found,
                                                 listed: plan.targetVersion, app: plan.app.name,
                                                 updatesItself: spec.appUpdatesItself == true)
        }

        // This app updating itself keeps running until the swap is done,
        // then relaunches (the caller does that, after saving its state).
        let isSelf = SelfUpdate.isRunningApp(plan.app, runningPath: Bundle.main.bundlePath)
        progress(.waitingToQuit)
        let wasRunning = isSelf ? false : try await quitBlocking(plan.app, reason: .update)

        progress(.replacing)
        let destination = Self.destination(for: plan.app, newBundleName: newApp.lastPathComponent)
        let trashed = try await swap(plan.app, with: newApp, to: destination)

        if wasRunning { await reopen(destination) }

        var notes: [String] = []
        var adopted: String?
        if let token = plan.adoptCask, homebrew.isInstalled {
            progress(.adopting)
            do {
                try await homebrew.adopt(cask: token)
                adopted = token
                notes.append("Adopted into Homebrew as \(token).")
            } catch {
                notes.append("Not adopted into Homebrew: \(error.localizedDescription)")
            }
        }
        let message = (isSelf ? "Updated to \(plan.targetVersion). Relaunching." : "Updated to \(plan.targetVersion). The previous version is in the Trash.")
            + (notes.isEmpty ? "" : " " + notes.joined(separator: " "))
        var record = entry(plan, method: "Download from \(spec.source.displayName) (\(spec.verification))", trashed: trashed, notes: notes)
        record.adoptedCask = adopted
        if destination != plan.app.path {
            record.appPath = destination
            record.previousPath = plan.app.path
        }
        return InstallOutcome(entry: record, message: message, relaunchPath: isSelf ? destination : nil)
    }

    private func download(_ spec: DownloadSpec, for app: InstalledApp, into work: URL,
                          transfer: @escaping @Sendable (TransferProgress) -> Void) async throws -> URL {
        var request = URLRequest(url: spec.url)
        request.timeoutInterval = 60
        switch spec.source {
        case .sparkle: for (k, v) in SparkleProvider.headers(for: app) { request.setValue(v, forHTTPHeaderField: k) }
        case .electron: request.setValue("electron-builder", forHTTPHeaderField: "User-Agent")
        default: request.setValue(URLSessionFetcher.userAgent, forHTTPHeaderField: "User-Agent")
        }
        let observer = DownloadObserver(report: transfer)
        let (temp, response) = try await URLSession.shared.download(for: request, delegate: observer)
        observer.finish()
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPError.status(http.statusCode, spec.url)
        }
        let name = (response.suggestedFilename?.isEmpty == false ? response.suggestedFilename! : spec.url.lastPathComponent)
            .replacingOccurrences(of: "/", with: "_")
        let file = work.appendingPathComponent(name.isEmpty ? "download" : name)
        try FileManager.default.moveItem(at: temp, to: file)
        return file
    }

    /// Unpacks into `staging`. Returns an installer package when a disk
    /// image holds one instead of an app.
    private func extract(_ file: URL, kind: ArchiveKind, into staging: URL, work: URL, for target: InstalledApp,
                         packages: [String]) async throws -> URL? {
        switch kind {
        case .zip:
            _ = try await run("/usr/bin/ditto", ["-x", "-k", file.path, staging.path])
        case .tarGZ, .tarXZ, .tarBZ2:
            _ = try await run("/usr/bin/tar", ["-xf", file.path, "-C", staging.path])
        case .dmg:
            let mount = work.appendingPathComponent("mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            // "Y" accepts a licence agreement shown on attach.
            _ = try await run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-noverify",
                                                   "-mountpoint", mount.path, file.path], input: Data("Y\n".utf8))
            defer { Task { _ = try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) } }
            // The cask says which installer package to run: that one, even
            // hidden (Jump Desktop Connect's ".jdc.sparkle_guided.pkg").
            if !packages.isEmpty {
                guard let pkg = AppPicker.package(in: mount, named: packages) else {
                    _ = try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
                    throw InstallError.commandFailed("The download doesn't contain the installer Homebrew names (\(packages.joined(separator: ", "))).")
                }
                let copy = work.appendingPathComponent(pkg.lastPathComponent)
                _ = try await run("/usr/bin/ditto", [pkg.path, copy.path])
                _ = try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
                return copy
            }
            // The app being updated, not just the first one: a disk image can
            // hold others (PreForm's has FormWashCureUpdater.app). With no
            // match, the first, so the bundle ID check explains what's wrong.
            if let app = findApp(in: mount, matching: target, depth: 2) ?? findApp(in: mount, matching: nil, depth: 2) {
                _ = try await run("/usr/bin/ditto", [app.path, staging.appendingPathComponent(app.lastPathComponent).path])
                _ = try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
                return nil
            }
            if let pkg = AppPicker.package(in: mount, named: []) {
                let copy = work.appendingPathComponent(pkg.lastPathComponent)
                _ = try await run("/usr/bin/ditto", [pkg.path, copy.path])
                _ = try? await run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
                return copy
            }
            throw InstallError.noAppInDownload
        case .pkg:
            return file
        }
        return nil
    }

    /// The new bundle: see `AppPicker`.
    func findApp(in folder: URL, matching app: InstalledApp?, depth: Int = 3) -> URL? {
        AppPicker.pick(in: folder, matching: app, depth: depth)
    }

    static func find(in folder: URL, depth: Int, where test: (URL) -> Bool) -> URL? {
        var found: URL?
        walk(folder, depth: depth) { url in
            if found == nil, test(url) { found = url; return false }
            return found == nil
        }
        return found
    }

    static func walk(_ folder: URL, depth: Int, _ visit: (URL) -> Bool) {
        AppPicker.walk(folder, depth: depth, visit)
    }

    /// The safety rules: valid code signature, same developer, same bundle
    /// ID, and actually newer.
    func checkReplacement(_ newApp: URL, for app: InstalledApp, spec: DownloadSpec) throws {
        guard let new = InventoryScanner(searchRoots: [], caskroomRoots: []).readApp(at: newApp) else {
            throw InstallError.noAppInDownload
        }
        if let id = app.bundleIdentifier, new.bundleIdentifier != id {
            throw VerificationError.wrongBundle(expected: id, found: new.bundleIdentifier)
        }
        try CodeSignature.validate(newApp)
        if let team = app.teamIdentifier {
            guard new.teamIdentifier == team else { throw VerificationError.wrongTeam(expected: team, found: new.teamIdentifier) }
        } else if !spec.verification.hasPublishedCheck {
            throw VerificationError.unverifiable
        }
        // Newer by version, or by build when the version is unchanged.
        let installed = app.shortVersion ?? app.buildVersion ?? ""
        let found = new.shortVersion ?? new.buildVersion ?? ""
        switch AppVersion.compare(found, installed) {
        case .orderedDescending?: return
        case .orderedSame?:
            if let b1 = app.buildVersion, let b2 = new.buildVersion, AppVersion.compare(b2, b1) == .orderedDescending { return }
            throw VerificationError.olderVersion(installed: installed, found: found)
        case .orderedAscending?:
            throw VerificationError.olderVersion(installed: installed, found: found)
        case nil:
            return // Unparseable versions: the signature checks above decide.
        }
    }

    /// Finds the app and every process running from its bundle (helpers,
    /// menu bar agents, XPC services), asks `confirmQuit`, then asks them
    /// to quit — never forcing them. Returns whether the app itself was
    /// running, so it can be reopened.
    func quitBlocking(_ app: InstalledApp, reason: QuitRequest.Reason) async throws -> Bool {
        let found = ProcessMatcher.blocking(await ProcessMatcher.running(), appPath: app.path,
                                            excludingPID: ProcessInfo.processInfo.processIdentifier)
        guard !found.isEmpty else { return false }
        let request = QuitRequest(app: app, processes: found, reason: reason)
        if let confirmQuit, await confirmQuit(request) == .cancel {
            throw InstallError.leftRunning(app.name)
        }
        let remaining = await ProcessMatcher.terminate(found, timeout: quitTimeout)
        if !remaining.isEmpty {
            // Only when asked: never forced without a Force Quit answer.
            let force = QuitRequest(app: app, processes: remaining, reason: reason, isForce: true)
            guard let confirmQuit, await confirmQuit(force) == .quit else {
                throw InstallError.appStillRunning(ProcessMatcher.joined(remaining.map(\.name)))
            }
            try await forceQuit(remaining, of: app)
        }
        return ProcessMatcher.includesApp(found, appPath: app.path)
    }

    /// Background services stopped by a force quit, to load again after the
    /// update (see `restoreStoppedJobs`).
    private static let stoppedJobs = StoppedJobs()

    /// Boots out the launchd jobs running the app's code (or the process
    /// would come straight back), then SIGKILLs what's left — as an
    /// administrator when a job is a daemon or a process isn't ours.
    private func forceQuit(_ processes: [RunningProcess], of app: InstalledApp) async throws {
        let jobs = ForceQuit.jobs(appPath: app.path, folders: PackageInspector.standardLaunchFolders)
        let others = processes.contains { kill($0.pid, 0) != 0 && errno == EPERM }
        let script = ForceQuit.script(jobs: jobs, pids: processes.map(\.pid), uid: getuid())
        do {
            if ForceQuit.needsAdministrator(jobs: jobs, othersProcesses: others) {
                try await privileged.run(script, prompt: "Mac Update Manager needs your password to force quit what's running from \(app.name).")
            } else {
                _ = try await ProcessRunner.run("/bin/sh", ["-c", script], timeout: 60)
            }
        } catch {
            throw InstallError.appStillRunning("\(ProcessMatcher.joined(processes.map(\.name))) (force quit failed: \(error.localizedDescription))")
        }
        await Self.stoppedJobs.set(jobs, for: app.path)
        // Give launchd a moment, then check nothing came back.
        let deadline = Date().addingTimeInterval(5)
        var still: [RunningProcess] = []
        repeat {
            try? await Task.sleep(nanoseconds: 300_000_000)
            still = ProcessMatcher.blocking(await ProcessMatcher.running(), appPath: app.path,
                                            excludingPID: ProcessInfo.processInfo.processIdentifier)
        } while !still.isEmpty && Date() < deadline
        guard still.isEmpty else {
            throw InstallError.appStillRunning("\(ProcessMatcher.joined(still.map(\.name))) (it came back after a force quit)")
        }
    }

    /// Forgets stopped jobs without loading them (the app is being removed).
    func discardStoppedJobs(for app: InstalledApp) async {
        _ = await Self.stoppedJobs.take(for: app.path)
    }

    /// Loads background services a force quit stopped, once the update is
    /// in place. Jobs inside the app come back when it opens.
    func restoreStoppedJobs(for app: InstalledApp) async -> String? {
        let jobs = await Self.stoppedJobs.take(for: app.path)
        guard !jobs.isEmpty else { return nil }
        if let script = ForceQuit.restoreScript(jobs: jobs, uid: getuid()) {
            do {
                if jobs.contains(where: { $0.isDaemon && !$0.isInBundle }) {
                    try await privileged.run(script, prompt: "Mac Update Manager needs your password to start \(app.name)'s background service again.")
                } else {
                    _ = try await ProcessRunner.run("/bin/sh", ["-c", script], timeout: 60)
                }
            } catch {
                Log.install.error("Couldn't restart \(app.name)'s background services: \(error.localizedDescription)")
                return "\(app.name)'s background service was stopped and couldn't be started again; restart your Mac or open \(app.name)."
            }
        }
        return jobs.contains(where: \.isInBundle)
            ? "\(app.name)'s background service was stopped; it starts again when \(app.name) opens."
            : "\(app.name)'s background service was stopped and started again."
    }

    /// Opens an app again (without bringing it forward) after an update.
    func reopen(_ path: String) async {
        guard FileManager.default.fileExists(atPath: path) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config)
    }

    /// Moves the installed bundle to the Trash and the new one into its
    /// place. Uses an administrator prompt when the folder needs it, and
    /// puts the old bundle back if the move fails.
    /// Where the new bundle goes: the installed path, except that a bundle
    /// whose name carries its version ("TigerVNC Viewer 1.15.0.app") is
    /// replaced by the new name, so the name matches what's inside and
    /// Homebrew can adopt it.
    static func destination(for app: InstalledApp, newBundleName: String) -> String {
        guard newBundleName != app.fileName, let version = app.shortVersion, !version.isEmpty,
              app.fileName.contains(version) else { return app.path }
        let folder = (app.path as NSString).deletingLastPathComponent
        let candidate = (folder as NSString).appendingPathComponent(newBundleName)
        return FileManager.default.fileExists(atPath: candidate) ? app.path : candidate
    }

    private func swap(_ app: InstalledApp, with newApp: URL, to destinationPath: String) async throws -> String? {
        let destination = URL(fileURLWithPath: destinationPath)
        let original = URL(fileURLWithPath: app.path)
        let trashed: URL?
        do {
            trashed = try Trash.move(original)
        } catch {
            return try await privilegedSwap(app, with: newApp, to: destinationPath)
        }
        do {
            try FileManager.default.moveItem(at: newApp, to: destination)
        } catch {
            if let trashed { try? FileManager.default.moveItem(at: trashed, to: original) }
            throw InstallError.swapFailed(error.localizedDescription)
        }
        return trashed?.path
    }

    private func privilegedSwap(_ app: InstalledApp, with newApp: URL, to destination: String) async throws -> String {
        // One prompt, and the old bundle goes back if the copy fails.
        let trashed = Trash.uniqueURL(for: app.fileName, label: app.displayVersion ?? "old").path
        let q = Shell.quote
        let command = "/bin/mv \(q(app.path)) \(q(trashed)) && (/usr/bin/ditto \(q(newApp.path)) \(q(destination)) || /bin/mv \(q(trashed)) \(q(app.path)))"
        try await privileged.run(command, prompt: "Mac Update Manager needs your password to update \(app.name).")
        guard FileManager.default.fileExists(atPath: destination) else { throw InstallError.swapFailed("the app is missing after the move") }
        return trashed
    }

    /// Checks an installer package's signature, then opens it in Installer
    /// for the user to finish.
    private func openPackage(_ pkg: URL, plan: UpdatePlan, spec: DownloadSpec) async throws -> InstallOutcome {
        let output = String(decoding: try await run("/usr/sbin/pkgutil", ["--check-signature", pkg.path]), as: UTF8.self)
        // "signed by untrusted certificate" also starts with "Status: signed".
        guard output.contains("signed by a developer certificate issued by Apple") || output.contains("signed Apple Software") else {
            throw VerificationError.codeSignature("the installer package is not signed with an Apple-issued certificate")
        }
        var notes = ["Opened in Installer."]
        if let team = plan.app.teamIdentifier, !output.contains("(\(team))") {
            let signer = Self.packageSigner(output)
            guard let signer, let signerTeam = Self.teamID(in: signer), signer.hasPrefix("Developer ID Installer:"),
                  spec.verification.hasPublishedCheck, let confirmSigner,
                  await isNotarizedPackage(pkg)
            else { throw VerificationError.packageSigner(expected: team, signer: signer) }
            let mismatch = SignerMismatch(app: plan.app, appTeam: team, signer: signer, signerTeam: signerTeam,
                                          verification: spec.verification)
            switch await confirmSigner(mismatch) {
            case .deny: throw VerificationError.packageSigner(expected: team, signer: signer)
            case .allowOnce: notes.append("Signed by \(signer), not the app's developer (\(team)); allowed once.")
            case .allowAlways: notes.append("Signed by \(signer), not the app's developer (\(team)); trusted for this app.")
            }
        }
        let installer = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app")
        _ = try await NSWorkspace.shared.open([pkg], withApplicationAt: installer, configuration: NSWorkspace.OpenConfiguration())
        return InstallOutcome(entry: entry(plan, method: "Installer package from \(spec.source.displayName)", notes: notes),
                              message: "The installer package was checked and opened in Installer; finish the installation there.",
                              handedOff: true)
    }

    /// Gatekeeper's verdict for installer packages: notarized Developer ID.
    private func isNotarizedPackage(_ pkg: URL) async -> Bool {
        // spctl prints its verdict on standard error; any non-zero exit fails.
        (try? await run("/usr/sbin/spctl", ["--assess", "--type", "install", pkg.path])) != nil
    }

    /// "Name (TEAMID)" → "TEAMID".
    static func teamID(in signer: String) -> String? {
        guard let open = signer.lastIndex(of: "("), let close = signer.lastIndex(of: ")"), open < close else { return nil }
        let id = String(signer[signer.index(after: open)..<close])
        return id.count == 10 && id.allSatisfy({ $0.isLetter || $0.isNumber }) ? id : nil
    }

    /// "Developer ID Installer: Name (TEAMID)" from `pkgutil --check-signature`.
    static func packageSigner(_ output: String) -> String? {
        output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("1. ") }
            .map { String($0.dropFirst(3)) }
    }

    // MARK: Restore

    /// Puts the previous version back from the Trash; the newer one goes to
    /// the Trash in its place.
    @discardableResult
    public func restore(_ entry: HistoryEntry) async throws -> String {
        if entry.restored {
            throw InstallError.commandFailed("\(entry.appName) \(entry.fromVersion) was already restored from this update.")
        }
        guard let trashedPath = entry.trashedPath, FileManager.default.fileExists(atPath: trashedPath) else {
            throw InstallError.commandFailed("The previous version is no longer in the Trash.")
        }
        let fm = FileManager.default
        let current = URL(fileURLWithPath: entry.appPath)
        let destination = URL(fileURLWithPath: entry.previousPath ?? entry.appPath)
        do {
            if fm.fileExists(atPath: current.path) { try Trash.move(current) }
            try fm.moveItem(at: URL(fileURLWithPath: trashedPath), to: destination)
        } catch {
            let q = Shell.quote
            let aside = Trash.uniqueURL(for: entry.appName + ".app", label: entry.toVersion).path
            try await privileged.run("( [ ! -e \(q(entry.appPath)) ] || /bin/mv \(q(entry.appPath)) \(q(aside)) ) && /bin/mv \(q(trashedPath)) \(q(entry.previousPath ?? entry.appPath))",
                                     prompt: "Mac Update Manager needs your password to restore \(entry.appName).")
        }
        UpdateHistory.markRestored(entry.id, at: historyURL)
        var message = entry.kind == .uninstall
            ? "Put \(entry.appName) \(entry.fromVersion) back in place."
            : "Restored \(entry.appName) \(entry.fromVersion). Version \(entry.toVersion) is in the Trash."
        if let token = entry.adoptedCask {
            message += " " + (await forgetCask(token))
        }
        return message
    }

    /// Removes Homebrew's install record for a cask (its Caskroom folder,
    /// moved to the Trash) without touching the app. `brew uninstall` would
    /// delete the app that was just put back.
    private func forgetCask(_ token: String) async -> String {
        guard let caskroom = await homebrew.caskroom()
        else { return "Homebrew still lists \(token); run `brew uninstall --cask \(token)` only after moving the app aside." }
        guard !token.contains("/"), !token.contains("..") else { return "" }
        let record = URL(fileURLWithPath: caskroom).appendingPathComponent(token, isDirectory: true)
        guard FileManager.default.fileExists(atPath: record.path) else { return "" }
        do {
            try Trash.move(record)
            return "Homebrew no longer manages it (its \(token) record is in the Trash)."
        } catch {
            return "Homebrew still lists \(token): \(error.localizedDescription)"
        }
    }

    // MARK: Helpers

    @discardableResult
    func run(_ tool: String, _ arguments: [String], environment: [String: String] = [:], timeout: TimeInterval = 600, input: Data? = nil) async throws -> Data {
        do {
            return try await ProcessRunner.run(tool, arguments, environment: environment, timeout: timeout, input: input)
        } catch let ProcessRunner.Failure.exited(name, code, output) {
            throw InstallError.commandFailed("\(name) failed (\(code)): \(ProcessRunner.summarize(output))")
        }
    }
}
/// Reports a download's progress from its task's `progress`, throttled.
///
/// No lock may be held while calling `observe`: with `.initial` it calls
/// the handler right away, on this thread. (0.1.2 held one, so the first
/// report waited on it forever and every download hung.)
final class DownloadObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let reporter: TransferReporter
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?
    private weak var task: URLSessionTask?

    init(report: @escaping @Sendable (TransferProgress) -> Void) {
        reporter = TransferReporter(report: report)
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let observation = task.progress.observe(\.completedUnitCount, options: [.initial, .new]) { [weak self, weak task] _, _ in
            guard let self, let task else { return }
            self.send(task)
        }
        lock.lock()
        self.task = task
        self.observation = observation
        lock.unlock()
    }

    private func send(_ task: URLSessionTask) {
        let expected = task.countOfBytesExpectedToReceive
        reporter.record(TransferProgress(received: task.countOfBytesReceived,
                                         expected: expected == NSURLSessionTransferSizeUnknown ? nil : expected))
    }

    /// The final figures, and no more reports.
    func finish() {
        lock.lock()
        let observation = self.observation, task = self.task
        self.observation = nil
        lock.unlock()
        observation?.invalidate()
        if let task { send(task) }
    }
}

#endif
