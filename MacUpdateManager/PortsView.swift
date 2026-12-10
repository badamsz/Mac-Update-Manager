import SwiftUI
import UpdateKit

/// MacPorts ports: what's installed, what the ports tree has newer, and
/// upgrading, removing and syncing — each asks for your password once.
struct PortsTable: View {
    @Environment(AppModel.self) private var model
    @State private var confirmUpgradeAll = false
    @State private var selection = Set<PortResult.ID>()
    @State private var pendingUninstall: PortResult?

    var body: some View {
        let ports = model.visiblePorts
        let upgradable = model.upgradablePorts
        Table(ports, selection: $selection) {
            TableColumn("Port") { port in
                VStack(alignment: .leading, spacing: 1) {
                    Text(port.name)
                    let detail = [port.variants.isEmpty ? nil : port.variants, port.isRequested ? nil : "dependency"].compactMap { $0 }
                    if !detail.isEmpty {
                        Text(detail.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .width(min: 200, ideal: 320)
            TableColumn("Installed") { Text($0.installedVersion).monospacedDigit() }
                .width(min: 80, ideal: 120)
            TableColumn("Latest") { port in
                Text(port.latestVersion).monospacedDigit().fontWeight(port.isOutdated ? .semibold : .regular)
            }
            .width(min: 80, ideal: 120)
            TableColumn("Status") { port in
                if let state = model.portJobs[port.name] {
                    InstallStateLabel(state: state)
                } else {
                    StatusLabel(status: port.isOutdated ? .updateAvailable : .upToDate)
                }
            }
            TableColumn("") { port in
                if port.isOutdated, model.portJobs[port.name]?.isPending != true {
                    Button("Upgrade") { model.upgradePorts([port]) }
                        .controlSize(.small)
                        .disabled(model.isChangingPorts || model.isSyncingPorts)
                }
            }
            .width(min: 80, ideal: 90)
        }
        .contextMenu(forSelectionType: PortResult.ID.self) { ids in
            let picked = model.visiblePorts.filter { ids.contains($0.id) && $0.isOutdated }
            if !picked.isEmpty {
                Button(picked.count == 1 ? "Upgrade \(picked[0].name)" : "Upgrade \(picked.count) Ports") { model.upgradePorts(picked) }
            }
            if let port = model.visiblePorts.first(where: { ids.contains($0.id) }) {
                Divider()
                Button("Uninstall \(port.name)\u{2026}") { pendingUninstall = port }
            }
        }
        .disabled(model.isSyncingPorts)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                if model.isSyncingPorts {
                    ProgressView().controlSize(.small)
                    Text("Syncing the ports tree…").foregroundStyle(.secondary)
                } else if model.isChangingPorts {
                    ProgressView().controlSize(.small)
                    Text("Running MacPorts… builds from source can take a while.").foregroundStyle(.secondary)
                } else {
                    Text(syncText).foregroundStyle(isStale ? .orange : .secondary)
                }
                Spacer()
                Button("Sync Ports Tree") { model.syncPorts() }
                    .help("Runs port selfupdate (asks for your password), so new versions show up.")
                    .disabled(model.isSyncingPorts || model.isChangingPorts)
                if !upgradable.isEmpty {
                    Button("Upgrade All (\(upgradable.count))") { confirmUpgradeAll = true }
                        .disabled(model.isSyncingPorts || model.isChangingPorts)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .confirmationDialog("Uninstall \(pendingUninstall?.name ?? "")?",
                            isPresented: Binding(get: { pendingUninstall != nil }, set: { if !$0 { pendingUninstall = nil } }),
                            presenting: pendingUninstall) { port in
            Button("Uninstall", role: .destructive) { model.uninstallPort(port) }
            Button("Cancel", role: .cancel) {}
        } message: { port in
            Text("Runs port uninstall \(port.name) as an administrator. MacPorts won't remove it if other installed ports depend on it.")
        }
        .confirmationDialog("Upgrade \(upgradable.count) ports with MacPorts?", isPresented: $confirmUpgradeAll) {
            Button("Upgrade \(upgradable.count)") { model.upgradePorts(upgradable) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(upgradable.map(\.name).joined(separator: ", ")
                 + "\n\nRuns port upgrade as an administrator (one password prompt). MacPorts may build from source, which can take a long time.")
        }
        .overlay {
            if ports.isEmpty {
                if let error = model.portsError {
                    ContentUnavailableView("MacPorts Unavailable", systemImage: "shippingbox", description: Text(error))
                } else if model.isChecking {
                    ProgressView()
                } else {
                    ContentUnavailableView("No Ports Installed", systemImage: "shippingbox")
                }
            }
        }
    }

    /// Older than a week: new versions may be missing from the list.
    private var isStale: Bool {
        guard let date = model.portsLastSync else { return true }
        return Date().timeIntervalSince(date) > 7 * 86400
    }

    private var syncText: String {
        guard let date = model.portsLastSync else { return "The ports tree hasn't been synced — new versions may be missing." }
        let when = date.formatted(.relative(presentation: .named))
        return isStale ? "Ports tree synced \(when) — sync to see new versions." : "Ports tree synced \(when)."
    }
}
