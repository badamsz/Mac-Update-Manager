import Foundation
import UpdateKit

/// Removing apps: work out the plan, ask (UninstallSheet), then remove.
extension AppModel {
    struct UninstallRequest: Identifiable {
        let id = UUID()
        let plan: UninstallPlan
    }

    func prepareUninstall(_ result: AppCheckResult) {
        guard !result.app.isAppleSystemApp, !isPreparingUninstall else { return }
        if result.app.isMacPortsApp {
            alertMessage = "MacPorts installed \(result.app.name). Remove its port in the Ports section (or with sudo port uninstall), so MacPorts' records stay right."
            return
        }
        isPreparingUninstall = true
        let casks = installedCasks
        let cask = UninstallPlan.cask(for: result, installedCasks: casks)
        let uninstaller = Uninstaller(engine: engine)
        Task {
            let plan = await uninstaller.plan(for: result.app, cask: cask, installedCasks: casks)
            uninstallRequest = UninstallRequest(plan: plan)
            isPreparingUninstall = false
        }
    }

    func cancelUninstall() {
        uninstallRequest = nil
    }

    func uninstall(_ plan: UninstallPlan, removing leftovers: [Leftover], packageItems: [PackageItem] = []) {
        uninstallRequest = nil
        let id = plan.app.id
        guard installs.begin(id, .removing) else { return }
        let uninstaller = Uninstaller(engine: engine)
        Task {
            do {
                let outcome = try await uninstaller.uninstall(plan, removing: leftovers, packageItems: packageItems)
                if let run { replaceRun(run.merging(nil, changed: [plan.app.path], present: Set(results.map(\.app.path)))) }
                installs.remove(id)
                if selection == id { selection = nil }
                alertMessage = outcome.message
            } catch {
                installs.finish(id, .failed(error.localizedDescription))
            }
            reloadHistory()
        }
    }
}
