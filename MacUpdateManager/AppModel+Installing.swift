import AppKit
import Foundation
import UpdateKit

/// Installing updates: one at a time from `installs`, then a re-check.
extension AppModel {
    /// A pending "installer signed by another developer" question.
    struct SignerQuestion: Identifiable {
        let id = UUID()
        let mismatch: SignerMismatch
        let reply: CheckedContinuation<SignerDecision, Never>
    }

    func plan(for result: AppCheckResult) -> UpdatePlan? {
        UpdatePlanner(installedCasks: installedCasks).plan(result)
    }

    /// Updates that can be installed now: automatic, not already queued.
    var installablePlans: [UpdatePlan] {
        results.compactMap(plan(for:)).filter { $0.method.isAutomatic && !installs.isPending($0.id) }
    }

    /// Whether any plan replaces an app bundle itself (so App Management is
    /// needed), as opposed to Homebrew, the App Store or Installer doing it.
    func needsAppManagement(_ plans: [UpdatePlan]) -> Bool {
        plans.contains(where: \.replacesBundle)
    }

    /// "Quit these to continue?" waiting for an answer.
    struct QuitQuestion: Identifiable {
        let id = UUID()
        let request: QuitRequest
        let reply: CheckedContinuation<QuitDecision, Never>
    }

    /// Queues updates; they install one at a time. `unattended` installs
    /// (the background agent's) don't ask to quit apps that are open.
    func install(_ plans: [UpdatePlan], unattended: Bool = false) {
        if unattended { unattendedInstalls.formUnion(plans.map(\.id)) }
        installs.enqueue(plans.map { (id: $0.id, job: $0) })
        guard !isInstalling, installs.hasWaiting else { return }
        Task { await drainInstalls() }
    }

    func cancelQueued() {
        installs.cancelWaiting()
    }

    private func drainInstalls() async {
        isInstalling = true
        var installedAny = false
        var relaunchPath: String?
        while let (id, plan) = installs.next() {
            do {
                let outcome = try await engine.install(plan, progress: { stage in
                    Task { @MainActor [weak self] in self?.installs.progress(id, stage) }
                }, transfer: { transfer in
                    Task { @MainActor [weak self] in self?.installs.transfer(id, transfer) }
                })
                installs.finish(id, outcome.handedOff ? .handedOff(outcome.message) : .done(outcome.message))
                installedAny = true
                if let path = outcome.relaunchPath { relaunchPath = path }
            } catch {
                installs.finish(id, .failed(error.localizedDescription))
            }
            unattendedInstalls.remove(id)
            reloadHistory()
        }
        isInstalling = false
        // This app replaced itself: start the new copy once the rest is done.
        if let relaunchPath { return relaunch(from: relaunchPath) }
        if installedAny { await check(keepFinished: true) }
    }

    func restore(_ entry: HistoryEntry) async {
        do {
            alertMessage = try await engine.restore(entry)
        } catch {
            alertMessage = "Could not restore \(entry.appName): \(error.localizedDescription)"
        }
        reloadHistory()
        await check()
    }

    /// Asks whether to open an installer package signed by someone other
    /// than the app's developer (remembered answers skip the question).
    func askSigner(_ mismatch: SignerMismatch) async -> SignerDecision {
        if preference(for: mismatch.app).trustedPackageSigners.contains(mismatch.signerTeam) { return .allowAlways }
        let decision = await withCheckedContinuation { (reply: CheckedContinuation<SignerDecision, Never>) in
            signerQuestion = SignerQuestion(mismatch: mismatch, reply: reply)
        }
        if decision == .allowAlways {
            update(mismatch.app, recheck: false) { $0.trustedPackageSigners.insert(mismatch.signerTeam) }
        }
        return decision
    }

    func answerSigner(_ decision: SignerDecision) {
        guard let question = signerQuestion else { return }
        signerQuestion = nil
        question.reply.resume(returning: decision)
    }

    /// Asks before quitting an app and its background processes, unless
    /// you've chosen to quit them without asking. Nobody is asked for the
    /// background agent's installs: open apps are left for later.
    func askQuit(_ request: QuitRequest) async -> QuitDecision {
        if request.isForce {
            if settings.forceQuitWithoutAsking { return .quit }
        } else if settings.quitAppsWithoutAsking {
            return .quit
        }
        if unattendedInstalls.contains(request.app.id) { return .cancel }
        // One question at a time (an uninstall can run beside the queue).
        while quitQuestion != nil { try? await Task.sleep(nanoseconds: 200_000_000) }
        return await withCheckedContinuation { (reply: CheckedContinuation<QuitDecision, Never>) in
            quitQuestion = QuitQuestion(request: request, reply: reply)
        }
    }

    /// `always` turns on quitting without asking from now on.
    func answerQuit(_ decision: QuitDecision, always: Bool = false) {
        guard let question = quitQuestion else { return }
        quitQuestion = nil
        if always, decision == .quit {
            if question.request.isForce { settings.forceQuitWithoutAsking = true } else { settings.quitAppsWithoutAsking = true }
        }
        question.reply.resume(returning: decision)
    }

    func forgetSigner(_ team: String, for app: InstalledApp) {
        update(app, recheck: false) { $0.trustedPackageSigners.remove(team) }
    }

    // MARK: App Management permission

    /// Tests the permission (macOS shows its prompt the first time).
    @discardableResult
    func checkAppManagement() async -> AppManagementPermission.Status {
        let apps = results.map(\.app)
        let status = await Task.detached(priority: .utility) { AppManagementPermission.probe(apps: apps) }.value
        appManagement = status
        return status
    }

    func openAppManagementSettings() {
        if !AppManagementPermission.openSettings() {
            alertMessage = "Open System Settings › Privacy & Security › App Management and turn on Mac Update Manager."
        }
    }
}
