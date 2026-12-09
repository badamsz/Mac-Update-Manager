import AppKit
import SwiftUI
import UpdateKit

/// The menu bar icon, with the number of updates waiting.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let count = model.counts.pending
        HStack(spacing: 3) {
            Image(systemName: count > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
            if count > 0 { Text("\(count)").monospacedDigit() }
        }
        .task {
            // The label exists as long as the menu bar item does, so it is
            // where the window-opening action and the agent start from.
            model.openMainWindowAction = { openWindow(id: "main") }
            model.startAgentIfNeeded()
        }
    }
}

/// The menu bar popover: updates with one-click install, Homebrew formulae,
/// and macOS updates for information.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let updates = model.menuBarUpdates
        let plans = model.installablePlans
        VStack(alignment: .leading, spacing: 10) {
            header

            if let release = model.appUpdate {
                Button {
                    model.showMainWindow()
                    model.showsAppUpdate = true
                } label: {
                    Label("Mac Update Manager \(release.version) is available", systemImage: "sparkles")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.link)
            }

            if updates.isEmpty {
                Text(model.run == nil ? "Checking your apps…" : "Your apps are up to date.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(updates.prefix(8)) { result in MenuBarUpdateRow(result: result) }
                }
                if updates.count > 8 {
                    Button("\(updates.count - 8) more…") { show(.updates) }
                        .buttonStyle(.link)
                }
                Button {
                    model.install(plans)
                } label: {
                    Text(plans.isEmpty ? "Update All" : "Update All (\(plans.count))").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(plans.isEmpty)
            }

            let formulae = model.upgradableTools
            if !formulae.isEmpty {
                Divider()
                HStack {
                    Label("\(formulae.count) Homebrew \(formulae.count == 1 ? "formula" : "formulae") outdated", systemImage: "terminal")
                    Spacer()
                    Button("Upgrade All") { model.upgradeTools(formulae) }
                        .controlSize(.small)
                }
            }

            if !model.macOSUpdates.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("macOS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(model.macOSUpdates) { update in
                        HStack {
                            Image(systemName: "apple.logo").foregroundStyle(.secondary)
                            Text(update.title)
                            Spacer()
                            if update.needsRestart { Text("Restart").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    Button("Open Software Update…") { MacOSUpdateLinks.openSoftwareUpdate() }
                        .buttonStyle(.link)
                }
            }

            Divider()
            HStack {
                Button("Open Mac Update Manager") { show(nil) }
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .help("Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .help("Quit Mac Update Manager")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 360)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Mac Update Manager").font(.headline)
                Group {
                    if model.isChecking {
                        Text("Checking…")
                    } else if model.isInstalling || model.isUpgradingTools {
                        Text("Installing updates…")
                    } else if let date = model.lastChecked {
                        Text("Checked \(date, format: .relative(presentation: .named))")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await model.check() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(model.isChecking)
            .help("Check now")
        }
    }

    private func show(_ section: AppModel.Section?) {
        if let section { model.section = section }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MenuBarUpdateRow: View {
    @Environment(AppModel.self) private var model
    let result: AppCheckResult

    var body: some View {
        HStack(spacing: 8) {
            AppIcon(path: result.app.path, bundleIdentifier: result.app.bundleIdentifier, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.app.name).lineLimit(1)
                Text("\(result.installedText) → \(result.availableText)")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer()
            if let state = model.installStates[result.id] {
                InstallStateLabel(state: state, transfer: model.installs.transfers[result.id]).font(.caption).labelStyle(.iconOnly)
            } else if let plan = model.plan(for: result), plan.method.isAutomatic {
                Button("Update") { model.install([plan]) }
                    .controlSize(.small)
            } else {
                Button("Open") { model.launch(result.app) }
                    .controlSize(.small)
                    .help("This update can't be installed automatically; open the app or its download page.")
            }
        }
    }
}

enum MacOSUpdateLinks {
    static func openSoftwareUpdate() {
        let urls = ["x-apple.systempreferences:com.apple.Software-Update-Settings.extension",
                    "x-apple.systempreferences:com.apple.preferences.softwareupdate"]
        _ = urls.contains { NSWorkspace.shared.open(URL(string: $0)!) }
    }
}
