import Foundation
import UpdateKit

/// MacPorts: listing ports, upgrading and removing them, and syncing the
/// ports tree. Every change asks for an administrator password (MacPorts
/// runs as root) in its own process, so a long build doesn't hold up the
/// app. Upgrades run as one `port upgrade`, since each would ask again.
extension AppModel {
    var upgradablePorts: [PortResult] {
        ports.filter { $0.isOutdated && !portJobs.isPending($0.name) }
    }

    func applyPorts(_ result: Result<[PortResult], Error>) {
        switch result {
        case let .success(list):
            ports = list
            portsError = nil
        case let .failure(error):
            ports = []
            portsError = error.localizedDescription
            Log.checks.error("port failed: \(error.localizedDescription)")
        }
        portsLastSync = macPorts?.lastSync()
    }

    private func reloadPorts() async {
        guard let macPorts else { return }
        let result: Result<[PortResult], Error>
        do { result = .success(try await macPorts.ports()) } catch { result = .failure(error) }
        applyPorts(result)
    }

    /// `port upgrade` for the chosen ports, with one password prompt. Ports
    /// still outdated afterwards are marked failed, with MacPorts' message.
    func upgradePorts(_ list: [PortResult]) {
        guard let macPorts, !isChangingPorts else { return }
        let names = list.map(\.name).filter { !portJobs.isPending($0) }
        guard !names.isEmpty else { return }
        for name in names { portJobs.begin(name, .runningMacPorts) }
        isChangingPorts = true
        Task {
            var failure: String?
            do { try await macPorts.upgrade(names) } catch { failure = error.localizedDescription }
            await reloadPorts()
            let stillOutdated = Set(ports.filter(\.isOutdated).map(\.name))
            for name in names {
                if stillOutdated.contains(name) || (failure != nil && ports.isEmpty) {
                    portJobs.finish(name, .failed(failure ?? "MacPorts didn't upgrade it."))
                } else {
                    let version = ports.first { $0.name == name }?.installedVersion ?? ""
                    portJobs.finish(name, .done("Upgraded to \(version) with MacPorts."))
                    UpdateHistory.append(.portUpgrade(name: name, from: list.first { $0.name == name }?.installedVersion, to: version))
                }
            }
            reloadHistory()
            isChangingPorts = false
        }
    }

    /// `port uninstall`; MacPorts refuses when other ports depend on it.
    func uninstallPort(_ port: PortResult) {
        guard let macPorts, !isChangingPorts, portJobs.begin(port.name, .removing) else { return }
        isChangingPorts = true
        Task {
            do {
                try await macPorts.uninstall(port.name)
                portJobs.remove(port.name)
                await reloadPorts()
            } catch {
                portJobs.finish(port.name, .failed(error.localizedDescription))
            }
            isChangingPorts = false
        }
    }

    /// `port selfupdate`: MacPorts itself and the ports tree, then a fresh
    /// list (new versions show only after this).
    func syncPorts() {
        guard let macPorts, !isSyncingPorts, !isChangingPorts else { return }
        isSyncingPorts = true
        Task {
            do {
                try await macPorts.sync()
            } catch {
                alertMessage = "Couldn't sync the MacPorts ports tree: \(error.localizedDescription)"
            }
            await reloadPorts()
            isSyncingPorts = false
        }
    }
}
