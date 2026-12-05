import Foundation
import UpdateKit

/// Homebrew formulae: upgrades one at a time from `toolJobs`, so each row
/// shows its own result; uninstalls.
extension AppModel {
    var upgradableTools: [CLIToolResult] {
        tools.filter { $0.isOutdated && !$0.isPinned && !toolJobs.isPending($0.name) }
    }

    func upgradeTools(_ list: [CLIToolResult]) {
        toolJobs.enqueue(list.map { (id: $0.name, job: $0) })
        guard !isUpgradingTools, toolJobs.hasWaiting else { return }
        Task { await drainToolUpgrades() }
    }

    private func drainToolUpgrades() async {
        isUpgradingTools = true
        let homebrew = Homebrew()
        while let (name, tool) = toolJobs.next() {
            toolJobs.progress(name, .runningHomebrew)
            do {
                try await homebrew.upgrade(formulae: [name])
                toolJobs.finish(name, .done("Upgraded to \(tool.latestVersion) with Homebrew."))
                UpdateHistory.append(.formulaUpgrade(tool))
            } catch {
                toolJobs.finish(name, .failed(error.localizedDescription))
            }
        }
        reloadHistory()
        do { tools = try await homebrew.installedFormulae() } catch { Log.checks.error("brew info failed: \(error)") }
        isUpgradingTools = false
    }

    /// `brew uninstall --formula`; Homebrew refuses if others depend on it.
    func uninstallTool(_ tool: CLIToolResult) {
        guard toolJobs.begin(tool.name, .removing) else { return }
        Task {
            do {
                try await Homebrew().uninstall(formula: tool.name)
                toolJobs.remove(tool.name)
                tools.removeAll { $0.name == tool.name }
            } catch {
                toolJobs.finish(tool.name, .failed(error.localizedDescription))
            }
        }
    }
}
